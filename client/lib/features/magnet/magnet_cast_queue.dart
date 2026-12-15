import '../../data/cast/dlna_xml.dart';
import '../../data/magnet/magnet_models.dart';
import '../../data/magnet/magnet_stream_service.dart';
import '../../data/private_media/relay.dart';
import '../cast/cast_queue.dart';

/// 磁力投屏（只在电脑上）：这一季有资源的分集，或者一部电影。
///
/// 每一集自己向引擎要一份流（[MagnetStreamService.prepare] / `release`），
/// 投屏期间 rqbit 不会因为空闲被关掉。电视从本机的局域网中转拉流，rqbit 的
/// 认证只在中转里。开始那一集先用播放器正在放的那条资源，别的集按索引的
/// 可播性排序，最多试两条。
class MagnetCastQueue extends CastQueue {
  MagnetCastQueue({
    required this.title,
    required this.episodes,
    required this.sourcesFor,
    required this.service,
    required this.save,
    this.season,
    this.startEpisode,
    this.startSource,
  });

  @override
  final String title;

  /// 分集号（电影是 `[null]`）
  final List<int?> episodes;
  final int? season;
  final Future<List<MagnetSource>> Function(int? episode) sourcesFor;
  final MagnetStreamService service;

  /// 写本机播放记录（集、位置、时长、资源）
  final Future<void> Function(
    int? episode,
    Duration position,
    Duration duration,
    String infoHash,
  )
  save;

  /// 播放器正在放的那一集和那条资源（先试它）
  final int? startEpisode;
  final MagnetSource? startSource;

  final _hashes = <int, String>{};
  int? completedIndex;

  @override
  String? get cover => null;

  @override
  int get length => episodes.length;

  @override
  String episodeName(int i) {
    final e = episodes[i];
    return e == null ? '' : '第 $e 集';
  }

  @override
  Future<CastMedia> resolve(int i, {required String host}) async {
    completedIndex = null;
    final episode = episodes[i];
    final candidates = <MagnetSource>[];
    final preferred = startSource;
    if (episode == startEpisode && preferred != null) candidates.add(preferred);
    if (candidates.isEmpty) {
      candidates.addAll((await sourcesFor(episode)).take(2));
    }
    if (candidates.isEmpty) {
      throw StateError(episode == null ? '没有可以播的资源' : '第 $episode 集没有可以播的资源');
    }
    Object? last;
    for (final source in candidates) {
      MagnetStream? stream;
      try {
        stream = await service.prepare(
          source,
          season: season,
          episode: episode,
        );
        final relay = await PrivateRelay.startLan(
          stream.endpoint.base,
          stream.media,
          stream.headers,
          host: host,
        );
        _hashes[i] = stream.infoHash;
        final s = stream;
        Future<void> release(MagnetRelease reason) async {
          try {
            await relay.close();
          } finally {
            await service.release(s, reason: reason);
          }
        }

        return CastMedia(
          url: relay.uri,
          mime: guessVideoMimeFromName(stream.filePath),
          release: () => release(MagnetRelease.other),
          releaseCompleted: () {
            completedIndex = i;
            return release(MagnetRelease.completed);
          },
        );
      } catch (e) {
        last = e;
        if (stream != null) {
          try {
            await service.release(stream);
          } catch (_) {}
        }
      }
    }
    throw last ?? StateError('资源打不开');
  }

  @override
  Future<void> report(int i, Duration position, Duration duration) async {
    final hash = _hashes[i];
    if (hash == null || position <= Duration.zero) return;
    try {
      await save(episodes[i], position, duration, hash);
    } catch (_) {}
  }
}
