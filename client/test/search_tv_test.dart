import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/local/search_history_storage.dart';
import 'package:streambox/data/models/category.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/favorite_item.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_aggregation.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/core/platform/voice_input.dart';
import 'package:streambox/data/hot/hot_search_repository.dart';
import 'package:streambox/features/shared/phone_input_sheet.dart';
import 'package:streambox/data/lan/phone_input_server.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/library/library_data.dart';
import 'package:streambox/features/search/providers/search_provider.dart';
import 'package:streambox/features/search/search_screen.dart';
import 'package:streambox/ui/appearance.dart';
import 'package:streambox/ui/cards.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'support/fake_phone.dart';
import 'support/sb_harness.dart';

const _site = Site(
  key: 'source',
  name: '测试片源',
  type: 3,
  api: 'https://source.example/api',
);

List<VideoItem> videos(int count, {String site = 'source'}) => List.generate(
  count,
  (i) => VideoItem(
    id: '$i',
    title: '测试影片 $i',
    cover: '',
    siteKey: site,
    year: '2026',
  ),
);

/// 最近更新：带几部能用首字母联想到的片名
List<VideoItem> latestWithTitles() => [
  for (final (i, t) in const ['夜城迷踪', '星海来信', '西虹市首富', '北境来客'].indexed)
    VideoItem(id: 'l$i', title: t, cover: '', siteKey: 'source', year: '2026'),
  ...videos(20),
];

