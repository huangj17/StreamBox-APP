import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/magnet/magnet_index_api.dart';
import 'package:streambox/data/magnet/magnet_models.dart';
import 'package:streambox/data/magnet/magnet_providers.dart';
import 'package:streambox/data/magnet/magnet_query.dart';
import 'package:streambox/data/magnet/magnet_settings.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/favorite_item.dart';
import 'package:streambox/data/models/playback_resume.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/features/detail/detail_screen.dart';
import 'package:streambox/features/detail/providers/cross_site_provider.dart';
import 'package:streambox/features/detail/providers/detail_provider.dart';
import 'package:streambox/features/detail/providers/similar_provider.dart';
import 'package:streambox/features/detail/widgets/detail_widgets.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/magnet/magnet_detail_rows.dart';
import 'package:streambox/features/shared/title_page.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/glass.dart';
import 'package:streambox/ui/overlays.dart';
import 'package:streambox/ui/root.dart';

import 'support/sb_harness.dart';

const site = Site(key: 's', name: '测试站', type: 3, api: 'https://s.example/api');

/// [lines] 条线路，每条 [count] 集；[playable] 为 false 时剧集没有播放地址（片源下架）
CmsVideoDetail series({int count = 120, int lines = 1, bool playable = true}) {
  String line(int l) => List.generate(count, (i) {
    final name = '第${(i + 1).toString().padLeft(2, '0')}集';
    return playable ? '$name\$https://1.1.1.1/$l/$i.m3u8' : name;
  }).join('#');
  return CmsVideoDetail(
    vodId: 'v1',
    vodName: '北境来客',
    vodPic: '',
    vodContent: '边境小镇来了一位不肯说出名字的旅人。',
    vodPlayFrom: List.generate(lines, (l) => 'line$l').join(r'$$$'),
    vodPlayUrl: List.generate(lines, line).join(r'$$$'),
    vodYear: '2025',
    vodClass: '剧情,悬疑',
    vodArea: '大陆',
    vodRemarks: '全$count集',
    vodDirector: '陈思远',
    vodActor: '王一鸣, 林晓',
    vodDoubanScore: '8.6',
    mediaType: '国产剧',
  );
}

WatchHistory watched(String name, int index, int position) => WatchHistory(
  videoId: 'v1',
  siteKey: 's',
  title: '北境来客',
  cover: '',
  episodeName: name,
  episodeIndex: index,
  positionMs: position,
  durationMs: 2700000,
  updatedAt: DateTime.utc(2026, 11, 1),
);

class FakeFavorites extends FavoriteStorage {
  final keys = <String>{};
  @override
  bool isFavorited(String videoId, String siteKey) =>
      keys.contains('${videoId}_$siteKey');
  @override
  Future<void> add(FavoriteItem item) async => keys.add(item.storageKey);
  @override
  Future<void> remove(String storageKey) async => keys.remove(storageKey);
}

class _History extends HistoryStorage {
  final List<WatchHistory> items;
  _History([this.items = const []]);
  @override
  List<WatchHistory> getAllUnfiltered() => List.of(items);
}

String? focus() => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 350));
  await tester.pump(const Duration(milliseconds: 16));
}

Future<void> key(WidgetTester tester, LogicalKeyboardKey k, {int n = 1}) async {
  for (var i = 0; i < n; i++) {
    await tester.sendKeyEvent(k);
    await settle(tester);
  }
}

class DetailPage {
  DetailPage(this.router, this.favorites);
  final GoRouter router;
  final FakeFavorites favorites;
  Map<String, dynamic>? played;
  MagnetPlayRequest? magnet;
}

