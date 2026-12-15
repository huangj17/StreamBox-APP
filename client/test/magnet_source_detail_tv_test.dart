import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/data/magnet/magnet_index_api.dart';
import 'package:streambox/data/magnet/magnet_providers.dart';
import 'package:streambox/data/magnet/magnet_source_adapter.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_client.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_process.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/magnet/magnet_play_request.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'home_tv_test.dart' as home;
import 'support/sb_harness.dart';

final _magnet = PrivateConnection(
  id: 'idx',
  name: '书房索引',
  kind: PrivateKind.magnet,
  base: Uri.parse('http://192.168.1.10:4000'),
);

class _Store extends PrivateStore {
  @override
  String? get activeId => _magnet.id;
  @override
  List<PrivateConnection> get connections => [_magnet];
  @override
  List<PrivateItem> history(String id) => const [];
}

/// 假的索引站：按路径回 JSON
class _Index implements HttpClientAdapter {
  final routes = <String, Object? Function(Uri)>{};
  final requests = <Uri>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
    final body = routes[options.uri.path]?.call(options.uri);
    return ResponseBody.fromString(
      jsonEncode(body ?? {'error': '没有这个接口'}),
      body == null ? 404 : 200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, Object?> _card(String id, String title, {String type = 'TV'}) => {
  'id': id,
  'mediaType': type,
  'title': title,
  'posterPath': null,
  'releaseDate': '2024-01-01',
  'rating': 8.0,
  'status': type == 'MOVIE' ? '已上映' : '连载中',
};

Map<String, Object?> _detail(
  String id,
  String title, {
  String type = 'TV',
  int magnets = 0,
  String backfill = 'idle',
}) => {
  ..._card(id, title, type: type),
  'overview': '一部片子',
  'genres': ['剧情'],
  'credits': {'directors': [], 'writers': [], 'cast': []},
  'stats': {'magnet': magnets},
  'recommendations': [],
  'backfill': {'state': backfill},
};

/// 进了磁力播放器的请求
MagnetPlayRequest? _played;

/// 只记启动次数的磁力引擎（详情页打开时预热）
class _Engine implements MagnetEngine {
  int starts = 0;

  @override
  bool get available => true;
  @override
  bool get running => starts > 0;
  @override
  Future<RqbitEndpoint> ensureStarted() async {
    starts++;
    return RqbitEndpoint(
      base: Uri.parse('http://127.0.0.1:9/'),
      authorization: 'Basic x',
    );
  }

  @override
  Future<void> shutdown() async {}
}

late _Engine _engine;

Future<void> _pump(
  WidgetTester t,
  _Index index, {
  VoidCallback? onDeactivate,
}) async {
  _engine = _Engine();
  useTvScreen(t);
  _played = null;
  final router = GoRouter(
    initialLocation: '/library',
    routes: [
      GoRoute(
        path: '/magnet-player',
        pageBuilder: (_, s) {
          final r = _played = s.extra! as MagnetPlayRequest;
          return sbPage(s, Center(child: Text('磁力播放 ${r.title} ${r.episode}')));
        },
      ),
      ShellRoute(
        pageBuilder: (_, s, child) => sbPage(
          s,
          SbShell(location: s.uri.path, child: child),
          name: 'shell',
        ),
        routes: [
          GoRoute(
            path: '/library',
            pageBuilder: (_, s) => sbSectionPage(
              s,
              _MountProbe(
                onDeactivate: onDeactivate,
                child: PrivateSection(connection: _magnet, path: '/library'),
              ),
            ),
          ),
        ],
      ),
    ],
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        ...sbTestOverrides(),
        privateStoreProvider.overrideWithValue(_Store()),
        privateAdapterProvider(_magnet).overrideWith(
          (_) => MagnetIndexAdapter(
            _magnet,
            api: MagnetIndexApi(
              magnetIndexRoot(_magnet.base),
              dio: Dio()..httpClientAdapter = index,
            ),
          ),
        ),
        magnetEngineAvailableProvider.overrideWithValue(true),
        magnetEngineProvider.overrideWithValue(_engine),
        historyStorageProvider.overrideWithValue(home.FakeHistory([])),
        favoriteStorageProvider.overrideWithValue(home.FakeFavorites()),
      ],
      child: sbTestApp(router: router, rootRouter: true),
    ),
  );
  await t.pumpAndSettle();
}

class _MountProbe extends StatefulWidget {
  const _MountProbe({required this.child, this.onDeactivate});
  final Widget child;
  final VoidCallback? onDeactivate;

  @override
  State<_MountProbe> createState() => _MountProbeState();
}

