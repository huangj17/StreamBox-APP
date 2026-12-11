import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

import '../../../core/network/url_policy.dart';
import '../../lan/phone_input_server.dart';
import '../dlna_xml.dart';
import 'renderer_descriptions.dart';

/// AVTransport 的播放状态
enum TransportState {
  noMedia('NO_MEDIA_PRESENT'),
  stopped('STOPPED'),
  playing('PLAYING'),
  paused('PAUSED_PLAYBACK'),
  transitioning('TRANSITIONING');

  const TransportState(this.upnp);
  final String upnp;
}

/// 控制端设置的媒体
class RendererMedia {
  const RendererMedia(this.uri, this.metadata);

  final Uri uri;
  final String metadata;

  String? get title => didlTitle(metadata);
}

/// 控制端要电视做的事。接收页收到后操作播放器，再用
/// [DlnaRendererServer.report] 回报状态。
sealed class RendererCommand {
  const RendererCommand();
}

final class RendererLoad extends RendererCommand {
  const RendererLoad(this.media, {required this.autoplay});
  final RendererMedia media;

  /// 正在播的时候换了片子：接着播新的
  final bool autoplay;
}

final class RendererPlay extends RendererCommand {
  const RendererPlay(this.media);
  final RendererMedia media;
}

final class RendererPause extends RendererCommand {
  const RendererPause();
}

final class RendererStop extends RendererCommand {
  const RendererStop();
}

final class RendererSeek extends RendererCommand {
  const RendererSeek(this.position);
  final Duration position;
}

final class RendererVolume extends RendererCommand {
  const RendererVolume(this.volume);

  /// 0–100
  final int volume;
}

final class RendererMute extends RendererCommand {
  const RendererMute(this.muted);
  final bool muted;
}

/// 电视上的 DLNA 接收端（MediaRenderer）的 HTTP 部分：设备描述、SOAP 控制、
/// GENA 事件。SSDP 由 `SsdpAdvertiser` 负责。
///
/// - 只接受私网 IPv4 来的请求（测试里可以放行本机）；
/// - 控制端给的地址要过 [UrlPolicy.requireCastUrl]；
/// - 事件回调只发回订阅者自己的地址。
class DlnaRendererServer {
  DlnaRendererServer._(
    this._server,
    this.location,
    this.udn,
    this.name,
    this.model,
    this._allowLoopback,
    this._checkUrl,
  ) {
    _server.listen(_accept, onError: (_) {});
  }

  /// 优先端口（被占用时随机）
  static const preferredPort = 7790;
  static const _maxBody = 64 * 1024;
  static const _subscriptionTimeout = Duration(seconds: 1800);

  final HttpServer _server;
  final bool _allowLoopback;

  /// 控制端给的播放地址的检查（不合格抛 [FormatException]）
  final Future<Uri> Function(String raw) _checkUrl;
  int _setUriSerial = 0;

  /// 设备描述地址（SSDP 的 LOCATION）
  final Uri location;
  final String udn;
  final String name;
  final String model;

  final _commands = StreamController<RendererCommand>.broadcast();

  /// 控制端的操作
  Stream<RendererCommand> get commands => _commands.stream;

  RendererMedia? _media;
  RendererMedia? get media => _media;
  TransportState _state = TransportState.noMedia;
  TransportState get state => _state;
  Duration _position = Duration.zero;
  DateTime _positionAt = DateTime.now();
  Duration _duration = Duration.zero;
  int _volume = 100;
  bool _muted = false;

