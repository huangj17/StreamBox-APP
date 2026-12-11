import '../../core/network/url_policy.dart';
import '../../data/cast/cast_media_server.dart';
import '../../data/cast/dlna_xml.dart';
import '../../data/models/episode.dart';
import '../cast/cast_queue.dart';

/// 一集的播放地址（JAR 解析后的地址和请求头）
typedef PlayableUrl = ({String url, Map<String, String>? headers});

/// 公共片源投屏：当前线路的分集。
///
/// - 没有请求头的公网地址直接交给电视，不经过本机；
/// - 要请求头的（JAR 常带 UA / Referer），或者安卓本机插件代理的地址，走
///   本机的请求头代理（[CastHeaderProxy]）。
class PublicCastQueue extends CastQueue {
  PublicCastQueue({
    required this.title,
    required this.episodes,
    required this.resolveEpisode,
    required this.save,
    this.cover,
  });

  @override
  final String title;
  @override
  final String? cover;
  final List<Episode> episodes;
  final Future<PlayableUrl> Function(Episode) resolveEpisode;
  final void Function(int index, Duration position, Duration duration) save;

  @override
  int get length => episodes.length;

  @override
  String episodeName(int i) => episodes.length > 1 ? episodes[i].name : '';

  @override
  Future<CastMedia> resolve(int i, {required String host}) async {
    final r = await resolveEpisode(episodes[i]);
    final upstream = UrlPolicy.requirePlaybackUrl(r.url);
    final mime = guessVideoMime(upstream);
    final headers = r.headers ?? const {};
    final local = upstream.host == '127.0.0.1' || upstream.host == 'localhost';
    if (headers.isEmpty && !local) return CastMedia(url: upstream, mime: mime);
    final proxy = await CastHeaderProxy.start(headers, host: host);
    return CastMedia(
      url: proxy.urlFor(upstream),
      mime: mime,
      release: proxy.close,
    );
  }

  @override
  Future<void> report(int i, Duration position, Duration duration) async =>
      save(i, position, duration);
}
