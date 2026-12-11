import 'dart:async';

import '../private_media/models.dart';
import 'magnet_index_api.dart';
import 'magnet_models.dart';

/// 索引站根地址：去掉末尾的斜杠和 `/api/v1`（填地址时常带着）
Uri magnetIndexRoot(Uri base) {
  var path = base.path;
  String trim(String p) {
    while (p.endsWith('/')) {
      p = p.substring(0, p.length - 1);
    }
    return p;
  }

  path = trim(path);
  if (path.toLowerCase().endsWith('/api/v1')) {
    path = trim(path.substring(0, path.length - '/api/v1'.length));
  }
  return base.replace(path: path);
}

/// 磁力索引片源里条目的编号：
///
/// - 分类：`@MOVIE`、`@TV`……
/// - 作品：索引站的 id（hashid，只有字母和数字）
/// - 季：`作品:季号`；集：`作品:季号:集号`
class MagnetItemId {
  const MagnetItemId(this.media, {this.season, this.episode});

  static MagnetItemId? parse(String id) {
    if (id.isEmpty || id.startsWith('@')) return null;
    final parts = id.split(':');
    if (parts.length > 3 || parts.first.isEmpty) return null;
    final season = parts.length > 1 ? int.tryParse(parts[1]) : null;
    final episode = parts.length > 2 ? int.tryParse(parts[2]) : null;
    if ((parts.length > 1 && season == null) ||
        (parts.length > 2 && episode == null)) {
      return null;
    }
    return MagnetItemId(parts.first, season: season, episode: episode);
  }

  final String media;
  final int? season, episode;

  bool get isSeason => season != null && episode == null;
  bool get isEpisode => episode != null;
}

/// 分类的编号（`@TV`）对应的分类
MagnetType? magnetTypeOf(String id) =>
    id.startsWith('@') ? MagnetType.of(id.substring(1)) : null;

/// 「6 个资源 · 1080P · 中字」
String magnetEpisodeNote(MagnetEpisode e) => [
  '${e.sources} 个资源',
  switch (e.best) {
    '4K' || '1080P' || '720P' => e.best,
    'SD' => '标清',
    _ => null,
  },
  if (e.hasCnSub) '中字',
].whereType<String>().join(' · ');

