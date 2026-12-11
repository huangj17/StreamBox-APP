import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../lan/phone_input_server.dart';
import '../dlna_xml.dart';

/// 接收端的 SSDP：应答 M-SEARCH（组播和单播都应答，iPhone 只能单播问），
/// 定时广播 NOTIFY alive，停止时发 byebye。
class SsdpAdvertiser {
  SsdpAdvertiser._(
    this._socket,
    this._udn,
    this._location,
    this._interface,
    this._group,
    this._groupPort,
    this._allowLoopback,
  ) {
    _socket.listen(_onEvent, onError: (_) {});
  }

  static const maxAge = 1800;
  static const _server = 'Android UPnP/1.0 StreamBox/1.0';

  final RawDatagramSocket _socket;
  final String _udn;
  final Uri _location;
  final InternetAddress? _interface;
  final InternetAddress _group;
  final int _groupPort;
  final bool _allowLoopback;
  Timer? _alive;
  bool _closed = false;
  final _random = Random();

  /// 本机监听的端口（测试用随机端口）
  int get port => _socket.port;

  /// [interfaceAddress] 是电视的局域网地址：在这块网卡上加入组播组、发
  /// NOTIFY。[port] 只给测试改（默认 1900）。1900 被别的程序独占时绑随机
  /// 端口：收不到组播搜索，只靠 NOTIFY 让控制端发现。
  static Future<SsdpAdvertiser> start({
    required String udn,
    required Uri location,
    InternetAddress? interfaceAddress,
    int port = ssdpPort,
    bool multicast = true,
    bool allowLoopback = false,
  }) async {
    final group = InternetAddress(ssdpGroup);
    RawDatagramSocket socket;
    try {
      socket = await RawDatagramSocket.bind(
        InternetAddress.anyIPv4,
        port,
        reuseAddress: true,
        reusePort: !Platform.isWindows,
        ttl: 2,
      );
    } on SocketException catch (e) {
      debugPrint('SSDP 端口 $port 被占用，只发 NOTIFY: $e');
      socket = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0, ttl: 2);
    }
    if (multicast) {
      try {
        final nic = interfaceAddress == null
            ? null
            : await _interfaceOf(interfaceAddress);
        socket.joinMulticast(group, nic);
        if (interfaceAddress != null) {
          socket.setRawOption(
            RawSocketOption(
              RawSocketOption.levelIPv4,
              RawSocketOption.IPv4MulticastInterface,
              Uint8List.fromList(interfaceAddress.rawAddress),
            ),
          );
        }
      } catch (e) {
        debugPrint('SSDP 加入组播失败: $e');
      }
    }
    final ad = SsdpAdvertiser._(
      socket,
      udn,
      location,
      interfaceAddress,
      group,
      ssdpPort,
      allowLoopback,
    );
    if (multicast) {
      ad._announce('ssdp:alive');
      // 刚开时多发一次，防丢包
      Timer(const Duration(seconds: 2), () => ad._announce('ssdp:alive'));
      ad._alive = Timer.periodic(
        const Duration(minutes: 15),
        (_) => ad._announce('ssdp:alive'),
      );
    }
    return ad;
  }

  static Future<NetworkInterface?> _interfaceOf(InternetAddress address) async {
    final all = await NetworkInterface.list(type: InternetAddressType.IPv4);
    for (final nic in all) {
      if (nic.addresses.any((a) => a.address == address.address)) return nic;
    }
    return null;
  }

  /// 接收端宣布的所有类型
  static List<String> typesOf(String udn) => [
    'upnp:rootdevice',
    udn,
    mediaRendererType,
    avTransportType,
    renderingControlType,
    connectionManagerType,
  ];

  static String usnOf(String udn, String type) =>
      type == udn ? udn : '$udn::$type';

  /// 一条 M-SEARCH 该回哪些类型（空 = 不回）
  static List<String> matches(SsdpMessage search, String udn) {
    if (!search.isSearch) return const [];
    final man = search['man']?.replaceAll('"', '').trim();
    if (man != 'ssdp:discover') return const [];
    final st = search['st']?.trim() ?? '';
    final types = typesOf(udn);
    if (st == 'ssdp:all') return types;
    if (types.contains(st)) return [st];
    // 请求的版本不高于我们的（都是 1）
    final m = RegExp(r'^(urn:.+:)(\d+)$').firstMatch(st);
    if (m != null) {
      final prefix = m[1]!;
      final version = int.parse(m[2]!);
      for (final t in types) {
        if (t.startsWith(prefix) && version <= 1) return [t];
      }
    }
    return const [];
  }

  /// 回给搜索者的 200 OK
  static String response(String udn, Uri location, String type) =>
      SsdpMessage('HTTP/1.1 200 OK', {
        'cache-control': 'max-age=$maxAge',
        'date': HttpDate.format(DateTime.now()),
        'ext': '',
        'location': location.toString(),
        'server': _server,
        'st': type,
        'usn': usnOf(udn, type),
      }).encode();

  static String notify(String udn, Uri location, String type, String nts) {
    final headers = <String, String>{
      'host': '$ssdpGroup:$ssdpPort',
      'nt': type,
      'nts': nts,
      'usn': usnOf(udn, type),
    };
    if (nts == 'ssdp:alive') {
      headers['cache-control'] = 'max-age=$maxAge';
      headers['location'] = location.toString();
      headers['server'] = _server;
    }
    return SsdpMessage('NOTIFY * HTTP/1.1', headers).encode();
  }

  void _onEvent(RawSocketEvent event) {
    if (event != RawSocketEvent.read) return;
    final dg = _socket.receive();
    if (dg == null || _closed) return;
    final from = dg.address;
    final allowed = from.isLoopback
        ? _allowLoopback
        : PhoneInputServer.isPrivateIPv4(from.address);
    if (!allowed) return;
    final msg = SsdpMessage.parse(dg.data);
    if (msg == null) return;
    final types = matches(msg, _udn);
    if (types.isEmpty) return;
    // 组播搜索按 MX 随机晚一点回，免得一起回挤爆；单播马上回
    final unicast = msg['host']?.startsWith(ssdpGroup) == false;
    final mx = int.tryParse(msg['mx'] ?? '') ?? 1;
    final delay = unicast
        ? Duration.zero
        : Duration(milliseconds: _random.nextInt(min(mx, 1) * 500 + 1));
    Timer(delay, () {
      if (_closed) return;
      for (final t in types) {
        _socket.send(utf8.encode(response(_udn, _location, t)), from, dg.port);
      }
    });
  }

  void _announce(String nts) {
    if (_closed && nts == 'ssdp:alive') return;
    for (final t in typesOf(_udn)) {
      try {
        _socket.send(
          utf8.encode(notify(_udn, _location, t, nts)),
          _group,
          _groupPort,
        );
      } catch (_) {}
    }
  }

  InternetAddress? get interfaceAddress => _interface;

  Future<void> close() async {
    if (_closed) return;
    _alive?.cancel();
    _announce('ssdp:byebye');
    _closed = true;
    // 让 byebye 发出去
    await Future<void>.delayed(const Duration(milliseconds: 50));
    _socket.close();
  }
}
