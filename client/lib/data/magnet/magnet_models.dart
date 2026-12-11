/// 影视索引站（`/api/v1`）返回的数据。约定见
/// `docs/streambox/video-index-integration.md`：字段只增不删，这里按需取、
/// 宽松解析（数字可能是 int 也可能是 double，缺字段不报错）。
library;

String _str(Object? v) => v is String ? v : '';
String? _strOr(Object? v) => v is String && v.isNotEmpty ? v : null;
int? _int(Object? v) => v is num ? v.toInt() : null;
double? _num(Object? v) => v is num ? v.toDouble() : null;
bool _bool(Object? v) => v == true;
Map<String, dynamic> _map(Object? v) =>
    v is Map<String, dynamic> ? v : const {};
List<Map<String, dynamic>> _maps(Object? v) => v is List
    ? [
        for (final e in v)
          if (e is Map<String, dynamic>) e,
      ]
    : const [];

/// 索引里的一部作品（lookup 的 match / candidates）
class MagnetMedia {
  const MagnetMedia({
    required this.id,
    required this.title,
    required this.movie,
    this.mediaType = '',
    this.originalTitle,
    this.year,
    this.posterUrl,
    this.rating,
    this.seasonCount,
    this.episodeCount,
    this.airedEpisodes,
    this.magnetCount = 0,
  });

  factory MagnetMedia.fromJson(Map<String, dynamic> j) => MagnetMedia(
    id: _str(j['id']),
    title: _str(j['title']),
    movie: j['tmdbKind'] == 'movie',
    mediaType: _str(j['mediaType']),
    originalTitle: _strOr(j['originalTitle']),
    year: _int(j['year']),
    posterUrl: _strOr(j['posterUrl']),
    rating: _num(j['rating']),
    seasonCount: _int(j['seasonCount']),
    episodeCount: _int(j['episodeCount']),
    airedEpisodes: _int(j['airedEpisodes']),
    magnetCount: _int(j['magnetCount']) ?? 0,
  );

  /// 索引站给的作品 id（hashid）
  final String id;
  final String title;

  /// 电影（`tmdbKind == movie`）；否则按剧集取分集
  final bool movie;
  final String mediaType;
  final String? originalTitle;
  final int? year;
  final String? posterUrl;
  final double? rating;
  final int? seasonCount;
  final int? episodeCount;
  final int? airedEpisodes;

  /// 可播的磁力条数
  final int magnetCount;
}

/// 索引站在全网找这部作品资源的进度
enum MagnetBackfillState { queued, running, cooldown, idle, disabled }

class MagnetBackfill {
  const MagnetBackfill({required this.state, this.ahead, this.paused = false});

  static MagnetBackfill? fromJson(Object? v) {
    if (v is! Map<String, dynamic>) return null;
    final state = MagnetBackfillState.values.asNameMap()[v['state']];
    if (state == null) return null;
    return MagnetBackfill(
      state: state,
      ahead: _int(v['ahead']),
      paused: _bool(v['paused']),
    );
  }

  final MagnetBackfillState state;

  /// 排队时前面还有几部
  final int? ahead;

  /// 后台暂停了回溯
  final bool paused;

  /// 正在排队或搜索
  bool get searching =>
      state == MagnetBackfillState.queued ||
      state == MagnetBackfillState.running;
}

/// lookup 时去 TMDB 补录的情况（没请求或本地已命中为 null）
enum MagnetRemote { ok, timeout, limited, unavailable }

class MagnetLookup {
  const MagnetLookup({
    this.match,
    this.seasonHint,
    this.candidates = const [],
    this.backfill,
    this.remote,
  });

  factory MagnetLookup.fromJson(Map<String, dynamic> j) {
    final match = j['match'];
    return MagnetLookup(
      match: match is Map<String, dynamic> ? MagnetMedia.fromJson(match) : null,
      seasonHint: _int(j['seasonHint']),
      candidates: [
        for (final c in _maps(j['candidates'])) MagnetMedia.fromJson(c),
      ],
      backfill: MagnetBackfill.fromJson(j['backfill']),
      remote: MagnetRemote.values.asNameMap()[j['remote']],
    );
  }

