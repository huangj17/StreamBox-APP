import 'package:flutter/foundation.dart';

import '../../data/magnet/magnet_models.dart';
import '../../data/magnet/magnet_source_adapter.dart';
import '../../data/private_media/models.dart';

/// 磁力播放器要播的一集（电影 [season] / [episode] 为 null）。只从磁力索引
/// 片源进来：[connection] 是那个片源，接口、进度都跟着它。
@immutable
class MagnetPlayRequest {
  const MagnetPlayRequest({
    required this.connection,
    required this.media,
    required this.title,
    this.poster,
    this.season,
    this.episode,
    this.episodes = const [],
    this.preferred,
  });

  final PrivateConnection connection;

  /// 索引站的作品 id
  final String media;

  /// 片名（播放器标题、继续观看卡片用）
  final String title;
  final Uri? poster;
  final int? season;
  final int? episode;

  /// 这一季有资源的集（播放器里的选集、上一集 / 下一集）
  final List<MagnetEpisode> episodes;

  /// 在「选择资源」里挑好的资源，先试它
  final MagnetSource? preferred;

  /// 同一集，先试 [source]
  MagnetPlayRequest withSource(MagnetSource source) => MagnetPlayRequest(
    connection: connection,
    media: media,
    title: title,
    poster: poster,
    season: season,
    episode: episode,
    episodes: episodes,
    preferred: source,
  );

  /// 本机播放记录里的一条（编号和磁力索引片源的条目一样：`作品` 或
  /// `作品:季:集`），继续观看、详情页的进度都认它
  PrivateItem record(
    int? episode, {
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    String? source,
  }) => episode == null
      ? PrivateItem(
          id: media,
          title: title,
          kind: MediaKind.movie,
          image: poster,
          position: position,
          duration: duration,
          source: source,
        )
      : PrivateItem(
          id: '$media:${season ?? 0}:$episode',
          title: '第 $episode 集',
          kind: MediaKind.episode,
          image: poster,
          seriesName: title,
          season: season,
          episode: episode,
          position: position,
          duration: duration,
          source: source,
        );
}

/// 磁力索引片源里的一部电影或一集要怎么播：片名、封面、这一季有资源的集。
/// 不是电影、也不是一集时为 null。
Future<MagnetPlayRequest?> magnetPlayRequestFor(
  MagnetIndexAdapter adapter,
  PrivateConnection connection,
  PrivateItem item, {
  MagnetSource? preferred,
}) async {
  final id = MagnetItemId.parse(item.id);
  if (id == null || id.isSeason) return null;
  final seasons = id.isEpisode ? adapter.seasons(id.media) : null;
  final MagnetMediaDetail d;
  try {
    d = await adapter.detail(id.media);
  } catch (_) {
    seasons?.ignore();
    rethrow;
  }
  var episodes = const <MagnetEpisode>[];
  if (seasons != null) {
    final season = (await seasons)
        .where((s) => s.season == id.season)
        .firstOrNull;
    episodes = season?.episodes ?? const [];
  }
  return MagnetPlayRequest(
    connection: connection,
    media: id.media,
    title: d.card.title,
    poster: magnetImage(d.card.posterPath),
    season: id.season,
    episode: id.episode,
    episodes: episodes,
    preferred: preferred,
  );
}