class _MountProbeState extends State<_MountProbe> {
  @override
  void deactivate() {
    widget.onDeactivate?.call();
    super.deactivate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 片库第一张卡片进详情页
Future<void> _openFirst(WidgetTester t) async {
  await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
  await t.pumpAndSettle();
  expect(home.focusLabel, startsWith('lib-card-'));
  await t.sendKeyEvent(LogicalKeyboardKey.select);
  await t.pumpAndSettle();
  expect(home.focusLabel, 'private-detail-play');
}

void main() {
  testWidgets('返回键已分发、片库刚被摘下但还没有 dispose：不再查旧页面的路由', (t) async {
    final index = _Index();
    index.routes['/api/v1/media/list'] = (_) => {
      'items': [_card('m1', '电影', type: 'MOVIE')],
      'total': 1,
    };
    index.routes['/api/v1/media/m1'] = (_) =>
        _detail('m1', '电影', type: 'MOVIE', magnets: 1);
    await _pump(t, index);
    await _openFirst(t);
    final listener = find.descendant(
      of: find.byType(PrivateSection),
      matching: find.byType(BackButtonListener),
    );
    final oldContext = t.element(listener);
    final back = t.widget<BackButtonListener>(listener).onBackButtonPressed;
    final shellBack = t
        .widget<BackButtonListener>(
          find.ancestor(
            of: find.byType(PrivateSection),
            matching: find.byType(BackButtonListener),
          ),
        )
        .onBackButtonPressed;
    late Future<List<bool>> handled;
    await t.pumpWidget(
      Builder(
        builder: (_) {
          expect(oldContext.mounted, isTrue);
          handled = Future.wait([back(), shellBack()]);
          return const SizedBox.shrink();
        },
      ),
    );
    expect(await handled, [false, false]);
    expect(await back(), isFalse);
    expect(await shellBack(), isFalse);
    expect(t.takeException(), isNull);
  });

  testWidgets('连续打开多部电影再返回：转场不摘下片库，焦点按播放器、详情、海报逐层恢复', (t) async {
    final index = _Index();
    index.routes['/api/v1/media/list'] = (_) => {
      'items': [
        for (var i = 1; i <= 4; i++) _card('m$i', '电影$i', type: 'MOVIE'),
      ],
      'total': 4,
    };
    for (var i = 1; i <= 4; i++) {
      index.routes['/api/v1/media/m$i'] = (_) =>
          _detail('m$i', '电影$i', type: 'MOVIE', magnets: 1);
    }
    var deactivations = 0;
    await _pump(t, index, onDeactivate: () => deactivations++);
    final initial = deactivations;
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    final visited = <String>{};
    for (var i = 1; i <= 4; i++) {
      if (i > 1) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
        await t.pumpAndSettle();
      }
      final card = FocusManager.instance.primaryFocus;
      expect(home.focusLabel, startsWith('lib-card-'));
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pumpAndSettle();
      expect(home.focusLabel, 'private-detail-play');
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pump();
      await t.pump(const Duration(milliseconds: 80));
      if (i.isEven) await t.pumpAndSettle();
      expect(visited.add(_played!.media), isTrue);
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(home.focusLabel, 'private-detail-play');
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus, same(card));
      expect(t.takeException(), isNull);
    }
    expect(deactivations, initial, reason: '播放器转场中片库应保留在原来的组件树上');
  });

