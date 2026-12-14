import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/live/xmltv.dart';
import 'package:streambox/data/models/live_channel.dart';
import 'package:streambox/data/models/live_source_catalog.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/live/live_channel_panel.dart';
import 'package:streambox/features/live/live_guide.dart';
import 'package:streambox/features/live/live_screen.dart';
import 'package:streambox/features/live/live_subscriptions_screen.dart';
import 'package:streambox/features/live/providers/live_epg_provider.dart';
import 'package:streambox/features/live/providers/live_provider.dart';
import 'package:streambox/features/player/engine/video_engine_factory.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/glass.dart';
import 'package:streambox/ui/overlays.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'support/fake_live.dart';
import 'support/sb_harness.dart';

void main() {
  late GoRouter router;
  late FakeLiveStorage storage;
  late FakeLiveRepository repository;
  final engines = <FakeLiveEngine>[];
  Completer<void>? nextOpen;

  /// 测试里的“现在”（节目单、预约都用它）
  final epgBase = DateTime.utc(2026, 12, 4, 11, 30);
  late DateTime clock;

  /// 测试频道 1–20 有节目单：每个台 4 档，每档一小时，第一档正在播出（已播一半）
  List<EpgProgramme>? guideFor(LiveChannel channel) {
    final n = int.tryParse(channel.name.replaceFirst('测试频道 ', ''));
    if (n == null || n > 20) return null;
    return [
      for (var i = 0; i < 4; i++)
        EpgProgramme(
          title: '节目 $n-$i',
          start: epgBase.add(Duration(minutes: 60 * i - 30)),
          stop: epgBase.add(Duration(minutes: 60 * i + 30)),
        ),
    ];
  }

  setUp(() {
    engines.clear();
    nextOpen = null;
    clock = epgBase;
    SbToast.current.value = null;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
  });

  /// 页面切换、焦点、停留预览都完成（直播页有无限循环的脉冲点和转圈，
  /// 不能用 pumpAndSettle）
  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    for (var i = 0; i < 6; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pump();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await settle(tester);
  }

  String? focus() => FocusManager.instance.primaryFocus?.debugLabel;

  Future<void> pumpApp(
    WidgetTester tester, {
    String path = '/live',
    Size size = sbTvSize,
    double scale = 1,
    bool? mobile,
    bool cached = true,
    int? lastIndex,
    List<LiveChannel>? channels,
    bool empty = false,
    Completer<LivePlaylist>? playlistLoad,
    Future<void> Function(String)? openBehavior,
    LiveChannel? rememberedChannel,
    Completer<LiveSourceCatalog>? catalogLoad,
    bool managed = false,
    bool migratedCache = false,
    Completer<LivePlaylist>? channelLoad,
    bool liveUpNext = false,
    bool guide = false,
  }) async {
    storage = FakeLiveStorage();
    repository = FakeLiveRepository();
    if (guide) repository.epg = guideFor;
    if (managed) {
      storage.items = [...liveTestCatalog().subscriptions];
      storage.selection = storage.items.first.url;
    }
    if (catalogLoad != null) {
      repository.catalogResponse = () => catalogLoad.future;
    }
    if (empty) {
      storage.items = [];
      storage.selection = null;
    }
    if (playlistLoad != null) repository.response = (_) => playlistLoad.future;
    if (channelLoad != null) repository.response = (_) => channelLoad.future;
    if (lastIndex != null) {
      storage.last[storage.selection!] =
          (channels ?? liveChannels())[lastIndex].identity;
    }
    if (rememberedChannel != null) {
      storage.last[storage.selection!] = rememberedChannel.identity;
      storage.lastDetails[storage.selection!] = rememberedChannel;
    }
    if (cached) {
      for (final item in storage.items) {
        storage.cacheData[item.url] = LivePlaylist(
          channels: channels ?? liveChannels(),
          updatedAt: migratedCache
              ? DateTime.fromMillisecondsSinceEpoch(0)
              : DateTime.now(),
          epgUrls: guide ? const ['https://epg.example/e.xml.gz'] : const [],
        );
      }
    }
    useTvScreen(tester, size: size);
    router = GoRouter(
      initialLocation: path,
      routes: [
        ShellRoute(
          pageBuilder: (_, s, child) => sbPage(
            s,
            SbShell(location: s.uri.path, child: child),
            name: 'shell',
          ),
          routes: [
            GoRoute(
              path: '/',
              pageBuilder: (_, s) => sbSectionPage(s, const Text('首页内容')),
            ),
            GoRoute(
              path: '/live',
              pageBuilder: (_, s) => sbSectionPage(s, const LiveScreen()),
            ),
          ],
        ),
        GoRoute(
          path: '/live/subscriptions',
          pageBuilder: (_, s) => sbPage(s, const LiveSubscriptionsScreen()),
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          liveStorageProvider.overrideWithValue(storage),
          liveRepositoryProvider.overrideWithValue(repository),
          liveClockProvider.overrideWithValue(() => clock),
          playerSettingsStorageProvider.overrideWithValue(
            FakeLiveSettings()..liveUpNext = liveUpNext,
          ),
          videoEngineFactoryProvider.overrideWithValue(({
            required bool hardwareDecode,
          }) {
            final engine = FakeLiveEngine()
              ..pendingOpen = nextOpen
              ..openResponse = openBehavior;
            nextOpen = null;
            engines.add(engine);
            return engine;
          }),
        ],
        child: MaterialApp.router(
          theme: AppTheme.dark,
          debugShowCheckedModeBanner: false,
          routerConfig: router,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(scale)),
            // 不传 router：初始路由是直播设置时，SbRoot 会在首帧构建中切换
            // 背景模式（见报告里的基础层建议），测试里和 sbTestApp 一样不传
            child: SbRoot(
              startHint: false,
              mobile: mobile ?? false,
              child: child!,
            ),
          ),
        ),
      ),
    );
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      router.dispose();
    });
  }

  Future<void> ready(WidgetTester tester) async {
    // No duration is published; IPTV clocks may start at a large live offset.
    for (final ms in [120000, 120250, 120500]) {
      engines.last.positions.add(Duration(milliseconds: ms));
      await tester.pump();
    }
    await settle(tester);
  }

  /// 频道页上按 OK：全屏播放焦点所在的台
  Future<void> watch(WidgetTester tester) async {
    expect(focus(), startsWith('live:channel:'));
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'livePlayer:root');
  }

  /// 播放器：右键唤出控件条，移到「直播设置」，打开直播设置
  Future<void> openSettings(WidgetTester tester) async {
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'livePlayer:channels');
    for (var i = 0; i < 3 && focus() != 'livePlayer:settings'; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'livePlayer:settings');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('直播设置'), findsOneWidget);
    expect(focus(), 'live:add');
  }

  // ───────────────────────── 频道页 ─────────────────────────

  testWidgets('TV: 导航停留切到直播时焦点留在导航，按下键才进频道列表', (tester) async {
    await pumpApp(tester, path: '/');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(focus(), 'nav-home');
    // 很快地经过「片库」（这个测试没有片库页），停在「直播」上
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(router.routerDelegate.currentConfiguration.uri.path, '/live');
    expect(focus(), 'nav-live');

    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), startsWith('live:channel:'));
  });

  testWidgets(
    'TV: channel page focuses remembered channel, OK plays full screen, group browsing keeps picture, back returns to the last channel',
    (tester) async {
      await pumpApp(tester, lastIndex: 28);
      // 直播页是频道列表：不自动播放，焦点在上次看的台上
      expect(engines, isEmpty);
      expect(focus(), 'live:channel:28');
      expect(find.text('上次在看 · ngo5 IPTV · IPv4'), findsOneWidget);
      expect(find.text('选择订阅'), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'live:channel:29');
      await settle(tester);
      // 右侧预览跟着焦点走
      expect(find.text('上次在看 · ngo5 IPTV · IPv4'), findsNothing);
      expect(find.text('30  卫视频道'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowUp);
      await watch(tester);
      expect(engines.single.opens.single, endsWith('/28.m3u8'));
      await ready(tester);

      // 频道面板打开在正在看的台所在的分组
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'livePlayer:channel:25');
      expect(find.text('测试频道 29').hitTestable(), findsWidgets);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'livePlayer:group:卫视频道');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'livePlayer:group:央视频道');
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'livePlayer:channel:0');
      expect(find.byType(LiveChannelRow), findsNWidgets(3));
      expect(engines, hasLength(1)); // Browsing does not change playback.
      await key(tester, LogicalKeyboardKey.select);
      expect(engines.last.opens.single, endsWith('/0.m3u8'));
      expect(focus(), 'livePlayer:root');
      expect(find.byType(LiveChannelRail), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(engines.last.opens.single, endsWith('/29.m3u8'));
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(engines.last.opens.single, endsWith('/0.m3u8'));

      // 返回：先关频道面板（打开面板时信息条已收起），再回到频道页
      await key(tester, LogicalKeyboardKey.select);
      expect(find.byType(LiveChannelRail), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(focus(), 'livePlayer:root');
      expect(find.byType(LiveChannelRail), findsNothing);
      await key(tester, LogicalKeyboardKey.escape);
      expect(engines.every((e) => e.disposed && e.seekCount == 0), isTrue);
      expect(focus(), 'live:channel:0');
      expect(find.text('上次在看 · ngo5 IPTV · IPv4'), findsOneWidget);

      // 频道页的返回交给外壳：先到导航，再回首页
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(focus(), isNot(startsWith('live:')));
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.text('首页内容'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('TV: number keys move focus and preview to a station', (
    tester,
  ) async {
    await pumpApp(tester);
    expect(focus(), 'live:channel:0');
    await key(tester, LogicalKeyboardKey.digit1);
    // 还差一位：右上角显示已输入的台号和对应的台
    expect(find.text('1–'), findsOneWidget);
    expect(find.text('测试频道 1'), findsWidgets);
    await key(tester, LogicalKeyboardKey.digit2);
    await settle(tester);
    expect(focus(), 'live:channel:11');
    expect(find.text('12  卫视频道'), findsOneWidget);
    expect(find.text('1–'), findsNothing);
    expect(engines, isEmpty);

    // 一位数后按 OK 立即跳台（不是全屏播放）
    await key(tester, LogicalKeyboardKey.digit7);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'live:channel:6');
    expect(engines, isEmpty);

    // 不存在的台号：提示，焦点不动
    await key(tester, LogicalKeyboardKey.digit9);
    await tester.sendKeyEvent(LogicalKeyboardKey.digit9);
    await tester.pump();
    expect(find.text('没有这个台'), findsOneWidget);
    await settle(tester);
    expect(focus(), 'live:channel:6');
    expect(find.text('没有 99 频道'), findsOneWidget);

    // 返回键先取消输入
    await key(tester, LogicalKeyboardKey.digit3);
    expect(find.text('3–'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('3–'), findsNothing);
    expect(focus(), 'live:channel:6');
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(focus(), 'live:channel:6');
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: channel and page keys step through the list', (
    tester,
  ) async {
    await pumpApp(tester);
    expect(focus(), 'live:channel:0');
    await key(tester, LogicalKeyboardKey.channelDown);
    expect(focus(), 'live:channel:1');
    await key(tester, LogicalKeyboardKey.pageDown);
    expect(focus(), 'live:channel:2');
    await key(tester, LogicalKeyboardKey.pageUp);
    expect(focus(), 'live:channel:1');
    await key(tester, LogicalKeyboardKey.channelUp);
    await key(tester, LogicalKeyboardKey.channelUp);
    expect(focus(), 'live:channel:29');
    expect(find.text('30  卫视频道'), findsOneWidget);
    // 上键回到分组，下键回到列表
    await key(tester, LogicalKeyboardKey.channelDown);
    expect(focus(), 'live:channel:0');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'live:group:全部');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:channel:0');
    expect(engines, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: 设置里改成上键下一台后，播放器里上下键换台方向反过来', (tester) async {
    await pumpApp(tester, lastIndex: 5, liveUpNext: true);
    expect(focus(), 'live:channel:5');
    await watch(tester);
    expect(engines.last.opens.single, endsWith('/5.m3u8'));
    await ready(tester);
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(engines.last.opens.single, endsWith('/6.m3u8'));
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(engines.last.opens.single, endsWith('/5.m3u8'));
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(engines.last.opens.single, endsWith('/4.m3u8'));
    expect(focus(), 'livePlayer:root');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'TV: exiting the player focuses the last watched channel even in another group',
    (tester) async {
      await pumpApp(tester, lastIndex: 1);
      expect(focus(), 'live:channel:1');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'live:group:全部');
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:group:央视频道');
      await key(tester, LogicalKeyboardKey.select);
      expect(find.byType(LiveChannelRow), findsNWidgets(3));
      expect(focus(), 'live:channel:1');
      await watch(tester);
      expect(engines.single.opens.single, endsWith('/1.m3u8'));
      await ready(tester);
      for (var i = 0; i < 3; i++) {
        await key(tester, LogicalKeyboardKey.channelDown);
      }
      expect(engines.last.opens.single, endsWith('/4.m3u8'));
      await ready(tester);
      // 换台后的信息条不拦截返回键：按一次就回到频道页
      await key(tester, LogicalKeyboardKey.escape);
      // 台 05 不在“央视频道”里：列表切回全部，焦点落在它上面
      expect(focus(), 'live:channel:4');
      expect(find.text('上次在看 · ngo5 IPTV · IPv4'), findsOneWidget);
      expect(find.text('05  卫视频道'), findsOneWidget);
      expect(storage.last.values.single, liveChannels()[4].identity);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('TV: 频道栏里嵌套的玻璃（分组分段、直播设置圆钮）传 GlassOver.glass', (tester) async {
    await pumpApp(tester);
    expect(
      tester
          .widget<SbSegmented<String?>>(find.byType(SbSegmented<String?>))
          .over,
      GlassOver.glass,
    );
    expect(
      tester
          .widget<SbRoundButton>(
            find.widgetWithIcon(SbRoundButton, Icons.tune_rounded),
          )
          .over,
      GlassOver.glass,
    );
  });

  testWidgets('TV: menu key opens quick actions for the focused channel', (
    tester,
  ) async {
    await pumpApp(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('刷新频道列表'), findsOneWidget);
    expect(focus(), 'live:menu:watch');
    await key(tester, LogicalKeyboardKey.select);
    expect(engines.single.opens.single, endsWith('/1.m3u8'));
    expect(focus(), 'livePlayer:root');
    expect(tester.takeException(), isNull);
  });

  // ───────────────────────── 节目单 ─────────────────────────

  /// 测试频道 [n] 第 [i] 档
  EpgProgramme programme(int n, int i) => guideFor(liveChannels()[n - 1])![i];

  String? toast() => SbToast.current.value?.message;

  const phone = Size(390, 844);

  testWidgets('竖屏节目单：手机横屏节目卡转为竖屏后焦点回到原频道', (tester) async {
    await pumpApp(
      tester,
      size: const Size(844, 390),
      mobile: true,
      guide: true,
    );
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:epg:0');
    tester.view.physicalSize = phone;
    await settle(tester);
    expect(find.byType(LiveEpgSlot), findsNothing);
    expect(focus(), 'live:channel:1');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:channel:1:guide');
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏节目单：触摸频道旁的入口查看后两档，预约、取消、返回及播放当前档', (tester) async {
    await pumpApp(tester, size: phone, mobile: true, scale: 1.3, guide: true);
    final secondGuide = find.text('节目单').hitTestable().at(1);
    await tester.tap(secondGuide);
    await settle(tester);
    expect(find.text('测试频道 2 · 节目单'), findsOneWidget);
    expect(find.text('节目 2-2').hitTestable(), findsOneWidget);
    expect(focus(), 'live:guide:0');
    await tester.tap(find.text('节目 2-1'));
    await settle(tester);
    expect(storage.reservationItems.single.title, '节目 2-1');
    expect(storage.reservationItems.single.channel, '测试频道 2');
    expect(find.textContaining('已预约 · 取消预约'), findsOneWidget);
    await tester.tap(find.textContaining('已预约 · 取消预约'));
    await settle(tester);
    expect(storage.reservationItems, isEmpty);
    expect(engines, isEmpty);
    await tester.tap(find.text('返回频道列表'));
    await settle(tester);
    expect(focus(), 'live:channel:1');
    await tester.tap(secondGuide);
    await settle(tester);
    await tester.tap(find.textContaining('正在播出 · 全屏观看'));
    await settle(tester);
    expect(engines.single.opens.single, endsWith('/1.m3u8'));
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏节目单：方向键和确认键查看、预约及取消，系统返回恢复频道焦点', (tester) async {
    await pumpApp(tester, size: phone, mobile: true, guide: true);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:channel:1:guide');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'live:channel:1');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'live:guide:0');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:guide:2');
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems.single.title, '节目 2-2');
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems, isEmpty);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(focus(), 'live:channel:1');
    // 快捷菜单也要打开竖屏浮层，而非请求宽屏预览里的槽位。
    await key(tester, LogicalKeyboardKey.contextMenu);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:menu:epg');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'live:guide:0');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:1');
    expect(engines, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏节目单：开播临界点不能预约旧档，节目耗尽可返回，无数据的频道仍可播放', (tester) async {
    await pumpApp(tester, size: phone, mobile: true, guide: true);
    await tester.tap(find.text('节目单').hitTestable().first);
    await settle(tester);
    clock = programme(1, 1).start;
    await tester.tap(find.text('节目 1-1'));
    await settle(tester);
    expect(storage.reservationItems, isEmpty);
    expect(find.text('节目 1-3'), findsOneWidget);
    // 刚选中的同一档现在正在播出，焦点应随节目移到第一行。
    expect(focus(), 'live:guide:0');
    await tester.tap(find.text('节目 1-3'));
    await settle(tester);
    expect(focus(), 'live:guide:2');
    clock = programme(1, 3).start;
    await tester.pump(const Duration(seconds: 30));
    await settle(tester);
    expect(focus(), 'live:guide:0');
    clock = programme(1, 3).stop;
    await tester.pump(const Duration(seconds: 30));
    await settle(tester);
    expect(find.text('暂无节目单'), findsOneWidget);
    expect(focus(), 'live:guide:back');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'live:channel:0');
    expect(find.text('节目单'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:channel:0');
    await tester.tap(find.text('测试频道 1'));
    await settle(tester);
    expect(engines.single.opens.single, endsWith('/0.m3u8'));
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'TV: 节目单：频道行显示正在播出；右键进入（预览先切台），左右移动大标题跟随，OK 预约 / 取消预约带铃铛，左键或返回回到频道',
    (tester) async {
      await pumpApp(tester, guide: true);
      expect(repository.epgRequests.single, ['https://epg.example/e.xml.gz']);
      expect(focus(), 'live:channel:0');
      // 右侧：台号台名 + 正在播出的节目做大标题 + 三档节目单
      expect(find.text('01  测试频道 1'), findsOneWidget);
      expect(
        find.text('正在播出  ${liveClockText(programme(1, 0).start)}'),
        findsOneWidget,
      );
      expect(
        find.text(liveProgrammeInfo(programme(1, 0), clock)),
        findsOneWidget,
      );
      expect(find.textContaining('已播出 50%'), findsOneWidget);
      // 频道行：正在播出的节目（行里 + 大标题 + 第一档）
      expect(find.text('节目 1-0'), findsNWidgets(3));
      expect(find.text('节目 2-0'), findsOneWidget);
      expect(find.text('节目 1-1'), findsOneWidget);
      expect(find.text('OK 全屏观看'), findsNothing);

      // 下移后马上按右：不等预览停顿，先把预览切到这个台
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(focus(), 'live:channel:1');
      expect(find.text('01  测试频道 1'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:epg:0');
      expect(find.text('02  测试频道 2'), findsOneWidget);
      expect(find.text('节目 2-0'), findsNWidgets(3));
      expect(find.text('OK 全屏观看'), findsOneWidget);
      expect(engines, isEmpty);

      // 右移：大标题换成那一档，说明变成还有多久开始
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:epg:1');
      expect(find.text('节目 2-1'), findsNWidgets(2));
      expect(find.text('节目 2-0'), findsNWidgets(2));
      expect(
        find.text('${liveClockText(programme(2, 1).start)} 开始  还有 30 分钟'),
        findsOneWidget,
      );
      expect(find.text('OK 预约'), findsOneWidget);

      // OK 预约：提示、按键说明变成取消预约，持久化
      await key(tester, LogicalKeyboardKey.select);
      expect(
        toast(),
        '已预约《节目 2-1》，${liveClockText(programme(2, 1).start)} 开播前 1 分钟提醒',
      );
      expect(find.text('OK 取消预约'), findsOneWidget);
      expect(storage.reservationItems.single.channel, '测试频道 2');
      expect(storage.reservationItems.single.title, '节目 2-1');
      expect(engines, isEmpty);
      // 焦点移走后已预约的那一档带铃铛
      expect(find.byIcon(Icons.notifications_rounded), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:epg:2');
      expect(find.text('节目 2-2'), findsNWidgets(2));
      expect(find.byIcon(Icons.notifications_rounded), findsOneWidget);
      // 最后一档按右、上下都原地回弹
      for (final k in [
        LogicalKeyboardKey.arrowRight,
        LogicalKeyboardKey.arrowUp,
        LogicalKeyboardKey.arrowDown,
      ]) {
        await key(tester, k);
        expect(focus(), 'live:epg:2');
      }

      // 左移回到第一档，再按左回到频道列表（落在节目单所属的台上）
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'live:epg:1');
      await key(tester, LogicalKeyboardKey.select);
      expect(toast(), '已取消预约《节目 2-1》');
      expect(storage.reservationItems, isEmpty);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'live:epg:0');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'live:channel:1');
      expect(find.text('节目 2-1'), findsOneWidget);
      expect(find.byIcon(Icons.notifications_rounded), findsNothing);

      // 返回键（遥控器 / 系统返回）也回到频道列表，大标题换回正在播出
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:epg:1');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'live:channel:1');
      expect(find.text('节目 2-1'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:epg:0');
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(focus(), 'live:channel:1');
      // 在频道上按返回仍然交给外壳（回到导航）
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(focus(), isNot(startsWith('live:')));
      expect(engines, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('TV: 两次刷新间节目开播不能预约，焦点回当前档，节目耗尽回频道', (tester) async {
    await pumpApp(tester, guide: true);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:epg:1');
    clock = programme(1, 1).start;
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems, isEmpty);
    expect(engines, isEmpty);
    expect(find.text('节目 1-3'), findsOneWidget);
    expect(focus(), 'live:epg:0');

    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    clock = programme(1, 3).stop;
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems, isEmpty);
    expect(find.byType(LiveEpgSlot), findsNothing);
    expect(focus(), 'live:channel:0');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:channel:1');
  });

  testWidgets('TV: 预约时节目从第三档移到第二档，预约和焦点跟随同一节目', (tester) async {
    await pumpApp(tester, guide: true);
    for (var i = 0; i < 3; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'live:epg:2');
    clock = programme(1, 1).start;
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems.single.title, '节目 1-2');
    expect(focus(), 'live:epg:1');
    expect(find.text('OK 取消预约'), findsOneWidget);
  });

  testWidgets('TV: 按住确认键期间节目单刷新，松开不会预约同一位置的新节目', (tester) async {
    await pumpApp(tester, guide: true);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.select);
    clock = programme(1, 1).start;
    await tester.pump(const Duration(seconds: 30));
    await settle(tester);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.select);
    await settle(tester);
    expect(storage.reservationItems, isEmpty);
    expect(engines, isEmpty);
    expect(focus(), 'live:epg:0');
  });

  testWidgets('TV: 确认时节目单已改名，不能按相同时间或旧下标预约新节目', (tester) async {
    await pumpApp(tester, guide: true);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LiveScreen)),
      listen: false,
    );
    final programmes = container
        .read(liveEpgProvider)!
        .of(liveChannels().first);
    final old = programmes[1];
    programmes[1] = EpgProgramme(
      title: '临时调整',
      start: old.start,
      stop: old.stop,
    );
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems, isEmpty);
    expect(focus(), 'live:epg:0');
    expect(find.text('临时调整'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems.single.title, '临时调整');
  });

  testWidgets('TV: 节目单正在播出按 OK 全屏观看；播放器顶栏、信息条和频道列表显示节目', (tester) async {
    await pumpApp(tester, guide: true, lastIndex: 2);
    expect(focus(), 'live:channel:2');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:epg:0');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'livePlayer:root');
    expect(engines.single.opens.single, endsWith('/2.m3u8'));
    await ready(tester);
    // 信息条：当前节目（开始时间、节目名、进度）和下一个节目
    expect(find.text('节目 3-0'), findsOneWidget);
    expect(find.text('节目 3-1'), findsOneWidget);
    expect(find.text(liveClockText(programme(3, 0).start)), findsOneWidget);
    expect(find.text(liveClockText(programme(3, 1).start)), findsOneWidget);
    // 控件条：顶栏副标题是正在播出的节目
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'livePlayer:channels');
    expect(find.text('03  测试频道 3'), findsOneWidget);
    expect(find.text('节目 3-0'), findsOneWidget);
    expect(find.text('节目 3-1'), findsNothing);
    // 频道列表：行里显示正在播出的节目
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'livePlayer:channel:2');
    for (final n in [1, 2, 3]) {
      expect(find.text('节目 $n-0').hitTestable(), findsOneWidget);
    }
    // 换台后信息条跟着换
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(engines.last.opens.single, endsWith('/3.m3u8'));
    expect(find.text('节目 4-0'), findsOneWidget);
    expect(find.text('节目 4-1'), findsOneWidget);
    // 没有节目单的台：信息条保持原样（线路 · 订阅）
    for (var i = 0; i < 2; i++) {
      await key(tester, LogicalKeyboardKey.arrowUp);
    }
    expect(engines.last.opens.single, endsWith('/1.m3u8'));
    await key(tester, LogicalKeyboardKey.digit2);
    await key(tester, LogicalKeyboardKey.digit5);
    await settle(tester);
    expect(engines.last.opens.single, endsWith('/24.m3u8'));
    expect(find.text('ngo5 IPTV · IPv4'), findsOneWidget);
    expect(find.textContaining('节目 25'), findsNothing);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:24');
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: 频道上的菜单键：全屏观看 / 查看节目单（直播设置、刷新还在）；没有节目单的台按右原地回弹', (
    tester,
  ) async {
    await pumpApp(tester, guide: true);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('02  测试频道 2'), findsWidgets);
    expect(find.text('正在播出：节目 2-0'), findsOneWidget);
    for (final t in ['全屏观看', '查看节目单', '直播设置', '刷新频道列表']) {
      expect(find.text(t), findsOneWidget);
    }
    expect(focus(), 'live:menu:watch');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:menu:epg');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('查看节目单'), findsNothing);
    expect(focus(), 'live:epg:0');
    expect(find.text('02  测试频道 2'), findsOneWidget);
    expect(find.text('节目 2-0'), findsNWidgets(3));
    // 播放键在节目单上也是全屏观看
    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(focus(), 'livePlayer:root');
    expect(engines.single.opens.single, endsWith('/1.m3u8'));
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:1');

    // 没有节目单的台：右侧保持原样，菜单里没有“查看节目单”，按右原地不动
    await key(tester, LogicalKeyboardKey.digit2);
    await key(tester, LogicalKeyboardKey.digit5);
    await settle(tester);
    expect(focus(), 'live:channel:24');
    expect(find.text('25  卫视频道'), findsOneWidget);
    expect(find.text('OK'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:channel:24');
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('25  测试频道 25'), findsOneWidget);
    expect(find.textContaining('正在播出：'), findsNothing);
    expect(focus(), 'live:menu:watch');
    expect(find.text('查看节目单'), findsNothing);
    expect(find.text('刷新频道列表'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:24');
    expect(engines, hasLength(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: 预约的节目开播前 1 分钟提醒；错过提醒时间、节目还在播时提醒开始了；提醒过后清掉', (tester) async {
    await pumpApp(tester, guide: true);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:epg:1');
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems.map((r) => r.title), ['节目 1-1', '节目 1-2']);
    // 还没到提醒时间
    await tester.pump(const Duration(minutes: 5));
    expect(toast(), startsWith('已预约《节目 1-2》'));
    // 开播前 1 分钟：提醒“台名 · 节目”，只清掉这一个
    clock = programme(1, 1).start.subtract(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 5));
    await settle(tester);
    expect(toast(), '预约的节目马上开始：测试频道 1 · 节目 1-1');
    expect(storage.reservationItems.map((r) => r.title), ['节目 1-2']);
    // 设备睡眠错过了提醒时间，节目已经开始但还在播
    clock = programme(1, 2).start.add(const Duration(minutes: 1));
    await tester.pump(const Duration(minutes: 5));
    await settle(tester);
    expect(toast(), '预约的节目开始了：测试频道 1 · 节目 1-2');
    expect(storage.reservationItems, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'TV: first entry loads playlist then shows channels; loading and missing subscriptions stay operable',
    (tester) async {
      final load = Completer<LivePlaylist>();
      await pumpApp(tester, cached: false, playlistLoad: load);
      expect(find.text('正在准备直播'), findsOneWidget);
      expect(engines, isEmpty);
      expect(find.text('直播设置'), findsOneWidget);
      load.complete(
        LivePlaylist(channels: liveChannels(), updatedAt: DateTime.now()),
      );
      await settle(tester);
      expect(focus(), 'live:channel:0');
      await watch(tester);
      expect(engines.single.opens.single, endsWith('/0.m3u8'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Cold entry restores the same station after playlist order and signed URLs change',
    (tester) async {
      const last = LiveChannel(
        name: 'CCTV-6',
        group: '央视频道',
        tvgId: 'cctv6',
        url: 'https://video.example/old.m3u8?token=expired',
      );
      final channels = [
        const LiveChannel(
          name: 'CCTV-1',
          group: '央视频道',
          url: 'https://video.example/first.m3u8',
        ),
        const LiveChannel(
          name: 'CCTV-6',
          group: '央视频道',
          tvgId: 'cctv6',
          url: 'https://video.example/new.m3u8?token=new',
        ),
        const LiveChannel(
          name: 'CCTV-6',
          group: '央视频道',
          tvgId: 'cctv6',
          url: 'https://video.example/backup.m3u8',
        ),
      ];
      await pumpApp(tester, channels: channels, rememberedChannel: last);
      expect(focus(), 'live:channel:1');
      await watch(tester);
      expect(engines.single.opens.single, channels[1].url);
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'livePlayer:channel:1');
      expect(find.text('CCTV-6'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TV: no subscriptions opens settings and adding recovers the channel list',
    (tester) async {
      await pumpApp(tester, empty: true);
      expect(find.text('添加订阅，开始看电视'), findsOneWidget);
      expect(focus(), 'live:stateAction');
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'live:add');
      await key(tester, LogicalKeyboardKey.select);
      expect(find.text('添加直播订阅'), findsOneWidget);
      expect(focus(), 'live:inputName');
      await tester.enterText(find.byType(TextField).first, '我的直播');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'live:inputUrl');
      await tester.enterText(
        find.byType(TextField).last,
        'https://custom.example/live.m3u',
      );
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'live:inputSave');
      await key(tester, LogicalKeyboardKey.select);
      expect(storage.selection, 'https://custom.example/live.m3u');
      expect(find.text('我的直播'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'live:channel:0');
      await watch(tester);
      expect(engines.last.opens.single, endsWith('/0.m3u8'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TV: settings disposes picture, source change resumes playback, returning preserves channel',
    (tester) async {
      await pumpApp(tester, lastIndex: 12);
      await watch(tester);
      await openSettings(tester);
      expect(engines.single.disposed, isTrue);
      await key(tester, LogicalKeyboardKey.escape);
      expect(engines.last.opens.single, endsWith('/12.m3u8'));
      expect(focus(), 'livePlayer:root');
      await openSettings(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'live:use:0');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'live:use:1');
      await key(tester, LogicalKeyboardKey.select);
      await settle(tester);
      expect(storage.selection, liveTestSubscriptions[1].url);
      expect(engines.last.opens.single, endsWith('/0.m3u8'));
      expect(engines.where((e) => !e.disposed), hasLength(1));
      expect(focus(), 'livePlayer:root');
      expect(find.text('添加订阅'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TV: duplicate addresses are lines, metadata excluded, last line restored, channel keys skip lines',
    (tester) async {
      final channels = [
        const LiveChannel(
          name: '2026-08-27 14:06:22',
          group: '更新时间',
          url: 'https://video.example/meta',
        ),
        const LiveChannel(
          name: 'CCTV-1',
          group: '央视频道',
          url: 'https://video.example/one',
        ),
        const LiveChannel(
          name: 'CCTV-1',
          group: '央视频道',
          url: 'https://video.example/backup',
          headers: {'User-Agent': 'IPTV'},
        ),
        const LiveChannel(
          name: 'CCTV-2',
          group: '央视频道',
          url: 'https://video.example/two',
        ),
      ];
      await pumpApp(tester, channels: channels, lastIndex: 2);
      expect(find.byType(LiveChannelRow), findsNWidgets(2));
      expect(find.text('央视频道 · 2 条线路'), findsOneWidget);
      expect(find.textContaining('2026-08-27'), findsNothing);
      await watch(tester);
      expect(engines.single.opens.single, endsWith('/backup'));
      expect(engines.single.headers.single, {'User-Agent': 'IPTV'});
      await key(tester, LogicalKeyboardKey.select);
      expect(find.text('频道  共 2 个'), findsOneWidget);
      expect(find.text('CCTV-1'), findsWidgets);
      expect(find.byType(LiveChannelRow), findsNWidgets(2));
      await key(tester, LogicalKeyboardKey.escape);
      await key(tester, LogicalKeyboardKey.channelDown);
      expect(engines.last.opens.single, endsWith('/two'));
      await key(tester, LogicalKeyboardKey.channelUp);
      expect(engines.last.opens.single, endsWith('/backup'));
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'livePlayer:line');
      expect(find.text('线路 2/2'), findsWidgets);
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'live:choice:1');
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.select);
      expect(engines.last.opens.single, endsWith('/one'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TV: fresh install loads remote JSON then M3U and shows channels',
    (tester) async {
      final catalog = Completer<LiveSourceCatalog>();
      await pumpApp(tester, empty: true, catalogLoad: catalog);
      expect(find.text('正在准备直播'), findsOneWidget);
      expect(engines, isEmpty);
      catalog.complete(liveTestCatalog());
      await settle(tester);
      expect(storage.selection, liveTestRecommendation.url);
      expect(focus(), 'live:channel:0');
      await watch(tester);
      expect(engines.single.opens.single, endsWith('/0.m3u8'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Changed subscription endpoint downloads its new M3U before using borrowed cache',
    (tester) async {
      final channelLoad = Completer<LivePlaylist>();
      await pumpApp(tester, migratedCache: true, channelLoad: channelLoad);
      expect(engines, isEmpty);
      expect(find.text('正在准备直播'), findsOneWidget);
      channelLoad.complete(
        LivePlaylist(
          channels: [
            const LiveChannel(
              name: '新频道',
              group: '分组',
              url: 'https://new.example/video.m3u8',
            ),
          ],
          updatedAt: DateTime.now(),
        ),
      );
      await settle(tester);
      expect(find.text('新频道'), findsWidgets);
      await watch(tester);
      expect(engines.single.opens.single, 'https://new.example/video.m3u8');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Unreachable changed endpoint still falls back to borrowed channel cache',
    (tester) async {
      final channelLoad = Completer<LivePlaylist>();
      await pumpApp(tester, migratedCache: true, channelLoad: channelLoad);
      expect(engines, isEmpty);
      channelLoad.completeError(const FormatException('新订阅暂不可用'));
      await settle(tester);
      await watch(tester);
      expect(engines.single.opens.single, endsWith('/0.m3u8'));
      expect(tester.takeException(), isNull);
    },
  );

  LiveNotifier live(WidgetTester tester) => ProviderScope.containerOf(
    tester.element(find.byType(LiveScreen, skipOffstage: false)),
    listen: false,
  ).read(liveProvider.notifier);

  LivePlaylist playlist(List<LiveChannel> channels) =>
      LivePlaylist(channels: channels, updatedAt: DateTime.now());

  testWidgets('竖屏节目单：后台重读同一清单不关闭浮层，保留节目焦点及预约操作', (tester) async {
    final channels = liveChannels(count: 3);
    await pumpApp(
      tester,
      size: phone,
      mobile: true,
      guide: true,
      channels: channels,
    );
    await tester.tap(find.text('节目单').at(1));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:guide:1');
    final url = storage.selection!;
    storage.cacheData[url] = LivePlaylist(
      channels: [for (final c in channels) LiveChannel.fromJson(c.toJson())],
      epgUrls: storage.cacheData[url]!.epgUrls,
      updatedAt: DateTime.now(),
    );
    repository.catalogResponse = () async => const LiveSourceCatalog([]);
    await live(tester).syncCatalog(force: true);
    await settle(tester);
    expect(find.text('测试频道 2 · 节目单'), findsOneWidget);
    expect(focus(), 'live:guide:1');
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems.single.title, '节目 2-1');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:1');
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏节目单：重排改名仍在原频道，可预约更新后的节目并用新地址观看', (tester) async {
    final channels = liveChannels(count: 3);
    channels[1] = LiveChannel.fromJson({
      ...channels[1].toJson(),
      'tvgId': 'station-b',
    });
    await pumpApp(
      tester,
      size: phone,
      mobile: true,
      guide: true,
      channels: channels,
    );
    await tester.tap(find.text('节目单').at(1));
    await settle(tester);
    final updated = LiveChannel.fromJson({
      ...channels[1].toJson(),
      'name': '更新后的频道',
      'url': 'https://new.example/b',
      'headers': {'Referer': 'new'},
    });
    repository.epg = (channel) => channel.tvgId == updated.tvgId
        ? [
            for (final p in guideFor(channels[1])!)
              EpgProgramme(title: '新${p.title}', start: p.start, stop: p.stop),
          ]
        : guideFor(channel);
    repository.response = (_) async => LivePlaylist(
      channels: [channels[0], channels[2], updated],
      epgUrls: storage.cacheData[storage.selection!]!.epgUrls,
      updatedAt: DateTime.now(),
    );
    await live(tester).refresh(storage.selection!);
    await settle(tester);
    expect(find.text('更新后的频道 · 节目单'), findsOneWidget);
    expect(find.text('节目 2-1'), findsNothing);
    await tester.tap(find.text('新节目 2-1'));
    await settle(tester);
    expect(storage.reservationItems.single.title, '新节目 2-1');
    expect(storage.reservationItems.single.channel, updated.name);
    await key(tester, LogicalKeyboardKey.select);
    expect(storage.reservationItems, isEmpty);
    await key(tester, LogicalKeyboardKey.arrowUp);
    await key(tester, LogicalKeyboardKey.select);
    expect(engines.single.opens.single, updated.url);
    expect(engines.single.headers.single, updated.headers);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:2');
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏节目单：原频道移除即关闭，不在旧位置的另一频道预约或播放', (tester) async {
    final channels = liveChannels(count: 3);
    await pumpApp(
      tester,
      size: phone,
      mobile: true,
      guide: true,
      channels: channels,
    );
    await tester.tap(find.text('节目单').at(1));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:guide:1');
    repository.response = (_) async => playlist([channels[0], channels[2]]);
    await live(tester).refresh(storage.selection!);
    await settle(tester);
    expect(find.byType(LiveCompactGuideSheet), findsNothing);
    expect(storage.reservationItems, isEmpty);
    expect(engines, isEmpty);
    expect(focus(), 'live:channel:0');
    await watch(tester);
    expect(engines.single.opens.single, channels[0].url);
    expect(tester.takeException(), isNull);
  });

  testWidgets('竖屏节目单：切换订阅关闭旧节目单，焦点落在新订阅记忆的频道', (tester) async {
    final channels = liveChannels(count: 4);
    await pumpApp(
      tester,
      size: phone,
      mobile: true,
      guide: true,
      channels: channels,
    );
    await tester.tap(find.text('节目单').at(1));
    await settle(tester);
    expect(find.text('测试频道 2 · 节目单'), findsOneWidget);
    final other = storage.items[1].url;
    await storage.rememberChannel(other, channels.last);
    await live(tester).select(other);
    await settle(tester);
    expect(find.byType(LiveCompactGuideSheet), findsNothing);
    expect(focus(), 'live:channel:3');
    expect(storage.reservationItems, isEmpty);
    expect(engines, isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final viaSettings in [false, true]) {
    testWidgets('TV: 同步重建目录不重播，${viaSettings ? '设置回来续播' : '返回聚焦'}重排后的 B 台', (
      tester,
    ) async {
      final channels = liveChannels(count: 4);
      await pumpApp(tester, channels: channels);
      await watch(tester);
      await key(tester, LogicalKeyboardKey.channelDown);
      final playingB = engines.last;
      expect(playingB.opens.single, channels[1].url);
      // Real catalog sync decodes the cached channels into fresh instances.
      // Don't publish progress: the route result, not stored history, owns B.
      storage.cacheData[storage.selection!] = playlist([
        for (final i in [3, 0, 1, 2])
          LiveChannel.fromJson(channels[i].toJson()),
      ]);
      repository.catalogResponse = () async => const LiveSourceCatalog([]);
      await live(tester).syncCatalog(force: true);
      await settle(tester);
      expect(engines, hasLength(2));
      expect(playingB.disposed, isFalse);
      if (viaSettings) {
        await openSettings(tester);
        await key(tester, LogicalKeyboardKey.escape);
        expect(focus(), 'livePlayer:root');
        expect(engines, hasLength(3));
        expect(engines.last.opens.single, channels[1].url);
      }
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'live:channel:2');
      expect(find.text('上次在看 · ngo5 IPTV · IPv4'), findsOneWidget);
      await watch(tester);
      expect(engines.last.opens.single, channels[1].url);
      expect(tester.takeException(), isNull);
    });
  }

  for (final leaveEarly in [false, true]) {
    testWidgets('TV: 稳定订阅迁移中${leaveEarly ? '提前返回仍恢复 B' : '丢弃旧 open 并按新线路重试'}', (
      tester,
    ) async {
      final old = [
        liveChannels().first,
        const LiveChannel(
          name: 'B',
          group: '旧组',
          tvgId: 'b',
          url: 'https://old.example/b',
        ),
      ];
      await pumpApp(tester, managed: true, channels: old);
      await watch(tester);
      final lateOpen = Completer<void>();
      nextOpen = lateOpen;
      await key(tester, LogicalKeyboardKey.channelDown);
      expect(engines.last.opens.single, old.last.url);
      final moved = LiveSubscription(
        name: '迁移后',
        url: storage.items[1].url,
        id: storage.items.first.id,
      );
      // The target URL used to belong to another subscription, whose fetch
      // (possibly via its own mirror) may finish after the move.
      final oldDownload = Completer<LivePlaylist>();
      repository.response = (_) => oldDownload.future;
      final stale = live(tester).refresh(moved.url);
      // Fake storage does not migrate caches. Seed the same epoch-marked cache
      // that real LiveStorage.applyCatalog copies across the stable ID.
      storage.cacheData[moved.url] = LivePlaylist(
        channels: old,
        updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
      );
      repository.catalogResponse = () async => LiveSourceCatalog([moved]);
      final download = Completer<LivePlaylist>();
      repository.response = (_) => download.future;
      await live(tester).syncCatalog(force: true);
      await settle(tester);
      expect(repository.requests.last, moved.url);
      expect(engines.every((e) => e.disposed), isTrue);
      expect(find.text('返回频道列表'), findsOneWidget);
      lateOpen.completeError(StateError('旧流的迟到错误'));
      oldDownload.complete(playlist([old.first]));
      await stale;
      await settle(tester);
      expect(engines, hasLength(2));
      expect(find.text('返回频道列表'), findsOneWidget);
      if (leaveEarly) {
        await tester.binding.handlePopRoute();
        await settle(tester);
        expect(find.text('返回频道列表'), findsNothing);
      }
      const current = LiveChannel(
        name: 'B 新闻',
        group: '新闻',
        tvgId: 'b',
        url: 'https://new.example/b',
        headers: {'Referer': 'new'},
      );
      const alternate = LiveChannel(
        name: 'B 新闻',
        group: '新闻',
        tvgId: 'b',
        url: 'https://new.example/b2',
      );
      download.complete(
        playlist([old.first, liveChannels()[2], current, alternate]),
      );
      await settle(tester);
      if (leaveEarly) {
        expect(engines, hasLength(2));
        expect(focus(), 'live:channel:2');
        await watch(tester);
      }
      expect(engines, hasLength(3));
      expect(engines.last.opens.single, current.url);
      expect(engines.last.headers.single, current.headers);
      engines.last.errors.add('新线路失败');
      await settle(tester);
      expect(engines.last.opens.single, alternate.url);
      engines.last.errors.add('备用线路失败');
      await settle(tester);
      expect(focus(), 'livePlayer:retry');
      await key(tester, LogicalKeyboardKey.select);
      expect(engines.last.opens.single, alternate.url);
      await ready(tester);
      expect(storage.last, {moved.url: alternate.identity});
      expect(storage.playedUrl, moved.url);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'live:channel:2');
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('TV: 同一帧退出和更新清单，最后频道与失败标记按台映射而不按旧下标', (tester) async {
    final old = liveChannels(count: 3);
    await pumpApp(tester, channels: old);
    await watch(tester);
    engines.last.errors.add('A 台不可用');
    await settle(tester);
    await key(tester, LogicalKeyboardKey.channelDown);
    final response = Completer<LivePlaylist>();
    repository.response = (_) => response.future;
    final refresh = live(tester).refresh(storage.selection!);
    // The pop result has been captured but the underlying page is still hidden.
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    response.complete(playlist([old[1], old[2], old[0]]));
    await refresh;
    await settle(tester);
    expect(engines, hasLength(2));
    expect(focus(), 'live:channel:0');
    final rows = tester.widgetList<LiveChannelRow>(find.byType(LiveChannelRow));
    expect(rows.singleWhere((r) => r.current).station, 0);
    expect(rows.singleWhere((r) => r.failed).station, 2);
    await watch(tester);
    expect(engines.last.opens.single, old[1].url);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: 刷新识别变更的请求头，当前台消失时只切到有效频道，空清单关闭浮层和播放器', (tester) async {
    final old = liveChannels(count: 2);
    await pumpApp(tester, channels: old);
    await watch(tester);
    await key(tester, LogicalKeyboardKey.channelDown);
    final url = storage.selection!;
    final updated = LiveChannel.fromJson({
      ...old.last.toJson(),
      'headers': {'User-Agent': 'new'},
    });
    repository.response = (_) async => playlist([old.first, updated]);
    await live(tester).refresh(url);
    await settle(tester);
    expect(engines, hasLength(3));
    expect(engines.last.opens.single, updated.url);
    expect(engines.last.headers.single, updated.headers);
    repository.response = (_) async => playlist([old.first]);
    await live(tester).refresh(url);
    await settle(tester);
    expect(engines, hasLength(4));
    expect(engines.last.opens.single, old.first.url);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(focus(), 'livePlayer:menu:channels');
    repository.response = (_) async => playlist([]);
    await live(tester).refresh(url);
    await settle(tester);
    expect(find.text('播放设置'), findsNothing);
    expect(find.text('暂无可用频道'), findsOneWidget);
    expect(focus(), 'live:stateAction');
    expect(engines.every((e) => e.disposed), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: 切到另一订阅时不把旧播放器的台或迟到错误写入新订阅', (tester) async {
    final channels = liveChannels(count: 3);
    await pumpApp(tester, channels: channels);
    await watch(tester);
    final lateOpen = Completer<void>();
    nextOpen = lateOpen;
    await key(tester, LogicalKeyboardKey.channelDown);
    final other = storage.items[1].url;
    await storage.rememberChannel(other, channels[2]);
    await live(tester).select(other);
    await settle(tester);
    lateOpen.completeError(StateError('旧订阅的迟到错误'));
    await settle(tester);
    expect(engines.every((e) => e.disposed), isTrue);
    expect(focus(), 'live:channel:2');
    await watch(tester);
    expect(engines.last.opens.single, channels[2].url);
    expect(tester.takeException(), isNull);
  });

  // ───────────────────────── 直播设置 ─────────────────────────

  testWidgets(
    'TV: remote configuration update is reachable and failure retains subscriptions and focus',
    (tester) async {
      await pumpApp(tester, path: '/live/subscriptions');
      expect(focus(), 'live:add');
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:catalogRefresh');
      final load = Completer<LiveSourceCatalog>();
      repository.catalogResponse = () => load.future;
      await key(tester, LogicalKeyboardKey.select);
      expect(find.text('正在同步服务器直播订阅…'), findsOneWidget);
      expect(focus(), 'live:catalogRefresh');
      load.completeError(const FormatException('bad catalog'));
      await settle(tester);
      expect(find.textContaining('继续使用缓存'), findsOneWidget);
      expect(storage.items, hasLength(2));
      expect(focus(), 'live:catalogRefresh');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TV: server removal restores focus from deleted row to configuration update',
    (tester) async {
      final load = Completer<LiveSourceCatalog>();
      await pumpApp(
        tester,
        path: '/live/subscriptions',
        managed: true,
        catalogLoad: load,
      );
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'live:use:0');
      load.complete(LiveSourceCatalog.fromJson([]));
      await settle(tester);
      expect(storage.items, isEmpty);
      expect(focus(), 'live:catalogRefresh');
      expect(find.text('暂无订阅，请添加 M3U 地址'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final size in [const Size(390, 844), const Size(800, 390)]) {
    testWidgets(
      'Remote config settings remains scrollable at $size with large fonts',
      (tester) async {
        await pumpApp(
          tester,
          path: '/live/subscriptions',
          size: size,
          scale: 1.3,
          mobile: true,
        );
        expect(tester.takeException(), isNull);
        await tester.tap(find.text('更新直播配置'));
        await settle(tester);
        expect(tester.takeException(), isNull);
        await tester.drag(
          find.byType(SingleChildScrollView).first,
          const Offset(0, -400),
        );
        await settle(tester);
        expect(find.text('ngo5 IPTV · IPv6'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'TV: cancel add, refresh error preserves cached playback, remove confirmation',
    (tester) async {
      await pumpApp(tester);
      await watch(tester);
      await openSettings(tester);
      await key(tester, LogicalKeyboardKey.select);
      expect(find.text('添加直播订阅'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text('添加直播订阅'), findsNothing);
      expect(focus(), 'live:add');
      repository.response = (_) =>
          Future.error(const FormatException('订阅服务器暂不可用'));
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:subscriptionRefresh:0');
      await key(tester, LogicalKeyboardKey.select);
      expect(find.textContaining('订阅服务器暂不可用'), findsWidgets);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:remove:0');
      await key(tester, LogicalKeyboardKey.select);
      expect(find.text('移除直播订阅'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.text('移除直播订阅'), findsNothing);
      expect(storage.items, hasLength(2));
      await key(tester, LogicalKeyboardKey.escape);
      expect(engines.last.opens.single, endsWith('/0.m3u8'));
      expect(focus(), 'livePlayer:root');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'TV: cold download failure can retry and removal selects another subscription',
    (tester) async {
      final load = Completer<LivePlaylist>();
      await pumpApp(tester, cached: false, playlistLoad: load);
      load.completeError(const FormatException('获取频道失败'));
      await settle(tester);
      expect(find.text('暂无可用频道'), findsOneWidget);
      expect(focus(), 'live:stateAction');
      repository.response = (_) => Future.value(
        LivePlaylist(channels: liveChannels(), updatedAt: DateTime.now()),
      );
      await tester.tap(find.text('重试'));
      await settle(tester);
      expect(focus(), 'live:channel:0');
      await watch(tester);
      expect(engines.last.opens.single, endsWith('/0.m3u8'));
      await openSettings(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'live:remove:0');
      await key(tester, LogicalKeyboardKey.select);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.select);
      expect(storage.items, hasLength(1));
      expect(storage.selection, liveTestSubscriptions[1].url);
      await key(tester, LogicalKeyboardKey.escape);
      await settle(tester);
      expect(engines.last.opens.single, endsWith('/0.m3u8'));
      expect(focus(), 'livePlayer:root');
      expect(tester.takeException(), isNull);
    },
  );

  // ───────────────────────── 播放器：自动线路 ─────────────────────────

  List<LiveChannel> backupChannels() => [
    for (var i = 0; i < 3; i++)
      LiveChannel(
        name: 'CCTV-1',
        group: '央视频道',
        url: 'https://video.example/backup/$i.m3u8',
        headers: {'User-Agent': 'line-$i'},
      ),
    const LiveChannel(
      name: 'CCTV-2',
      group: '央视频道',
      url: 'https://video.example/other.m3u8',
    ),
  ];

  testWidgets(
    'Auto lines: open failures wrap once from remembered line and remember successful backup',
    (tester) async {
      final channels = backupChannels();
      await pumpApp(
        tester,
        channels: channels,
        lastIndex: 1,
        openBehavior: (url) => url.endsWith('/0.m3u8')
            ? Future.value()
            : Future.error(StateError('open failed')),
      );
      await watch(tester);
      expect(engines.map((e) => e.opens.single).toList(), [
        channels[1].url,
        channels[2].url,
        channels[0].url,
      ]);
      expect(engines.take(2).every((e) => e.disposed), isTrue);
      expect(engines.last.headers.single, {'User-Agent': 'line-0'});
      expect(find.text('该频道暂时无法播放'), findsNothing);
      expect(find.text('正在尝试备用线路…'), findsOneWidget);
      await ready(tester);
      expect(storage.last.values.single, channels[0].identity);
      await tester.pump(const Duration(seconds: 60));
      expect(engines, hasLength(3));
      expect(focus(), 'livePlayer:root');
      await settle(tester);
      expect(find.text('正在尝试备用线路…'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Auto lines: timeouts try all lines once, ignore late open and retry resets the cycle',
    (tester) async {
      final channels = backupChannels();
      final firstOpen = Completer<void>();
      await pumpApp(
        tester,
        channels: channels,
        openBehavior: (url) =>
            url == channels[0].url ? firstOpen.future : Future.value(),
      );
      await watch(tester);
      await tester.pump(const Duration(seconds: 26));
      await settle(tester);
      expect(engines, hasLength(2));
      expect(engines.last.opens.single, channels[1].url);
      expect(find.text('该频道暂时无法播放'), findsNothing);
      firstOpen.completeError(StateError('late failure'));
      await settle(tester);
      expect(engines, hasLength(2));
      await tester.pump(const Duration(seconds: 26));
      await settle(tester);
      expect(engines, hasLength(3));
      expect(engines.last.opens.single, channels[2].url);
      await tester.pump(const Duration(seconds: 26));
      await settle(tester);
      expect(find.text('该频道暂时无法播放'), findsOneWidget);
      expect(find.textContaining('已尝试全部 3 条线路'), findsOneWidget);
      expect(engines.every((e) => e.disposed), isTrue);
      expect(focus(), 'livePlayer:retry');
      await tester.pump(const Duration(minutes: 3));
      expect(engines, hasLength(3));
      await key(tester, LogicalKeyboardKey.select);
      expect(engines.last.opens.single, channels[2].url);
      engines.last.errors.add('retry failed');
      await settle(tester);
      // Line 0 still returns the completed failed open; it must be tried again
      // in the new cycle, then fall through to the remaining line 1.
      expect(engines.skip(3).map((e) => e.opens.single).toList(), [
        channels[2].url,
        channels[0].url,
        channels[1].url,
      ]);
      expect(find.text('该频道暂时无法播放'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Auto lines: stalled buffering and subsequent errors exhaust only this channel',
    (tester) async {
      final channels = backupChannels();
      await pumpApp(tester, channels: channels);
      await watch(tester);
      await ready(tester);
      engines.last.buffers.add(true);
      await settle(tester);
      await tester.pump(const Duration(seconds: 26));
      await settle(tester);
      expect(engines.last.opens.single, channels[1].url);
      engines.last.errors.add('decoder failed');
      engines.last.errors.add('duplicate error');
      await settle(tester);
      expect(engines, hasLength(3));
      expect(engines.last.opens.single, channels[2].url);
      await ready(tester);
      expect(storage.last.values.single, channels[2].identity);
      engines.last.errors.add('stream lost');
      await settle(tester);
      expect(find.textContaining('已尝试全部 3 条线路'), findsOneWidget);
      expect(engines, hasLength(3));
      expect(
        engines.map((e) => e.opens.single),
        isNot(contains(channels[3].url)),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Auto lines: channel panel and manual line picker retain focus during fallback',
    (tester) async {
      final channels = backupChannels();
      await pumpApp(tester, channels: channels);
      await watch(tester);
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'livePlayer:channel:0');
      engines.last.errors.add('network failed');
      await settle(tester);
      expect(engines.last.opens.single, channels[1].url);
      expect(focus(), 'livePlayer:channel:0');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'livePlayer:root');
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'livePlayer:line');
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'live:choice:1');
      engines.last.errors.add('network failed');
      await settle(tester);
      expect(engines.last.opens.single, channels[2].url);
      expect(focus(), 'live:choice:1');
      engines.last.errors.add('network failed');
      await settle(tester);
      expect(focus(), 'live:choice:1');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'livePlayer:line');
      expect(find.textContaining('已尝试全部 3 条线路'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'live:channel:0');
      expect(engines.every((e) => e.disposed), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Auto lines: manual choice restarts attempts and channel switching cancels the previous cycle',
    (tester) async {
      final channels = backupChannels();
      final oldOpen = Completer<void>();
      await pumpApp(
        tester,
        channels: channels,
        openBehavior: (url) =>
            url == channels[1].url ? oldOpen.future : Future.value(),
      );
      await watch(tester);
      engines.last.errors.add('network failed');
      await settle(tester);
      expect(engines.last.opens.single, channels[1].url);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'livePlayer:line');
      await key(tester, LogicalKeyboardKey.select);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.select);
      expect(engines.last.opens.single, channels[2].url);
      engines.last.errors.add('manual line failed');
      await settle(tester);
      expect(engines.last.opens.single, channels[0].url);
      await key(tester, LogicalKeyboardKey.channelDown);
      expect(engines.last.opens.single, channels[3].url);
      await ready(tester);
      oldOpen.completeError(StateError('old channel late failure'));
      await settle(tester);
      await tester.pump(const Duration(seconds: 26));
      expect(engines.last.opens.single, channels[3].url);
      expect(find.text('该频道暂时无法播放'), findsNothing);
      await key(tester, LogicalKeyboardKey.channelUp);
      expect(engines.last.opens.single, channels[2].url);
      expect(tester.takeException(), isNull);
    },
  );

  // ───────────────────────── 播放器：按键 / 返回 / 失败 ─────────────────────────

  testWidgets('TV: player number keys and channel keys switch stations', (
    tester,
  ) async {
    await pumpApp(tester);
    await watch(tester);
    expect(engines.single.opens.single, endsWith('/0.m3u8'));
    await key(tester, LogicalKeyboardKey.digit1);
    expect(find.text('1–'), findsOneWidget);
    expect(engines, hasLength(1));
    await key(tester, LogicalKeyboardKey.digit5);
    await settle(tester);
    expect(engines.last.opens.single, endsWith('/14.m3u8'));
    expect(find.text('1–'), findsNothing);
    await key(tester, LogicalKeyboardKey.pageDown);
    expect(engines.last.opens.single, endsWith('/15.m3u8'));
    await key(tester, LogicalKeyboardKey.pageUp);
    expect(engines.last.opens.single, endsWith('/14.m3u8'));
    // 一位数后按 OK 立即换台，不会打开频道列表
    await key(tester, LogicalKeyboardKey.digit4);
    await key(tester, LogicalKeyboardKey.select);
    expect(engines.last.opens.single, endsWith('/3.m3u8'));
    expect(find.byType(LiveChannelRail), findsNothing);
    // 返回键先取消台号输入
    await key(tester, LogicalKeyboardKey.digit9);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('9–'), findsNothing);
    expect(focus(), 'livePlayer:root');
    await tester.pump(const Duration(seconds: 2));
    expect(engines.last.opens.single, endsWith('/3.m3u8'));
    await ready(tester);
    // 信息条还在也不拦截：回到频道页，焦点在最后看的台上
    expect(find.text('04'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'live:channel:3');
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'TV: stale opens, zero duration, hidden controls, retry, timeout and system back',
    (tester) async {
      await pumpApp(tester);
      await watch(tester);
      nextOpen = Completer<void>();
      final oldOpen = nextOpen!;
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowDown);
      oldOpen.completeError(StateError('旧频道迟到的错误'));
      await settle(tester);
      expect(find.text('该频道暂时无法播放'), findsNothing);
      await ready(tester);
      expect(storage.last.values.single, liveChannels()[2].identity);
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(find.text('直播设置'), findsNothing);
      expect(find.text('↑↓  '), findsNothing);
      expect(focus(), 'livePlayer:root');
      await key(tester, LogicalKeyboardKey.select);
      expect(find.byType(LiveChannelRail), findsOneWidget);
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(find.byType(LiveChannelRail), findsNothing);
      expect(focus(), 'livePlayer:root');
      engines.last.errors.add('network failed');
      await settle(tester);
      expect(focus(), 'livePlayer:retry');
      await key(tester, LogicalKeyboardKey.select);
      expect(engines.last.opens.single, endsWith('/2.m3u8'));
      await tester.pump(const Duration(seconds: 26));
      await settle(tester);
      expect(find.text('该频道暂时无法播放'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.channelDown);
      expect(engines.last.opens.single, endsWith('/3.m3u8'));
      // 系统返回：信息条不拦截，直接回到频道页
      await tester.binding.handlePopRoute();
      await settle(tester);
      expect(focus(), 'live:channel:3');
      expect(engines.every((e) => e.disposed), isTrue);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('TV: failed playback exposes settings without exiting live', (
    tester,
  ) async {
    await pumpApp(tester);
    await watch(tester);
    engines.last.errors.add('network timeout');
    await settle(tester);
    expect(find.text('测试频道 1 · ngo5 IPTV · IPv4'), findsOneWidget);
    expect(focus(), 'livePlayer:retry');
    for (var i = 0; i < 3; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'livePlayer:switchSubscription');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('直播设置'), findsOneWidget);
    expect(focus(), 'live:add');
    await key(tester, LogicalKeyboardKey.escape);
    expect(engines.last.opens.single, endsWith('/0.m3u8'));
    expect(focus(), 'livePlayer:root');
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: 播放器里菜单键打开播放设置：频道 / 线路 / 直播设置，线路子菜单返回回到上一级，选中一项全部关掉', (
    tester,
  ) async {
    final channels = backupChannels();
    await pumpApp(tester, channels: channels);
    await watch(tester);
    await ready(tester);
    expect(focus(), 'livePlayer:root');
    // 控件隐藏时按菜单键：播放设置（不是根部的“没有更多操作”提示）
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('播放设置'), findsOneWidget);
    expect(focus(), 'livePlayer:menu:channels');
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('live-menu-channels')),
        matching: find.text('01  CCTV-1'),
      ),
      findsOneWidget,
    );
    expect(find.text('ngo5 IPTV · IPv4'), findsOneWidget);
    expect(toast(), isNull);
    // 线路：叠在上面的二级菜单，返回回到「线路」那一行
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'livePlayer:menu:line');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'live:choice:0');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'livePlayer:menu:line');
    expect(find.text('播放设置'), findsOneWidget);
    // 选中一条线路：整组关掉，换到这条线路
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'live:choice:1');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('播放设置'), findsNothing);
    expect(find.text('当前线路连不上时会自动换到下一条'), findsNothing);
    expect(engines.last.opens.single, channels[1].url);
    expect(focus(), 'livePlayer:root');

    // 电脑键盘上的 M 也是菜单键；「频道」打开频道列表
    await key(tester, LogicalKeyboardKey.keyM);
    expect(focus(), 'livePlayer:menu:channels');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('播放设置'), findsNothing);
    expect(find.byType(LiveChannelRail), findsOneWidget);
    expect(focus(), 'livePlayer:channel:0');
    // 频道栏里的分组分段嵌在频道栏的玻璃里
    expect(
      tester
          .widget<SbSegmented<String?>>(find.byType(SbSegmented<String?>))
          .over,
      GlassOver.glass,
    );
    // 频道列表里按菜单键也是播放设置，返回回到原来的台
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(focus(), 'livePlayer:menu:channels');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'livePlayer:channel:0');
    expect(toast(), isNull);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byType(LiveChannelRail), findsNothing);
    expect(focus(), 'livePlayer:root');

    // 「直播设置」：和控件条上的按钮一样打开直播设置
    await key(tester, LogicalKeyboardKey.contextMenu);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'livePlayer:menu:settings');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('播放设置'), findsNothing);
    expect(focus(), 'live:add');
    expect(engines.every((e) => e.disposed), isTrue);
    expect(toast(), isNull);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'TV: 控件条：直播中时间轴（节目的起止时间）、左侧暂停圆钮；播放键暂停 / 继续，暂停时控件不收起，暂停太久继续时重新连接',
    (tester) async {
      await pumpApp(tester, guide: true);
      await watch(tester);
      // 进入时缓冲胶囊说清楚换到哪个台
      expect(find.text('正在切换到 01 测试频道 1'), findsOneWidget);
      await ready(tester);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      // 右键唤出控件条，焦点在「频道」上；时间轴：直播中 + 正在播出的节目起止时间
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'livePlayer:channels');
      expect(find.text('直播中'), findsOneWidget);
      expect(find.text(liveClockText(programme(1, 0).start)), findsOneWidget);
      expect(find.text(liveClockText(programme(1, 0).stop)), findsOneWidget);
      // 左边是播放 / 暂停圆钮，再往左原地回弹
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'livePlayer:playPause');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'livePlayer:playPause');
      // OK 暂停：圆钮换成播放图标，控件不再自动收起
      final engine = engines.single;
      await key(tester, LogicalKeyboardKey.select);
      expect(engine.pauseCount, 1);
      expect(
        find.widgetWithIcon(SbRoundButton, Icons.play_arrow_rounded),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(focus(), 'livePlayer:playPause');
      expect(find.text('直播中'), findsOneWidget);
      // 播放键继续：不重新连接，5 秒后控件收起
      await key(tester, LogicalKeyboardKey.mediaPlayPause);
      expect(engines, hasLength(1));
      expect(
        find.widgetWithIcon(SbRoundButton, Icons.pause_rounded),
        findsOneWidget,
      );
      await tester.pump(const Duration(seconds: 6));
      await settle(tester);
      expect(find.text('直播中'), findsNothing);
      expect(focus(), 'livePlayer:root');
      // 控件隐藏时也能暂停（电脑上 P），没有回弹提示
      await key(tester, LogicalKeyboardKey.keyP);
      expect(engine.pauseCount, 2);
      expect(find.text('直播中'), findsOneWidget);
      expect(toast(), isNull);
      // 暂停超过 30 秒：继续（空格）时重新连接，回到直播进度
      clock = clock.add(const Duration(minutes: 1));
      await key(tester, LogicalKeyboardKey.space);
      expect(engines, hasLength(2));
      expect(engines.last.opens.single, endsWith('/0.m3u8'));
      expect(find.text('正在连接直播…'), findsOneWidget);
      await ready(tester);
      // 换台：缓冲胶囊是新台的台号台名
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(find.text('正在切换到 02 测试频道 2'), findsOneWidget);
      await settle(tester);
      await ready(tester);
      // 返回键：控件显示时先收起控件，再按一次回到频道页
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'livePlayer:channels');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'livePlayer:root');
      expect(find.text('直播中'), findsNothing);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'live:channel:1');
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Background pause and resume reopen current channel without seeking',
    (tester) async {
      await pumpApp(tester);
      await watch(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      final paused = engines.last;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await settle(tester);
      expect(paused.pauseCount, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await settle(tester);
      expect(paused.disposed, isTrue);
      expect(engines.last.opens.single, endsWith('/1.m3u8'));
      expect(engines.last.seekCount, 0);
      expect(tester.takeException(), isNull);
    },
  );

  // ───────────────────────── 尺寸 / 触屏 ─────────────────────────

  for (final (size, mobile) in [
    (const Size(960, 540), false),
    (const Size(390, 844), true),
    (const Size(800, 390), true),
  ]) {
    testWidgets('Layout and touch playback at $size, text scale 1.3', (
      tester,
    ) async {
      await pumpApp(tester, size: size, scale: 1.3, mobile: mobile);
      expect(tester.takeException(), isNull);
      expect(find.byType(LiveChannelRail), findsOneWidget);
      // 点一下频道直接全屏播放
      await tester.tap(find.text('测试频道 2').first);
      await settle(tester);
      expect(engines.single.opens.single, endsWith('/1.m3u8'));
      await ready(tester);
      await tester.pump(const Duration(seconds: 5));
      await settle(tester);
      // 点画面唤出控件条，再点「频道」打开频道列表
      await tester.tapAt(tester.getCenter(find.byType(Scaffold).last));
      await settle(tester);
      await tester.tap(find.text('频道'));
      await settle(tester);
      expect(find.byType(LiveChannelRail), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('测试频道 3').last);
      await settle(tester);
      expect(engines.last.opens.single, endsWith('/2.m3u8'));
      engines.last.errors.add('network');
      await settle(tester);
      expect(find.text('该频道暂时无法播放'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await key(tester, LogicalKeyboardKey.select);
      await key(tester, LogicalKeyboardKey.escape);
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.byType(LiveChannelRail), findsOneWidget);
      expect(engines.every((e) => e.disposed), isTrue);
      expect(tester.takeException(), isNull);
    });
  }
}
