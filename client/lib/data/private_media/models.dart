enum PrivateKind { webdav, jellyfin, emby, magnet }

extension PrivateKindTraits on PrivateKind {
  /// 服务器自己记播放进度和续看清单（Emby、Jellyfin）；WebDAV 和磁力索引
  /// 用本机记录
  bool get serverProgress =>
      this == PrivateKind.jellyfin || this == PrivateKind.emby;
}

enum MediaKind { folder, series, season, movie, episode, file }

class PrivateConnection {
  const PrivateConnection({
    required this.id,
    required this.name,
    required this.kind,
    required this.base,
    this.username = '',
    this.userId = '',
    this.authDeviceId,
  });
  final String id, name, username, userId;

  /// Login generation, independent of the local library ID. Null retains the
  /// historical wire DeviceId (derived from [id]) for existing server tokens.
  final String? authDeviceId;
  final PrivateKind kind;

  /// Complete only for an authenticated adapter or an editor. Catalog and
  /// navigation snapshots may contain just the display origin.
  final Uri base;

  /// Public metadata. A WebDAV share URL can grant access by itself.
  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'base': base.origin,
    'username': username,
    'userId': userId,
    if (authDeviceId != null) 'authDeviceId': authDeviceId,
  };
  factory PrivateConnection.fromMap(Map m) => PrivateConnection(
    id: m['id'],
    name: m['name'],
    kind: PrivateKind.values.byName(m['kind']),
    base: Uri.parse(m['base']),
    username: m['username'] ?? '',
    userId: m['userId'] ?? '',
    authDeviceId: m['authDeviceId'],
  );
}

/// Compare the directory the adapter actually addresses. Do not decode path
/// segments, fold their case, or collapse interior slashes: a reverse proxy or
/// WebDAV server may legitimately distinguish those paths.
Uri privateApiRoot(PrivateKind kind, Uri base) {
  var path = base.path.endsWith('/') ? base.path : '${base.path}/';
  if (kind == PrivateKind.emby &&
      base.pathSegments.where((p) => p.isNotEmpty).lastOrNull?.toLowerCase() !=
          'emby') {
    path += 'emby/';
  }
  return base.replace(path: path);
}

class PrivateItem {
  const PrivateItem({
    required this.id,
    required this.title,
    required this.kind,
    this.image,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.backdrop,
    this.overview,
    this.year,
    this.rating,
    this.genres = const [],
    this.seriesName,
    this.season,
    this.episode,
    this.played = false,
    this.source,
  });
  final String id, title;
  final MediaKind kind;
  final Uri? image;
  final Duration position, duration;

  // 以下是首页、片库展示用的元数据，只在内存里，不写进收藏和播放记录（封面、
  // 剧名、季和集例外：继续观看卡片要用，见 [toMap]）。

  /// 横版背景图（舞台背景、继续观看卡片）；没有时用 [image]
  final Uri? backdrop;

  /// 简介
  final String? overview;
  final int? year;

  /// 社区评分（0–10）
  final double? rating;
  final List<String> genres;

  /// 单集所属的剧集、季号和集号
  final String? seriesName;
  final int? season, episode;

  /// 服务器记的「已看过」（看完后进度会清零，只看进度认不出来）
  final bool played;

  /// 上次播的那个资源（磁力：种子的 infoHash），续播时先试它
  final String? source;

  /// 看过：服务器标记过，或者进度到了片尾
  bool get watched => played || isFinished();
  bool get playable =>
      kind == MediaKind.movie ||
      kind == MediaKind.episode ||
      kind == MediaKind.file;
  bool isFinished({Duration fallbackDuration = Duration.zero}) {
    final length = duration > Duration.zero ? duration : fallbackDuration;
    return length > Duration.zero &&
        position.inMicroseconds * 100 >= length.inMicroseconds * 95;
  }

  Duration resumePosition({Duration fallbackDuration = Duration.zero}) =>
      isFinished(fallbackDuration: fallbackDuration) ? Duration.zero : position;

  PrivateItem at(Duration p, Duration d) => PrivateItem(
    id: id,
    title: title,
    kind: kind,
    image: image,
    position: p,
    duration: d,
    backdrop: backdrop,
    overview: overview,
    year: year,
    rating: rating,
    genres: genres,
    seriesName: seriesName,
    season: season,
    episode: episode,
    played: played,
    source: source,
  );

