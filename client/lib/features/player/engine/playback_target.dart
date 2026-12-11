import '../../../core/network/url_policy.dart';
import '../../../data/private_media/relay.dart';

/// Private engines accept a single live capability, never an exception to the
/// public playback policy. The upstream credentials stay inside the relay.
final class PlaybackTarget {
  const PlaybackTarget.public() : _session = null, _cast = false;
  PlaybackTarget.privateSession(Uri session)
    : _session = session,
      _cast = false {
    if (!PrivateRelay.owns(session)) throw _invalid;
  }

  /// 电视上的投屏接收：地址来自局域网里的 DLNA 控制端，可以是发送端的私网
  /// 中转，但不能是本机（[UrlPolicy.requireCastUrl]）。不带请求头。
  const PlaybackTarget.cast() : _session = null, _cast = true;

  static const _invalid = FormatException('私有媒体播放会话无效');
  final Uri? _session;
  final bool _cast;
  bool get isPrivate => _session != null;

  /// 公共片源才去嗅探 HLS 画质（私人中转和投屏地址不再额外请求）
  bool get probesQualities => _session == null && !_cast;

  Uri require(String raw, {Map<String, String>? headers}) {
    final session = _session;
    if (session == null) {
      if (!_cast) return UrlPolicy.requirePlaybackUrl(raw);
      if (headers != null && headers.isNotEmpty) {
        throw const FormatException('投屏播放不带请求头');
      }
      return UrlPolicy.requireCastUrl(raw);
    }
    if (raw != session.toString() ||
        !PrivateRelay.owns(session) ||
        (headers != null && headers.isNotEmpty)) {
      throw _invalid;
    }
    return session;
  }

  String errorMessage(String raw) => isPrivate ? '私有媒体播放失败' : raw;
}