void main() {
  late _Search search;
  late _History history;
  late GoRouter router;
  FakePhoneSession? phone;

  Future<void> pumpSearch(
    WidgetTester tester, {
    Size size = sbTvSize,
    String? initialKeyword,
    Future<List<VideoItem>>? latest,
    List<HotTitle> hot = const [],
    VoiceInput? voice,
    String path = '/search',
    bool mobile = false,
    double textScale = 1,
    bool reduceMotion = false,
    bool useRealSearch = false,
    List<Override> overrides = const [],
  }) async {
    // 离开搜索页时 searchProvider 会释放，回来时重新创建：每次给一个新的
    // 假实现，搜过的关键词记在同一个列表里
    final queries = <String>[];
    search = _Search(queries);
    history = _History();
    useTvScreen(tester, size: size);
    router = GoRouter(
      initialLocation: path,
      routes: [
        ShellRoute(
          pageBuilder: (_, state, child) => sbPage(
            state,
            SbShell(location: state.uri.path, child: child),
            name: 'shell',
          ),
          routes: [
            GoRoute(
              path: '/',
              pageBuilder: (_, state) =>
                  sbSectionPage(state, const Center(child: Text('首页内容'))),
            ),
            GoRoute(
              path: '/search',
              pageBuilder: (_, state) => sbSectionPage(
                state,
                SearchScreen(
                  initialKeyword: initialKeyword,
                  voiceRequest:
                      (state.extra as Map<String, dynamic>?)?['voice'] as int?,
                ),
              ),
            ),
            GoRoute(
              path: '/settings',
              pageBuilder: (_, state) =>
                  sbSectionPage(state, const Center(child: Text('片源设置'))),
            ),
          ],
        ),
        GoRoute(
          path: '/detail',
          pageBuilder: (_, state) =>
              sbPage(state, const Center(child: Text('详情页'))),
        ),
        GoRoute(
          path: '/aggregate-detail',
          pageBuilder: (_, state) => sbPage(
            state,
            Center(
              child: Text(
                '聚合详情页 · ${(state.extra as VideoItem).sources.length} 个片源',
              ),
            ),
          ),
        ),
      ],
    );
    addTearDown(router.dispose);
    final app = mobile
        ? MaterialApp.router(
            theme: AppTheme.dark,
            debugShowCheckedModeBanner: false,
            routerConfig: router,
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(textScale)),
              child: SbRoot(startHint: false, mobile: true, child: child!),
            ),
          )
        : sbTestApp(router: router, rootRouter: true);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...reduceMotion
              ? [
                  // 和 sbTestOverrides 一样，只是打开「减少动态效果」（测试里
                  // 不能中途切换：导航的 AnimatedSize 时长为 0 时会断言）
                  coverResolverProvider.overrideWithValue(SbNoCover()),
                  hotSearchProvider.overrideWith((ref) async => hot),
                  voiceInputProvider.overrideWithValue(voice ?? SbNoVoice()),
                  appearanceProvider.overrideWith(
                    (ref) => AppearanceNotifier(null)
                      ..setFx(FxSetting.mid)
                      ..setReduceMotion(true),
                  ),
                ]
              : sbTestOverrides(hot: hot, voice: voice),
          ...overrides,
          phoneInputStarterProvider.overrideWithValue(
            (kind) async => phone = FakePhoneSession(kind),
          ),
          if (!useRealSearch)
            searchProvider.overrideWith(() => search = _Search(queries)),
          searchHistoryStorageProvider.overrideWithValue(history),
          sitesProvider.overrideWith((ref) => [_site]),
          latestUpdatesProvider.overrideWith(
            (ref) => latest ?? Future.value(latestWithTitles()),
          ),
        ],
        child: app,
      ),
    );
    await settle(tester);
    await settle(tester);
  }

  testWidgets('TV: 后台重排保留结果焦点，换站重搜时可从关键词继续操作', (tester) async {
    final other = _site.copyWith(key: 'other');
    final sites = StateProvider<List<Site>>((_) => [_site, other]);
    final api = _UpdatingCms();
    await pumpSearch(
      tester,
      initialKeyword: '测试影片',
      useRealSearch: true,
      overrides: [
        searchSitesProvider.overrideWith((ref) => ref.watch(sites)),
        cmsApiProvider.overrideWithValue(api),
      ],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchScreen)),
      listen: false,
    );
    final update = container.read(sites.notifier);
    await key(tester, LogicalKeyboardKey.arrowDown);
    final card = FocusManager.instance.primaryFocus;
    expect(focus(), 'search-video-source-0');
    update.state = [other, _site];
    await settle(tester);
    expect(FocusManager.instance.primaryFocus, same(card));
    expect(api.calls, 2);
    expect(find.text('没有可以搜索的站点'), findsNothing);

    api.gate = Completer<void>();
    update.state = [other];
    await settle(tester);
    expect(api.calls, 3);
    expect(find.text('没有可以搜索的站点'), findsNothing);
    expect(focus(), 'search-kw');
    api.gate!.complete();
    await settle(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-video-other-0');
    update.state = [];
    await settle(tester);
    expect(find.text('没有可以搜索的站点'), findsOneWidget);
    expect(focus(), 'search-kw');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-state-action');
    update.state = [_site];
    await settle(tester);
    expect(find.text('没有可以搜索的站点'), findsNothing);
    expect(focus(), 'search-kw');
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 聚合卡片推荐变化保留焦点，打开和返回聚合详情恢复原卡片', (tester) async {
    await pumpSearch(tester, initialKeyword: '测试影片');
    expect(search.queries, ['测试影片']);
    expect(focus(), 'search-kw');
    final first = videos(1).single;
    search.complete(aggregateVideos([first]));
    await settle(tester);
    // 结果到达不抢焦点
    expect(focus(), 'search-kw');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-video-source-0');
    final alternative = videos(1, site: 'other').single;
    search.complete(
      aggregateVideos([
        first,
        alternative,
      ], compareSources: (a, b) => b.siteKey.compareTo(a.siteKey)),
    );
    await settle(tester);
    expect(focus(), 'search-video-source-0');
    expect(find.text('2 个站点'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('聚合详情页 · 2 个片源'), findsOneWidget);
    router.pop();
    await settle(tester);
    expect(focus(), 'search-video-source-0');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 屏幕键盘用方向键和 OK 输入首字母，联想高亮命中部分，选中后搜索', (tester) async {
    await pumpSearch(tester);
    expect(focus(), 'search-key-A');
    expect(find.byType(TextField), findsNothing);
    // A → 下 3 → S → 右 5 → X
    for (var i = 0; i < 3; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    for (var i = 0; i < 5; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'search-key-X');
    await key(tester, LogicalKeyboardKey.select);
    // X → 上 2 → L → 左 4 → H
    await key(tester, LogicalKeyboardKey.arrowUp);
    await key(tester, LogicalKeyboardKey.arrowUp);
    for (var i = 0; i < 4; i++) {
      await key(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(focus(), 'search-key-H');
    await key(tester, LogicalKeyboardKey.select);
    expect(fieldText(), 'XH');
    expect(focus(), 'search-key-H');

    // 联想：星海来信（XHLX）、西虹市首富（XHSSF），命中的 XH 加粗
    expect(find.textContaining(RegExp('^联想 ')), findsOneWidget);
    expect(find.text('星海来信'), findsOneWidget);
    expect(find.text('西虹市首富'), findsOneWidget);
    expect(find.text('夜城迷踪'), findsNothing);
    expect(highlighted('XHLX'), 'XH');
    expect(highlighted('XHSSF'), 'XH');

    // 键盘最右列再按右进入联想；左键回到键盘
    for (var i = 0; i < 5; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'search-sug-星海来信');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-sug-西虹市首富');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), startsWith('search-key-'));
    for (var i = 0; i < 6 && focus()!.startsWith('search-key-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'search-sug-西虹市首富');
    await key(tester, LogicalKeyboardKey.arrowUp);
    await key(tester, LogicalKeyboardKey.select);
    expect(search.queries, ['星海来信']);
    expect(focus(), 'search-kw');
    expect(fieldText(), '星海来信');
    expect(find.text('正在搜索 0/2 个站点'), findsOneWidget);

    search.complete(videos(12));
    await settle(tester);
    expect(find.text('2 个站点已搜完'), findsOneWidget);
    expect(focus(), 'search-kw');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-video-source-0');
    expect(find.text('1 个站点'), findsNWidgets(12));
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'search-video-source-1');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'search-kw');

    // 退格：先退回联想（保留首字母），焦点落在第一条联想
    await key(tester, LogicalKeyboardKey.backspace);
    expect(fieldText(), 'XH');
    expect(find.text('星海来信'), findsOneWidget);
    expect(focus(), 'search-sug-星海来信');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 电脑键盘直接输入，退格删除；返回键交给导航，从导航按下键回到键盘', (tester) async {
    await pumpSearch(tester);
    expect(focus(), 'search-key-A');
    await key(tester, LogicalKeyboardKey.keyX);
    await key(tester, LogicalKeyboardKey.keyH);
    await key(tester, LogicalKeyboardKey.digit2);
    expect(fieldText(), 'XH2');
    expect(find.text('没有联想到“XH2”'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.backspace);
    expect(fieldText(), 'XH');
    expect(find.text('星海来信'), findsOneWidget);
    // 焦点一直在键盘上
    expect(focus(), 'search-key-A');

    // 屏幕键盘的「删除」「清空」
    for (var i = 0; i < 6; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'search-key-clear');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'search-key-delete');
    await key(tester, LogicalKeyboardKey.select);
    expect(fieldText(), 'X');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.select);
    expect(fieldText(), isNull);
    expect(find.text('最近更新'), findsOneWidget);
    expect(focus(), 'search-key-clear');

    // 返回键：焦点回到导航上的「搜索」，输入的内容保留
    await key(tester, LogicalKeyboardKey.keyQ);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'nav-search');
    expect(fieldText(), 'Q');
    // 导航上按下键：落在键盘上次停留的键
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-key-clear');
    // 内容为空时退格就是返回键
    await key(tester, LogicalKeyboardKey.backspace);
    expect(fieldText(), isNull);
    expect(focus(), 'search-key-clear');
    await key(tester, LogicalKeyboardKey.backspace);
    expect(focus(), 'nav-search');
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('首页内容'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 中文输入支持校验、方向键和取消后恢复焦点', (tester) async {
    await pumpSearch(tester);
    for (var i = 0; i < 7; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'search-key-ime');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'search-input');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-submit');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('先输入片名'), findsOneWidget);
    expect(focus(), 'search-input');
    await tester.enterText(find.byType(TextField), ' 庆余年 ');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    expect(search.queries, ['庆余年']);
    expect(find.byType(TextField), findsNothing);
    expect(focus(), 'search-kw');
    expect(fieldText(), '庆余年');

    // 再打开：带着当前关键词；返回键取消，焦点回到「中文输入」键
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), startsWith('search-key-'));
    for (var i = 0; i < 9 && focus() != 'search-key-phone'; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    // 最后一行是「中文输入 / 手机输入」，从右半边下来落在手机输入上
    expect(focus(), 'search-key-phone');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'search-key-ime');
    await key(tester, LogicalKeyboardKey.select);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '庆余年',
    );
    // 实体退格交给输入框，不当成遥控器返回；删选区和空框时也不关闭浮层。
    final controller = tester
        .widget<TextField>(find.byType(TextField))
        .controller!;
    await key(tester, LogicalKeyboardKey.backspace);
    expect(controller.text, '庆余');
    controller.selection = const TextSelection(baseOffset: 0, extentOffset: 2);
    await key(tester, LogicalKeyboardKey.backspace);
    await key(tester, LogicalKeyboardKey.backspace);
    expect(controller.text, isEmpty);
    expect(focus(), 'search-input');
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byType(TextField), findsNothing);
    expect(focus(), 'search-key-ime');
    expect(search.queries, ['庆余年']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 结果网格能走到懒加载的行再回来，打开详情返回后恢复焦点', (tester) async {
    await pumpSearch(tester, initialKeyword: '测试影片');
    search.complete(videos(80));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-video-source-0');
    final grid = tester.widget<GridView>(find.byType(GridView));
    final columns =
        (grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount)
            .crossAxisCount;
    for (var i = 0; i < 8; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    final target = 'search-video-source-${columns * 8}';
    expect(focus(), target);
    expectFocusVisible(tester);
    // 第一列按左回到键盘，再一路按右回到原来的卡片
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), startsWith('search-key-'));
    for (var i = 0; i < 6 && focus()!.startsWith('search-key-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), target);
    expectFocusVisible(tester);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('详情页'), findsOneWidget);
    router.pop();
    await settle(tester);
    expect(focus(), target);
    expectFocusVisible(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('陆续到达的结果不抢焦点，也不改变滚动位置', (tester) async {
    await pumpSearch(tester, initialKeyword: '沙丘');
    expect(focus(), 'search-kw');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), startsWith('search-key-'));
    final keyFocus = focus();
    search.complete(videos(20), completed: 1);
    await settle(tester);
    expect(find.text('正在搜索 1/2 个站点'), findsOneWidget);
    expect(focus(), keyFocus);
    for (var i = 0; i < 6 && focus()!.startsWith('search-key-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'search-video-source-0');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    final focused = focus();
    final offset = Scrollable.of(
      FocusManager.instance.primaryFocus!.context!,
    ).position.pixels;
    search.complete([...videos(20), ...videos(20, site: 'second')]);
    await settle(tester);
    expect(focus(), focused);
    expect(
      Scrollable.of(
        FocusManager.instance.primaryFocus!.context!,
      ).position.pixels,
      offset,
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('最近搜索：OK 搜索，菜单键删除单条，清空全部要确认', (tester) async {
    await pumpSearch(tester);
    expect(find.text('最近更新'), findsOneWidget);
    expect(find.textContaining(RegExp('^最近搜索 ')), findsOneWidget);
    expect(find.text('夜城迷踪'), findsOneWidget);
    // 键盘最右列按右进入右侧，再往下走到最近搜索
    for (var i = 0; i < 6; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), startsWith('search-hot-'));
    for (var i = 0; i < 6 && focus()!.startsWith('search-hot-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'search-recent-庆余年');
    // 最后一行按下键原地回弹
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-recent-庆余年');

    // OK：用这条记录搜索；关键词上按 OK 清除，回到键盘
    await key(tester, LogicalKeyboardKey.select);
    expect(search.queries, ['庆余年']);
    expect(focus(), 'search-kw');
    await key(tester, LogicalKeyboardKey.select);
    expect(fieldText(), isNull);
    expect(focus(), 'search-key-F');
    await key(tester, LogicalKeyboardKey.arrowRight);
    for (var i = 0; i < 6 && focus()!.startsWith('search-hot-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'search-recent-庆余年');

    // 菜单键：删除这条记录，焦点落在下一条
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(focus(), 'search-recent-run');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-recent-remove');
    await key(tester, LogicalKeyboardKey.select);
    expect(history.items, ['沙丘', 'Avatar']);
    expect(find.text('已删除这条搜索记录'), findsOneWidget);
    expect(focus(), 'search-recent-沙丘');

    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'search-recent-clear');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('清空搜索记录？'), findsOneWidget);
    // 默认在「取消」上
    await key(tester, LogicalKeyboardKey.select);
    expect(history.items, ['沙丘', 'Avatar']);
    expect(focus(), 'search-recent-clear');
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    expect(history.items, isEmpty);
    expect(find.textContaining(RegExp('^最近搜索')), findsNothing);
    // 记录没了，焦点落到右侧第一项
    expect(focus(), 'search-hot-0');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  const hotTitles = [
    HotTitle(title: '两京十五日', kind: '剧集', rate: '6.6'),
    HotTitle(title: '可能的爱', kind: '电影', rate: '8.6'),
    HotTitle(title: '峡湾', kind: '电影'),
  ];

  testWidgets('TV: 空闲时显示大家都在搜，OK 用片名去所有站点搜索', (tester) async {
    await pumpSearch(tester, hot: hotTitles);
    expect(find.text('大家都在搜'), findsOneWidget);
    expect(find.text('最近更新'), findsNothing);
    expect(find.text('两京十五日'), findsOneWidget);
    expect(find.text('剧集  6.6'), findsOneWidget);
    expect(find.text('电影'), findsOneWidget);
    expect(focus(), 'search-key-A');
    for (var i = 0; i < 7 && !(focus() ?? '').startsWith('search-hot-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    // 按行对齐：键盘第一行对着第二条
    expect(focus(), 'search-hot-1');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'search-hot-0');
    await key(tester, LogicalKeyboardKey.select);
    expect(search.queries, ['两京十五日']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首字母联想包含热搜片名，并标出来源', (tester) async {
    await pumpSearch(tester, hot: hotTitles);
    await key(tester, LogicalKeyboardKey.keyL);
    await key(tester, LogicalKeyboardKey.keyJ);
    expect(find.text('两京十五日'), findsOneWidget);
    expect(find.text('热搜'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('热搜取不到时退回最近更新', (tester) async {
    await pumpSearch(tester);
    expect(find.text('大家都在搜'), findsNothing);
    expect(find.text('最近更新'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  Future<void> toPhoneKey(WidgetTester tester) async {
    expect(focus(), 'search-key-A');
    for (var i = 0; i < 9 && focus() != 'search-key-ime'; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'search-key-ime');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'search-key-phone');
  }

  testWidgets('TV: 手机输入弹出二维码和地址，手机提交后直接搜索', (tester) async {
    phone = null;
    await pumpSearch(tester);
    await toPhoneKey(tester);
    await key(tester, LogicalKeyboardKey.select);
    expect(phone?.kind, PhoneInputKind.search);
    expect(find.byKey(const ValueKey('phone-qr')), findsOneWidget);
    expect(find.textContaining('192.168.1.20:7788/abc123'), findsOneWidget);
    expect(focus(), 'phone-fallback');
    phone!.controller.add('庆余年');
    await settle(tester);
    expect(search.queries, ['庆余年']);
    expect(phone!.closed, isTrue);
    expect(find.byKey(const ValueKey('phone-qr')), findsNothing);
    expect(fieldText(), '庆余年');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('手机输入里选「改用中文输入」打开系统输入法，返回键关掉弹层', (tester) async {
    await pumpSearch(tester);
    await toPhoneKey(tester);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'phone-fallback');
    await key(tester, LogicalKeyboardKey.select);
    expect(phone!.closed, isTrue);
    expect(find.byType(TextField), findsOneWidget);
    expect(focus(), 'search-input');
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byType(TextField), findsNothing);
    expect(focus(), 'search-key-phone');
    // 返回键直接关掉手机输入，焦点回到键上
    await key(tester, LogicalKeyboardKey.select);
    expect(find.byKey(const ValueKey('phone-qr')), findsOneWidget);
    final second = phone!;
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byKey(const ValueKey('phone-qr')), findsNothing);
    expect(second.closed, isTrue);
    expect(focus(), 'search-key-phone');
    expect(search.queries, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 有语音识别时提示语音键，按语音键说出片名直接搜索', (tester) async {
    final voice = _Voice('庆余年');
    await pumpSearch(tester, voice: voice);
    expect(find.text('按遥控器上的语音键，直接说片名'), findsOneWidget);
    expect(focus(), 'search-key-A');
    await key(tester, LogicalKeyboardKey.browserSearch);
    await settle(tester);
    expect(voice.listens, 1);
    expect(search.queries, ['庆余年']);
    expect(fieldText(), '庆余年');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 有语音识别时键盘多一个「语音输入」键，选中后说出片名直接搜索', (tester) async {
    final voice = _Voice('庆余年');
    await pumpSearch(tester, voice: voice);
    expect(find.text('语音输入'), findsOneWidget);
    await toPhoneKey(tester);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'search-key-voice');
    // 上面是「删除」，左边是「手机输入」，再往右进入右侧
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'search-key-delete');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'search-key-phone');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), isNot(startsWith('search-key-')));
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), startsWith('search-key-'));
    for (var i = 0; i < 9 && focus() != 'search-key-phone'; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'search-key-voice');
    await key(tester, LogicalKeyboardKey.select);
    await settle(tester);
    expect(voice.listens, 1);
    expect(search.queries, ['庆余年']);
    expect(fieldText(), '庆余年');
    expect(focus(), 'search-kw');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 一级页面按语音键：去搜索页并开始语音识别', (tester) async {
    final voice = _Voice('西虹市首富');
    await pumpSearch(tester, voice: voice, path: '/');
    expect(find.text('首页内容'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.browserSearch);
    await settle(tester);
    expect(router.routerDelegate.currentConfiguration.uri.path, '/search');
    expect(voice.listens, 1);
    expect(search.queries, ['西虹市首富']);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('没有语音识别：提示键盘输入，按语音键给出说明', (tester) async {
    await pumpSearch(tester);
    expect(find.text('电脑键盘和遥控器数字键也能直接输入'), findsOneWidget);
    expect(find.text('语音输入'), findsNothing);
    await key(tester, LogicalKeyboardKey.browserSearch);
    expect(find.text('这台设备没有语音识别，可以用中文输入或手机输入'), findsOneWidget);
    expect(search.queries, isEmpty);
    expect(focus(), 'search-key-A');
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('加载、出错、重试、全部站点失败和没有站点时都有可用的按钮', (tester) async {
    await pumpSearch(tester, initialKeyword: '无结果');
    expect(focus(), 'search-kw');
    search.fail();
    await settle(tester);
    expect(find.text('暂时无法完成搜索'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-state-action');
    await key(tester, LogicalKeyboardKey.select);
    expect(search.queries, ['无结果', '无结果']);
    expect(focus(), 'search-kw');

    search.complete([]);
    await settle(tester);
    expect(find.text('没有找到“无结果”'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-state-action');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'search-input');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'search-state-action');

    search.failSites();
    await settle(tester);
    expect(find.text('站点都没有响应'), findsOneWidget);
    expect(focus(), 'search-state-action');
    await key(tester, LogicalKeyboardKey.select);
    expect(search.queries, ['无结果', '无结果', '无结果']);

    search.complete([], total: 0);
    await settle(tester);
    expect(find.text('没有可以搜索的站点'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-state-action');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('片源设置'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('最近更新晚到时不抢走最近搜索上的焦点', (tester) async {
    final latest = Completer<List<VideoItem>>();
    await pumpSearch(tester, latest: latest.future);
    for (var i = 0; i < 6; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), startsWith('search-recent-'));
    final before = focus();
    latest.complete(latestWithTitles());
    await settle(tester);
    expect(find.text('夜城迷踪'), findsOneWidget);
    expect(focus(), before);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('首字母联想包含首页各行和片库已经加载的片名（标「片单」，排在热搜之后）', (tester) async {
    final rows = <String>[];
    await pumpSearch(
      tester,
      hot: const [HotTitle(title: '星辰大海', kind: '剧集')],
      overrides: [
        categoriesProvider.overrideWith(
          (ref) async => [
            for (final id in ['1', '2'])
              Category(
                id: id,
                name: '分类$id',
                siteKey: 'source',
                type: CategoryType.dynamic,
              ),
          ],
        ),
        categoryItemsProvider.overrideWith((ref, key) async {
          ref.keepAlive();
          rows.add(key.categoryId);
          return VideoListResult(
            items: [
              VideoItem(
                id: 'h${key.categoryId}',
                title: key.categoryId == '1' ? '星际穿越' : '戏梦人生',
                cover: '',
                siteKey: 'source',
              ),
              // 和最近更新重名：只出现一次，来源按优先级记为「更新」
              const VideoItem(
                id: 'dup',
                title: '星海来信',
                cover: '',
                siteKey: 'source',
              ),
            ],
            total: 2,
            pageCount: 1,
          );
        }),
      ],
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SearchScreen)),
    );
    // 首页加载过分类和第一行；第二行没有加载过
    await container.read(categoriesProvider.future);
    await container.read(
      categoryItemsProvider((siteKey: 'source', categoryId: '1')).future,
    );
    // 片库缓存里有一个分类
    container
        .read(libraryFeedCacheProvider)
        .feed(_site, '3')
        .items
        .add(
          const VideoItem(
            id: 'lib',
            title: '新龙门客栈',
            cover: '',
            siteKey: 'source',
          ),
        );

    await key(tester, LogicalKeyboardKey.keyX);
    for (final t in ['星辰大海', '星海来信', '西虹市首富', '星际穿越', '新龙门客栈']) {
      expect(find.text(t), findsOneWidget, reason: t);
    }
    // 只读已经加载的，不会为了联想去加载第二行
    expect(find.text('戏梦人生'), findsNothing);
    expect(rows, ['1']);
    expect(find.text('片单'), findsNWidgets(2));
    expect(find.text('热搜'), findsOneWidget);
    double top(String t) => tester.getTopLeft(find.text(t)).dy;
    expect(top('星辰大海'), lessThan(top('星海来信')));
    expect(top('星海来信'), lessThan(top('星际穿越')));
    expect(top('星际穿越'), lessThan(top('新龙门客栈')));

    await key(tester, LogicalKeyboardKey.keyJ);
    expect(find.text('星际穿越'), findsOneWidget);
    expect(find.text('片单'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 有片子的联想行：菜单键打开快捷菜单，播放键直接播放', (tester) async {
    await pumpSearch(
      tester,
      overrides: [
        cmsApiProvider.overrideWithValue(_NoDetailCms()),
        historyStorageProvider.overrideWithValue(_EmptyHistory()),
        favoriteStorageProvider.overrideWithValue(_NoFavorites()),
      ],
    );
    await key(tester, LogicalKeyboardKey.keyX);
    await key(tester, LogicalKeyboardKey.keyH);
    expect(focus(), 'search-key-A');
    for (var i = 0; i < 6 && focus()!.startsWith('search-key-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'search-sug-星海来信');
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('查看详情'), findsOneWidget);
    expect(find.text('加入收藏'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('查看详情'), findsNothing);
    expect(focus(), 'search-sug-星海来信');
    // 播放键：取详情（没有可播的剧集时退回详情页）
    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(find.text('详情页'), findsOneWidget);
    expect(search.queries, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 多个站点合并的结果卡片：菜单键打开快捷菜单，「播放」进聚合详情', (tester) async {
    await pumpSearch(tester, initialKeyword: '测试影片');
    final first = videos(1).single;
    final alternative = videos(1, site: 'other').single;
    search.complete(aggregateVideos([first, alternative]));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-video-source-0');
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('在详情里选择片源'), findsOneWidget);
    expect(find.text('查看详情'), findsOneWidget);
    expect(find.text('加入收藏'), findsOneWidget);
    expect(focus(), 'menu-play');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('聚合详情页 · 2 个片源'), findsOneWidget);
    router.pop();
    await settle(tester);
    expect(focus(), 'search-video-source-0');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('同站两个 ID 只算一个站点，确认键、播放键和菜单都保留备用候选', (tester) async {
    await pumpSearch(tester, initialKeyword: '测试影片');
    final first = videos(1).single;
    final backup = VideoItem(
      id: 'backup',
      title: first.title,
      cover: '',
      siteKey: first.siteKey,
      year: first.year,
    );
    search.complete(aggregateVideos([first, backup]));
    await settle(tester);
    expect(find.text('1 个站点'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    for (final entry in ['确认', '播放', '菜单播放', '菜单详情']) {
      if (entry.startsWith('菜单')) {
        await key(tester, LogicalKeyboardKey.contextMenu);
        expect(focus(), 'menu-play');
        expect(find.text('在详情里选择片源'), findsOneWidget);
        if (entry == '菜单详情') {
          await key(tester, LogicalKeyboardKey.arrowDown);
          expect(focus(), 'menu-info');
        }
      }
      await key(
        tester,
        entry == '播放'
            ? LogicalKeyboardKey.mediaPlayPause
            : LogicalKeyboardKey.select,
      );
      expect(find.text('聚合详情页 · 2 个片源'), findsOneWidget, reason: entry);
      router.pop();
      await settle(tester);
      expect(focus(), 'search-video-source-0');
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('结果陆续到达时新卡片有入场动画，已有的卡片不重播', (tester) async {
    await pumpSearch(tester, initialKeyword: '测试影片');
    search.complete(videos(8), completed: 1);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(cardEntering('测试影片 0'), isTrue);
    await settle(tester);
    expect(cardEntering('测试影片 0'), isFalse);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'search-video-source-0');

    search.complete([...videos(8), ...videos(4, site: 'second')]);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    // 焦点所在的旧卡片不动，新到的第二个站点的卡片在入场
    expect(
      opacityAbove(FocusManager.instance.primaryFocus!.context! as Element),
      1,
    );
    expect(find.text('测试影片 3'), findsNWidgets(2));
    expect(
      find.text('测试影片 3').evaluate().where((e) => opacityAbove(e) < 1).length,
      1,
    );
    await settle(tester);
    expect(focus(), 'search-video-source-0');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('减少动态效果：结果卡片直接出现', (tester) async {
    await pumpSearch(tester, initialKeyword: '测试影片', reduceMotion: true);
    search.complete(videos(8));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 40));
    expect(find.byType(SbPosterCard), findsWidgets);
    expect(cardEntering('测试影片 0'), isFalse);
    await settle(tester);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('输入的首字母和关键词跨分区保留；语音键进入时按新的说法搜索', (tester) async {
    await pumpSearch(tester, voice: _Voice('西虹市首富'));
    await key(tester, LogicalKeyboardKey.keyX);
    await key(tester, LogicalKeyboardKey.keyH);
    router.go('/');
    await settle(tester);
    await settle(tester);
    expect(find.text('首页内容'), findsOneWidget);
    router.go('/search');
    await settle(tester);
    await settle(tester);
    expect(fieldText(), 'XH');
    expect(find.text('星海来信'), findsOneWidget);
    expect(focus(), 'search-key-A');

    // 看结果时离开：回来时关键词还在，重新搜一遍，焦点不被拉到关键词上
    for (var i = 0; i < 6 && focus()!.startsWith('search-key-'); i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    await key(tester, LogicalKeyboardKey.select);
    expect(search.queries, ['星海来信']);
    router.go('/');
    await settle(tester);
    await settle(tester);
    router.go('/search');
    await settle(tester);
    await settle(tester);
    expect(fieldText(), '星海来信');
    expect(search.queries, ['星海来信', '星海来信']);
    expect(focus(), 'search-key-A');
    search.complete(videos(3));
    await settle(tester);
    expect(find.text('测试影片 0'), findsOneWidget);

    // 一级页面按语音键：不重搜上次的关键词，直接用说出的片名
    router.go('/');
    await settle(tester);
    await settle(tester);
    await key(tester, LogicalKeyboardKey.browserSearch);
    await settle(tester);
    expect(router.routerDelegate.currentConfiguration.uri.path, '/search');
    expect(search.queries, ['星海来信', '星海来信', '西虹市首富']);
    expect(fieldText(), '西虹市首富');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final size in const [Size(960, 540), Size(1280, 720)]) {
    testWidgets('TV: 结果卡片和片名完整显示在网格里（$size）', (tester) async {
      await pumpSearch(tester, size: size, initialKeyword: '测试影片');
      search.complete(videos(20));
      await settle(tester);
      final gridFinder = find.byKey(const ValueKey('search-result-grid'));
      final grid = tester.getRect(gridFinder);
      final title = tester.getRect(
        find.descendant(of: gridFinder, matching: find.text('测试影片 0')),
      );
      expect(title.bottom, lessThanOrEqualTo(grid.bottom));
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'search-video-source-0');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      final focused = focusRect();
      expect(focused.top, greaterThanOrEqualTo(grid.top));
      expect(focused.bottom, lessThanOrEqualTo(grid.bottom));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  for (final size in const [Size(390, 844), Size(800, 390)]) {
    testWidgets('手机：系统键盘输入、大字号和弹出键盘时不溢出（$size）', (tester) async {
      await pumpSearch(tester, size: size, mobile: true, textScale: 1.3);
      expect(tester.takeException(), isNull);
      // 手机上没有屏幕键盘
      expect(find.text('中文输入'), findsNothing);
      expect(find.byType(TextField), findsOneWidget);
      await tester.tap(find.byType(TextField));
      await settle(tester);
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      addTearDown(tester.view.resetViewInsets);
      await settle(tester);
      expect(tester.takeException(), isNull);
      await tester.enterText(find.byType(TextField), ' 中文影片 ');
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await settle(tester);
      expect(search.queries, ['中文影片']);
      tester.view.resetViewInsets();
      search.complete(videos(8));
      await settle(tester);
      expect(tester.takeException(), isNull);
      expect(find.text('测试影片 0'), findsWidgets);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

String? focus() => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 16));
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump(const Duration(milliseconds: 16));
}

Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await settle(tester);
}

/// 输入框里显示的文字（没有输入时是 null）
String? fieldText() {
  final field = find.byWidgetPredicate(
    (w) =>
        w is Semantics &&
        w.properties.textField == true &&
        w.properties.label == '搜索',
  );
  if (field.evaluate().isEmpty) return null;
  final value = (field.evaluate().first.widget as Semantics).properties.value;
  return value == null || value.isEmpty ? null : value;
}

/// 联想里首字母串 [letters] 加粗的那一段
String? highlighted(String letters) {
  for (final e in find.byType(RichText).evaluate()) {
    final text = (e.widget as RichText).text;
    if (text.toPlainText() != letters) continue;
    String? hit;
    text.visitChildren((span) {
      if (span is TextSpan &&
          span.text != null &&
          span.text!.isNotEmpty &&
          span.style?.fontWeight == FontWeight.w800) {
        hit = span.text;
        return false;
      }
      return true;
    });
    return hit;
  }
  return null;
}

/// [e] 外面各层 Opacity 里最小的值（没有时为 1）
double opacityAbove(Element e) {
  var value = 1.0;
  e.visitAncestorElements((a) {
    final w = a.widget;
    if (w is Opacity && w.opacity < value) value = w.opacity;
    return true;
  });
  return value;
}

/// 片名为 [title] 的结果卡片还在入场动画里
bool cardEntering(String title) =>
    find.text(title).evaluate().any((e) => opacityAbove(e) < 1);

/// 焦点所在组件在屏幕上的位置（设计画布缩放之后）
Rect focusRect() {
  final box =
      FocusManager.instance.primaryFocus!.context!.findRenderObject()!
          as RenderBox;
  return MatrixUtils.transformRect(
    box.getTransformTo(null),
    Offset.zero & box.size,
  );
}

void expectFocusVisible(WidgetTester tester) {
  final rect = focusRect();
  expect(rect.top, greaterThanOrEqualTo(0));
  expect(rect.bottom, lessThanOrEqualTo(tester.view.physicalSize.height));
}

class _UpdatingCms extends CmsApi {
  _UpdatingCms() : super(Dio());
  int calls = 0;
  Completer<void>? gate;

  @override
  Future<VideoListResult> search({
    required Site site,
    required String keyword,
    CancelToken? cancelToken,
  }) async {
    calls++;
    await gate?.future;
    return VideoListResult(
      items: videos(1, site: site.key),
      total: 1,
      pageCount: 1,
    );
  }
}

class _Search extends SearchNotifier {
  _Search(this.queries);
  final List<String> queries;
  @override
  Future<List<VideoItem>> build() async => [];
  @override
  Future<void> search(String keyword) async {
    queries.add(keyword);
    state = const AsyncLoading();
    ref.read(searchProgressProvider.notifier).state = (completed: 0, total: 2);
    ref.read(searchSiteStatusProvider.notifier).state = const [];
    await ref.read(searchHistoryStorageProvider).add(keyword);
    ref.invalidate(searchHistoryProvider);
  }

  void complete(List<VideoItem> items, {int total = 2, int? completed}) {
    ref.read(searchSiteStatusProvider.notifier).state = const [];
    ref.read(searchProgressProvider.notifier).state = (
      completed: completed ?? total,
      total: total,
    );
    state = AsyncData(items);
  }

  void fail() {
    state = AsyncError(
      StateError('private network details'),
      StackTrace.current,
    );
  }

  /// 两个站点都超时 / 出错
  void failSites() {
    ref.read(searchSiteStatusProvider.notifier).state = const [
      SearchSiteStatus(key: 'a', name: '站点甲', state: SearchSiteState.timeout),
      SearchSiteStatus(key: 'b', name: '站点乙', state: SearchSiteState.failed),
    ];
    ref.read(searchProgressProvider.notifier).state = (completed: 2, total: 2);
    state = const AsyncData([]);
  }

  @override
  void clear() {
    state = const AsyncData([]);
    ref.read(searchProgressProvider.notifier).state = (completed: 0, total: 0);
    ref.read(searchSiteStatusProvider.notifier).state = const [];
  }
}

class _History extends SearchHistoryStorage {
  final items = ['庆余年', '沙丘', 'Avatar'];
  @override
  List<String> getAll() => List.of(items);
  @override
  Future<void> add(String keyword) async {
    items
      ..remove(keyword)
      ..insert(0, keyword);
  }

  @override
  Future<void> remove(String keyword) async {
    items.remove(keyword);
  }

  @override
  Future<void> clearAll() async {
    items.clear();
  }
}

/// 取不到详情（播放键退回详情页）
class _NoDetailCms extends CmsApi {
  _NoDetailCms() : super(Dio());

  @override
  Future<CmsVideoDetail?> fetchVideoDetail({
    required Site site,
    required String videoId,
    CancelToken? cancelToken,
  }) async => null;
}

class _EmptyHistory extends HistoryStorage {
  @override
  List<WatchHistory> getAllUnfiltered() => const [];
}

class _NoFavorites extends FavoriteStorage {
  @override
  List<FavoriteItem> getAll() => const [];

  @override
  bool isFavorited(String videoId, String siteKey) => false;
}

class _Voice extends VoiceInput {
  _Voice(this.reply);
  final String? reply;
  int listens = 0;
  @override
  Future<bool> available() async => true;
  @override
  Future<String?> listen() async {
    listens++;
    return reply;
  }
}
