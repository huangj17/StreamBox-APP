import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/models/category.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/favorite_item.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/library/library_data.dart';
import 'package:streambox/features/library/library_screen.dart';
import 'package:streambox/features/mine/mine_screen.dart';
import 'package:streambox/ui/appearance.dart';
import 'package:streambox/ui/cards.dart';
import 'package:streambox/ui/layout.dart';
import 'package:streambox/ui/nav.dart';
import 'package:streambox/ui/overlays.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'support/sb_harness.dart';

// ─────────────────────────── 假数据 ───────────────────────────

const siteA = Site(
  key: 'a',
  name: '光速资源',
  type: 1,
  api: 'https://a.example/api.php/provide/vod',
);
const siteB = Site(
  key: 'b',
  name: '量子资源',
  type: 1,
  api: 'https://b.example/api.php/provide/vod',
);

const catNames = {'1': '动作片', '2': '喜剧片', '3': '体育', '4': '动漫'};

/// 假 CMS：「体育」没有片子，「动漫」第一次加载超时，其余每个分类 2 页 × 20 部。
/// [gate] 不为空时片子列表等它完成才返回（模拟慢站点）。
class FakeCms extends CmsApi {
  FakeCms({this.perPage = 20, this.pages = 2}) : super(Dio());

  final int perPage;
  final int pages;
  final calls = <String>[];
  final failOnce = <String>{'4'};
  Completer<void>? gate;

  @override
  Future<List<Category>> fetchCategories(
    Site site, {
    CancelToken? cancelToken,
  }) async => [
    for (final e in catNames.entries)
      Category(
        id: e.key,
        name: e.value,
        siteKey: site.key,
        type: CategoryType.dynamic,
        typePid: 1,
      ),
  ];

  @override
  Future<VideoListResult> fetchVideoList({
    required Site site,
    required String categoryId,
    int page = 1,
    String? year,
  }) async {
    calls.add('${site.key}:$categoryId:$page${year == null ? '' : ':$year'}');
    final g = gate;
    if (g != null) await g.future;
    if (categoryId == '3') {
      return const VideoListResult(items: [], total: 0, pageCount: 1);
    }
    if (failOnce.remove(categoryId)) throw TimeoutException('timeout');
    final name = categoryId.isEmpty ? '全部' : catNames[categoryId]!;
    return VideoListResult(
      items: [
        for (var i = 0; i < perPage; i++)
          VideoItem(
            id: '${site.key}-$categoryId-$page-$i',
            title: '$name $page-$i',
            cover: '',
            siteKey: site.key,
            year: '${2026 - i % 5}',
            remarks: 'HD',
            score: '${(i * 7) % 10}.0',
          ),
      ],
      total: perPage * pages,
      pageCount: pages,
    );
  }

  @override
  Future<CmsVideoDetail?> fetchVideoDetail({
    required Site site,
    required String videoId,
    CancelToken? cancelToken,
  }) async => null;
}

class _CategoryRetryCms extends FakeCms {
  _CategoryRetryCms(this.failingSite);

  final Site failingSite;
  final retry = Completer<void>();
  final requests = <String>[];

  @override
  Future<List<Category>> fetchCategories(
    Site site, {
    CancelToken? cancelToken,
  }) async {
    requests.add(site.key);
    if (site.key == failingSite.key) {
      // 仓库在首次失败时会自动再试一次。
      if (requests.length <= 2) throw TimeoutException('分类超时');
      await retry.future;
    }
    return super.fetchCategories(site, cancelToken: cancelToken);
  }
}

class FakeHistory extends HistoryStorage {
  FakeHistory([List<WatchHistory>? items]) : items = [...?items];
  final List<WatchHistory> items;

  @override
  List<WatchHistory> getAllUnfiltered() =>
      List.of(items)..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  @override
  Future<List<WatchHistory>> getAll({int limit = 20}) async =>
      getAllUnfiltered().where((h) => h.progress < .95).take(limit).toList();

  @override
  Future<void> delete(String storageKey) async =>
      items.removeWhere((h) => h.storageKey == storageKey);

  @override
  Future<void> clearAll() async => items.clear();

  @override
  Future<void> save(WatchHistory h) async {
    items.removeWhere((e) => e.storageKey == h.storageKey);
    items.add(h);
  }