/// 影视索引站当作一个私人片源：首页、片库、搜索、详情都来自索引站，播放走
/// 磁力播放器（`/magnet-player`），进度记在本机（[history]，和 WebDAV 一样）。
/// 封面是 TMDB 的公开图片，不带凭据直接取。
class MagnetIndexAdapter
    implements
        PrivateAdapter,
        PrivateCatalog,
        PrivateDetailSource,
        PrivatePublicArtwork {
  MagnetIndexAdapter(
    PrivateConnection connection, {
    MagnetIndexApi? api,
    List<PrivateItem> Function()? history,
  }) : requestRoot = magnetIndexRoot(connection.base),
       _history = history ?? (() => const []) {
    _api = api ?? MagnetIndexApi(requestRoot);
  }

  @override
  final Uri requestRoot;
  late final MagnetIndexApi _api;
  final List<PrivateItem> Function() _history;

  /// 播放器、详情页状态行用的同一个客户端
  MagnetIndexApi get api => _api;

  static const _detailTtl = Duration(minutes: 2);
  static const _episodesTtl = Duration(minutes: 1);
  final _details = <String, (DateTime, Future<MagnetMediaDetail>)>{};
  final _episodes = <String, (DateTime, Future<List<MagnetSeason>>)>{};

  static final libraries = [
    for (final t in MagnetType.values)
      PrivateItem(id: '@${t.wire}', title: t.label, kind: MediaKind.folder),
  ];

  /// 首页的几行：今日更新、各类最近更新（只要有资源的）、热门榜、高分榜
  static final homeShelves = [
    const PrivateShelf(id: 'today', title: '今日更新'),
    for (final t in [
      MagnetType.tv,
      MagnetType.movie,
      MagnetType.anime,
      MagnetType.variety,
    ])
      PrivateShelf(
        id: '@${t.wire}',
        title: '最近更新 · ${t.label}',
        library: '@${t.wire}',
        sort: PrivateSort.updated,
      ),
    for (final t in [MagnetType.tv, MagnetType.movie, MagnetType.anime])
      PrivateShelf(
        id: 'popular:${t.wire}',
        title: '热门${t.label}',
        library: '@${t.wire}',
        sort: PrivateSort.popular,
      ),
    for (final t in [MagnetType.movie, MagnetType.tv])
      PrivateShelf(
        id: 'rating:${t.wire}',
        title: '高分${t.label}',
        library: '@${t.wire}',
        sort: PrivateSort.rating,
      ),
  ];

  static const _homeTtl = Duration(minutes: 5);
  final _home = <String, (DateTime, Future<MagnetHome>)>{};

  /// 热门榜、高分榜、连载日历（首页几行共用一次请求）
  Future<MagnetHome> _homeData() =>
      _cached(_home, '', _homeTtl, () => _api.home());

  @override
  Map<String, String> get headers => const {};

  @override
  bool publicImage(Uri url) =>
      url.scheme == 'https' &&
      url.host == 'image.tmdb.org' &&
      !url.hasPort &&
      url.userInfo.isEmpty &&
      url.path.startsWith('/t/p/') &&
      !url.hasQuery;

  @override
  Future<(String, String)> login(String password) async {
    await _api.ping();
    return ('', '');
  }

  // ─────────────── 数据 ───────────────

  Future<T> _cached<T>(
    Map<String, (DateTime, Future<T>)> cache,
    String key,
    Duration ttl,
    Future<T> Function() load,
  ) {
    final hit = cache[key];
    if (hit != null && DateTime.now().difference(hit.$1) < ttl) return hit.$2;
    final future = load();
    cache[key] = (DateTime.now(), future);
    if (cache.length > 64) cache.remove(cache.keys.first);
    // 失败的不留着，下次重新取
    unawaited(
      future.then<void>(
        (_) {},
        onError: (Object _) {
          if (identical(cache[key]?.$2, future)) cache.remove(key);
        },
      ),
    );
    return future;
  }

  /// 作品详情（短时间缓存：详情页、分集、相似内容都要用）
  Future<MagnetMediaDetail> detail(String media, {bool refresh = false}) {
    if (refresh) _details.remove(media);
    return _cached(_details, media, _detailTtl, () => _api.media(media));
  }

  Future<List<MagnetSeason>> seasons(String media, {bool refresh = false}) {
    if (refresh) _episodes.remove(media);
    return _cached(
      _episodes,
      media,
      _episodesTtl,
      () async => [
        for (final s in await _api.episodes(media))
          if (s.episodes.isNotEmpty) s,
      ],
    );
  }

  /// 本机记录里的进度
  PrivateItem _progress(PrivateItem item) {
    if (!item.playable) return item;
    for (final h in _history()) {
      if (h.id == item.id) return item.at(h.position, h.duration);
    }
    return item;
  }

  PrivateItem _card(MagnetCard c) => _progress(
    PrivateItem(
      id: c.id,
      title: c.title,
      kind: c.movie ? MediaKind.movie : MediaKind.series,
      image: magnetImage(c.posterPath),
      year: c.year,
      rating: c.rating,
    ),
  );

  PrivateItem _media(MagnetMediaDetail d, {MediaKind? kind}) => _progress(
    PrivateItem(
      id: d.card.id,
      title: d.card.title,
      kind: kind ?? (d.card.movie ? MediaKind.movie : MediaKind.series),
      image: magnetImage(d.card.posterPath),
      backdrop: magnetImage(d.backdropPath, size: 'w780'),
      overview: d.overview,
      year: d.card.year,
      rating: d.card.rating,
      genres: d.genres,
    ),
  );

  PrivateItem _season(
    String media,
    String series,
    Uri? image,
    MagnetSeason s,
  ) => PrivateItem(
    id: '$media:${s.season}',
    title: s.name,
    kind: MediaKind.season,
    image: image,
    seriesName: series,
    // 和 Emby 一样：季的序号放在 episode 里
    episode: s.season,
  );

  PrivateItem _episode(
    String media,
    String series,
    int season,
    MagnetEpisode e,
  ) => _progress(
    PrivateItem(
      id: '$media:$season:${e.episode}',
      title: '第 ${e.episode} 集',
      kind: MediaKind.episode,
      overview: magnetEpisodeNote(e),
      seriesName: series,
      season: season,
      episode: e.episode,
    ),
  );

  /// 剧集下面的季。没有分季资源、其实是电影（搜索结果不知道是不是剧场版）
  /// 时返回它自己，当作一部电影播。
  Future<List<PrivateItem>> _seasonsOf(String media) async {
    final pending = detail(media);
    final list = await seasons(media);
    final d = await pending;
    if (list.isEmpty) {
      return d.card.movie && d.magnets > 0
          ? [_media(d, kind: MediaKind.movie)]
          : const [];
    }
    final poster = magnetImage(d.card.posterPath);
    return [for (final s in list) _season(media, d.card.title, poster, s)];
  }

  Future<List<PrivateItem>> _episodesOf(String media, int season) async {
    final pending = detail(media);
    final list = await seasons(media);
    final d = await pending;
    final s = list.where((s) => s.season == season).firstOrNull;
    if (s == null) return const [];
    return [
      for (final e in s.episodes) _episode(media, d.card.title, season, e),
    ];
  }

  // ─────────────── PrivateAdapter ───────────────

  @override
  Future<List<PrivateItem>> browse(String? parent) async {
    if (parent == null) return libraries;
    if (magnetTypeOf(parent) != null) {
      return (await page(parent, start: 0, limit: 60)).items;
    }
    final id = MagnetItemId.parse(parent);
    if (id == null) return const [];
    if (id.isSeason) return _episodesOf(id.media, id.season!);
    if (id.isEpisode) return const [];
    return _seasonsOf(id.media);
  }

  @override
  Future<List<PrivateItem>> search(String query) async {
    final q = query.trim();
    if (q.isEmpty) return const [];
    return [for (final c in await _api.search(q)) _card(c)];
  }

  /// 没有服务器端的续看清单：继续观看用本机记录
  @override
  Future<List<PrivateItem>> resume() async => const [];

  @override
  Future<PrivateStream> resolve(PrivateItem item) =>
      throw UnsupportedError('磁力资源由磁力播放器播放');

  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async {}

  @override
  void close() {
    _details.clear();
    _episodes.clear();
    _home.clear();
  }

  // ─────────────── PrivateCatalog ───────────────

  @override
  Future<PrivateItem?> details(String id) async =>
      (await fullDetails(id))?.item;

  @override
  Future<List<PrivateItem>> latest(String parent, {int limit = 24}) async {
    if (parent == 'today') {
      final today = (await _homeData()).today(DateTime.now());
      return [for (final c in today.take(limit)) _card(c)];
    }
    final ranked = RegExp(r'^(popular|rating):(\w+)$').firstMatch(parent);
    final rankedType = ranked == null ? null : MagnetType.of(ranked[2]!);
    if (rankedType != null) {
      final home = await _homeData();
      final list = ranked![1] == 'popular'
          ? home.popular[rankedType]
          : home.rated[rankedType];
      return [for (final c in (list ?? const []).take(limit)) _card(c)];
    }
    final type = magnetTypeOf(parent);
    if (type == null) return (await browse(parent)).take(limit).toList();
    final r = await _api.list(type: type, limit: limit, resources: true);
    return [for (final c in r.items) _card(c)];
  }

  @override
  Future<({List<PrivateItem> items, int? total})> page(
    String parent, {
    required int start,
    required int limit,
    PrivateSort sort = PrivateSort.added,
  }) async {
    final type = magnetTypeOf(parent);
    if (type == null) {
      final all = await browse(parent);
      return (items: all.skip(start).take(limit).toList(), total: all.length);
    }
    final size = limit.clamp(1, 60);
    final r = await _api.list(
      type: type,
      sort: switch (sort) {
        PrivateSort.rating => 'rating',
        PrivateSort.popular => 'popular',
        _ => 'latest',
      },
      page: start ~/ size + 1,
      limit: size,
    );
    return (
      items: [for (final c in r.items.skip(start % size)) _card(c)],
      total: r.total,
    );
  }

  // ─────────────── PrivateDetailSource ───────────────

  @override
  Future<PrivateDetail?> fullDetails(String id) async {
    final key = MagnetItemId.parse(id);
    if (key == null) return null;
    final d = await detail(key.media);
    final poster = magnetImage(d.card.posterPath, size: 'w500');
    final backdrop = magnetImage(d.backdropPath, size: 'w1280');
    final people = [
      for (final n in d.directors)
        PrivatePerson(name: n, type: PrivatePersonType.director),
      for (final n in d.cast)
        PrivatePerson(name: n, type: PrivatePersonType.actor),
      for (final n in d.writers)
        PrivatePerson(name: n, type: PrivatePersonType.writer),
    ];
    if (key.isEpisode || key.isSeason) {
      final items = key.isEpisode
          ? await _episodesOf(key.media, key.season!)
          : await _seasonsOf(key.media);
      final item = items.where((i) => i.id == id).firstOrNull;
      if (item == null) return null;
      return PrivateDetail(
        item: item,
        seriesId: key.media,
        seasonId: key.isEpisode ? '${key.media}:${key.season}' : null,
        backdrop: backdrop,
        poster: poster,
        premiere: d.card.releaseDate,
        people: people,
      );
    }
    return PrivateDetail(
      item: _media(d),
      backdrop: backdrop,
      poster: poster,
      premiere: d.card.releaseDate,
      tagline: d.tagline,
      people: people,
    );
  }

  @override
  Future<List<PrivateItem>> similar(String id, {int limit = 20}) async {
    final key = MagnetItemId.parse(id);
    if (key == null) return const [];
    final d = await detail(key.media);
    return [for (final c in d.recommendations.take(limit)) _card(c)];
  }
}
