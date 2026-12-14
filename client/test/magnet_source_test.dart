import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/magnet/magnet_index_api.dart';
import 'package:streambox/data/magnet/magnet_models.dart';
import 'package:streambox/data/magnet/magnet_source_adapter.dart';
import 'package:streambox/data/private_media/models.dart';

/// 假的索引站：按路径回 JSON，记下每个请求
class _Index implements HttpClientAdapter {
  final routes = <String, Object Function(RequestOptions)>{};
  final requests = <Uri>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
    final handler = routes[options.uri.path];
    return ResponseBody.fromString(
      jsonEncode(handler == null ? {'error': '没有这个接口'} : handler(options)),
      handler == null ? 404 : 200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, Object?> _card(
  String id,
  String title, {
  String type = 'TV',
  String? status = '连载中',
}) => {
  'id': id,
  'mediaType': type,
  'title': title,
  'originalTitle': null,
  'posterPath': '/$id.jpg',
  'releaseDate': '2023-04-22',
  'rating': 8.5,
  'status': status,
  'episodeCount': 12,
  'airedEpisodes': 12,
  'updatedAt': '2026-12-10T00:00:00.000Z',
};

Map<String, Object?> _detail(
  String id,
  String title, {
  String type = 'TV',
  String? status = '已完结',
  int magnets = 30,
}) => {
  ..._card(id, title, type: type, status: status),
  'backdropPath': '/${id}b.jpg',
  'overview': '一部好剧',
  'tagline': null,
  'runtime': null,
  'seasonCount': 1,
  'genres': ['剧情', '悬疑'],
  'credits': {
    'directors': ['辛爽'],
    'writers': [],
    'cast': ['范伟', '秦昊'],
  },
  'stats': {'magnet': magnets},
  'recommendations': [_card('r1', '相似的剧')],
  'backfill': {'state': 'idle'},
};

void main() {
  late _Index index;
  late List<PrivateItem> history;
  late MagnetIndexAdapter adapter;

  setUp(() {
    index = _Index();
    history = [];
    final connection = PrivateConnection(
      id: 'c1',
      name: '索引',
      kind: PrivateKind.magnet,
      base: Uri.parse('http://192.168.1.10:4000/'),
    );
    adapter = MagnetIndexAdapter(
      connection,
      api: MagnetIndexApi(
        magnetIndexRoot(connection.base),
        dio: Dio()..httpClientAdapter = index,
      ),
      history: () => history,
    );
  });

  test('地址：去掉末尾的斜杠和 /api/v1，http 和局域网地址原样保留', () {
    expect(
      magnetIndexRoot(Uri.parse('http://192.168.1.10:4000/api/v1/')).toString(),
      'http://192.168.1.10:4000',
    );
    expect(
      magnetIndexRoot(Uri.parse('https://idx.example/video/API/V1')).toString(),
      'https://idx.example/video',
    );
    expect(adapter.requestRoot.toString(), 'http://192.168.1.10:4000');
  });

  test('条目编号：分类、作品、季、集', () {
    expect(MagnetItemId.parse('@TV'), isNull);
    expect(magnetTypeOf('@TV'), MagnetType.tv);
    final media = MagnetItemId.parse('Ab3')!;
    expect(
      (media.media, media.isSeason, media.isEpisode),
      ('Ab3', false, false),
    );
    final season = MagnetItemId.parse('Ab3:2')!;
    expect((season.season, season.isSeason), (2, true));
    final ep = MagnetItemId.parse('Ab3:2:7')!;
    expect((ep.season, ep.episode, ep.isEpisode), (2, 7, true));
    expect(MagnetItemId.parse('Ab3:x'), isNull);
  });

  test('登录就是 ping；不是索引站时报错', () async {
    index.routes['/api/v1/ping'] = (_) => {'pong': true};
    expect(await adapter.login(''), ('', ''));
    index.routes['/api/v1/ping'] = (_) => {'ok': 1};
    await expectLater(adapter.login(''), throwsA(isA<MagnetIndexException>()));
  });

  test('根目录是四个分类；最近更新只要有资源的，电影和剧场版按电影播', () async {
    final root = await adapter.browse(null);
    expect(root.map((i) => (i.id, i.title, i.kind)), [
      ('@MOVIE', '电影', MediaKind.folder),
      ('@TV', '剧集', MediaKind.folder),
      ('@ANIME', '动漫', MediaKind.folder),
      ('@VARIETY', '综艺', MediaKind.folder),
    ]);

    index.routes['/api/v1/media/list'] = (_) => {
      'items': [
        _card('a1', '漫长的季节‎'),
        _card('a2', '剧场版', type: 'ANIME', status: '已上映'),
        _card('a3', '电影', type: 'MOVIE', status: null),
      ],
      'page': 1,
      'limit': 24,
      'total': 3,
    };
    final latest = await adapter.latest('@ANIME');
    final q = index.requests.last.queryParameters;
    expect(q['type'], 'ANIME');
    expect(q['sort'], 'latest');
    expect(q['has_resources'], '1');
    expect(latest.map((i) => (i.title, i.kind)), [
      ('漫长的季节', MediaKind.series),
      ('剧场版', MediaKind.movie),
      ('电影', MediaKind.movie),
    ]);
    expect(
      latest.first.image.toString(),
      'https://image.tmdb.org/t/p/w342/a1.jpg',
    );
    expect(latest.first.year, 2023);

    final page = await adapter.page(
      '@TV',
      start: 60,
      limit: 60,
      sort: PrivateSort.rating,
    );
    final p = index.requests.last.queryParameters;
    expect((p['sort'], p['page'], p['limit']), ('rating', '2', '60'));
    expect(p.containsKey('has_resources'), isFalse);
    expect(page.total, 3);
  });

  test('首页的热门、高分、今日更新几行共用一次 /home；片库按热度排', () async {
    index.routes['/api/v1/home'] = (_) => {
      'rankings': {
        'TV': {
          'popular': [_card('p1', '热门剧')],
          'rating': [_card('r1', '高分剧')],
        },
      },
      'calendar': [
        for (var i = 0; i < 7; i++) [_card('d$i', '第 $i 天的剧')],
      ],
    };
    expect((await adapter.latest('popular:TV')).single.title, '热门剧');
    expect((await adapter.latest('rating:TV')).single.title, '高分剧');
    expect(await adapter.latest('popular:MOVIE'), isEmpty);
    final today = DateTime.now().weekday % 7;
    expect((await adapter.latest('today')).single.title, '第 $today 天的剧');
    expect(index.requests.where((u) => u.path == '/api/v1/home').length, 1);
    expect(MagnetIndexAdapter.homeShelves.map((s) => s.id).take(3), [
      'today',
      '@TV',
      '@MOVIE',
    ]);

    index.routes['/api/v1/media/list'] = (_) => {'items': [], 'total': 0};
    await adapter.page(
      '@MOVIE',
      start: 0,
      limit: 60,
      sort: PrivateSort.popular,
    );
    expect(index.requests.last.queryParameters['sort'], 'popular');
  });

  test('剧集下面是季，季下面是有资源的集；进度取本机记录', () async {
    index.routes['/api/v1/media/s1'] = (_) => _detail('s1', '漫长的季节');
    index.routes['/api/v1/media/s1/episodes'] = (_) => {
      'seasons': [
        {
          'season': 1,
          'name': '第一季',
          'episodes': [
            {'episode': 1, 'sources': 6, 'best': '1080P', 'hasCnSub': true},
            {'episode': 2, 'sources': 1, 'best': 'OTHER', 'hasCnSub': false},
          ],
          'packs': 1,
        },
        // 只有对不上集的整季包：放不了，不显示
        {'season': 2, 'name': '第二季', 'episodes': [], 'packs': 2},
      ],
    };
    history = [
      const PrivateItem(
        id: 's1:1:2',
        title: '第 2 集',
        kind: MediaKind.episode,
      ).at(const Duration(minutes: 12), const Duration(minutes: 45)),
    ];

    final seasons = await adapter.browse('s1');
    expect(
      seasons.map((s) => (s.id, s.title, s.kind, s.episode, s.seriesName)),
      [('s1:1', '第一季', MediaKind.season, 1, '漫长的季节')],
    );
    final eps = await adapter.browse('s1:1');
    expect(eps.map((e) => (e.id, e.title, e.season, e.episode, e.overview)), [
      ('s1:1:1', '第 1 集', 1, 1, '6 个资源 · 1080P · 中字'),
      ('s1:1:2', '第 2 集', 1, 2, '1 个资源'),
    ]);
    expect(eps.last.position, const Duration(minutes: 12));
    expect(eps.first.position, Duration.zero);

    // 分集和季的详情：带上所属的剧集和季
    final ep = (await adapter.fullDetails('s1:1:2'))!;
    expect((ep.seriesId, ep.seasonId), ('s1', 's1:1'));
    expect(ep.item.position, const Duration(minutes: 12));
    // 同一部剧的详情和分集短时间内只取一次
    expect(index.requests.where((u) => u.path == '/api/v1/media/s1').length, 1);
  });

  test('详情：简介、类型、背景图、导演和主演、相似内容', () async {
    index.routes['/api/v1/media/s1'] = (_) => _detail('s1', '漫长的季节');
    final d = (await adapter.fullDetails('s1'))!;
    expect(d.item.overview, '一部好剧');
    expect(d.item.genres, ['剧情', '悬疑']);
    expect(d.item.kind, MediaKind.series);
    expect(d.backdrop.toString(), 'https://image.tmdb.org/t/p/w1280/s1b.jpg');
    expect(d.poster.toString(), 'https://image.tmdb.org/t/p/w500/s1.jpg');
    expect(d.people.map((p) => (p.name, p.type)), [
      ('辛爽', PrivatePersonType.director),
      ('范伟', PrivatePersonType.actor),
      ('秦昊', PrivatePersonType.actor),
    ]);
    final similar = await adapter.similar('s1');
    expect(similar.single.title, '相似的剧');
  });

  test('搜索结果不知道是不是剧场版：没有分季资源时按电影播', () async {
    index.routes['/api/v1/search'] = (_) => [
      {
        'id': 'm9',
        'mediaType': 'ANIME',
        'title': '某剧场版',
        'year': 2024,
        'posterPath': '/m9.jpg',
      },
    ];
    final hits = await adapter.search(' 某剧场版 ');
    expect(index.requests.last.queryParameters['remote'], '1');
    expect(index.requests.last.queryParameters['q'], '某剧场版');
    expect(hits.single.kind, MediaKind.series);

    index.routes['/api/v1/media/m9'] = (_) =>
        _detail('m9', '某剧场版', type: 'ANIME', status: '已上映', magnets: 3);
    index.routes['/api/v1/media/m9/episodes'] = (_) => {'seasons': []};
    final children = await adapter.browse('m9');
    final detail = index.requests.singleWhere(
      (u) => u.path == '/api/v1/media/m9',
    );
    expect(detail.queryParameters['streambox'], '1');
    expect(children.map((c) => (c.id, c.kind)), [('m9', MediaKind.movie)]);
  });

  test('封面只放行 TMDB 的图片地址', () {
    expect(
      adapter.publicImage(Uri.parse('https://image.tmdb.org/t/p/w342/a.jpg')),
      isTrue,
    );
    for (final url in [
      'http://image.tmdb.org/t/p/w342/a.jpg',
      'https://image.tmdb.org/other/a.jpg',
      'https://image.tmdb.org:8443/t/p/w342/a.jpg',
      'https://evil.example/t/p/w342/a.jpg',
      'http://192.168.1.10:4000/t/p/a.jpg',
    ]) {
      expect(adapter.publicImage(Uri.parse(url)), isFalse, reason: url);
    }
    expect(magnetImage('/../x.jpg'), isNull);
    expect(magnetImage(null), isNull);
  });
}