  final MagnetMedia? match;

  /// 片名里写的季号（「某剧 第二季」）
  final int? seasonHint;

  /// 没命中时最多 3 个候选
  final List<MagnetMedia> candidates;
  final MagnetBackfill? backfill;
  final MagnetRemote? remote;
}

/// 一集的资源概况
class MagnetEpisode {
  const MagnetEpisode({
    required this.episode,
    required this.sources,
    this.best = '',
    this.hasCnSub = false,
  });

  factory MagnetEpisode.fromJson(Map<String, dynamic> j) => MagnetEpisode(
    episode: _int(j['episode']) ?? 0,
    sources: _int(j['sources']) ?? 0,
    best: _str(j['best']),
    hasCnSub: _bool(j['hasCnSub']),
  );

  final int episode;

  /// 明确覆盖这一集的资源数
  final int sources;

  /// 其中最高的分辨率：4K / 1080P / 720P / SD / OTHER
  final String best;
  final bool hasCnSub;
}

class MagnetSeason {
  const MagnetSeason({
    required this.season,
    required this.name,
    required this.episodes,
    this.packs = 0,
  });

  factory MagnetSeason.fromJson(Map<String, dynamic> j) {
    final season = _int(j['season']) ?? 1;
    final name = _str(j['name']);
    return MagnetSeason(
      season: season,
      name: name.isEmpty ? '第 $season 季' : name,
      episodes: [
        for (final e in _maps(j['episodes']))
          if (_int(e['episode']) case final n? when n > 0)
            MagnetEpisode.fromJson(e),
      ]..sort((a, b) => a.episode.compareTo(b.episode)),
      packs: _int(j['packs']) ?? 0,
    );
  }

  final int season;
  final String name;
  final List<MagnetEpisode> episodes;

  /// 整季包 / 合集数
  final int packs;
}

/// 种子里的一个文件（索引给的提示）
class MagnetFileHint {
  const MagnetFileHint({required this.index, required this.path, this.size});

  static MagnetFileHint? fromJson(Object? v) {
    if (v is! Map<String, dynamic>) return null;
    final index = _int(v['index']);
    if (index == null || index < 0) return null;
    return MagnetFileHint(
      index: index,
      path: _str(v['path']),
      size: _int(v['sizeBytes']),
    );
  }

  /// 种子 info 里 files 的原始顺序，从 0 开始（同 rqbit 的 file_idx）
  final int index;
  final String path;
  final int? size;
}

/// 一条可以试着播放的资源（play-sources 的一项）
class MagnetSource {
  const MagnetSource({
    required this.infoHash,
    required this.magnet,
    required this.title,
    this.resourceId = '',
    this.group,
    this.resolution = '',
    this.hasCnSub = false,
    this.isPack = false,
    this.sizeBytes,
    this.videoCodec,
    this.bitDepth,
    this.hdr,
    this.audio = const [],
    this.metaReady = false,
    this.file,
    this.subtitles = const [],
    this.disc = false,
    this.seeders,
    this.peers,
    this.score = 0,
  });

  factory MagnetSource.fromJson(Map<String, dynamic> j) {
    final codecs = _map(j['codecs']);
    final health = _map(j['health']);
    return MagnetSource(
      resourceId: _str(j['resourceId']),
      infoHash: _str(j['infoHash']).toLowerCase(),
      magnet: _str(j['magnet']),
      title: _str(j['title']),
      group: _strOr(j['group']),
      resolution: _str(j['resolution']),
      hasCnSub: _bool(j['hasCnSub']),
      isPack: _bool(j['isPack']),
      sizeBytes: _int(j['sizeBytes']),
      videoCodec: _strOr(codecs['video']),
      bitDepth: _int(codecs['bitDepth']),
      hdr: _strOr(codecs['hdr']),
      audio: [
        if (codecs['audio'] case final List list)
          for (final a in list)
            if (a is String) a,
      ],
      metaReady: j['meta'] == 'ok',
      file: MagnetFileHint.fromJson(j['file']),
      subtitles: [
        for (final s in _maps(j['subtitles'])) ?MagnetFileHint.fromJson(s),
      ],
      disc: _bool(j['disc']),
      seeders: _int(health['seeders']),
      peers: _int(health['peers']),
      score: _num(j['score']) ?? 0,
    );
  }