/// 首页 → 详情页（返回键回到首页），详情页推 /player 时记下参数
Future<DetailPage> pumpPage(
  WidgetTester tester, {
  CmsVideoDetail? vod,
  List<WatchHistory> history = const [],
  List<VideoItem> similar = const [],
  List<Override> extra = const [],
}) async {
  useTvScreen(tester);
  late final DetailPage page;
  final router = GoRouter(
    initialLocation: '/detail',
    routes: [
      GoRoute(
        path: '/',
        builder: (_, _) => const Scaffold(body: Text('首页')),
        routes: [
          GoRoute(
            path: 'detail',
            builder: (_, _) =>
                DetailScreen(site: site, videoId: 'v1', preloadedDetail: vod),
          ),
        ],
      ),
      GoRoute(
        path: '/player',
        builder: (_, state) {
          page.played = state.extra as Map<String, dynamic>;
          return const Scaffold(body: Text('播放页'));
        },
      ),
      GoRoute(
        path: '/magnet-player',
        builder: (_, state) {
          page.magnet = state.extra as MagnetPlayRequest;
          return const Scaffold(body: Text('磁力播放页'));
        },
      ),
    ],
  );
  addTearDown(router.dispose);
  page = DetailPage(router, FakeFavorites());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...sbTestOverrides(),
        favoriteStorageProvider.overrideWithValue(page.favorites),
        historyStorageProvider.overrideWithValue(_History(history)),
        sitesProvider.overrideWith((ref) => [site]),
        similarTitlesProvider.overrideWith((ref, _) async => similar),
        ...extra,
      ],
      child: sbTestApp(router: router),
    ),
  );
  await settle(tester);
  await tester.pump(const Duration(seconds: 1));
  return page;
}

/// 主推区：播放 → 右 →（从头播放）→ 收藏 → 片源
Future<void> toSource(WidgetTester tester) async {
  expect(focus(), 'detail-play');
  for (var i = 0; i < 3 && focus() != 'detail-source-switch'; i++) {
    await key(tester, LogicalKeyboardKey.arrowRight);
  }
  expect(focus(), 'detail-source-switch');
}

Finder focusable(String label) => find.byWidgetPredicate(
  (w) => w is Focus && w.focusNode?.debugLabel == label,
);

List<VideoItem> titles(int n) => [
  for (var i = 0; i < n; i++)
    VideoItem(
      id: 'sim$i',
      title: '相似$i',
      cover: '',
      siteKey: 's',
      year: '2024',
    ),
];

