import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/local/source_storage.dart';
import 'package:streambox/data/models/category.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/favorite_item.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/data/sources/source_parser.dart';
import 'package:streambox/features/detail/providers/detail_provider.dart';
import 'package:streambox/features/home/home_screen.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/home/widgets/home_shelf.dart';
import 'package:streambox/features/source/providers/source_library_provider.dart';
import 'package:streambox/ui/backdrop.dart';
import 'package:streambox/ui/cards.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/design_canvas.dart';
import 'package:streambox/ui/nav.dart';
import 'package:streambox/ui/overlays.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'support/sb_harness.dart';

const homeSite = Site(
  key: 'site',
  name: '量子资源',
  type: 1,
  api: 'https://cms.example/api',
);
const homeSite2 = Site(
  key: 'b',
  name: '备用资源',
  type: 1,
  api: 'https://b.example/api',
);

Category homeCategory(String id, String name) =>
    Category(id: id, name: name, siteKey: 'site', type: CategoryType.dynamic);

final homeCategories = [
  homeCategory('1', '电影'),
  homeCategory('2', '连续剧'),
  homeCategory('3', '纪录片'),
];

const _titles = ['寂静群山', '星海来信', '夜城迷踪', '北境来客', '远山', '潮汐之间', '白昼漫游', '深海回声'];

VideoItem homeVideo(String cat, int i) => VideoItem(
  id: '$cat-$i',
  title: '${_titles[i % _titles.length]}${cat == '1' ? '' : ' $cat'}',
  cover: '',
  siteKey: 'site',
  year: '2026',
  mediaType: cat == '1' ? '电影' : '剧集',
  category: '剧情,冒险',
  score: '8.${i + 1}',
  remarks: i.isEven ? 'HD' : '更新至 12 集',
  description: '一位摄影师重返故乡，在寻找旧日足迹的途中，遇见守护山林的人们。远山沉默，却记得每一次告别与重逢。',
);

WatchHistory homeHistory(String id, String title, {int minutes = 21}) =>
    WatchHistory(
      videoId: id,
      siteKey: 'site',
      title: title,
      cover: '',
      episodeName: '第 6 集',
      episodeIndex: 5,
      positionMs: (46 - minutes) * 60000,
      durationMs: 46 * 60000,
      updatedAt: DateTime.utc(2026, 11, 1),
    );

/// 首页测试环境：路由、外壳、假数据。[visits] 记录进入过的路由和参数。
class HomeHarness {
  HomeHarness(this.router, this.history, this.loads);
  final GoRouter router;
  final FakeHistory history;
  final Map<String, int> loads;
  final visits = <(String, Object?)>[];

  /// 最上面的页面（push 进来的页面也算）
  String get path =>
      router.routerDelegate.currentConfiguration.last.matchedLocation;
}

