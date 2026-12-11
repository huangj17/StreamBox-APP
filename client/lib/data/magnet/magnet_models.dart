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

/// 片名里夹着的书写方向控制符（索引站的片名有时带 U+200E）
final _bidiMarks = RegExp(r'[\u200e\u200f\u202a-\u202e\u2066-\u2069]');
String _title(Object? v) => _str(v).replaceAll(_bidiMarks, '').trim();

List<String> _names(Object? v) => v is List
    ? [
        for (final e in v)
          if (e is String && e.trim().isNotEmpty)
            e.trim()
          else if (e is Map && e['name'] is String)
            (e['name'] as String).trim(),
      ]
    : const [];

/// TMDB 图片地址（索引站给的是 `/xxx.jpg` 这样的路径）。[size]：w342 海报，
/// w1280 背景。
Uri? magnetImage(String? path, {String size = 'w342'}) {
  if (path == null || !RegExp(r'^/[A-Za-z0-9_\-]+\.\w+$').hasMatch(path)) {
    return null;
  }
  return Uri.https('image.tmdb.org', '/t/p/$size$path');
}

/// 索引站的分类（`mediaType`）
enum MagnetType {
  movie('MOVIE', '电影'),
  tv('TV', '剧集'),
  anime('ANIME', '动漫'),
  variety('VARIETY', '综艺');

  const MagnetType(this.wire, this.label);
  final String wire;
  final String label;

  static MagnetType? of(String wire) =>
      values.where((t) => t.wire == wire).firstOrNull;
}

/// 列表里的一部作品（`/media/list`、`/home`、`/search`、相似内容）
class MagnetCard {
  const MagnetCard({
    required this.id,
    required this.title,
    this.mediaType = '',
    this.originalTitle,
    this.posterPath,
    this.year,
    this.releaseDate,
    this.rating,
    this.status,
    this.episodeCount,
    this.airedEpisodes,
  });

  factory MagnetCard.fromJson(Map<String, dynamic> j) {
    final date = DateTime.tryParse(_str(j['releaseDate']));
    return MagnetCard(
      id: _str(j['id']),
      title: _title(j['title']),
      mediaType: _str(j['mediaType']),
      originalTitle: _strOr(j['originalTitle']),
      posterPath: _strOr(j['posterPath']),
      year: _int(j['year']) ?? date?.year,
      releaseDate: date,
      rating: _num(j['rating']),
      status: _strOr(j['status']),
      episodeCount: _int(j['episodeCount']),
      airedEpisodes: _int(j['airedEpisodes']),
    );
  }

  final String id;
  final String title;
  final String mediaType;
  final String? originalTitle;
  final String? posterPath;
  final int? year;
  final DateTime? releaseDate;
  final double? rating;

  /// 剧集：连载中 / 已完结 / 未上映；电影：已上映 / 未上映
  final String? status;
  final int? episodeCount;
  final int? airedEpisodes;

  /// 按电影播放（动漫里的剧场版状态是「已上映」）
  bool get movie => mediaType == 'MOVIE' || status == '已上映';
}

/// `/media/list` 的一页
class MagnetCardPage {
  const MagnetCardPage({required this.items, required this.total});

  factory MagnetCardPage.fromJson(Map<String, dynamic> j) => MagnetCardPage(
    items: [
      for (final c in _maps(j['items']))
        if (MagnetCard.fromJson(c) case final card when card.id.isNotEmpty)
          card,
    ],
    total: _int(j['total']),
  );

  final List<MagnetCard> items;
  final int? total;
}

/// `/media/:id`：详情页要的完整信息
class MagnetMediaDetail {
  const MagnetMediaDetail({
    required this.card,
    this.backdropPath,
    this.overview,
    this.tagline,
    this.runtime,
    this.seasonCount,
    this.genres = const [],
    this.directors = const [],
    this.writers = const [],
    this.cast = const [],
    this.magnets = 0,
    this.recommendations = const [],
    this.backfill,
  });

  factory MagnetMediaDetail.fromJson(Map<String, dynamic> j) {
    final credits = _map(j['credits']);
    return MagnetMediaDetail(
      card: MagnetCard.fromJson(j),
      backdropPath: _strOr(j['backdropPath']),
      overview: _strOr(j['overview']),
      tagline: _strOr(j['tagline']),
      runtime: _int(j['runtime']),
      seasonCount: _int(j['seasonCount']),
      genres: _names(j['genres']),
      directors: _names(credits['directors']),
      writers: _names(credits['writers']),
      cast: _names(credits['cast']),
      magnets: _int(_map(j['stats'])['magnet']) ?? 0,
      recommendations: [
        for (final c in _maps(j['recommendations']))
          if (MagnetCard.fromJson(c) case final card when card.id.isNotEmpty)
            card,
      ],
      backfill: MagnetBackfill.fromJson(j['backfill']),
    );
  }

  final MagnetCard card;
  final String? backdropPath;
  final String? overview;
  final String? tagline;

  /// 片长（分钟）
  final int? runtime;
  final int? seasonCount;
  final List<String> genres;
  final List<String> directors;
  final List<String> writers;
  final List<String> cast;

  /// 可播的磁力条数
  final int magnets;
  final List<MagnetCard> recommendations;
  final MagnetBackfill? backfill;
}

/// `/home`：热门榜、高分榜（电影、剧集、动漫各 10 部）和连载日历
class MagnetHome {
  const MagnetHome({
    this.popular = const {},
    this.rated = const {},
    this.calendar = const [],
  });

  factory MagnetHome.fromJson(Map<String, dynamic> j) {
    final rankings = _map(j['rankings']);
    List<MagnetCard> cards(Object? v) => [
      for (final c in _maps(v))
        if (MagnetCard.fromJson(c) case final card when card.id.isNotEmpty)
          card,
    ];
    final popular = <MagnetType, List<MagnetCard>>{};
    final rated = <MagnetType, List<MagnetCard>>{};
    for (final type in MagnetType.values) {
      final r = _map(rankings[type.wire]);
      popular[type] = cards(r['popular']);
      rated[type] = cards(r['rating']);
    }
    final calendar = j['calendar'];
    return MagnetHome(
      popular: popular,
      rated: rated,
      calendar: [
        if (calendar is List)
          for (final day in calendar) cards(day),
      ],
    );
  }

  final Map<MagnetType, List<MagnetCard>> popular;
  final Map<MagnetType, List<MagnetCard>> rated;

  /// 下标 0 = 周日 … 6 = 周六
  final List<List<MagnetCard>> calendar;

  /// 今天（本机时间）更新的连载
  List<MagnetCard> today(DateTime now) {
    final i = now.weekday % 7;
    return i < calendar.length ? calendar[i] : const [];
  }
}