  @override
  Map<String, int> getCategoryWeights() => const {};
}

class FakeFavorites extends FavoriteStorage {
  FakeFavorites([List<FavoriteItem>? items]) {
    for (final f in items ?? const <FavoriteItem>[]) {
      map[f.storageKey] = f;
    }
  }
  final map = <String, FavoriteItem>{};

  @override
  List<FavoriteItem> getAll() =>
      map.values.toList()..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  @override
  Future<void> add(FavoriteItem item) async => map[item.storageKey] = item;

  @override
  Future<void> remove(String storageKey) async => map.remove(storageKey);

  @override
  bool isFavorited(String videoId, String siteKey) =>
      map.containsKey(FavoriteItem.keyFor(videoId, siteKey));

  @override
  Future<void> clearAll() async => map.clear();
}

WatchHistory hist(
  String id,
  String title, {
  double p = .5,
  int ep = 0,
  Duration ago = const Duration(hours: 1),
  String site = 'a',
}) => WatchHistory(
  videoId: id,
  siteKey: site,
  title: title,
  cover: '',
  episodeName: '第${ep + 1}集',
  episodeIndex: ep,
  positionMs: (p * 3600000).round(),
  durationMs: 3600000,
  updatedAt: DateTime.now().subtract(ago),
);

FavoriteItem fav(String id, String title, {int order = 0, String site = 'a'}) =>
    FavoriteItem(
      videoId: id,
      siteKey: site,
      title: title,
      cover: '',
      year: '2025',
      createdAt: DateTime(2026, 1, 1).add(Duration(minutes: order)),
    );

// ─────────────────────────── 外壳 ───────────────────────────

/// 外壳 + 片库 / 我的 + 详情 / 播放器占位页
GoRouter testRouter({String initial = '/library', Object? extra}) => GoRouter(
  initialLocation: initial,
  initialExtra: extra,
  routes: [
    ShellRoute(
      pageBuilder: (c, s, child) => sbPage(
        s,
        SbShell(location: s.uri.path, child: child),
        name: 'shell',
      ),
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (_, s) => sbSectionPage(s, const Text('首页')),
        ),
        GoRoute(
          path: '/library',
          pageBuilder: (_, s) {
            final e = s.extra as Map<String, dynamic>?;
            return sbSectionPage(
              s,
              LibraryScreen(
                initialCategory: e?['category'] as Category?,
                site: e?['site'] as Site?,
              ),
            );
          },
        ),
        GoRoute(
          path: '/live',
          pageBuilder: (_, s) => sbSectionPage(s, const Text('直播页')),
        ),
        GoRoute(
          path: '/mine',
          pageBuilder: (_, s) => sbSectionPage(s, const MineScreen()),
        ),
        GoRoute(
          path: '/settings',
          pageBuilder: (_, s) => sbSectionPage(s, const Text('设置页')),
        ),
      ],
    ),
    GoRoute(
      path: '/detail',
      pageBuilder: (_, s) => sbPage(
        s,
        Scaffold(
          body: Center(
            child: Text('详情 ${(s.extra as Map<String, dynamic>)['videoId']}'),
          ),
        ),
      ),
    ),
    GoRoute(
      path: '/player',
      pageBuilder: (_, s) => sbPage(s, const Scaffold(body: Text('播放器'))),
    ),
  ],
);

List<Override> testOverrides({
  FakeCms? cms,
  List<Site> sites = const [siteA],
  FakeHistory? history,
  FakeFavorites? favorites,
}) => [
  ...sbTestOverrides(),
  cmsApiProvider.overrideWithValue(cms ?? FakeCms()),
  sitesProvider.overrideWith((ref) => sites),
  homeSitesProvider.overrideWith((ref) => sites.take(1).toList()),
  historyStorageProvider.overrideWithValue(history ?? FakeHistory()),
  favoriteStorageProvider.overrideWithValue(favorites ?? FakeFavorites()),
];

Future<GoRouter> pumpShell(
  WidgetTester tester, {
  String initial = '/library',
  Object? extra,
  List<Override>? overrides,
  bool waitIdle = true,
}) async {
  useTvScreen(tester);
  SbToast.current.value = null;
  final router = testRouter(initial: initial, extra: extra);
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides ?? testOverrides(),
      child: sbTestApp(router: router),
    ),
  );
  await (waitIdle ? settle(tester) : frames(tester));
  return router;
}