  testWidgets('剧集还没有资源：播放按钮写索引的搜索状态，搜到后自动出现分集文字卡片', (t) async {
    final index = _Index();
    var found = false;
    index.routes['/api/v1/media/list'] = (_) => {
      'items': [_card('s1', '漫长的季节')],
      'total': 1,
    };
    index.routes['/api/v1/media/s1'] = (_) => _detail(
      's1',
      '漫长的季节',
      magnets: found ? 6 : 0,
      backfill: found ? 'idle' : 'running',
    );
    index.routes['/api/v1/media/s1/episodes'] = (_) => {
      'seasons': [
        if (found)
          {
            'season': 1,
            'name': '第一季',
            'episodes': [
              {'episode': 1, 'sources': 6, 'best': '1080P', 'hasCnSub': true},
            ],
            'packs': 0,
          },
      ],
    };
    index.routes['/api/v1/media/s1/backfill'] = (_) => {
      'backfill': {'state': 'idle'},
      'stats': {'magnet': found ? 6 : 0},
    };
    await _pump(t, index);
    expect(_engine.starts, 0);
    await _openFirst(t);
    // 打开详情页就把磁力引擎启动起来，点播放时少等一步
    expect(_engine.starts, 1);

    expect(find.text('暂无资源'), findsOneWidget);
    expect(find.text('索引正在全网搜索资源…'), findsOneWidget);
    expect(find.text('索引正在全网搜索资源，搜到后这里会自动更新。'), findsOneWidget);

    // 5 秒后查回溯状态：搜到了 6 个资源，季和分集重新取
    found = true;
    await t.pump(const Duration(seconds: 5));
    await t.pumpAndSettle();
    expect(
      index.requests.where((u) => u.path == '/api/v1/media/s1/backfill'),
      hasLength(1),
    );
    expect(find.text('暂无资源'), findsNothing);
    expect(find.text('播放'), findsOneWidget);
    // 分集没有剧照：大号集数，集名和「第 1 集」重复时不写两遍
    expect(find.text('01'), findsOneWidget);
    expect(find.text('第 1 集'), findsWidgets);
    expect(find.text('6 个资源 · 1080P · 中字'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('播放进磁力播放器，带上这一季有资源的集；菜单里选资源后先试那条', (t) async {
    final index = _Index();
    index.routes['/api/v1/media/list'] = (_) => {
      'items': [_card('s1', '漫长的季节')],
      'total': 1,
    };
    index.routes['/api/v1/media/s1'] = (_) =>
        _detail('s1', '漫长的季节', magnets: 9);
    index.routes['/api/v1/media/s1/episodes'] = (_) => {
      'seasons': [
        {
          'season': 1,
          'name': '第一季',
          'episodes': [
            for (final e in [1, 2, 3])
              {'episode': e, 'sources': 3, 'best': '1080P', 'hasCnSub': false},
          ],
          'packs': 0,
        },
      ],
    };
    index.routes['/api/v1/media/s1/play-sources'] = (u) => {
      'media': {'id': 's1', 'title': '漫长的季节', 'mediaType': 'TV'},
      'season': 1,
      'episode': int.parse(u.queryParameters['episode']!),
      'items': [
        for (final g in ['甲组', '乙组'])
          {
            'resourceId': g,
            'infoHash': (g == '甲组' ? 'a' : 'b') * 40,
            'magnet': 'magnet:?xt=urn:btih:${(g == '甲组' ? 'a' : 'b') * 40}',
            'title': 'S01E02 1080p',
            'group': g,
            'resolution': '1080P',
            'meta': 'ok',
          },
      ],
    };
    await _pump(t, index);
    await _openFirst(t);
    expect(find.text('播放'), findsOneWidget);

    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(find.text('磁力播放 漫长的季节 1'), findsOneWidget);
    expect(_played!.connection, same(_magnet));
    expect(
      (_played!.media, _played!.season, _played!.preferred),
      ('s1', 1, null),
    );
    expect(_played!.episodes.map((e) => e.episode), [1, 2, 3]);
    await t.binding.handlePopRoute();
    await t.pumpAndSettle();

    // 第 2 集上按菜单键：选择资源，挑第二条
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.pumpAndSettle();
    expect(home.focusLabel, 'private-episode-1');
    await t.sendKeyEvent(LogicalKeyboardKey.contextMenu);
    await t.pumpAndSettle();
    await t.tap(find.text('选择资源'));
    await t.pumpAndSettle();
    expect(find.text('第 2 集 · 选择资源'), findsOneWidget);
    await t.tap(find.text('1080P · 乙组'));
    await t.pumpAndSettle();
    expect(find.text('磁力播放 漫长的季节 2'), findsOneWidget);
    expect(_played!.preferred?.group, '乙组');
    expect(t.takeException(), isNull);
  });

  testWidgets('电影搜完了也没有资源：暂无资源，按了不播', (t) async {
    final index = _Index();
    index.routes['/api/v1/media/list'] = (_) => {
      'items': [_card('m1', '雪国列车', type: 'MOVIE')],
      'total': 1,
    };
    index.routes['/api/v1/media/m1'] = (_) =>
        _detail('m1', '雪国列车', type: 'MOVIE', magnets: 0);
    await _pump(t, index);
    await _openFirst(t);

    expect(find.text('暂无资源'), findsOneWidget);
    expect(find.text('索引里还没有这部片子的资源'), findsOneWidget);
    // 搜索已经结束，不再轮询
    await t.pump(const Duration(seconds: 6));
    expect(index.requests.where((u) => u.path.endsWith('/backfill')), isEmpty);

    await t.sendKeyEvent(LogicalKeyboardKey.select);
    await t.pumpAndSettle();
    expect(home.focusLabel, 'private-detail-play');
    expect(t.takeException(), isNull);
  });
}
