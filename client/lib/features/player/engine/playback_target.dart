import '../../../core/network/url_policy.dart';
import '../../../data/private_media/relay.dart';

/// Private engines accept a single live capability, never an exception to the
/// public playback policy. The upstream credentials stay inside the relay.
final class PlaybackTarget {
  const PlaybackTarget.public() : _session = null;
  PlaybackTarget.privateSession(Uri session) : _session = session {
    if (!PrivateRelay.owns(session)) throw _invalid;
  }

  static const _invalid = FormatException('私有媒体播放会话无效');
  final Uri? _session;
  bool get isPrivate => _session != null;

  Uri require(String raw, {Map<String, String>? headers}) {
    final session = _session;
    if (session == null) return UrlPolicy.requirePlaybackUrl(raw);
    if (raw != session.toString() ||
        !PrivateRelay.owns(session) ||
        (headers != null && headers.isNotEmpty)) {
      throw _invalid;
    }
    return session;
  }

  String errorMessage(String raw) => isPrivate ? '私有媒体播放失败' : raw;
}