Future<HomeHarness> pumpHome(
  WidgetTester tester, {
  List<Category>? categories,
  List<WatchHistory> histories = const [],
  Future<void>? historyReady,
  List<Site> sites = const [homeSite, homeSite2],
  List<VideoItem>? banner,
  int perRow = 6,
  FutureOr<VideoListResult> Function(String categoryId, int attempt)? load,
  bool mobile = false,
  Future<List<VideoItem>>? bannerLoad,
  bool loading = false,
}) async {
  final history = FakeHistory(histories, ready: historyReady);
  final loads = <String, int>{};
  late final HomeHarness h;
  Page<void> probe(GoRouterState s, String name) => sbPage(
    s,
    Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(child: Text('$name 页')),
    ),
  );
  final router = GoRouter(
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
            pageBuilder: (_, s) => sbSectionPage(s, const HomeScreen()),
          ),
          for (final p in [
            '/library',
            '/live',
            '/mine',
            '/search',
            '/settings',
          ])
            GoRoute(
              path: p,
              pageBuilder: (_, s) {
                h.visits.add((p, s.extra));
                return sbSectionPage(
                  s,
                  p == '/live'
                      ? const _EntryProbe()
                      : Center(child: Text('$p 页')),
                );
              },
            ),
        ],
      ),
      for (final p in ['/detail', '/player', '/source'])
        GoRoute(
          path: p,
          pageBuilder: (_, s) {
            h.visits.add((p, s.extra));
            return probe(s, p);
          },
        ),
    ],
  );
  h = HomeHarness(router, history, loads);
  final cats = categories ?? homeCategories;
  Widget app = ProviderScope(
    overrides: [
      ...sbTestOverrides(),
      sourceLibraryProvider.overrideWith((ref) => _Library()),
      sitesProvider.overrideWith((ref) => sites),
      homeSitesProvider.overrideWith((ref) => sites.take(1).toList()),
      categoriesProvider.overrideWith((ref) async => cats),
      categoryItemsProvider.overrideWith((ref, key) async {
        final n = loads[key.categoryId] = (loads[key.categoryId] ?? 0) + 1;
        if (load != null) return load(key.categoryId, n);
        return VideoListResult(
          items: [
            for (var i = 0; i < perRow; i++) homeVideo(key.categoryId, i),
          ],
          total: perRow,
          pageCount: 1,
        );
      }),
      bannerItemsProvider.overrideWith(
        (ref) async => bannerLoad != null
            ? await bannerLoad
            : banner ?? [homeVideo('1', 0)],
      ),
      historyStorageProvider.overrideWithValue(history),
      favoriteStorageProvider.overrideWithValue(FakeFavorites()),
      videoDetailProvider.overrideWith(
        (ref, p) async => CmsVideoDetail(
          vodId: p.videoId,
          vodName: p.videoId,
          vodPic: '',
          vodContent: '',
          vodPlayFrom: 'line',
          vodPlayUrl:
              '第1集\$http://a.example/1.m3u8#第2集\$http://a.example/2.m3u8',
        ),
      ),
    ],
    child: mobile
        ? MaterialApp.router(
            theme: AppTheme.dark,
            debugShowCheckedModeBanner: false,
            routerConfig: router,
            builder: (context, child) =>
                SbRoot(startHint: false, mobile: true, child: child!),
          )
        : sbTestApp(router: router),
  );
  await tester.pumpWidget(app);
  // 还在加载（骨架屏有动画）时等不到 pumpAndSettle：固定走几帧
  loading ? await pumpFrames(tester) : await settle(tester);
  return h;
}

Future<void> pumpFrames(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 等动画和 110ms 的主推切换都结束
Future<void> settle(WidgetTester tester) async {
  await tester.pump(const Duration(milliseconds: 200));
  await tester.pumpAndSettle();
}

Future<void> press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester);
}

String? get focusLabel => FocusManager.instance.primaryFocus?.debugLabel;

class FakeHistory extends HistoryStorage {
  FakeHistory(List<WatchHistory> items, {this.ready}) : items = List.of(items);
  final Future<void>? ready;
  final List<WatchHistory> items;
  final deleted = <String>[];

  @override
  Future<List<WatchHistory>> getAll({int limit = 20}) async {
    if (ready != null) await ready;
    return items.where((h) => h.progress < .95).take(limit).toList();
  }

  @override
  List<WatchHistory> getAllUnfiltered() => List.of(items);

  @override
  Future<void> delete(String storageKey) async {
    deleted.add(storageKey);
    items.removeWhere((h) => h.storageKey == storageKey);
  }

  @override
  Map<String, int> getCategoryWeights() => const {};
}

class FakeFavorites extends FavoriteStorage {
  final items = <String, FavoriteItem>{};

  @override
  List<FavoriteItem> getAll() => items.values.toList();

  @override
  bool isFavorited(String videoId, String siteKey) =>
      items.containsKey(FavoriteItem.keyFor(videoId, siteKey));

  @override
  Future<void> add(FavoriteItem item) async => items[item.storageKey] = item;

  @override
  Future<void> remove(String storageKey) async => items.remove(storageKey);
}

class _Library extends SourceLibraryNotifier {
  _Library() : super(SourceStorage(), SourceParser(Dio()));

  @override
  Future<void> restore() async {}
}

/// 首页某一行标题的纵坐标（行按整行对齐，当前行在 664）
double rowTop(WidgetTester tester, String title) => tester
    .getTopLeft(
      find.byWidgetPredicate(
        (w) => w is Text && w.data == title && w.style?.fontSize == 27,
      ),
    )
    .dy;

/// 登记了导航入口的占位页（和直播页一样）：入口不是离导航最近的那个按钮
class _EntryProbe extends StatefulWidget {
  const _EntryProbe();

  @override
  State<_EntryProbe> createState() => _EntryProbeState();
}