  final String resourceId;

  /// 40 位小写十六进制
  final String infoHash;

  /// 带 tracker 的磁力（播放前用 `MagnetLink.sanitize` 清洗）
  final String magnet;

  /// 资源原始标题
  final String title;

  /// 字幕组 / 压制组
  final String? group;

  /// 4K / 1080P / 720P / SD / OTHER
  final String resolution;
  final bool hasCnSub;
  final bool isPack;

  /// 整个种子的大小
  final int? sizeBytes;
  final String? videoCodec;
  final int? bitDepth;
  final String? hdr;
  final List<String> audio;

  /// 索引已经取到文件列表
  final bool metaReady;

  /// 这一集（电影为主视频）在种子里的文件；没取到元数据时为 null
  final MagnetFileHint? file;
  final List<MagnetFileHint> subtitles;

  /// 只有光盘结构（ISO / BDMV / VIDEO_TS），边下边播基本不行
  final bool disc;
  final int? seeders;
  final int? peers;

  /// 可播性得分 0~1
  final double score;
}

/// play-sources 的结果
class MagnetPlaySources {
  const MagnetPlaySources({
    required this.mediaId,
    required this.title,
    this.season,
    this.episode,
    required this.items,
  });

  factory MagnetPlaySources.fromJson(Map<String, dynamic> j) {
    final media = _map(j['media']);
    return MagnetPlaySources(
      mediaId: _str(media['id']),
      title: _str(media['title']),
      season: _int(j['season']),
      episode: _int(j['episode']),
      items: [
        for (final i in _maps(j['items']))
          if (MagnetSource.fromJson(i) case final s
              when s.infoHash.length == 40 && s.magnet.isNotEmpty)
            s,
      ],
    );
  }

  final String mediaId;
  final String title;
  final int? season;
  final int? episode;
  final List<MagnetSource> items;
}

/// `/media/:id/backfill`：回溯状态和磁力总数（轮询时据此判断有没有新资源）
class MagnetBackfillStatus {
  const MagnetBackfillStatus({this.backfill, this.magnets});

  factory MagnetBackfillStatus.fromJson(Map<String, dynamic> j) =>
      MagnetBackfillStatus(
        backfill: MagnetBackfill.fromJson(j['backfill']),
        magnets: _int(_map(j['stats'])['magnet']),
      );

  final MagnetBackfill? backfill;
  final int? magnets;
}

/// 播放结果（匿名回传给索引站，帮它给资源打分）
enum MagnetOutcome { started, noMetadata, stalled, noAudio, decodeError }

extension MagnetOutcomeWire on MagnetOutcome {
  String get wire => switch (this) {
    MagnetOutcome.started => 'started',
    MagnetOutcome.noMetadata => 'no_metadata',
    MagnetOutcome.stalled => 'stalled',
    MagnetOutcome.noAudio => 'no_audio',
    MagnetOutcome.decodeError => 'decode_error',
  };
}

class MagnetPlaybackReport {
  const MagnetPlaybackReport({
    required this.infoHash,
    required this.outcome,
    required this.platform,
    this.fileIndex,
    this.startupMs,
    this.appVersion,
  });

  final String infoHash;
  final MagnetOutcome outcome;

  /// macos / windows
  final String platform;
  final int? fileIndex;

  /// 起播成功时：从点播放到出画面的毫秒数
  final int? startupMs;
  final String? appVersion;

  Map<String, Object?> toJson() => {
    'infoHash': infoHash,
    'fileIndex': ?fileIndex,
    'outcome': outcome.wire,
    if (outcome == MagnetOutcome.started) 'startupMs': startupMs ?? 0,
    'platform': platform,
    'engine': 'rqbit',
    if (appVersion != null && appVersion!.isNotEmpty) 'appVersion': appVersion,
  };
}