void main() {
  testWidgets('有历史：默认焦点「继续观看」，播放键续播，从头播放从 0 开始', (tester) async {
    final page = await pumpPage(
      tester,
      vod: series(),
      history: [watched('第36集', 35, 1260000)],
    );
    expect(focus(), 'detail-play');
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.textContaining('第36集  剩 24 分钟'), findsOneWidget);
    // 当前集所在的 31–60 段已经建好，第 36 集带着进度
    expect(focusable('episode-0-35'), findsOneWidget);
    expect(focusable('episode-0-0'), findsNothing);

    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(page.played!['initialEpisodeIndex'], 35);
    expect(page.played!['initialPositionMs'], 1260000);
    page.router.pop();
    await settle(tester);
    expect(focus(), 'detail-play');

    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'detail-restart');
    await key(tester, LogicalKeyboardKey.select);
    expect(page.played!['initialEpisodeIndex'], 35);
    expect(page.played!['initialPositionMs'], 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('无历史：默认焦点「播放」，没有从头播放，从第 1 集开始', (tester) async {
    final page = await pumpPage(tester, vod: series());
    expect(focus(), 'detail-play');
    expect(find.text('播放'), findsOneWidget);
    expect(find.text('从头播放'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'detail-favorite');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.select);
    expect(page.played!['initialGroupIndex'], 0);
    expect(page.played!['initialEpisodeIndex'], 0);
    expect(page.played!['initialPositionMs'], 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('选集：从主推区按下进入当前段和当前集，段间切换后进入新段第一集，播放键播放焦点所在集', (tester) async {
    final page = await pumpPage(
      tester,
      vod: series(),
      history: [watched('第36集', 35, 1260000)],
    );
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-range-1');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'episode-0-35');
    // 选集卡片里没有序号：集名就是卡片上的字
    expect(find.text('第36集'), findsOneWidget);
    expect(find.text('36'), findsNothing);

    // 选集横排：往左走到这一段的第一集，按上回到选中的分段，再上回到播放按钮
    await key(tester, LogicalKeyboardKey.arrowLeft, n: 5);
    expect(focus(), 'episode-0-30');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'detail-range-1');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'detail-play');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-range-1');
    // 回到选集时落在上次停留的那一集
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'episode-0-30');
    await key(tester, LogicalKeyboardKey.arrowUp);

    // 停在下一段上一会儿就切过去
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'detail-range-2');
    await tester.pump(const Duration(milliseconds: 600));
    await settle(tester);
    expect(find.text('第61集'), findsOneWidget);
    expect(find.text('第36集'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'episode-0-60');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'episode-0-61');

    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(page.played!['initialEpisodeIndex'], 61);
    expect(page.played!['initialPositionMs'], 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('相似内容是最下面一行：从选集按下进入，按上回到上次停留的那一集', (tester) async {
    await pumpPage(
      tester,
      vod: series(),
      history: [watched('第36集', 35, 1260000)],
      similar: titles(3),
    );
    expect(find.text('相似内容'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
    expect(focus(), 'episode-0-35');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'episode-0-36');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-similar-0');
    await key(tester, LogicalKeyboardKey.arrowRight, n: 2);
    expect(focus(), 'detail-similar-2');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'episode-0-36');

    // 再次进入时回到上次停留的卡片；一路往上回到播放按钮，页面回到顶部
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-similar-2');
    await key(tester, LogicalKeyboardKey.arrowUp, n: 3);
    expect(focus(), 'detail-play');
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('北境来客').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('没有相似内容时不显示这一行，选集是最下面一行', (tester) async {
    await pumpPage(tester, vod: series());
    expect(find.text('相似内容'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
    expect(focus(), 'episode-0-0');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'episode-0-0');
    await tester.pump(const Duration(seconds: 4));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('电影只有一集：不显示选集', (tester) async {
    await pumpPage(tester, vod: series(count: 1), similar: titles(2));
    expect(find.text('选集'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-similar-0');
    await tester.pump(const Duration(seconds: 4));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('线路面板：返回键先关面板，换线路后提示；再按返回离开详情页', (tester) async {
    await pumpPage(tester, vod: series(count: 12, lines: 2));
    expect(find.text('测试站 · 线路 1'), findsOneWidget);
    await toSource(tester);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('切换线路'), findsOneWidget);
    expect(focus(), 'detail-line-0');

    await key(tester, LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text('切换线路'), findsNothing);
    expect(find.text('北境来客'), findsWidgets);
    expect(focus(), 'detail-source-switch');

    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-line-1');
    await key(tester, LogicalKeyboardKey.select);
    await settle(tester);
    expect(find.text('已切换到 线路 2'), findsOneWidget);
    expect(find.text('测试站 · 线路 2'), findsOneWidget);
    expect(focus(), 'detail-source-switch');

    await key(tester, LogicalKeyboardKey.escape);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('首页'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('从播放器回来：选集落点换成正在看的那一集，焦点在选集上时跟过去', (tester) async {
    final page = await pumpPage(
      tester,
      vod: series(),
      history: [watched('第36集', 35, 1260000)],
    );
    await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
    expect(focus(), 'episode-0-35');
    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(page.played!['initialEpisodeIndex'], 35);
    // 在播放器里一直播到了另一段的第 62 集
    page.router.pop(
      const PlaybackResume(
        episodeName: '第62集',
        groupIndex: 0,
        episodeIndex: 61,
        positionMs: 30000,
      ),
    );
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('61–90'), findsOneWidget);
    expect(focusable('episode-0-61'), findsOneWidget);
    expect(focus(), 'episode-0-61');
    expect(find.text('第62集').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('从播放器回来：之前停过的选集不再是落点，从上面按下键落在正在看的那一集', (tester) async {
    final page = await pumpPage(
      tester,
      vod: series(),
      history: [watched('第36集', 35, 1260000)],
    );
    await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
    expect(focus(), 'episode-0-35');
    await key(tester, LogicalKeyboardKey.arrowUp, n: 2);
    expect(focus(), 'detail-play');
    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(page.played!['initialEpisodeIndex'], 35);
    page.router.pop(
      const PlaybackResume(
        episodeName: '第37集',
        groupIndex: 0,
        episodeIndex: 36,
        positionMs: 30000,
      ),
    );
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(focus(), 'detail-play');
    // 播放按钮 → 分段 → 选集
    await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
    expect(focus(), 'episode-0-36');
    expect(find.text('正在看 · 看到 0:30'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('单站详情：片源行打开「切换片源」才去别的站点找，选中后按集名定位到正在看的那一集', (tester) async {
    final api = _CrossApi();
    final page = await pumpPage(
      tester,
      vod: series(count: 12),
      history: [watched('第05集', 4, 60000)],
      extra: [
        cmsApiProvider.overrideWithValue(api),
        crossSiteSearchSitesProvider.overrideWith((ref) => [site, otherSite]),
        crossSiteSitesProvider.overrideWith((ref) => [site, otherSite]),
        crossSiteHealthProvider.overrideWith((ref) => const {}),
      ],
    );
    expect(api.searches, isEmpty, reason: '进详情页时不搜');
    await toSource(tester);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('切换片源'), findsOneWidget);
    expect(api.searches, ['片源乙'], reason: '只搜别的站点');
    expect(focus(), 'detail-source-s:v1');
    expect(find.text('12 集可播放'), findsOneWidget);
    expect(find.text('还没检测，按 OK 加载'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-source-o:v2');
    await key(tester, LogicalKeyboardKey.select);
    await settle(tester);
    expect(find.text('切换片源'), findsNothing);
    expect(find.text('已切换到 片源乙'), findsOneWidget);
    expect(find.text('片源乙'), findsOneWidget, reason: '片源行换成新站点');
    expect(focus(), 'detail-source-switch');

    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect((page.played!['site'] as Site).key, 'o');
    expect(page.played!['initialEpisodeIndex'], 2, reason: '按集名找到第05集');
    expect(page.played!['initialPositionMs'], 60000);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    // 换站点时预热新站点播放地址的 DNS（2 秒超时）
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('单站详情：别的站点没有正在看的那一集时不换，保留当前片源', (tester) async {
    final api = _CrossApi(episodes: const ['第01集', '第02集']);
    await pumpPage(
      tester,
      vod: series(count: 12),
      history: [watched('第05集', 4, 60000)],
      extra: [
        cmsApiProvider.overrideWithValue(api),
        crossSiteSearchSitesProvider.overrideWith((ref) => [otherSite]),
        crossSiteSitesProvider.overrideWith((ref) => [site, otherSite]),
        crossSiteHealthProvider.overrideWith((ref) => const {}),
      ],
    );
    await toSource(tester);
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    await settle(tester);
    expect(find.textContaining('没有可匹配的「第05集」'), findsOneWidget);
    expect(find.text('测试站'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('单站详情：列表缺年份、详情为同名重拍版时保留原进度和面板焦点', (tester) async {
    final api = _CrossApi(listYear: null, detailYear: '2024');
    final page = await pumpPage(
      tester,
      vod: series(count: 12),
      history: [watched('第05集', 4, 60000)],
      extra: [
        cmsApiProvider.overrideWithValue(api),
        crossSiteSearchSitesProvider.overrideWith((ref) => [otherSite]),
        crossSiteSitesProvider.overrideWith((ref) => [site, otherSite]),
      ],
    );
    await toSource(tester);
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.textContaining('与原作不匹配'), findsOneWidget);
    expect(focus(), 'detail-source-o:v2');
    await key(tester, LogicalKeyboardKey.gameButtonB);
    expect(focus(), 'detail-source-switch');
    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(page.played!['videoId'], 'v1');
    expect(page.played!['initialPositionMs'], 60000);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('收藏：按下切换图标和文字，并提示加入 / 移除', (tester) async {
    final page = await pumpPage(tester, vod: series(count: 12));
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'detail-favorite');
    expect(find.byIcon(Icons.favorite_border_rounded), findsOneWidget);

    await key(tester, LogicalKeyboardKey.select);
    await settle(tester);
    expect(page.favorites.keys, contains('v1_s'));
    expect(find.text('已收藏'), findsOneWidget);
    expect(find.text('已加入收藏'), findsOneWidget);
    expect(
      find.descendant(
        of: focusable('detail-favorite'),
        matching: find.byIcon(Icons.favorite_rounded),
      ),
      findsOneWidget,
    );

    await tester.pump(const Duration(seconds: 4));
    await key(tester, LogicalKeyboardKey.select);
    await settle(tester);
    expect(page.favorites.keys, isEmpty);
    expect(find.text('已从收藏移除'), findsOneWidget);
    expect(find.text('收藏'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('菜单键打开页面菜单，返回键关上后焦点回到原处', (tester) async {
    final page = await pumpPage(
      tester,
      vod: series(count: 12, lines: 2),
      history: [watched('第05集', 4, 60000)],
    );
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(focus(), 'menu-play');
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.text('切换线路'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    await settle(tester);
    expect(focus(), 'detail-play');

    await key(tester, LogicalKeyboardKey.contextMenu);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'menu-restart');
    await key(tester, LogicalKeyboardKey.select);
    await settle(tester);
    expect(page.played!['initialEpisodeIndex'], 4);
    expect(page.played!['initialPositionMs'], 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('片源下架：没有可播放的剧集时给出提示，按播放不崩溃', (tester) async {
    final page = await pumpPage(tester, vod: series(count: 6, playable: false));
    expect(find.text('这个片源暂时没有可播放的剧集'), findsOneWidget);
    expect(find.text('暂无可播放的剧集'), findsWidgets);
    await key(tester, LogicalKeyboardKey.select);
    expect(page.played, isNull);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('加载中显示骨架，失败显示错误页，重试重新请求', (tester) async {
    var calls = 0;
    await pumpPage(
      tester,
      extra: [
        videoDetailProvider.overrideWith((ref, _) async {
          calls++;
          await Future<void>.delayed(const Duration(milliseconds: 100));
          throw Exception('连接超时');
        }),
      ],
    );
    expect(find.text('详情加载失败'), findsOneWidget);
    expect(focus(), 'detail-error-retry');
    expect(calls, 1);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump();
    // 重试时先回到骨架
    expect(find.text('详情加载失败'), findsNothing);
    expect(find.byType(DetailSkeleton), findsOneWidget);
    await tester.pump(const Duration(milliseconds: 200));
    await settle(tester);
    expect(calls, 2);
    expect(find.text('详情加载失败'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('片源里找不到这部片子时提示并可以返回', (tester) async {
    await pumpPage(
      tester,
      extra: [videoDetailProvider.overrideWith((ref, _) async => null)],
    );
    expect(find.text('这个片源里找不到这部片子'), findsOneWidget);
    expect(focus(), 'detail-missing-back');
    await key(tester, LogicalKeyboardKey.select);
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('首页'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('电视：大字号、四个按钮时片源按钮缩短，不超出屏幕', (tester) async {
    useTvScreen(tester);
    final node = FocusNode(debugLabel: 'detail-source-switch');
    addTearDown(node.dispose);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => DetailScreen(
            site: const Site(
              key: 's',
              name: '一个名字特别特别长的资源站点',
              type: 3,
              api: 'https://s.example/api',
            ),
            videoId: 'v1',
            preloadedDetail: series(lines: 2),
            initialGroupIndex: 0,
            initialEpisodeIndex: 35,
            initialPositionMs: 1260000,
            sources: DetailSources(
              focusNode: node,
              status: '1234 ms · 13 个站点 · 27 个片源 · 还有一段很长的说明',
              open: (_) {},
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          favoriteStorageProvider.overrideWithValue(FakeFavorites()),
          historyStorageProvider.overrideWithValue(_History()),
          sitesProvider.overrideWith((ref) => [site]),
          similarTitlesProvider.overrideWith((ref, _) async => const []),
        ],
        child: MaterialApp.router(
          theme: AppTheme.dark,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(1.3)),
            child: SbRoot(startHint: false, mobile: false, child: child!),
          ),
        ),
      ),
    );
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    expect(find.text('从头播放'), findsOneWidget);
    final source = tester.getRect(
      find
          .descendant(
            of: find.byType(DetailSourceButton),
            matching: find.byType(Glass),
          )
          .first,
    );
    expect(source.right, lessThanOrEqualTo(tester.view.physicalSize.width));
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('手机：竖向滚动，选集卡片横排，点按播放', (tester) async {
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    Map<String, dynamic>? played;
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => DetailScreen(
            site: site,
            videoId: 'v1',
            preloadedDetail: series(count: 40),
          ),
        ),
        GoRoute(
          path: '/player',
          builder: (_, state) {
            played = state.extra as Map<String, dynamic>;
            return const Scaffold(body: Text('播放页'));
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(_phone(router, similar: titles(4)));
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);
    // 这一段的 30 集都建好了（横排里看不见的也在），下一段的还没有
    expect(find.text('第30集', skipOffstage: false), findsOneWidget);
    expect(find.text('第31集', skipOffstage: false), findsNothing);
    await tester.ensureVisible(find.text('第03集'));
    await tester.pump(const Duration(milliseconds: 400));
    await tester.tap(find.text('第03集'));
    await settle(tester);
    expect(played!['initialEpisodeIndex'], 2);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('手机：播放不预先点亮，返回按钮在状态栏下面，按钮放不下时换行', (tester) async {
    // 390×844 的手机，状态栏（含挖孔）47
    tester.view.physicalSize = const Size(1170, 2532);
    tester.view.devicePixelRatio = 3;
    tester.view.padding = const FakeViewPadding(top: 141);
    addTearDown(tester.view.reset);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => DetailScreen(
            site: site,
            videoId: 'v1',
            preloadedDetail: series(count: 3),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(_phone(router, similar: titles(4)));
    await settle(tester);
    await tester.pump(const Duration(seconds: 1));
    expect(tester.takeException(), isNull);

    expect(focus(), isNot('detail-play'));
    expect(
      tester.getRect(find.byType(TitleBackChip)).top,
      greaterThanOrEqualTo(47),
    );

    Rect glassOf(Finder button) => tester.getRect(
      find.descendant(of: button, matching: find.byType(Glass)).first,
    );
    final play = glassOf(
      find.byWidgetPredicate((w) => w is SbButton && w.primary),
    );
    final fav = glassOf(find.byType(DetailFavButton));
    final source = glassOf(find.byType(DetailSourceButton));
    // 播放和收藏一行，片源换到下一行；都在屏幕里
    expect(fav.top, moreOrLessEquals(play.top));
    expect(source.top, greaterThan(play.bottom));
    for (final r in [play, fav, source]) {
      expect(r.right, lessThanOrEqualTo(390));
    }

    // 接了键盘等用方向键时照样点亮；按下先到换了行的片源，再到选集
    FocusManager.instance.rootScope.descendants
        .firstWhere((n) => n.debugLabel == 'detail-play')
        .requestFocus();
    await tester.pump(const Duration(seconds: 1));
    expect(focus(), 'detail-play');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'detail-source-switch');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'episode-0-0');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  group('磁力', () {
    List<Override> magnet(_FakeIndex index) => [
      magnetSupportedProvider.overrideWithValue(true),
      magnetSettingsProvider.overrideWith(
        (_) => MagnetSettings.memory()..indexUrl = 'https://video.example',
      ),
      magnetIndexApiProvider.overrideWithValue(index),
    ];

    testWidgets('默认（不是电脑或没填索引服务器）不显示磁力分区', (tester) async {
      final index = _FakeIndex();
      await pumpPage(
        tester,
        vod: series(count: 5),
        extra: [magnetIndexApiProvider.overrideWithValue(index)],
      );
      expect(find.text('磁力'), findsNothing);
      expect(index.lookups, isEmpty);
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('选集下面是磁力分集：上下键 选集 → 磁力 → 相似内容，OK 进磁力播放器，长按选资源', (tester) async {
      final index = _FakeIndex()
        ..seasons = [
          _season(1, [1, 2, 3]),
        ];
      final page = await pumpPage(
        tester,
        vod: series(count: 5),
        similar: titles(2),
        extra: [
          ...magnet(index),
          magnetEngineAvailableProvider.overrideWithValue(true),
        ],
      );
      expect(index.lookups.single.params, {
        'title': '北境来客',
        'year': '2025',
        'type': 'TV',
      });
      expect(find.text('磁力'), findsOneWidget);
      expect(find.text('3 集有资源'), findsOneWidget);
      expect(find.text('1080P · 中字 · 2 个资源'), findsNWidgets(3));
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'episode-0-0');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'magnet-ep-1-1');
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'magnet-ep-1-2');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'detail-similar-0');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focus(), 'magnet-ep-1-2');

      await key(tester, LogicalKeyboardKey.select);
      await settle(tester);
      expect(find.text('磁力播放页'), findsOneWidget);
      expect(page.magnet!.media.id, 'm1');
      expect(page.magnet!.season, 1);
      expect(page.magnet!.episode, 2);
      expect(page.magnet!.episodes.map((e) => e.episode), [1, 2, 3]);
      expect(page.magnet!.preferred, isNull);
      expect(index.sources, isEmpty);
      await key(tester, LogicalKeyboardKey.escape);
      await settle(tester);
      expect(focus(), 'magnet-ep-1-2');

      await tester.longPress(find.text('第 2 集'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('第 2 集 · 选择资源'), findsOneWidget);
      expect(find.text('1080P · 某字幕组'), findsOneWidget);
      expect(find.text('HEVC 10bit · 1.4 GB · 做种 40 · 中字'), findsOneWidget);
      expect(index.sources.single, (season: 1, episode: 2));
      await key(tester, LogicalKeyboardKey.select);
      await settle(tester);
      expect(find.text('磁力播放页'), findsOneWidget);
      expect(page.magnet!.episode, 2);
      expect(page.magnet!.preferred?.title, isNotNull);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('多季时按片名里的季号选中那一季，换季后分集跟着换', (tester) async {
      final index = _FakeIndex()
        ..seasonHint = 2
        ..seasons = [
          _season(1, [1, 2]),
          _season(2, [1, 2, 3, 4]),
        ];
      await pumpPage(tester, vod: series(count: 5), extra: magnet(index));
      expect(find.text('第一季'), findsOneWidget);
      expect(find.text('第二季'), findsOneWidget);
      expect(focusable('magnet-ep-2-4'), findsOneWidget);
      expect(focusable('magnet-ep-1-1'), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
      expect(focus(), 'magnet-season-2-0');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'magnet-season-1-0');
      await key(tester, LogicalKeyboardKey.select);
      expect(focusable('magnet-ep-1-1'), findsOneWidget);
      expect(focusable('magnet-ep-2-4'), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'magnet-ep-1-1');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('索引正在搜索时轮询进度，有资源后显示分集', (tester) async {
      final index = _FakeIndex()
        ..searching = true
        ..seasons = [];
      await pumpPage(tester, vod: series(count: 5), extra: magnet(index));
      expect(find.text('索引正在全网搜索资源…'), findsOneWidget);
      index
        ..searching = false
        ..magnets = 6
        ..seasons = [
          _season(1, [1]),
        ];
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      expect(index.polls, 1);
      expect(find.text('1 集有资源'), findsOneWidget);
      expect(focusable('magnet-ep-1-1'), findsOneWidget);
      // 搜完了就不再轮询
      await tester.pump(const Duration(seconds: 10));
      expect(index.polls, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('TMDB 补录超时先显示查找中，3 秒后自动再查；电影只有一张正片卡', (tester) async {
      final index = _FakeIndex()
        ..remote = MagnetRemote.timeout
        ..movie = true;
      await pumpPage(tester, vod: series(count: 5), extra: magnet(index));
      expect(find.text('正在查找磁力资源…'), findsOneWidget);
      index.remote = null;
      await tester.pump(const Duration(seconds: 3));
      await settle(tester);
      expect(index.lookups, hasLength(2));
      expect(index.refreshed, isTrue);
      expect(find.text('3 个资源'), findsOneWidget);
      expect(find.text('正片'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
      expect(focus(), 'magnet-ep-movie');
      // 安装包里没有 rqbit：只提示，不进播放器
      await key(tester, LogicalKeyboardKey.select);
      expect(SbToast.current.value?.message, contains('rqbit'));
      expect(find.text('磁力播放页'), findsNothing);
      SbToast.current.value = null;
      await tester.longPress(find.text('正片'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('正片 · 选择资源'), findsOneWidget);
      expect(index.sources.single, (season: null, episode: null));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('没找到且 TMDB 限流时可以重新查找；索引出错时可以重试', (tester) async {
      final index = _FakeIndex()..remote = MagnetRemote.limited;
      await pumpPage(tester, vod: series(count: 5), extra: magnet(index));
      expect(find.text('索引里没有找到「北境来客」'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowDown, n: 2);
      expect(focus(), 'magnet-retry');
      index
        ..remote = null
        ..error = const MagnetIndexException('索引服务器繁忙，稍后再试', status: 429);
      await key(tester, LogicalKeyboardKey.select);
      expect(index.lookups, hasLength(2));
      expect(index.refreshed, isTrue);
      expect(find.text('磁力索引暂时不可用：索引服务器繁忙，稍后再试'), findsOneWidget);
      expect(find.text('重试'), findsOneWidget);
      index
        ..error = null
        ..seasons = [
          _season(1, [1]),
        ];
      await tester.tap(find.text('重试'));
      await settle(tester);
      expect(find.text('1 集有资源'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });
}

Widget _phone(GoRouter router, {List<VideoItem> similar = const []}) =>
    ProviderScope(
      overrides: [
        ...sbTestOverrides(),
        favoriteStorageProvider.overrideWithValue(FakeFavorites()),
        historyStorageProvider.overrideWithValue(_History()),
        sitesProvider.overrideWith((ref) => [site]),
        similarTitlesProvider.overrideWith((ref, _) async => similar),
      ],
      child: MaterialApp.router(
        theme: AppTheme.dark,
        routerConfig: router,
        builder: (context, child) =>
            SbRoot(startHint: false, mobile: true, child: child!),
      ),
    );

const otherSite = Site(
  key: 'o',
  name: '片源乙',
  type: 3,
  api: 'https://o.example/api',
);

/// 别的站点：搜得到同名影片，集数和本站不一样
class _CrossApi extends CmsApi {
  _CrossApi({
    this.episodes = const ['第03集', '第04集', '第05集', '第06集'],
    this.listYear = '2025',
    this.detailYear = '2025',
  }) : super(Dio());
  final List<String> episodes;
  final String? listYear;
  final String detailYear;
  final searches = <String>[];

  @override
  Future<VideoListResult> search({
    required Site site,
    required String keyword,
    CancelToken? cancelToken,
  }) async {
    searches.add(site.name);
    return VideoListResult(
      items: [
        VideoItem(
          id: 'v2',
          title: keyword,
          cover: '',
          siteKey: site.key,
          year: listYear,
        ),
      ],
      total: 1,
      pageCount: 1,
    );
  }

  @override
  Future<CmsVideoDetail?> fetchVideoDetail({
    required Site site,
    required String videoId,
    CancelToken? cancelToken,
  }) async => CmsVideoDetail(
    vodId: 'v2',
    vodName: '北境来客',
    vodPic: '',
    vodContent: '',
    vodYear: detailYear,
    vodPlayFrom: 'hd',
    vodPlayUrl: [
      for (final (i, name) in episodes.indexed)
        '$name\$https://1.1.1.1/o/$i.m3u8',
    ].join('#'),
  );
}

MagnetSeason _season(int season, List<int> episodes) => MagnetSeason(
  season: season,
  name: season == 1 ? '第一季' : '第二季',
  episodes: [
    for (final e in episodes)
      MagnetEpisode(episode: e, sources: 2, best: '1080P', hasCnSub: true),
  ],
);

/// 假的磁力索引：查得到「北境来客」这部剧
class _FakeIndex extends MagnetIndexApi {
  _FakeIndex() : super(Uri.parse('https://video.example'));

  final lookups = <MagnetLookupQuery>[];
  final sources = <({int? season, int? episode})>[];
  var refreshed = false;
  var polls = 0;
  MagnetRemote? remote;
  MagnetIndexException? error;
  int? seasonHint;
  var movie = false;
  var searching = false;
  var magnets = 3;
  List<MagnetSeason>? seasons;

  @override
  Future<MagnetLookup> lookup(
    MagnetLookupQuery q, {
    bool refresh = false,
  }) async {
    lookups.add(q);
    refreshed |= refresh;
    if (error case final e?) throw e;
    if (remote != null) return MagnetLookup(remote: remote);
    return MagnetLookup(
      match: MagnetMedia(
        id: 'm1',
        title: '北境来客',
        movie: movie,
        magnetCount: magnets,
      ),
      seasonHint: seasonHint,
      backfill: MagnetBackfill(
        state: searching
            ? MagnetBackfillState.running
            : MagnetBackfillState.idle,
      ),
    );
  }

  @override
  Future<List<MagnetSeason>> episodes(String mediaId) async => seasons ?? [];

  @override
  Future<MagnetBackfillStatus> backfill(String mediaId) async {
    polls++;
    return MagnetBackfillStatus(
      backfill: MagnetBackfill(
        state: searching
            ? MagnetBackfillState.running
            : MagnetBackfillState.cooldown,
      ),
      magnets: magnets,
    );
  }

  @override
  Future<MagnetPlaySources> playSources(
    String mediaId, {
    int? season,
    int? episode,
    int limit = 20,
  }) async {
    sources.add((season: season, episode: episode));
    return MagnetPlaySources(
      mediaId: mediaId,
      title: '北境来客',
      season: season,
      episode: episode,
      items: const [
        MagnetSource(
          infoHash: '0123456789abcdef0123456789abcdef01234567',
          magnet:
              'magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567',
          title: 'S01E02',
          group: '某字幕组',
          resolution: '1080P',
          hasCnSub: true,
          videoCodec: 'h265',
          bitDepth: 10,
          metaReady: true,
          file: MagnetFileHint(index: 0, path: 'a.mkv', size: 1500000000),
          seeders: 40,
        ),
      ],
    );
  }
}