class _EntryProbeState extends State<_EntryProbe> {
  final _near = FocusNode(debugLabel: 'probe-near');
  final _entry = FocusNode(debugLabel: 'probe-entry');
  SbShellScope? _shell;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shell = SbShellScope.maybeOf(context);
    if (shell == null || shell.section != SbSection.live) return;
    _shell = shell..setEntry(_entry);
  }

  @override
  void dispose() {
    _shell?.setEntry(null);
    _near.dispose();
    _entry.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    children: [
      const SizedBox(height: 180),
      Focus(focusNode: _near, child: const SizedBox(width: 200, height: 60)),
      const SizedBox(height: 300),
      Focus(focusNode: _entry, child: const SizedBox(width: 200, height: 60)),
      const Text('/live 页'),
    ],
  );
}

void main() {
  testWidgets('remote: default focus on 播放, up/down switch whole rows', (
    tester,
  ) async {
    useTvScreen(tester);
    final h = await pumpHome(
      tester,
      histories: [
        homeHistory('1-0', '寂静群山'),
        homeHistory('2-1', '星海来信 2', minutes: 9),
      ],
    );
    expect(h.path, '/');

    // 默认焦点在主推区「播放」，主推是继续观看的第一部
    expect(focusLabel, 'home-play');
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.text('寂静群山'), findsWidgets);
    expect(rowTop(tester, '继续观看'), closeTo(664, 1));

    // 下：进继续观看；按钮收起，换成续播提示
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-card-1-0_site');
    expect(find.text('查看详情等更多操作'), findsOneWidget);

    // 右：主推跟着焦点换
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, 'home-card-2-1_site');
    expect(
      find.descendant(
        of: find.byType(HomeScreen),
        matching: find.text('星海来信 2'),
      ),
      findsWidgets,
    );

    // 下：整行切换到「电影」，它对齐到 664，上一行淡出
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, startsWith('home-card-1-'));
    expect(rowTop(tester, '电影'), closeTo(664, 1));
    expect(find.text('直接播放'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, startsWith('home-card-2-'));
    expect(rowTop(tester, '连续剧'), closeTo(664, 1));

    // 上：回到上一行时落在记住的那张
    await press(tester, LogicalKeyboardKey.arrowUp);
    final remembered = focusLabel;
    expect(remembered, startsWith('home-card-1-'));
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, 'home-card-2-1_site');
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, 'home-play');
    expect(rowTop(tester, '继续观看'), closeTo(664, 1));

    // 主推区再往上进导航
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, startsWith('nav-'));
  });

  testWidgets('remote: left/right stay in the row, OK opens detail, play key '
      'plays, menu key opens the quick menu', (tester) async {
    useTvScreen(tester);
    final h = await pumpHome(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-card-1-0_site');

    // 第一张再按左：原地回弹，焦点不动
    await press(tester, LogicalKeyboardKey.arrowLeft);
    expect(focusLabel, 'home-card-1-0_site');
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, 'home-card-1-2_site');

    // 菜单键：快捷菜单
    await press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('加入收藏'), findsOneWidget);
    expect(find.text('播放'), findsWidgets);
    expect(find.text('从继续观看中移除'), findsNothing);
    await press(tester, LogicalKeyboardKey.escape);
    expect(find.text('加入收藏'), findsNothing);
    expect(focusLabel, 'home-card-1-2_site');

    // OK：详情
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.path, '/detail');
    expect((h.visits.last.$2! as Map)['videoId'], '1-2');
    await press(tester, LogicalKeyboardKey.escape);
    expect(h.path, '/');
    expect(focusLabel, 'home-card-1-2_site');

    // 播放键：直接播放焦点所在的片子
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, 'home-card-1-3_site');
    await press(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(h.path, '/player');
    expect((h.visits.last.$2! as Map)['videoId'], '1-3');
    expect((h.visits.last.$2! as Map)['initialEpisodeIndex'], 0);
    await press(tester, LogicalKeyboardKey.escape);
    expect(h.path, '/');

    // 主推区的按钮作用于当前展示的片子：「详情」、焦点在按钮上按播放键
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, 'home-play');
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, 'home-info');
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.path, '/detail');
    expect((h.visits.last.$2! as Map)['videoId'], '1-3');
    await press(tester, LogicalKeyboardKey.escape);
    expect(focusLabel, 'home-info');
    await press(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(h.path, '/player');
    expect((h.visits.last.$2! as Map)['videoId'], '1-3');
  });

  testWidgets('removing the last continue-watching title collapses the row', (
    tester,
  ) async {
    useTvScreen(tester);
    final h = await pumpHome(
      tester,
      histories: [homeHistory('1-0', '寂静群山'), homeHistory('2-1', '星海来信 2')],
    );
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-card-1-0_site');

    // 移除第一部：卡片收起，焦点落到右边那张
    await press(tester, LogicalKeyboardKey.contextMenu);
    await tester.tap(find.text('从继续观看中移除'));
    await settle(tester);
    expect(h.history.deleted, [WatchHistory.keyFor('1-0', 'site')]);
    expect(focusLabel, 'home-card-2-1_site');
    expect(find.text('1 部'), findsOneWidget);

    // 移除最后一部：整行收起，焦点去下一行，下一行对齐到 664
    await press(tester, LogicalKeyboardKey.contextMenu);
    await tester.tap(find.text('从继续观看中移除'));
    await settle(tester);
    expect(h.history.deleted, [
      WatchHistory.keyFor('1-0', 'site'),
      WatchHistory.keyFor('2-1', 'site'),
    ]);
    expect(find.text('继续观看'), findsNothing);
    expect(focusLabel, startsWith('home-card-1-'));
    expect(rowTop(tester, '电影'), closeTo(664, 1));

    // 上：直接回主推区（没有继续观看这一行了）
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, 'home-play');
    expect(find.text('播放'), findsOneWidget);
  });

  testWidgets('continue watching: OK resumes playback, menu offers details', (
    tester,
  ) async {
    useTvScreen(tester);
    final h = await pumpHome(tester, histories: [homeHistory('1-0', '寂静群山')]);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-card-1-0_site');
    await press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('继续播放'), findsWidgets);
    expect(find.text('查看详情'), findsOneWidget);
    await tester.tap(find.text('查看详情'));
    await settle(tester);
    expect(h.path, '/detail');
    final args = h.visits.last.$2! as Map;
    expect(args['videoId'], '1-0');
    // 详情页按最新集名匹配；卡片上的旧下标和时间不能覆盖匹配结果。
    expect(args['initialGroupIndex'], isNull);
    expect(args['initialEpisodeIndex'], isNull);
    expect(args['initialPositionMs'], isNull);
  });

  for (final mobile in [false, true]) {
    testWidgets('${mobile ? '触屏' : '电视'}：历史晚于推荐到达，继续观看行和主推自动刷新', (
      tester,
    ) async {
      useTvScreen(tester, size: mobile ? const Size(390, 844) : sbTvSize);
      final ready = Completer<void>();
      await pumpHome(
        tester,
        mobile: mobile,
        histories: [homeHistory('later', '迟到的观看记录')],
        historyReady: ready.future,
      );
      expect(find.text('播放'), findsOneWidget);
      expect(find.text('1 部'), findsNothing);

      ready.complete();
      await settle(tester);
      expect(find.text('继续播放'), findsOneWidget);
      expect(find.text('1 部'), findsOneWidget);
      expect(find.text('迟到的观看记录'), findsWidgets);
    });
  }

  testWidgets('电视：从继续观看打开播放器，返回后卡片和当前主推一起更新进度', (tester) async {
    useTvScreen(tester);
    final h = await pumpHome(tester, histories: [homeHistory('1-0', '寂静群山')]);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
    );
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.path, '/player');

    h.history.items[0] = homeHistory('1-0', '寂静群山', minutes: 5);
    container.invalidate(watchHistoryProvider);
    await press(tester, LogicalKeyboardKey.escape);
    expect(h.path, '/');
    expect(focusLabel, 'home-card-1-0_site');
    expect(find.text('第 6 集  剩 5 分钟'), findsNWidgets(2));
    expect(find.text('第 6 集  剩 21 分钟'), findsNothing);

    // 再看完最后一部：继续观看行消失，遥控器仍有可用的焦点。
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.path, '/player');
    h.history.items[0] = homeHistory('1-0', '寂静群山', minutes: 0);
    container.invalidate(watchHistoryProvider);
    await press(tester, LogicalKeyboardKey.escape);
    expect(h.path, '/');
    expect(find.text('1 部'), findsNothing);
    expect(focusLabel, startsWith('home-'));
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, anyOf('home-info', 'home-card-1-1_site'));
  });

  testWidgets('电视：返回时最近播放的片子移到行首，焦点跟着片子而非旧序号', (tester) async {
    useTvScreen(tester);
    final h = await pumpHome(
      tester,
      histories: [homeHistory('1-0', '寂静群山'), homeHistory('2-1', '星海来信 2')],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
    );
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.path, '/player');
    final resumed = h.history.items.removeLast();
    h.history.items.insert(0, resumed);
    container.invalidate(watchHistoryProvider);
    await press(tester, LogicalKeyboardKey.escape);
    expect(focusLabel, 'home-card-2-1_site');
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, 'home-card-1-0_site');
  });

  testWidgets('no source: guide to source management', (tester) async {
    useTvScreen(tester);
    final h = await pumpHome(tester, sites: const []);
    expect(find.text('还没有启用的片源'), findsOneWidget);
    expect(focusLabel, 'home-add-source');
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.path, '/source');
  });

  testWidgets('a failing row only affects itself and can be retried', (
    tester,
  ) async {
    useTvScreen(tester);
    final h = await pumpHome(
      tester,
      load: (id, attempt) {
        if (id == '2' && attempt == 1) {
          throw TimeoutException('超时');
        }
        return VideoListResult(
          items: [for (var i = 0; i < 4; i++) homeVideo(id, i)],
          total: 4,
          pageCount: 1,
        );
      },
    );
    expect(find.text('这一行没有加载出来'), findsOneWidget);
    expect(find.text('寂静群山 3'), findsWidgets);

    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-retry-cat:site:2');
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.loads['2'], 2);
    expect(find.text('这一行没有加载出来'), findsNothing);
    expect(focusLabel, 'home-card-2-0_site');

    // 再往下是下一行
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, startsWith('home-card-3-'));
  });

  testWidgets('empty rows are hidden and 查看全部 opens the library', (
    tester,
  ) async {
    useTvScreen(tester);
    final h = await pumpHome(
      tester,
      perRow: 2,
      load: (id, _) => VideoListResult(
        items: id == '2' ? const [] : [homeVideo(id, 0), homeVideo(id, 1)],
        total: 2,
        pageCount: 1,
      ),
    );
    expect(find.text('连续剧'), findsNothing);

    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, startsWith('home-card-3-'));
    await press(tester, LogicalKeyboardKey.arrowRight);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, 'home-more-cat:site:3');
    await press(tester, LogicalKeyboardKey.enter);
    expect(h.path, '/library');
    final extra = h.visits.last.$2! as Map;
    expect((extra['category'] as Category).id, '3');
    expect((extra['site'] as Site).key, 'site');
  });

  VideoListResult row(String id) => VideoListResult(
    items: [homeVideo(id, 0), homeVideo(id, 1)],
    total: 2,
    pageCount: 1,
  );

  Future<void> remote(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    // 慢分类的骨架屏持续播放动画，不能等 pumpAndSettle。
    await pumpFrames(tester);
  }

  testWidgets('电视：大量慢分类按顺序等待，连按下只移动一次，跳过确认空行', (tester) async {
    useTvScreen(tester);
    final pending = <String, Completer<VideoListResult>>{};
    final h = await pumpHome(
      tester,
      loading: true,
      categories: [for (var i = 1; i <= 48; i++) homeCategory('$i', '分类$i')],
      load: (id, _) => id == '1'
          ? row(id)
          : (pending[id] = Completer<VideoListResult>()).future,
    );
    await remote(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-card-1-0_site');
    for (var n = 0; n < 3; n++) {
      await remote(tester, LogicalKeyboardKey.arrowDown);
      expect(focusLabel, 'home-card-1-0_site');
    }
    pending['4']!.complete(row('4'));
    pending['3']!.complete(row('3'));
    await pumpFrames(tester);
    expect(focusLabel, 'home-card-1-0_site');
    expect(h.loads.keys, ['1', '2', '3', '4']);

    pending['2']!.complete(
      const VideoListResult(items: [], total: 0, pageCount: 1),
    );
    await pumpFrames(tester);
    expect(focusLabel, 'home-card-3-0_site');
    expect(rowTop(tester, '分类3'), closeTo(664, 1));
    expect(h.loads.keys, ['1', '2', '3', '4', '5', '6']);
    await remote(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-card-4-0_site');
    await remote(tester, LogicalKeyboardKey.arrowDown);
    pending['5']!.complete(row('5'));
    await pumpFrames(tester);
    expect(focusLabel, 'home-card-5-0_site');
    expect(h.loads.length, 8);
  });

  testWidgets('电视：等待下一行时横移或返回会取消下移，迟到的数据不抢焦点', (tester) async {
    useTvScreen(tester);
    final second = Completer<VideoListResult>();
    final third = Completer<VideoListResult>();
    await pumpHome(
      tester,
      loading: true,
      load: (id, _) => switch (id) {
        '1' => row(id),
        '2' => second.future,
        _ => third.future,
      },
    );
    await remote(tester, LogicalKeyboardKey.arrowDown);
    await remote(tester, LogicalKeyboardKey.arrowDown);
    await remote(tester, LogicalKeyboardKey.arrowRight);
    second.complete(row('2'));
    await pumpFrames(tester);
    expect(focusLabel, 'home-card-1-1_site');

    await remote(tester, LogicalKeyboardKey.arrowDown);
    await remote(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, startsWith('home-card-2-'));
    await remote(tester, LogicalKeyboardKey.gameButtonB);
    expect(focusLabel, 'nav-home');
    third.complete(row('3'));
    await pumpFrames(tester);
    expect(focusLabel, 'nav-home');
    await remote(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-play');
  });

  for (final history in [false, true]) {
    testWidgets('电视：${history ? '只有续看' : '无主推'}时从片源入口按下，数据到达后进入首个分类', (
      tester,
    ) async {
      useTvScreen(tester);
      final first = Completer<VideoListResult>();
      final rest = Completer<VideoListResult>();
      final h = await pumpHome(
        tester,
        loading: true,
        banner: const [],
        histories: [if (history) homeHistory('local', '本地续看')],
        categories: [for (var i = 1; i <= 48; i++) homeCategory('$i', '分类$i')],
        load: (id, _) => id == '1' ? first.future : rest.future,
      );
      final initialLoads = Map.of(h.loads);
      expect(initialLoads.length, lessThanOrEqualTo(4));
      if (history) {
        await remote(tester, LogicalKeyboardKey.arrowDown);
        expect(focusLabel, 'home-card-local_site');
      } else {
        await remote(tester, LogicalKeyboardKey.arrowUp);
      }
      await remote(tester, LogicalKeyboardKey.arrowDown);
      expect(focusLabel, 'home-source-picker');
      await remote(tester, LogicalKeyboardKey.arrowDown);
      expect(focusLabel, 'home-source-picker');
      expect(h.loads, initialLoads);
      first.complete(row('1'));
      await pumpFrames(tester);
      expect(focusLabel, 'home-card-1-0_site');
      expect(h.loads.length, 4);
    });
  }

  testWidgets('电视：在片源行换到大量分类的新站点时只加载首屏附近', (tester) async {
    useTvScreen(tester);
    final sites = [homeSite];
    final cats = [for (var i = 1; i <= 6; i++) homeCategory('$i', '分类$i')];
    final slow = Completer<VideoListResult>();
    final h = await pumpHome(
      tester,
      sites: sites,
      categories: cats,
      load: (id, _) => id.startsWith('b') && id != 'b1' ? slow.future : row(id),
    );
    for (var i = 0; i < 7; i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focusLabel, 'home-source-picker');
    final container = ProviderScope.containerOf(
      tester.element(find.byType(HomeScreen)),
    );
    sites[0] = homeSite2;
    cats
      ..clear()
      ..addAll([
        for (var i = 1; i <= 48; i++)
          Category(
            id: 'b$i',
            name: '新分类$i',
            siteKey: homeSite2.key,
            type: CategoryType.dynamic,
          ),
      ]);
    container.invalidate(homeSitesProvider);
    container.invalidate(categoriesProvider);
    await pumpFrames(tester);
    expect(h.loads.keys.where((id) => id.startsWith('b')), [
      'b1',
      'b2',
      'b3',
      'b4',
    ]);
    expect(focusLabel, 'home-source-picker');
    await remote(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, startsWith('home-card-b1-'));
  });

  testWidgets('back key: rows return to the top and focus goes to the nav; '
      'down lands on 播放', (tester) async {
    useTvScreen(tester);
    final h = await pumpHome(tester);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(rowTop(tester, '连续剧'), closeTo(664, 1));

    await press(tester, LogicalKeyboardKey.escape);
    expect(h.path, '/');
    expect(focusLabel, startsWith('nav-'));
    expect(rowTop(tester, '电影'), closeTo(664, 1));
    expect(find.text('播放'), findsOneWidget);

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-play');

    // 再按两次返回：回到导航 → 提示再按一次退出
    await press(tester, LogicalKeyboardKey.escape);
    expect(focusLabel, startsWith('nav-'));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump(const Duration(milliseconds: 100));
    expect(SbToast.current.value?.message, contains('再按一次返回键退出'));
    await tester.pumpAndSettle(const Duration(seconds: 4));
  });

  testWidgets('导航上按下键回到上次停留的主推按钮', (tester) async {
    useTvScreen(tester);
    await pumpHome(tester);
    expect(focusLabel, 'home-play');
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focusLabel, 'home-info');
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, startsWith('nav-'));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-info');
  });

  testWidgets('mouse wheel steps one row per notch; horizontal wheel scrolls '
      'the row under the pointer', (tester) async {
    useTvScreen(tester);
    await pumpHome(tester, perRow: 12);
    var t = const Duration(seconds: 10);
    Future<void> wheel(
      Offset delta, {
      Offset at = const Offset(700, 900),
    }) async {
      t += const Duration(milliseconds: 400);
      tester.binding.handlePointerEvent(
        PointerScrollEvent(position: at, scrollDelta: delta, timeStamp: t),
      );
      await settle(tester);
    }

    // 主推区上滚：已经在顶部，不动
    await wheel(const Offset(0, -100));
    expect(focusLabel, 'home-play');

    await wheel(const Offset(0, 100));
    expect(focusLabel, startsWith('home-card-1-'));
    await wheel(const Offset(0, 100));
    expect(focusLabel, startsWith('home-card-2-'));
    expect(rowTop(tester, '连续剧'), closeTo(664, 1));

    // 碰一下（很小的量）不翻
    await wheel(const Offset(0, 3));
    expect(focusLabel, startsWith('home-card-2-'));

    // 横向滚：这一行连续滚动，停下后焦点落在鼠标下的卡片
    final card = find.byWidgetPredicate(
      (w) => w is SbPosterCard && w.debugLabel == 'home-card-2-0_site',
    );
    final before = tester.getTopLeft(card).dx;
    await wheel(const Offset(600, 0));
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();
    // 第一张滚出去了（或者至少往左移了一大段）
    expect(
      card.evaluate().isEmpty || tester.getTopLeft(card).dx < before - 300,
      isTrue,
    );
    final idx = int.parse(
      RegExp(r'home-card-2-(\d+)_site').firstMatch(focusLabel!)!.group(1)!,
    );
    expect(idx, greaterThanOrEqualTo(3));

    await wheel(const Offset(0, -100));
    expect(focusLabel, startsWith('home-card-1-'));
    await wheel(const Offset(0, -100));
    expect(focusLabel, 'home-play');
  });

  testWidgets('phone: compact layout keeps the same components and scrolls', (
    tester,
  ) async {
    useTvScreen(tester, size: const Size(390, 844));
    await pumpHome(
      tester,
      mobile: true,
      histories: [homeHistory('1-0', '寂静群山')],
    );
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.text('继续观看'), findsWidgets);
    expect(find.text('电影'), findsOneWidget);
    // 竖屏手机：主推区用满屏宽，两个按钮平分一行，收藏贴着右边距
    Rect rectOf(String label) => tester.getRect(
      find.byWidgetPredicate(
        (w) =>
            (w is SbButton && w.debugLabel == label) ||
            (w is SbRoundButton && w.debugLabel == label),
      ),
    );
    final play = rectOf('home-play'), info = rectOf('home-info');
    final fav = rectOf('home-fav');
    expect(play.width, moreOrLessEquals(info.width, epsilon: 1));
    expect(390 - fav.right, moreOrLessEquals(play.left, epsilon: 1));
    // 背景图只是顶部一块横幅：主推按钮落在横幅底部，内容行接在横幅下面
    const screen = Size(390, 844);
    final scale = DesignCanvas.scaleFor(screen, mobile: true);
    final banner = StageBackdrop.bannerHeight(screen / scale)! * scale;
    expect(play.bottom, lessThanOrEqualTo(banner));
    expect(play.bottom, greaterThan(banner - 40));
    final shelf = tester.getRect(find.byType(HomeShelf).first);
    expect(shelf.top, greaterThanOrEqualTo(banner - 1));
    final list = find.descendant(
      of: find.byType(HomeScreen),
      matching: find.byType(Scrollable),
    );
    expect(list, findsWidgets);
    await tester.drag(find.text('电影'), const Offset(0, -400));
    await settle(tester);
    expect(find.text('纪录片'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('1024×768 横屏平板：手指纵拖换分类、横拖到行尾并点开查看全部', (tester) async {
    useTvScreen(tester, size: const Size(1024, 768));
    final h = await pumpHome(
      tester,
      mobile: true,
      perRow: 18,
      categories: [...homeCategories, homeCategory('4', '动画')],
    );
    final firstCard = find
        .byWidgetPredicate(
          (w) => w is SbPosterCard && w.debugLabel == 'home-card-4-0_site',
        )
        .hitTestable();
    expect(firstCard, findsNothing);
    for (var i = 0; i < 5 && firstCard.evaluate().isEmpty; i++) {
      await tester.dragFrom(const Offset(600, 650), const Offset(0, -350));
      await settle(tester);
    }
    expect(firstCard, findsOneWidget);

    final more = find
        .descendant(
          of: find.byWidgetPredicate((w) => w is HomeShelf && w.title == '动画'),
          matching: find.text('查看全部'),
        )
        .hitTestable();
    final y = tester.getCenter(firstCard).dy;
    expect(more, findsNothing);
    for (var i = 0; i < 6 && more.evaluate().isEmpty; i++) {
      await tester.dragFrom(Offset(900, y), const Offset(-550, 0));
      await settle(tester);
    }
    expect(more, findsOneWidget);
    await tester.tap(more);
    await settle(tester);
    expect(h.path, '/library');
    final extra = h.visits.last.$2! as Map;
    expect((extra['category'] as Category).id, '4');
    expect((extra['site'] as Site).key, 'site');
  });

  testWidgets('从首页切到别的分区：首页淡出时不会占掉新分区的导航入口', (tester) async {
    final h = await pumpHome(tester);
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focusLabel, 'nav-home');
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(h.path, '/live');
    expect(focusLabel, 'nav-live');
    expect(find.byType(HomeScreen), findsNothing);

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'probe-entry');
  });

  testWidgets('导航停留切回首页：焦点一直在导航上，主推区晚构建也不抢', (tester) async {
    final h = await pumpHome(tester);
    await press(tester, LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(h.path, '/library');
    expect(focusLabel, 'nav-library');

    final seen = <String?>[];
    void listener() => seen.add(focusLabel);
    FocusManager.instance.addListener(listener);
    addTearDown(() => FocusManager.instance.removeListener(listener));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 401));
    // 慢设备：每帧 300ms，首页数据（异步）要过一两帧才到、主推区才构建
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 300));
    }
    await settle(tester);
    expect(h.path, '/');
    expect(focusLabel, 'nav-home');
    // 页面推入时不能把焦点短暂拿走（导航会收起再展开）
    expect(seen, ['nav-home']);

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-play');
  });

  testWidgets('启动时首页还在加载：按上键进导航，数据到了也不抢走焦点', (tester) async {
    final banner = Completer<List<VideoItem>>();
    final rows = Completer<VideoListResult>();
    await pumpHome(
      tester,
      bannerLoad: banner.future,
      load: (_, _) => rows.future,
      loading: true,
    );
    // 页面里还没有能拿焦点的东西：焦点停在页面的路由作用域上
    expect(FocusManager.instance.primaryFocus, isA<FocusScopeNode>());

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await pumpFrames(tester);
    expect(focusLabel, 'nav-home');

    banner.complete([homeVideo('1', 0)]);
    rows.complete(
      VideoListResult(
        items: [for (var i = 0; i < 6; i++) homeVideo('1', i)],
        total: 6,
        pageCount: 1,
      ),
    );
    await settle(tester);
    expect(focusLabel, 'nav-home');

    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focusLabel, 'home-play');
  });

  testWidgets('启动时首页还在加载、没按键：数据到了焦点落在「播放」', (tester) async {
    final banner = Completer<List<VideoItem>>();
    await pumpHome(tester, bannerLoad: banner.future);
    banner.complete([homeVideo('1', 0)]);
    await settle(tester);
    expect(focusLabel, 'home-play');
  });
}