/// 走几帧（骨架卡片的微光是循环动画，加载中不能用 pumpAndSettle）
Future<void> frames(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

/// 等动画、停留切换、假接口都完成
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
  await tester.pumpAndSettle();
}

String? focused() => FocusManager.instance.primaryFocus?.debugLabel;

/// 最上面一层页面的路径（push 的页面不会改 `currentConfiguration.uri`）
String topLocation(GoRouter router) =>
    router.routerDelegate.currentConfiguration.last.matchedLocation;

/// 有海报卡片还在入场动画里（外面包着没到 1 的 Opacity）
bool cardsEntering() => find
    .byType(SbPosterCard)
    .evaluate()
    .any(
      (e) => find
          .ancestor(of: find.byWidget(e.widget), matching: find.byType(Opacity))
          .evaluate()
          .any((o) => (o.widget as Opacity).opacity < 1),
    );

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester);
}

// ─────────────────────────── 测试 ───────────────────────────

void main() {
  testWidgets('片库：分类分段、海报网格、初始焦点在已选分类', (tester) async {
    final cms = FakeCms();
    await pumpShell(tester, overrides: testOverrides(cms: cms));

    expect(find.text('片库'), findsWidgets);
    for (final n in ['全部', '动作片', '喜剧片', '体育', '动漫']) {
      expect(find.text(n), findsOneWidget);
    }
    expect(find.text('全部 1-0'), findsOneWidget);
    expect(find.text('40 部  最近更新'), findsOneWidget);
    // 进入片库时焦点落在已选的分类（全部）上
    expect(focused(), 'lib-cat:');
    expect(cms.calls.first, 'a::1');
  });

  for (final site in [siteA, siteB]) {
    testWidgets('TV: ${site.name}分类失败仍能看全部，遥控器单独重试分类', (tester) async {
      final cms = _CategoryRetryCms(site);
      await pumpShell(
        tester,
        extra: {'site': site},
        overrides: testOverrides(cms: cms, sites: [siteA, siteB]),
      );
      expect(find.text('分类加载失败，重试'), findsOneWidget);
      expect(find.text('全部 1-0'), findsOneWidget);
      expect(focused(), 'lib-cat:');
      await press(tester, LogicalKeyboardKey.arrowDown);
      expect(focused(), startsWith('lib-card-'));
      await press(tester, LogicalKeyboardKey.arrowUp);
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(focused(), 'lib-cats-retry');
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await frames(tester);
      expect(find.text('全部 1-0'), findsOneWidget);
      expect(focused(), 'lib-cat:');
      cms.retry.complete();
      await settle(tester);
      expect(cms.requests, [site.key, site.key, site.key]);
      expect(cms.calls.where((call) => call == '${site.key}::1'), hasLength(1));
      expect(find.text('分类加载失败，重试'), findsNothing);
      expect(find.text('动作片'), findsOneWidget);
      expect(focused(), 'lib-cat:');
      await press(tester, LogicalKeyboardKey.arrowRight);
      expect(focused(), 'lib-cat:1');
      expect(find.text('动作片 1-0'), findsOneWidget);
    });
  }

  testWidgets('导航：左右键只在导航这一行里走，不会掉进下面的分类', (tester) async {
    final router = await pumpShell(tester);
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focused(), 'nav-library');

    // 片库的分类行在导航右下方：右键必须走到「直播」，不能斜着掉进分类
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(focused(), 'nav-live');
    for (final next in ['nav-mine', 'nav-search', 'nav-settings']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump();
      expect(focused(), next);
    }
    // 走到头：不离开导航
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(focused(), 'nav-settings');
    for (final next in ['nav-search', 'nav-mine', 'nav-live']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pump();
      expect(focused(), next);
    }
    // 停在「直播」上 400ms：切到直播
    await settle(tester);
    expect(topLocation(router), '/live');
    expect(focused(), 'nav-live');
  });

  testWidgets('导航停留切到片库：焦点留在导航，按下键才进分类', (tester) async {
    // 分类已经在缓存里（立即可用）时，片库的初始焦点不能抢走导航的焦点
    final router = await pumpShell(tester, initial: '/mine');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(focused(), 'nav-mine');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(topLocation(router), '/library');
    expect(focused(), 'nav-library');

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-cat:');
  });

  testWidgets('导航停留切到片库：电视很慢（一帧几百毫秒）时焦点也留在导航', (tester) async {
    final router = await pumpShell(tester, initial: '/mine');
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 420));
    // 停留切换已经发生；之后每一帧都要 500ms（低端电视、模拟器上真实出现过）
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await settle(tester);
    expect(topLocation(router), '/library');
    expect(focused(), 'nav-library');
  });

  testWidgets('导航停留切分区的途中又按了左右键：焦点留在新标签，接着停留切换', (tester) async {
    final router = await pumpShell(tester, initial: '/mine');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(focused(), 'nav-mine');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    expect(focused(), 'nav-live');
    // 停留 400ms 切到直播；外壳要等新页面推入两帧后才把焦点放回导航
    await tester.pump(const Duration(milliseconds: 320));
    expect(topLocation(router), '/live');
    // 慢电视上这两帧之间用户又按了一次左键
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'nav-library');
    for (var i = 0; i < 4; i++) {
      await tester.pump(const Duration(milliseconds: 500));
    }
    await settle(tester);
    expect(focused(), 'nav-library');
    expect(topLocation(router), '/library');
  });

  testWidgets('导航停留切分区的途中按下键进了页面：不再把焦点拉回导航', (tester) async {
    final router = await pumpShell(tester, initial: '/mine');
    await tester.binding.handlePopRoute();
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    expect(focused(), 'nav-library');
    await tester.pump(const Duration(milliseconds: 320));
    expect(topLocation(router), '/library');
    // 慢电视上外壳还没把焦点放回导航（两帧之间）用户就按了下键
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    final entered = focused();
    expect(entered, isNot(startsWith('nav-')));
    await settle(tester);
    expect(focused(), entered);
  });

  testWidgets('一级页面按返回回首页：导航焦点落在「首页」上，不留在原来的标签', (tester) async {
    final router = await pumpShell(tester, initial: '/mine');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(focused(), 'nav-mine');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(topLocation(router), '/');
    expect(focused(), 'nav-home');
  });

  testWidgets('焦点在导航上时，页面路由的内部状态变化不会抢走焦点', (tester) async {
    await pumpShell(tester);
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focused(), 'nav-library');
    // 旧页面淡出结束、页面改变 offstage 等都会走到这里，Flutter 会对页面所在的
    // 作用域调 setFirstFocus
    ModalRoute.of(
      tester.element(find.byType(LibraryScreen)),
    )!.changedInternalState();
    await settle(tester);
    expect(focused(), 'nav-library');
  });

  testWidgets('分类：焦点停留 400ms 切换，按 OK 立即切换', (tester) async {
    final cms = FakeCms();
    await pumpShell(tester, overrides: testOverrides(cms: cms));

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 200));
    expect(focused(), 'lib-cat:1');
    // 还没到 400ms：仍然是「全部」
    expect(find.text('全部 1-0'), findsOneWidget);
    await settle(tester);
    expect(find.text('动作片 1-0'), findsOneWidget);
    expect(cms.calls, contains('a:1:1'));

    // 快速移动不会每一格都切换
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    expect(focused(), 'lib-cat:3');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    // OK 立即切换到喜剧片
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(find.text('喜剧片 1-0'), findsOneWidget);
    expect(cms.calls.where((c) => c.startsWith('a:3:')), isEmpty);
  });

  testWidgets('网格：上下左右、第一行按上回到已选分类、OK 进详情', (tester) async {
    final router = await pumpShell(tester);

    // 分类在右上角：按下落在正下方的那一列（第一行），再往左走到行首
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), startsWith('lib-card-'));
    final col = int.parse(focused()!.split('-').last);
    expect(col, lessThan(7));
    for (var i = 0; i < col; i++) {
      await press(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(focused(), 'lib-card-0');
    // 行首再按左：不会跑出网格
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'lib-card-0');
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focused(), 'lib-card-1');
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-card-8');
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'lib-card-7');
    // 行首按左：不会斜着跳到上一行
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'lib-card-7');
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focused(), 'lib-card-0');
    // 先移到右边几列再按上：回到已选的分类，而不是正上方的那一项
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focused(), 'lib-cat:');
    expect(find.text('全部 1-0'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowRight);
    final label = focused()!;
    final index = int.parse(label.split('-').last);
    await press(tester, LogicalKeyboardKey.enter);
    expect(topLocation(router), '/detail');
    expect(find.text('详情 a--1-$index'), findsOneWidget);
  });

  testWidgets('菜单键：片子上打开快捷菜单，别处打开排序', (tester) async {
    await pumpShell(tester);

    await press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('排序方式'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('排序方式'), findsNothing);
    expect(find.text('40 部  评分最高'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.arrowDown);
    final card = focused();
    expect(card, startsWith('lib-card-'));
    await press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('查看详情'), findsOneWidget);
    expect(find.text('加入收藏'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('查看详情'), findsNothing);
    expect(focused(), card);
  });

  testWidgets('换排序：网格滚回顶部并重新播入场动画', (tester) async {
    await pumpShell(tester);
    bool entering() => cardsEntering();
    ScrollPosition grid() => find
        .byType(Scrollable)
        .evaluate()
        .map((e) => (e as StatefulElement).state as ScrollableState)
        .firstWhere(
          (s) =>
              s.position.axis == Axis.vertical &&
              s.position.maxScrollExtent > 0,
        )
        .position;

    expect(entering(), isFalse);
    grid().jumpTo(400);
    await settle(tester);
    expect(focused(), 'lib-cat:');
    await press(tester, LogicalKeyboardKey.contextMenu);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('40 部  评分最高'), findsOneWidget);
    expect(entering(), isTrue);
    await settle(tester);
    expect(entering(), isFalse);
    expect(grid().pixels, 0);
  });

  testWidgets('换排序：减少动态效果时不播入场动画', (tester) async {
    // 不带外壳：导航的 AnimatedSize 在切换「减少动态效果」时会断言（时长为 0），
    // 和这里要测的无关
    useTvScreen(tester);
    await tester.pumpWidget(
      ProviderScope(
        overrides: testOverrides(),
        child: sbTestApp(home: const LibraryScreen()),
      ),
    );
    await settle(tester);
    expect(focused(), 'lib-cat:');
    ProviderScope.containerOf(
      tester.element(find.byType(LibraryScreen)),
    ).read(appearanceProvider.notifier).setReduceMotion(true);
    await settle(tester);
    await press(tester, LogicalKeyboardKey.contextMenu);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 60));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.text('40 部  评分最高'), findsOneWidget);
    expect(cardsEntering(), isFalse);
    await settle(tester);
  });

  testWidgets('滚到底自动加载下一页', (tester) async {
    final cms = FakeCms();
    await pumpShell(tester, overrides: testOverrides(cms: cms));
    await press(tester, LogicalKeyboardKey.arrowDown);
    // 20 部 = 3 行：走到倒数第二行就开始加载第 2 页
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(cms.calls, contains('a::2'));
    for (var i = 0; i < 5; i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
    }
    // 40 部 = 6 行，最后一行是 35–39
    expect(int.parse(focused()!.split('-').last), greaterThanOrEqualTo(35));
    expect(find.text('已经到底了  共 40 部'), findsOneWidget);
  });

  testWidgets('空分类：显示空状态，从分类按下落在第一个按钮', (tester) async {
    await pumpShell(tester);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 60));
    }
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('这个分类暂时没有内容'), findsOneWidget);
    expect(find.text('查看全部'), findsOneWidget);
    expect(find.text('管理站点'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-state-first');
    // 查看全部：切回「全部」，焦点回到分类
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('全部 1-0'), findsOneWidget);
    expect(focused(), 'lib-cat:');
  });

  testWidgets('空分类「查看全部」之后：分类上按下键进网格，不被卸载的状态页吞掉', (tester) async {
    await pumpShell(tester);
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 60));
    }
    await press(tester, LogicalKeyboardKey.enter);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-state-first');
    await press(tester, LogicalKeyboardKey.enter);
    expect(focused(), 'lib-cat:');
    expect(find.text('这个分类暂时没有内容'), findsNothing);
    // 状态页已经卸载（节点的 context 还在）：下键交给默认遍历，落在网格里
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), startsWith('lib-card-'));
  });

  testWidgets('导航停留切到片库：晚到的失败页不抢导航上的焦点', (tester) async {
    final cms = FakeCms()..failOnce.add('');
    final router = await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(cms: cms),
    );
    // 片库的第一页很慢，导航把焦点放回去之后才失败
    cms.gate = Completer<void>();
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(focused(), 'nav-mine');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 500));
    await frames(tester);
    expect(topLocation(router), '/library');
    expect(focused(), 'nav-library');
    expect(find.text('重试'), findsNothing);
    cms.gate!.complete();
    await settle(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(focused(), 'nav-library');
    // 按下键进分类，再按下落在「重试」上
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-cat:');
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-state-first');
  });

  testWidgets('焦点在分类上时失败页照常出现，焦点不动', (tester) async {
    // 焦点在分类上：失败页出现后焦点不动（autofocus 只在页面没有焦点时生效）
    final cms = FakeCms()..failOnce.add('');
    cms.gate = Completer<void>();
    await pumpShell(
      tester,
      overrides: testOverrides(cms: cms),
      waitIdle: false,
    );
    expect(focused(), 'lib-cat:');
    cms.gate!.complete();
    await settle(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(focused(), 'lib-cat:');
  });

  testWidgets('首屏失败后切换排序：重试入口保留，遥控器可按新排序恢复', (tester) async {
    final cms = FakeCms()..failOnce.add('');
    cms.gate = Completer<void>();
    await pumpShell(
      tester,
      overrides: testOverrides(cms: cms),
      waitIdle: false,
    );
    cms.gate!.complete();
    await settle(tester);
    expect(find.text('重试'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.contextMenu);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await frames(tester);
    expect(find.text('重试'), findsOneWidget);
    expect(cms.calls, ['a::1']);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-state-first');
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('40 部  评分最高'), findsOneWidget);
    expect(cms.calls, ['a::1', 'a::1']);
    expect(focused(), 'lib-cat:');
  });

  testWidgets('重新进入首屏失败的分类会再试一次，不复用旧错误', (tester) async {
    final cms = FakeCms()..failOnce.add('');
    cms.gate = Completer<void>();
    await pumpShell(
      tester,
      overrides: testOverrides(cms: cms),
      waitIdle: false,
    );
    cms.gate!.complete();
    await settle(tester);
    expect(find.text('重试'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('动作片 1-0'), findsOneWidget);
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(find.text('全部 1-0'), findsOneWidget);
    expect(cms.calls.where((c) => c == 'a::1'), hasLength(2));
  });

  testWidgets('加载失败：显示原因和重试，重试后恢复', (tester) async {
    final cms = FakeCms();
    await pumpShell(
      tester,
      overrides: testOverrides(cms: cms, sites: const [siteA, siteB]),
    );
    for (var i = 0; i < 4; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 60));
    }
    await press(tester, LogicalKeyboardKey.enter);
    // 原因带上站点名（原型「{站点}  连接超时…」）
    expect(find.text('光速资源  连接片源超时，请稍后重试'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('换片源'), findsOneWidget);
    expect(find.text('这个分类暂时没有内容'), findsNothing);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), 'lib-state-first');
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('动漫 1-0'), findsOneWidget);
    // 焦点在被替换的按钮上时，交还给已选分类
    expect(focused(), 'lib-cat:4');
  });

  testWidgets('多个片源：可以换站点，分类跟着换', (tester) async {
    final cms = FakeCms();
    await pumpShell(
      tester,
      overrides: testOverrides(cms: cms, sites: const [siteA, siteB]),
    );
    expect(find.text('光速资源'), findsOneWidget);
    await tester.tap(find.text('光速资源'));
    await settle(tester);
    expect(find.text('选择片源'), findsOneWidget);
    await tester.tap(find.text('量子资源'));
    await settle(tester);
    expect(find.text('量子资源'), findsOneWidget);
    expect(cms.calls, contains('b::1'));
    expect(find.text('全部 1-0'), findsOneWidget);
  });

  testWidgets('从首页「更多」进入：选中传进来的站点和分类', (tester) async {
    final cms = FakeCms();
    await pumpShell(
      tester,
      extra: {
        'category': const Category(
          id: '2',
          name: '喜剧片',
          siteKey: 'b',
          type: CategoryType.dynamic,
          typePid: 1,
        ),
        'site': siteB,
      },
      overrides: testOverrides(cms: cms, sites: const [siteA, siteB]),
    );
    expect(find.text('喜剧片 1-0'), findsOneWidget);
    expect(find.text('量子资源'), findsOneWidget);
    expect(cms.calls.first, 'b:2:1');
    expect(focused(), 'lib-cat:2');
  });

  testWidgets('没有启用的站点：引导去设置', (tester) async {
    final router = await pumpShell(
      tester,
      overrides: testOverrides(sites: const []),
    );
    expect(find.text('还没有启用任何站点'), findsOneWidget);
    await tester.tap(find.text('去设置启用站点'));
    await settle(tester);
    expect(router.routerDelegate.currentConfiguration.uri.path, '/settings');
  });

  testWidgets('排序与筛选：按年份重新加载', (tester) async {
    final cms = FakeCms();
    await pumpShell(tester, overrides: testOverrides(cms: cms));
    await tester.tap(
      find.byIcon(Icons.filter_list_rounded).hitTestable().first,
    );
    await settle(tester);
    await tester.tap(find.text('年份'));
    await settle(tester);
    expect(find.text('按年份筛选'), findsOneWidget);
    await tester.tap(find.text('2025 年'));
    await settle(tester);
    expect(find.text('按年份筛选'), findsNothing);
    expect(cms.calls, contains('a::1:2025'));
    expect(find.text('40 部  最近更新  2025 年'), findsOneWidget);
  });

  test('排序：评分、年份是稳定排序', () {
    final items = [
      for (var i = 0; i < 5; i++)
        VideoItem(
          id: '$i',
          title: '$i',
          cover: '',
          siteKey: 'a',
          score: i.isEven ? '8.0' : '9.0',
          year: '${2020 + i}',
        ),
    ];
    expect(LibrarySort.score.apply(items).map((v) => v.id), [
      '1',
      '3',
      '0',
      '2',
      '4',
    ]);
    expect(LibrarySort.year.apply(items).first.id, '4');
    expect(LibrarySort.latest.apply(items), same(items));
  });

  testWidgets('返回键回到顶部时网格滚回去', (tester) async {
    await pumpShell(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    for (var i = 0; i < 2; i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
    }
    final scrollable = find
        .byType(Scrollable)
        .evaluate()
        .map((e) => (e as StatefulElement).state as ScrollableState);
    double offset() => scrollable
        .where((s) => s.position.axis == Axis.vertical)
        .map((s) => s.position.pixels)
        .fold(0.0, (a, b) => a > b ? a : b);
    expect(offset(), greaterThan(0));
    await press(tester, LogicalKeyboardKey.escape);
    expect(offset(), 0);
    expect(find.byType(SbShell), findsOneWidget);
    expect(SbRoot.modeFor('/library').name, 'soft');
  });

  testWidgets('手机竖屏：导航和标题在状态栏下面，海报网格三列', (tester) async {
    // 412×915 的手机，状态栏（含挖孔）48
    tester.view.physicalSize = const Size(1236, 2745);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 144);
    addTearDown(tester.view.reset);
    SbToast.current.value = null;
    await tester.pumpWidget(
      ProviderScope(
        overrides: testOverrides(),
        child: sbTestApp(router: testRouter(), mobile: true),
      ),
    );
    await settle(tester);

    final nav = tester.getRect(find.byType(SbNav));
    expect(nav.top, greaterThanOrEqualTo(48));
    expect(
      tester.getRect(find.byType(SbPageHeader)).top,
      greaterThan(nav.bottom),
    );

    final cards = find.byType(SbPosterCard).evaluate().toList();
    final firstTop = tester.getRect(find.byWidget(cards.first.widget)).top;
    final firstRow = cards.where(
      (e) => (tester.getRect(find.byWidget(e.widget)).top - firstTop).abs() < 1,
    );
    expect(firstRow.length, 3);
  });
}