  /// 收藏和播放记录。除了编号、名称、进度，还记封面、剧名、季和集（磁力索引
  /// 的继续观看卡片没有服务器可问），以及上次播的资源。旧记录没有这几项。
  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'kind': kind.name,
    'position': position.inMilliseconds,
    'duration': duration.inMilliseconds,
    'image': ?image?.toString(),
    'seriesName': ?seriesName,
    'season': ?season,
    'episode': ?episode,
    'source': ?source,
  };
  factory PrivateItem.fromMap(Map m) {
    T? opt<T>(String key) => m[key] is T ? m[key] as T : null;
    final image = opt<String>('image');
    return PrivateItem(
      id: m['id'],
      title: m['title'],
      kind: MediaKind.values.byName(m['kind']),
      position: Duration(milliseconds: m['position'] ?? 0),
      duration: Duration(milliseconds: m['duration'] ?? 0),
      image: image == null ? null : Uri.tryParse(image),
      seriesName: opt<String>('seriesName'),
      season: opt<int>('season'),
      episode: opt<int>('episode'),
      source: opt<String>('source'),
    );
  }
}

class PrivateStream {
  const PrivateStream(
    this.url, {
    this.sourceId = '',
    this.sessionId = '',
    this.position = Duration.zero,
  });
  final Uri url;
  final String sourceId, sessionId;
  final Duration position;
}

enum ReportEvent { start, progress, stop }

/// 私人片库的排序（服务器端排序；WebDAV 只按名称）。各类型支持哪些见
/// `privateSortsOf`。
enum PrivateSort {
  added('最近添加'),
  name('名称'),
  rating('评分最高'),
  year('年份最新'),

  /// 磁力索引：最近有更新的
  updated('最近更新'),

  /// 磁力索引：TMDB 热度
  popular('最热门');

  const PrivateSort(this.label);
  final String label;
}

/// 能分页、能取「最近添加」的服务器（Emby、Jellyfin）。WebDAV 没有这些接口，
/// 由 `privateLatest` / `privatePage` 退回到整目录读取。
abstract interface class PrivateCatalog {
  /// 一个条目的完整信息（简介、类型、评分、背景图）；收藏和播放记录里只存了
  /// 片名和进度。取不到返回 null。
  Future<PrivateItem?> details(String id);

  /// [parent] 里最近添加的条目（单集按剧集归并）
  Future<List<PrivateItem>> latest(String parent, {int limit = 24});

  /// [parent] 的一页直接子项；[total] 为服务器报告的总数
  Future<({List<PrivateItem> items, int? total})> page(
    String parent, {
    required int start,
    required int limit,
    PrivateSort sort = PrivateSort.added,
  });
}

/// 演职人员
class PrivatePerson {
  const PrivatePerson({
    required this.name,
    this.role,
    this.type = PrivatePersonType.other,
    this.image,
  });
  final String name;

  /// 演员饰演的角色（其他人为空）
  final String? role;
  final PrivatePersonType type;

  /// 头像（服务器上的人物图片）
  final Uri? image;
}

enum PrivatePersonType { actor, guest, director, writer, producer, other }

enum PrivateStreamKind { video, audio, subtitle }

/// 文件里的一条视频 / 音频 / 字幕流
class PrivateMediaStream {
  const PrivateMediaStream({
    required this.kind,
    this.title,
    this.codec,
    this.profile,
    this.language,
    this.range,
    this.width,
    this.height,
    this.bitrate,
    this.bitDepth,
    this.channels,
    this.frameRate,
    this.isDefault = false,
    this.external = false,
  });
  final PrivateStreamKind kind;

  /// 服务器拼好的说明（「Chinese - AAC - Stereo - Default」）
  final String? title;
  final String? codec, profile, language;

  /// 动态范围：SDR、HDR10、HDR10+、HLG、杜比视界
  final String? range;
  final int? width, height, bitrate, bitDepth, channels;
  final double? frameRate;
  final bool isDefault, external;
}

/// 一部片子的一个文件（同一部片子可能有 4K、1080p 两个版本）
class PrivateMediaSource {
  const PrivateMediaSource({
    required this.id,
    this.name,
    this.fileName,
    this.container,
    this.size,
    this.bitrate,
    this.streams = const [],
  });
  final String id;

  /// 版本名（服务器给的，常常就是文件名）
  final String? name;

  /// 文件名（不含服务器上的目录）
  final String? fileName;
  final String? container;

  /// 字节数、比特每秒
  final int? size, bitrate;
  final List<PrivateMediaStream> streams;

  PrivateMediaStream? get video =>
      streams.where((s) => s.kind == PrivateStreamKind.video).firstOrNull;
  List<PrivateMediaStream> get audio => [
    for (final s in streams)
      if (s.kind == PrivateStreamKind.audio) s,
  ];
  List<PrivateMediaStream> get subtitles => [
    for (final s in streams)
      if (s.kind == PrivateStreamKind.subtitle) s,
  ];
}