  final _subscriptions = <String, _Subscription>{};
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 3)
    ..idleTimeout = const Duration(seconds: 5);
  bool _closed = false;

  /// [host] 是写进 LOCATION 的局域网地址。[bind] 只给测试用（回环）。
  /// [checkUrl] 默认是 [UrlPolicy.requireCastTarget]（会解析域名），测试里
  /// 可以换掉。
  static Future<DlnaRendererServer> start({
    required String host,
    required String udn,
    required String name,
    String model = 'StreamBox',
    int port = preferredPort,
    InternetAddress? bind,
    bool allowLoopback = false,
    Future<Uri> Function(String raw)? checkUrl,
  }) async {
    final address = bind ?? InternetAddress.anyIPv4;
    HttpServer server;
    try {
      server = await HttpServer.bind(address, port);
    } on SocketException {
      server = await HttpServer.bind(address, 0);
    }
    final location = Uri(
      scheme: 'http',
      host: host,
      port: server.port,
      path: '/dlna/device.xml',
    );
    return DlnaRendererServer._(
      server,
      location,
      udn,
      name,
      model,
      allowLoopback,
      checkUrl ?? UrlPolicy.requireCastTarget,
    );
  }

  // -------------------------------------------------------------------------
  // 状态（接收页回报）

  /// 当前播放位置（播放中按经过的时间往前推）
  Duration get position {
    if (_state != TransportState.playing) return _position;
    final p = _position + DateTime.now().difference(_positionAt);
    return _duration > Duration.zero && p > _duration ? _duration : p;
  }

  Duration get duration => _duration;
  int get volume => _volume;
  bool get muted => _muted;

  /// 接收页回报播放器的状态。播放状态、时长、音量变了就推事件。
  void report({
    TransportState? state,
    Duration? position,
    Duration? duration,
    int? volume,
    bool? muted,
  }) {
    if (_closed) return;
    var avChanged = false, rcChanged = false;
    if (position != null) {
      _position = position;
      _positionAt = DateTime.now();
    } else if (state != null && state != _state) {
      // 播放状态变了，把推算的位置定下来
      _position = this.position;
      _positionAt = DateTime.now();
    }
    if (state != null && state != _state) {
      _state = state;
      avChanged = true;
    }
    if (duration != null && duration != _duration) {
      _duration = duration;
      avChanged = true;
    }
    if (volume != null && volume != _volume) {
      _volume = volume.clamp(0, 100);
      rcChanged = true;
    }
    if (muted != null && muted != _muted) {
      _muted = muted;
      rcChanged = true;
    }
    if (avChanged) _notify('AVTransport');
    if (rcChanged) _notify('RenderingControl');
  }

  // -------------------------------------------------------------------------
  // HTTP

  bool _allowedPeer(InternetAddress? address) {
    if (address == null) return false;
    if (address.isLoopback) return _allowLoopback;
    return address.type == InternetAddressType.IPv4 &&
        PhoneInputServer.isPrivateIPv4(address.address);
  }

  Future<void> _accept(HttpRequest req) async {
    final res = req.response;
    try {
      res.headers
        ..set(HttpHeaders.serverHeader, 'Android UPnP/1.0 StreamBox/1.0')
        ..set(HttpHeaders.cacheControlHeader, 'no-cache');
      if (_closed || !_allowedPeer(req.connectionInfo?.remoteAddress)) {
        res.statusCode = HttpStatus.forbidden;
        return;
      }
      final path = req.uri.path;
      switch ((req.method, path)) {
        case ('GET' || 'HEAD', '/dlna/device.xml'):
          _xml(
            res,
            rendererDeviceDescription(udn: udn, name: name, model: model),
          );
        case ('GET' || 'HEAD', '/dlna/AVTransport.xml'):
          _xml(res, avTransportScpd);
        case ('GET' || 'HEAD', '/dlna/RenderingControl.xml'):
          _xml(res, renderingControlScpd);
        case ('GET' || 'HEAD', '/dlna/ConnectionManager.xml'):
          _xml(res, connectionManagerScpd);
        case ('POST', '/dlna/AVTransport/control'):
          await _control(req, avTransportType, _avTransport);
        case ('POST', '/dlna/RenderingControl/control'):
          await _control(req, renderingControlType, _renderingControl);
        case ('POST', '/dlna/ConnectionManager/control'):
          await _control(req, connectionManagerType, _connectionManager);
        case ('SUBSCRIBE', _) when _eventServices.containsKey(path):
          _subscribe(req, _eventServices[path]!);
        case ('UNSUBSCRIBE', _) when _eventServices.containsKey(path):
          _unsubscribe(req);
        default:
          res.statusCode = HttpStatus.notFound;
      }
    } catch (e) {
      debugPrint('投屏接收端请求出错: $e');
      try {
        res.statusCode = HttpStatus.internalServerError;
      } catch (_) {}
    } finally {
      try {
        await res.close();
      } catch (_) {}
    }
  }

  static const _eventServices = {
    '/dlna/AVTransport/event': 'AVTransport',
    '/dlna/RenderingControl/event': 'RenderingControl',
    '/dlna/ConnectionManager/event': 'ConnectionManager',
  };

  void _xml(HttpResponse res, String body, {int status = HttpStatus.ok}) {
    final bytes = utf8.encode(body);
    res
      ..statusCode = status
      ..headers.set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"')
      ..headers.set('EXT', '')
      ..contentLength = bytes.length
      ..add(bytes);
  }

  Future<void> _control(
    HttpRequest req,
    String serviceType,
    FutureOr<Map<String, String>> Function(SoapCall) handle,
  ) async {
    final body = await _readBody(req);
    if (body == null) {
      req.response.statusCode = HttpStatus.requestEntityTooLarge;
      return;
    }
    try {
      final call = parseSoapRequest(body);
      final id = call['InstanceID'];
      if (id != null && id.trim() != '0') throw UpnpError.invalidInstanceId;
      final out = await handle(call);
      _xml(req.response, soapResponse(serviceType, call.action, out));
    } on UpnpError catch (e) {
      _xml(req.response, soapFault(e), status: HttpStatus.internalServerError);
    }
  }

  static Future<String?> _readBody(HttpRequest req) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in req) {
      bytes.add(chunk);
      if (bytes.length > _maxBody) return null;
    }
    return utf8.decode(bytes.takeBytes(), allowMalformed: true);
  }

  // -------------------------------------------------------------------------
  // AVTransport

  Future<Map<String, String>> _setUri(SoapCall call) async {
    final serial = ++_setUriSerial;
    final raw = (call['CurrentURI'] ?? '').trim();
    final Uri uri;
    try {
      uri = await _checkUrl(raw);
    } on FormatException {
      throw UpnpError.resourceNotFound;
    }
    // 解析域名时控制端又换了片子：以后来的为准
    if (_closed || serial != _setUriSerial) return const {};
    final wasPlaying =
        _state == TransportState.playing ||
        _state == TransportState.transitioning;
    final media = RendererMedia(uri, call['CurrentURIMetaData'] ?? '');
    _media = media;
    _position = Duration.zero;
    _positionAt = DateTime.now();
    _duration = Duration.zero;
    _state = wasPlaying ? TransportState.transitioning : TransportState.stopped;
    _commands.add(RendererLoad(media, autoplay: wasPlaying));
    _notify('AVTransport');
    return const {};
  }

  FutureOr<Map<String, String>> _avTransport(SoapCall call) {
    switch (call.action) {
      case 'SetAVTransportURI':
        return _setUri(call);
      case 'Play':
        final media = _media;
        if (media == null) throw UpnpError.noContents;
        if (_state != TransportState.playing) {
          _state = TransportState.transitioning;
          _notify('AVTransport');
        }
        _commands.add(RendererPlay(media));
        return const {};
      case 'Pause':
        if (_media == null) throw UpnpError.transitionNotAvailable;
        _commands.add(const RendererPause());
        return const {};
      case 'Stop':
        if (_media != null) _commands.add(const RendererStop());
        report(state: _media == null ? null : TransportState.stopped);
        return const {};
      case 'Seek':
        if (_media == null) throw UpnpError.transitionNotAvailable;
        final unit = (call['Unit'] ?? '').trim();
        if (unit != 'REL_TIME' && unit != 'ABS_TIME') {
          throw UpnpError.seekModeNotSupported;
        }
        final target = parseUpnpTime(call['Target']);
        if (target == null) throw UpnpError.illegalSeekTarget;
        _position = target;
        _positionAt = DateTime.now();
        _commands.add(RendererSeek(target));
        return const {};
      case 'Next' || 'Previous':
        throw UpnpError.transitionNotAvailable;
      case 'SetPlayMode':
        if ((call['NewPlayMode'] ?? 'NORMAL') != 'NORMAL') {
          throw UpnpError.invalidArgs;
        }
        return const {};
      case 'GetTransportInfo':
        return {
          'CurrentTransportState': _state.upnp,
          'CurrentTransportStatus': 'OK',
          'CurrentSpeed': '1',
        };
      case 'GetPositionInfo':
        final media = _media;
        final pos = upnpTime(position);
        return {
          'Track': media == null ? '0' : '1',
          'TrackDuration': upnpTime(_duration),
          'TrackMetaData': media?.metadata ?? '',
          'TrackURI': media?.uri.toString() ?? '',
          'RelTime': pos,
          'AbsTime': pos,
          'RelCount': '2147483647',
          'AbsCount': '2147483647',
        };
      case 'GetMediaInfo':
        final media = _media;
        return {
          'NrTracks': media == null ? '0' : '1',
          'MediaDuration': upnpTime(_duration),
          'CurrentURI': media?.uri.toString() ?? '',
          'CurrentURIMetaData': media?.metadata ?? '',
          'NextURI': '',
          'NextURIMetaData': '',
          'PlayMedium': 'NETWORK',
          'RecordMedium': 'NOT_IMPLEMENTED',
          'WriteStatus': 'NOT_IMPLEMENTED',
        };
      case 'GetTransportSettings':
        return {'PlayMode': 'NORMAL', 'RecQualityMode': 'NOT_IMPLEMENTED'};
      case 'GetDeviceCapabilities':
        return {
          'PlayMedia': 'NETWORK',
          'RecMedia': 'NOT_IMPLEMENTED',
          'RecQualityModes': 'NOT_IMPLEMENTED',
        };
      case 'GetCurrentTransportActions':
        return {'Actions': _actions};
      default:
        throw UpnpError.invalidAction;
    }
  }

  String get _actions => switch (_state) {
    TransportState.noMedia => '',
    TransportState.stopped => 'Play,Seek',
    TransportState.playing => 'Pause,Stop,Seek',
    TransportState.paused => 'Play,Stop,Seek',
    TransportState.transitioning => 'Stop',
  };

  // -------------------------------------------------------------------------
  // RenderingControl / ConnectionManager

  Map<String, String> _renderingControl(SoapCall call) {
    switch (call.action) {
      case 'GetVolume':
        return {'CurrentVolume': '$_volume'};
      case 'SetVolume':
        final v = int.tryParse((call['DesiredVolume'] ?? '').trim());
        if (v == null || v < 0 || v > 100) throw UpnpError.invalidArgs;
        _commands.add(RendererVolume(v));
        report(volume: v);
        return const {};
      case 'GetMute':
        return {'CurrentMute': _muted ? '1' : '0'};
      case 'SetMute':
        final raw = (call['DesiredMute'] ?? '').trim().toLowerCase();
        final m = raw == '1' || raw == 'true' || raw == 'yes';
        _commands.add(RendererMute(m));
        report(muted: m);
        return const {};
      default:
        throw UpnpError.invalidAction;
    }
  }

  Map<String, String> _connectionManager(SoapCall call) {
    switch (call.action) {
      case 'GetProtocolInfo':
        return {'Source': '', 'Sink': rendererSinkProtocols.join(',')};
      case 'GetCurrentConnectionIDs':
        return {'ConnectionIDs': '0'};
      case 'GetCurrentConnectionInfo':
        return {
          'RcsID': '0',
          'AVTransportID': '0',
          'ProtocolInfo': '',
          'PeerConnectionManager': '',
          'PeerConnectionID': '-1',
          'Direction': 'Input',
          'Status': 'OK',
        };
      default:
        throw UpnpError.invalidAction;
    }
  }

  // -------------------------------------------------------------------------
  // GENA

  void _subscribe(HttpRequest req, String service) {
    final res = req.response;
    final sid = req.headers.value('sid');
    final timeout = _timeoutOf(req.headers.value('timeout'));
    if (sid != null) {
      // 续订
      final sub = _subscriptions[sid];
      if (sub == null || sub.service != service) {
        res.statusCode = HttpStatus.preconditionFailed;
        return;
      }
      sub.expires = DateTime.now().add(timeout);
      res.headers
        ..set('SID', sid)
        ..set('TIMEOUT', 'Second-${timeout.inSeconds}');
      return;
    }
    if (req.headers.value('nt') != 'upnp:event') {
      res.statusCode = HttpStatus.preconditionFailed;
      return;
    }
    final peer = req.connectionInfo!.remoteAddress;
    final callback = _callbackOf(req.headers.value('callback'), peer);
    if (callback == null) {
      res.statusCode = HttpStatus.preconditionFailed;
      return;
    }
    _expire();
    if (_subscriptions.length >= 32) {
      res.statusCode = HttpStatus.serviceUnavailable;
      return;
    }
    final id = 'uuid:${randomUuid()}';
    final sub = _Subscription(
      id,
      service,
      callback,
      DateTime.now().add(timeout),
    );
    _subscriptions[id] = sub;
    res.headers
      ..set('SID', id)
      ..set('TIMEOUT', 'Second-${timeout.inSeconds}');
    // 回复发出去以后再推第一次事件
    Timer(const Duration(milliseconds: 50), () => _send(sub));
  }

  void _unsubscribe(HttpRequest req) {
    final sid = req.headers.value('sid');
    if (sid == null || _subscriptions.remove(sid) == null) {
      req.response.statusCode = HttpStatus.preconditionFailed;
    }
  }

  static Duration _timeoutOf(String? raw) {
    final m = RegExp(
      r'second-(\d+)',
      caseSensitive: false,
    ).firstMatch(raw ?? '');
    final seconds = int.tryParse(m?[1] ?? '');
    if (seconds == null) return _subscriptionTimeout;
    return Duration(seconds: seconds.clamp(60, _subscriptionTimeout.inSeconds));
  }

  /// CALLBACK 头里第一个发回订阅者自己的 http 地址
  Uri? _callbackOf(String? raw, InternetAddress peer) {
    for (final m in RegExp(r'<([^>]+)>').allMatches(raw ?? '')) {
      final uri = Uri.tryParse(m[1]!.trim());
      if (uri == null ||
          uri.scheme != 'http' ||
          uri.userInfo.isNotEmpty ||
          uri.host != peer.address) {
        continue;
      }
      return uri;
    }
    return null;
  }

  void _expire() {
    final now = DateTime.now();
    _subscriptions.removeWhere((_, s) => s.expires.isBefore(now));
  }

  void _notify(String service) {
    if (_closed) return;
    _expire();
    for (final s in _subscriptions.values) {
      if (s.service == service) unawaited(_send(s));
    }
  }

  String _eventBody(String service) {
    String property(String name, String value) =>
        '<e:property><$name>${xmlEscape(value)}</$name></e:property>';
    final props = switch (service) {
      'AVTransport' => property('LastChange', _avLastChange()),
      'RenderingControl' => property('LastChange', _rcLastChange()),
      _ =>
        property('SourceProtocolInfo', '') +
            property('SinkProtocolInfo', rendererSinkProtocols.join(',')) +
            property('CurrentConnectionIDs', '0'),
    };
    return '<?xml version="1.0" encoding="utf-8"?>'
        '<e:propertyset xmlns:e="urn:schemas-upnp-org:event-1-0">'
        '$props</e:propertyset>';
  }

  String _avLastChange() {
    final media = _media;
    String v(String name, String value) => '<$name val="${xmlEscape(value)}"/>';
    return '<Event xmlns="urn:schemas-upnp-org:metadata-1-0/AVT/">'
        '<InstanceID val="0">'
        '${v('TransportState', _state.upnp)}'
        '${v('TransportStatus', 'OK')}'
        '${v('TransportPlaySpeed', '1')}'
        '${v('CurrentPlayMode', 'NORMAL')}'
        '${v('NumberOfTracks', media == null ? '0' : '1')}'
        '${v('CurrentTrack', media == null ? '0' : '1')}'
        '${v('CurrentTrackDuration', upnpTime(_duration))}'
        '${v('CurrentMediaDuration', upnpTime(_duration))}'
        '${v('AVTransportURI', media?.uri.toString() ?? '')}'
        '${v('CurrentTrackURI', media?.uri.toString() ?? '')}'
        '${v('AVTransportURIMetaData', media?.metadata ?? '')}'
        '${v('CurrentTrackMetaData', media?.metadata ?? '')}'
        '${v('CurrentTransportActions', _actions)}'
        '</InstanceID></Event>';
  }

  String _rcLastChange() =>
      '<Event xmlns="urn:schemas-upnp-org:metadata-1-0/RCS/">'
      '<InstanceID val="0">'
      '<Volume channel="Master" val="$_volume"/>'
      '<Mute channel="Master" val="${_muted ? 1 : 0}"/>'
      '</InstanceID></Event>';

  Future<void> _send(_Subscription s) async {
    if (_closed || !_subscriptions.containsKey(s.id)) return;
    final seq = s.seq;
    s.seq = seq >= 0xFFFFFFFF ? 1 : seq + 1;
    try {
      final req = await _client
          .openUrl('NOTIFY', s.callback)
          .timeout(const Duration(seconds: 3));
      final body = utf8.encode(_eventBody(s.service));
      req.headers
        ..set(HttpHeaders.contentTypeHeader, 'text/xml; charset="utf-8"')
        ..set('NT', 'upnp:event')
        ..set('NTS', 'upnp:propchange')
        ..set('SID', s.id)
        ..set('SEQ', '$seq');
      req.contentLength = body.length;
      req.add(body);
      final res = await req.close().timeout(const Duration(seconds: 3));
      await res.drain<void>();
      if (res.statusCode == HttpStatus.preconditionFailed) {
        _subscriptions.remove(s.id);
      }
    } catch (_) {
      // 控制端不在了：到期时清掉
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _subscriptions.clear();
    _client.close(force: true);
    await _server.close(force: true);
    await _commands.close();
  }
}

class _Subscription {
  _Subscription(this.id, this.service, this.callback, this.expires);

  final String id;
  final String service;
  final Uri callback;
  DateTime expires;
  int seq = 0;
}
