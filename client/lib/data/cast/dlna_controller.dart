import 'package:dio/dio.dart';

import 'dlna_device.dart';
import 'dlna_xml.dart';

/// 电视报回来的播放位置
class CastPosition {
  const CastPosition(this.position, this.duration, {this.uri});

  final Duration position;
  final Duration duration;

  /// 电视正在放的地址（被别的 App 抢走时和我们给的不一样）
  final String? uri;
}

/// 电视的播放状态（AVTransport 的 TransportState）
enum CastTransport {
  playing,
  paused,
  stopped,
  transitioning,
  noMedia,
  unknown;

  static CastTransport parse(String? raw) => switch (raw?.trim()) {
    'PLAYING' => playing,
    'PAUSED_PLAYBACK' || 'PAUSED_RECORDING' => paused,
    'STOPPED' => stopped,
    'TRANSITIONING' => transitioning,
    'NO_MEDIA_PRESENT' => noMedia,
    _ => unknown,
  };
}

/// 控制一台电视（投屏控制页用；测试里换成假的）
abstract interface class CastControl {
  DlnaRenderer get renderer;
  Future<void> setUri(String url, String metadata);
  Future<void> play();
  Future<void> pause();
  Future<void> stop();
  Future<void> seek(Duration to);
  Future<CastTransport> transport();
  Future<CastPosition> position();
  Future<int?> volume();
  Future<void> setVolume(int v);
  void close();
}

/// 发送端控制一台电视：SOAP 调 AVTransport / RenderingControl。每个请求 5 秒
/// 超时，只连设备描述里那台主机（[parseRendererDescription] 已经检查过）。
class DlnaController implements CastControl {
  DlnaController(this.renderer, {Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 5),
              sendTimeout: const Duration(seconds: 5),
              receiveTimeout: const Duration(seconds: 5),
              responseType: ResponseType.plain,
              followRedirects: false,
              validateStatus: (s) => s != null && s < 600,
            ),
          );

  @override
  final DlnaRenderer renderer;
  final Dio _dio;

  Future<Map<String, String>> _call(
    Uri control,
    String serviceType,
    String action,
    Map<String, String> args,
  ) async {
    final res = await _dio.postUri<String>(
      control,
      data: soapEnvelope(serviceType, action, args),
      options: Options(
        headers: {
          'Content-Type': 'text/xml; charset="utf-8"',
          'SOAPACTION': '"$serviceType#$action"',
        },
      ),
    );
    final body = res.data ?? '';
    final status = res.statusCode ?? 0;
    if (status != 200 && status != 500) {
      throw UpnpError(status, '设备返回 HTTP $status');
    }
    return parseSoapResponse(body, action);
  }

  Future<Map<String, String>> _av(String action, [Map<String, String>? args]) =>
      _call(renderer.avTransport, avTransportType, action, {
        'InstanceID': '0',
        ...?args,
      });

  /// 设置要放的片子。[metadata] 是 DIDL-Lite（[didlLite]）。
  @override
  Future<void> setUri(String url, String metadata) => _av('SetAVTransportURI', {
    'CurrentURI': url,
    'CurrentURIMetaData': metadata,
  });

  @override
  Future<void> play() => _av('Play', {'Speed': '1'});
  @override
  Future<void> pause() => _av('Pause');
  @override
  Future<void> stop() => _av('Stop');

  @override
  Future<void> seek(Duration to) =>
      _av('Seek', {'Unit': 'REL_TIME', 'Target': upnpTime(to)});

  @override
  Future<CastTransport> transport() async {
    final out = await _av('GetTransportInfo');
    return CastTransport.parse(out['CurrentTransportState']);
  }

  @override
  Future<CastPosition> position() async {
    final out = await _av('GetPositionInfo');
    return CastPosition(
      parseUpnpTime(out['RelTime']) ??
          parseUpnpTime(out['AbsTime']) ??
          Duration.zero,
      parseUpnpTime(out['TrackDuration']) ?? Duration.zero,
      uri: out['TrackURI'],
    );
  }

  /// 0–100。设备没有 RenderingControl 时返回 null。
  @override
  Future<int?> volume() async {
    final rc = renderer.renderingControl;
    if (rc == null) return null;
    final out = await _call(rc, renderingControlType, 'GetVolume', {
      'InstanceID': '0',
      'Channel': 'Master',
    });
    return int.tryParse(out['CurrentVolume']?.trim() ?? '');
  }

  @override
  Future<void> setVolume(int v) async {
    final rc = renderer.renderingControl;
    if (rc == null) return;
    await _call(rc, renderingControlType, 'SetVolume', {
      'InstanceID': '0',
      'Channel': 'Master',
      'DesiredVolume': '${v.clamp(0, 100)}',
    });
  }

  @override
  void close() => _dio.close(force: true);
}