/// 详情页要的完整信息（Emby、Jellyfin）。列表里的 [PrivateItem] 只有片名、
/// 封面、简介这些。
class PrivateDetail {
  const PrivateDetail({
    required this.item,
    this.seriesId,
    this.seasonId,
    this.logo,
    this.backdrop,
    this.poster,
    this.stills = const [],
    this.premiere,
    this.ended,
    this.officialRating,
    this.criticRating,
    this.tagline,
    this.studios = const [],
    this.people = const [],
    this.sources = const [],
  });
  final PrivateItem item;

  /// 单集所属的剧集、季（打开整部剧、把这一季的分集交给播放器）
  final String? seriesId, seasonId;

  /// 片名图（透明底的艺术字）
  final Uri? logo;

  /// 高清背景图（主推区铺满整屏）。列表里的 [PrivateItem.backdrop] 是缩小过的。
  final Uri? backdrop;

  /// 大尺寸海报
  final Uri? poster;

  /// 剧照（这部片子的全部背景图）
  final List<Uri> stills;

  /// 首播 / 上映日期（只取年月日）；剧集的完结日期
  final DateTime? premiere, ended;

  /// 分级（PG-13、TV-MA）
  final String? officialRating;

  /// 影评人好评率（0–100）
  final int? criticRating;
  final String? tagline;
  final List<String> studios;
  final List<PrivatePerson> people;

  /// 可播放的文件（电影、单集才有）
  final List<PrivateMediaSource> sources;
}

/// 能给详情页完整信息的服务器（Emby、Jellyfin）
abstract interface class PrivateDetailSource {
  /// 取不到返回 null
  Future<PrivateDetail?> fullDetails(String id);

  /// 服务器按类型、演员等推荐的相似条目
  Future<List<PrivateItem>> similar(String id, {int limit = 20});
}

/// 封面要先查目录才知道是哪个文件的服务器（WebDAV）。界面拿到的是占位地址，
/// 取图前由 [artwork] 换成真正的图片地址（仍在连接范围内）；没有封面时为
/// null。不是占位地址时原样返回。
abstract interface class PrivateArtworkLookup {
  Future<Uri?> artwork(Uri image);
}

/// 首页按自己的几行排的片源（磁力索引：今日更新、各类最近更新、热门、高分）。
/// 每一行的内容用 [PrivateCatalog.latest] 按 [id] 取。
class PrivateShelf {
  const PrivateShelf({
    required this.id,
    required this.title,
    this.library,
    this.sort,
  });
  final String id;
  final String title;

  /// 「查看全部」进片库时选中的媒体库和排序；没有时这一行不能查看全部
  final String? library;
  final PrivateSort? sort;
}

/// 封面放在公开图床上的片源（磁力索引的 TMDB 图片）。[publicImage] 认可的
/// 地址不带这个连接的凭据、不走它的传输层，直接取；其他地址照常只在连接
/// 范围内取。
abstract interface class PrivatePublicArtwork {
  bool publicImage(Uri url);
}

/// 能取到这一集自带弹幕的服务器：Emby / Jellyfin 装了 Danmu 弹幕插件，或者
/// WebDAV 上视频旁边放着同名 `.xml`。都是弹幕插件存的 B 站格式 XML。
abstract interface class PrivateDanmakuSource {
  /// 弹幕 XML 原文；服务器上没有这一集的弹幕（或没装插件）时为 null
  Future<String?> danmakuXml(PrivateItem item);
}

/// 弹幕文件最大多少字节（几万条的 XML 也就几 MB）
const privateDanmakuMaxBytes = 16 << 20;

/// 登录后能报出服务器自己名称的适配器（Emby、Jellyfin），用作新连接的默认名称
abstract interface class NamedPrivateServer {
  /// 服务器后台里设置的名称；没取到为 null
  String? get serverName;
}

abstract interface class PrivateAdapter {
  /// Credential scope of the actual authenticated client. The connection
  /// shown in navigation may contain only an origin, never use it for I/O.
  Uri get requestRoot;

  /// Validates login and returns (server user ID, token or WebDAV password).
  Future<(String, String)> login(String password);
  Future<List<PrivateItem>> browse(String? parent);
  Future<List<PrivateItem>> search(String query);
  Future<List<PrivateItem>> resume();
  Future<PrivateStream> resolve(PrivateItem item);
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  );
  Map<String, String> get headers;
  void close();
}
