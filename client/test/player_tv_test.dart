import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/danmaku/danmaku_api.dart';
import 'package:streambox/data/local/danmaku_settings.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/local/player_settings_storage.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/episode.dart';
import 'package:streambox/data/models/playback_resume.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/features/cast/cast_control_screen.dart';
import 'package:streambox/features/cast/cast_picker_sheet.dart';
import 'package:streambox/features/detail/providers/cross_site_provider.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/player/danmaku/danmaku_layer.dart';
import 'package:streambox/features/player/engine/video_engine.dart';
import 'package:streambox/features/player/engine/video_engine_factory.dart';
import 'package:streambox/features/player/playback_takeover.dart';
import 'package:streambox/features/player/player_screen.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/overlays.dart';
import 'package:streambox/ui/root.dart';

import 'support/fake_cast.dart';
import 'support/sb_harness.dart';

/// 默认起播位置：10 分钟，已经过了片头（跳过片头只在前 85 秒出现）
const _at = Duration(minutes: 10, milliseconds: 500);
const _length = Duration(minutes: 90);
const _mixedEpisodes = [
  Episode(name: '预告', url: '   '),
  Episode(name: '第1集', url: 'https://video.example/one'),
  Episode(name: '第2集', url: ''),
  Episode(
    name: '第3集',
    url: 'https://video.example/needs-resolver',
    requiresResolve: true,
  ),
  Episode(name: '第4集', url: 'https://video.example/four'),
  Episode(name: '花絮', url: 'invalid'),
];

void main() {
  late _Engine engine;
  late _History history;
  late GoRouter router;
  PlaybackResume? returnedResume;

  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
    messenger.setMockMethodCallHandler(
      const MethodChannel('window_manager'),
      (_) async => false,
    );
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pump(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await settle(tester);
  }

  String? focus() => FocusManager.instance.primaryFocus?.debugLabel;

  /// 抽屉标题（标题和备注在同一段富文本里，按标题找）
  Finder drawer(String title) =>
      find.byWidgetPredicate((w) => w is SbDrawerHeader && w.title == title);

  /// 模拟真实起播顺序：元数据、退出缓冲、连续时间推进，最后停在 [at]。
  Future<void> startPlayback(
    WidgetTester tester, {
    Duration at = _at,
    Duration duration = _length,
  }) async {
    engine.duration.add(duration);
    engine.playing.add(true);
    engine.buffering.add(false);
    for (final ms in [0, 250, 500]) {
      engine.position.add(Duration(milliseconds: ms));
      await tester.pump();
    }
    engine.position.add(at);
    await tester.pump();
    await settle(tester);
  }

  Future<void> pumpPlayer(
    WidgetTester tester, {
    int count = 3,
    int groups = 2,
    int episode = 0,
    Duration resume = Duration.zero,
    Size size = sbTvSize,
    bool mobile = false,
    double textScale = 1,
    bool ready = true,
    bool startAtDetails = false,
    Duration at = _at,
    List<List<Episode>>? episodes,
    Site? site,
    _Settings? settings,
    List<Override> overrides = const [],
  }) async {
    engine = _Engine();
    history = _History();
    returnedResume = null;
    useTvScreen(tester, size: size);
    router = GoRouter(
      initialLocation: startAtDetails ? '/' : '/player',
      routes: [
        GoRoute(
          path: '/',
          builder: (context, _) => startAtDetails
              ? Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('详情页'),
                      SbButton(
                        label: '继续观看',
                        primary: true,
                        autofocus: true,
                        debugLabel: 'detail-play',
                        onPressed: () async {
                          returnedResume = await context.push<PlaybackResume>(
                            '/player',
                          );
                        },
                      ),
                    ],
                  ),
                )
              : const Text('详情页'),
          routes: [
            GoRoute(
              path: 'player',
              builder: (_, _) => PlayerScreen(
                videoId: 'movie',
                site:
                    site ??
                    Site.fromUrl('https://source.example/api', name: '测试片源'),
                videoTitle: '测试影片：这是一个较长的名字',
                cover: '',
                episodeGroups:
                    episodes ??
                    List.generate(
                      groups,
                      (g) => List.generate(
                        count,
                        (i) => Episode(
                          name: '第 ${i + 1} 集',
                          url: 'https://video.example/$g/$i.m3u8',
                        ),
                      ),
                    ),
                sourceNames: List.generate(
                  episodes?.length ?? groups,
                  (g) => '线路 ${g + 1}',
                ),
                initialEpisodeIndex: episode,
                initialPositionMs: resume.inMilliseconds,
              ),
            ),
          ],
        ),
      ],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          videoEngineFactoryProvider.overrideWithValue(
            ({required bool hardwareDecode}) => engine,
          ),
          playerSettingsStorageProvider.overrideWithValue(
            settings ?? _Settings(),
          ),
          historyStorageProvider.overrideWithValue(history),
          ...overrides,
        ],
        child: MaterialApp.router(
          routerConfig: router,
          theme: AppTheme.dark,
          debugShowCheckedModeBanner: false,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: SbRoot(startHint: false, mobile: mobile, child: child!),
          ),
        ),
      ),
    );
    await settle(tester);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(seconds: 5));
      router.dispose();
    });
    if (ready && !startAtDetails) await startPlayback(tester, at: at);
  }

  /// 从时间轴走到操作栏，再左右移动到 [id] 按钮
  Future<void> focusAction(WidgetTester tester, String id) async {
    if (!(focus() ?? '').startsWith('player:')) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    for (var i = 0; i < 14 && focus() != 'player:$id'; i++) {
      await key(tester, LogicalKeyboardKey.arrowRight);
    }
    expect(focus(), 'player:$id');
  }

  Future<void> openSources(WidgetTester tester) async {
    await focusAction(tester, 'sources');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'playerSource:0');
  }

  testWidgets('进度每 10 秒存一次最新值，停住时不重复写，退出前刷新', (tester) async {
    await pumpPlayer(tester);
    for (var i = 1; i <= 6; i++) {
      engine.position.add(_at + Duration(seconds: i));
      await tester.pump(const Duration(seconds: 1));
    }
    expect(history.saved, isEmpty);
    await tester.pump(const Duration(seconds: 4));
    expect(history.saved.single.positionMs, _at.inMilliseconds + 6000);
    await tester.pump(const Duration(seconds: 20));
    expect(history.saved, hasLength(1));
    engine.position.add(_at + const Duration(seconds: 8));
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    expect(history.saved.last.positionMs, _at.inMilliseconds + 8000);

    engine.position.add(_at + const Duration(seconds: 9));
    await tester.pump();
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(history.saved.last.positionMs, _at.inMilliseconds + 9000);
    await tester.pump(const Duration(seconds: 11));
    expect(history.saved, hasLength(3));
  });

  testWidgets('后台 hidden 和 paused 立即保存，不重复写相同进度', (tester) async {
    await pumpPlayer(tester);
    final lifecycle = tester.binding.handleAppLifecycleStateChanged;
    lifecycle(AppLifecycleState.hidden);
    expect(history.saved.single.positionMs, _at.inMilliseconds);
    lifecycle(AppLifecycleState.paused);
    expect(history.saved, hasLength(1));
    lifecycle(AppLifecycleState.resumed);
    engine.position.add(const Duration(minutes: 5));
    await tester.pump();
    lifecycle(AppLifecycleState.paused);
    lifecycle(AppLifecycleState.resumed);
    expect(history.saved, hasLength(2));
    expect(history.saved.last.positionMs, 300000, reason: '回退后实际位置也能存盘');
  });

  testWidgets('续播等待定位时不存启动值，时钟已在目标附近推进后存实际位置', (tester) async {
    await pumpPlayer(tester, ready: false, resume: _at);
    engine.duration.add(_length);
    await tester.pump();
    expect(engine.seeks, [_at]);
    for (final ms in [0, 250, 500]) {
      engine.position.add(Duration(milliseconds: ms));
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 10));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(history.saved, isEmpty);

    // 关键帧不精确，错过了目标前后 1 秒的窗口。
    for (final ms in [1500, 1750, 2000]) {
      engine.position.add(_at + Duration(milliseconds: ms));
      await tester.pump();
    }
    await tester.pump(const Duration(seconds: 10));
    expect(history.saved.single.positionMs, _at.inMilliseconds + 2000);
  });

  testWidgets('切集仅收到新时长和一次位置回报，退出不把旧时钟记在新一集', (tester) async {
    await pumpPlayer(tester);
    await key(tester, LogicalKeyboardKey.mediaTrackNext);
    engine.duration.add(_length);
    engine.position.add(_at);
    await tester.pump();
    await tester.pump(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
    expect(history.saved.single.episodeIndex, 0);
    expect(history.saved.single.positionMs, _at.inMilliseconds);
  });

  testWidgets('TV: 切线路按名称匹配乱序列表，打开完成后续播，返回保留待恢复进度', (tester) async {
    await pumpPlayer(
      tester,
      episode: 4,
      startAtDetails: true,
      episodes: [
        List.generate(
          5,
          (i) => Episode(
            name: '第${i + 1}集',
            url: 'https://video.example/origin/$i.m3u8',
          ),
        ),
        [
          const Episode(
            name: 'EP1',
            url: 'https://video.example/target/one.m3u8',
          ),
          const Episode(
            name: 'EP005',
            url: 'https://video.example/target/five.m3u8',
          ),
          const Episode(
            name: 'EP2',
            url: 'https://video.example/target/two.m3u8',
          ),
        ],
      ],
    );
    await key(tester, LogicalKeyboardKey.select);
    engine.duration.add(_length);
    engine.position.add(_at);
    await settle(tester);
    await openSources(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    final opening = Completer<void>();
    engine.pendingOpen = opening;
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.opens.last, 'https://video.example/target/five.m3u8');
    expect(drawer('线路'), findsNothing, reason: '选中后抽屉关闭');
    expect(focus(), 'player:sources');
    engine.duration.add(const Duration(minutes: 80));
    await settle(tester);
    expect(engine.seeks, isEmpty, reason: '新视频尚未打开完成');
    opening.complete();
    await settle(tester);
    expect(engine.seeks, [_at]);
    await key(tester, LogicalKeyboardKey.gameButtonB);
    await key(tester, LogicalKeyboardKey.gameButtonB);
    expect(returnedResume?.episodeName, 'EP005');
    expect(returnedResume?.episodeIndex, 1);
    expect(returnedResume?.groupIndex, 1);
    expect(returnedResume?.positionMs, _at.inMilliseconds);
    expect(focus(), 'detail-play');
    expect(tester.takeException(), isNull);
  });

  testWidgets('TV: 缺集线路不能按索引切到另一集，原线路和焦点可继续操作', (tester) async {
    await pumpPlayer(
      tester,
      episode: 1,
      episodes: [
        [
          const Episode(name: '第1集', url: 'https://video.example/one.m3u8'),
          const Episode(name: '第5集', url: 'https://video.example/five.m3u8'),
        ],
        [
          const Episode(name: '第1集', url: 'https://video.example/other1.m3u8'),
          const Episode(name: '第2集', url: 'https://video.example/other2.m3u8'),
        ],
      ],
    );
    await openSources(tester);
    // 打开抽屉就标出缺这一集的线路，不用选了才知道
    expect(find.text('当前线路'), findsOneWidget);
    expect(find.text('没有「第5集」'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.opens, ['https://video.example/five.m3u8']);
    expect(find.textContaining('没有可匹配的「第5集」'), findsOneWidget);
    expect(drawer('线路'), findsOneWidget, reason: '切换失败时抽屉保留');
    await key(tester, LogicalKeyboardKey.gameButtonB);
    expect(drawer('线路'), findsNothing);
    expect(focus(), 'player:sources');
    expect(engine.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动故障切线跳过缺集线路，并按名称续播当前进度', (tester) async {
    await pumpPlayer(
      tester,
      episodes: [
        [const Episode(name: '第05集', url: 'https://video.example/origin.m3u8')],
        [const Episode(name: '第9集', url: 'https://video.example/wrong.m3u8')],
        [
          const Episode(name: 'EP2', url: 'https://video.example/two.m3u8'),
          const Episode(name: 'EP5', url: 'https://video.example/right.m3u8'),
        ],
      ],
    );
    engine.errors.add('线路失效');
    await settle(tester);
    expect(engine.opens.last, 'https://video.example/right.m3u8');
    expect(engine.opens, isNot(contains('https://video.example/wrong.m3u8')));
    expect(find.text('正在切换到 线路 3'), findsOneWidget);
    engine.duration.add(const Duration(minutes: 80));
    await settle(tester);
    expect(engine.seeks.last, _at);
    expect(tester.takeException(), isNull);
  });

  testWidgets('自动切线都失败后，失败面板可以换线路继续看，进度保留', (tester) async {
    await pumpPlayer(tester);
    engine.errors.add('HTTP 403');
    await settle(tester);
    expect(engine.opens.last, 'https://video.example/1/0.m3u8');
    engine.errors.add('HTTP 403');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('这条线路暂时放不了'), findsOneWidget);
    // 原始错误不上面板，换成人话
    expect(find.textContaining('HTTP 403'), findsNothing);
    expect(find.textContaining('线路 2：播放地址已失效'), findsOneWidget);
    expect(find.text('换到 线路 1'), findsOneWidget);
    expect(focus(), 'playerError:sources');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, 'https://video.example/0/0.m3u8');
    expect(find.text('这条线路暂时放不了'), findsNothing);
    engine.duration.add(_length);
    await settle(tester);
    expect(engine.seeks.last, _at);
    expect(tester.takeException(), isNull);
  });

  testWidgets('主动换到下一集仍从头开始，不沿用上一集进度', (tester) async {
    await pumpPlayer(tester, count: 6, episode: 4);
    await focusAction(tester, 'next');
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.opens.last, 'https://video.example/0/5.m3u8');
    engine.duration.add(const Duration(minutes: 80));
    await settle(tester);
    expect(engine.seeks, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('上一集 / 下一集键切集，到头给提示；播放键和菜单键直接生效', (tester) async {
    await pumpPlayer(tester, count: 3, episode: 1);
    await key(tester, LogicalKeyboardKey.bracketRight);
    expect(engine.opens.last, 'https://video.example/0/2.m3u8');
    await key(tester, LogicalKeyboardKey.mediaTrackNext);
    expect(engine.opens.length, 2);
    expect(find.text('已经是最后一集'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.bracketLeft);
    expect(engine.opens.last, 'https://video.example/0/1.m3u8');
    await key(tester, LogicalKeyboardKey.mediaTrackPrevious);
    expect(engine.opens.last, 'https://video.example/0/0.m3u8');
    await key(tester, LogicalKeyboardKey.bracketLeft);
    expect(engine.opens.length, 4);
    expect(find.text('已经是第一集'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(engine.toggleCount, 1);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('播放设置'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('播放设置'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('预览快进：步长 10→30→60 秒加速，松手 0.65 秒后才跳转', (tester) async {
    await pumpPlayer(tester);
    expect(focus(), 'playerProgress', reason: '起播后焦点在时间轴');
    // 操作栏里左右只移动焦点，不快进
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'player:playPause');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'player:rewind');
    expect(engine.seeks, isEmpty);
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'playerProgress');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(find.text('前进 00:10'), findsOneWidget);
    for (var i = 0; i < 9; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 40));
    }
    // 前 8 步每步 10 秒，之后每步 30 秒
    expect(find.text('前进 02:20'), findsOneWidget);
    for (var i = 0; i < 12; i++) {
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await tester.pump(const Duration(milliseconds: 40));
    }
    // 第 21 步起每步 60 秒
    expect(find.text('前进 09:20'), findsOneWidget);
    // 按住多久都不跳转
    await tester.pump(const Duration(seconds: 3));
    expect(engine.seeks, isEmpty);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(milliseconds: 400));
    expect(engine.seeks, isEmpty, reason: '松手后 0.65 秒内还能继续累加');
    await tester.pump(const Duration(milliseconds: 300));
    expect(engine.seeks.single, _at + const Duration(minutes: 9, seconds: 20));
    expect(focus(), 'playerProgress');
    await settle(tester);
    expect(find.text('前进 09:20'), findsNothing);

    // 连按两下后退：累加成 20 秒后一次跳转
    final from = engine.seeks.single;
    engine.position.add(from);
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 200));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.text('后退 00:20'), findsOneWidget);
    expect(engine.seeks.length, 1);
    await tester.pump(const Duration(milliseconds: 700));
    expect(engine.seeks.last, from - const Duration(seconds: 20));
    expect(engine.seeks.length, 2);

    // 预览中按 OK 立即跳转，松开方向键不会再提交一次
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.seeks.length, 3);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 1));
    expect(engine.seeks.length, 3);
    expect(engine.toggleCount, 0, reason: '提交预览不应变成暂停');
  });

  testWidgets('控件隐藏时左右直接预览，返回键取消预览且松键不提交', (tester) async {
    await pumpPlayer(tester);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'playerRoot');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    await settle(tester);
    expect(focus(), 'playerProgress');
    expect(find.text('后退 00:10'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('后退 00:10'), findsNothing);
    expect(focus(), 'playerProgress', reason: '第一次返回只取消预览，控件仍在');
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(engine.seeks, isEmpty);
    expect(find.text('详情页'), findsNothing);
  });

  testWidgets('鼠标点击时间轴跳转，滚轮调音量', (tester) async {
    await pumpPlayer(tester);
    final timeline = find.byKey(const ValueKey('player-timeline'));
    await tester.tapAt(tester.getCenter(timeline));
    await settle(tester);
    expect(engine.seeks.single.inMinutes, inInclusiveRange(40, 50));

    final pointer = TestPointer(1, PointerDeviceKind.mouse);
    await tester.sendEventToBinding(
      pointer.hover(tester.getCenter(find.byType(PlayerScreen))),
    );
    await tester.sendEventToBinding(pointer.scroll(const Offset(0, 40)));
    await settle(tester);
    expect(engine.volumes.last, closeTo(0.95, 0.001));
    expect(find.text('95%'), findsOneWidget);
  });

  testWidgets('鼠标悬停在时间轴上显示那一点的时间，移到两边的时间上不显示', (tester) async {
    await pumpPlayer(tester);
    final timeline = find.byKey(const ValueKey('player-timeline'));
    final center = tester.getCenter(timeline);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: center - const Offset(0, 300));
    await mouse.moveTo(center);
    await tester.pump();
    // 90 分钟的片子，轨道正中间是 45:00；当前在 10:00.5
    expect(find.text('45:00'), findsOneWidget);
    expect(find.text('前进 34:59'), findsOneWidget);
    await mouse.moveTo(
      tester.getRect(timeline).centerLeft + const Offset(20, 0),
    );
    await settle(tester);
    expect(find.text('45:00'), findsNothing);
    expect(engine.seeks, isEmpty, reason: '悬停不跳转');
    await mouse.removePointer();
    await settle(tester);
  });

  testWidgets('回车退出播放后松键不会触发详情页继续观看', (tester) async {
    await pumpPlayer(tester, startAtDetails: true, ready: false, groups: 1);
    expect(focus(), 'detail-play');
    await key(tester, LogicalKeyboardKey.enter);
    expect(find.byType(PlayerScreen), findsOneWidget);
    engine.errors.add('测试网络失败');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(focus(), 'playerError:retry');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'playerError:back');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
    // 按住确认一段时间再松开，复现事件泄漏
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    expect(find.byType(PlayerScreen).hitTestable(), findsOneWidget);
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
    await tester.pump(const Duration(milliseconds: 500));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    await tester.pump();
    expect(find.text('详情页').hitTestable(), findsOneWidget);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(engine.opens.length, 1);
    expect(focus(), 'detail-play');
  });

  testWidgets('隐藏时确认只唤起，暂停不自动收起，返回分层退出', (tester) async {
    await pumpPlayer(tester, count: 1, groups: 1);
    expect(find.byKey(const ValueKey('player-next')), findsNothing);
    expect(find.byKey(const ValueKey('player-previous')), findsNothing);
    expect(find.byKey(const ValueKey('player-episodes')), findsNothing);
    expect(find.byKey(const ValueKey('player-sources')), findsNothing);
    engine.buffering.add(true);
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    expect(focus(), 'playerProgress', reason: '缓冲时控件不收起');
    engine.buffering.add(false);
    await tester.pump();
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(focus(), 'playerRoot');
    await key(tester, LogicalKeyboardKey.enter);
    expect(focus(), 'playerProgress');
    expect(engine.toggleCount, 0, reason: '隐藏时 OK 只唤出控件');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.toggleCount, 1);
    await tester.pump(const Duration(seconds: 8));
    expect(focus(), 'playerProgress', reason: '暂停时控件不自动收起');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'playerRoot');
    expect(find.text('详情页'), findsNothing);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('详情页'), findsOneWidget);
  });

  testWidgets('返回键分层：抽屉 → 预览 → 控件 → 退出并带回续播进度', (tester) async {
    await pumpPlayer(tester, startAtDetails: true, ready: false);
    await key(tester, LogicalKeyboardKey.enter);
    await startPlayback(tester);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('播放设置'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('播放设置'), findsNothing);
    expect(focus(), 'playerProgress');

    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await settle(tester);
    expect(find.text('前进 00:10'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('前进 00:10'), findsNothing);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 1));
    expect(engine.seeks, isEmpty);
    expect(focus(), 'playerProgress');

    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'playerRoot');
    expect(find.byType(PlayerScreen), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(PlayerScreen), findsNothing);
    expect(returnedResume?.positionMs, _at.inMilliseconds);
    expect(returnedResume?.episodeIndex, 0);
    expect(focus(), 'detail-play');
  });

  testWidgets('系统返回先关闭抽屉再收起控件，最后退出播放页', (tester) async {
    await pumpPlayer(tester, count: 1, groups: 1);
    await focusAction(tester, 'settings');
    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text('播放设置'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('播放设置'), findsNothing);
    expect(focus(), 'player:settings');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(focus(), 'playerRoot');
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('详情页'), findsOneWidget);
  });

  testWidgets('前 85 秒出现跳过片头，接过焦点，OK 跳到 1:30', (tester) async {
    await pumpPlayer(tester, at: const Duration(seconds: 20));
    expect(find.text('跳过片头').hitTestable(), findsOneWidget);
    expect(focus(), 'playerSkip');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.seeks.single, const Duration(seconds: 90));
    expect(find.text('跳过片头').hitTestable(), findsNothing);
    expect(focus(), 'playerProgress');
    expect(engine.toggleCount, 0);
  });

  testWidgets('控件收起后跳过片头仍在，OK 直接跳过；下键回到时间轴', (tester) async {
    await pumpPlayer(tester, at: const Duration(seconds: 20));
    expect(focus(), 'playerSkip');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerProgress');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'playerSkip');
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(find.text('跳过片头').hitTestable(), findsOneWidget);
    expect(find.byKey(const ValueKey('player-timeline')), findsOneWidget);
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.seeks.single, const Duration(seconds: 90));
    expect(engine.toggleCount, 0);
  });

  testWidgets('片尾 15 秒出现下一集倒计时，OK 立即播下一集', (tester) async {
    await pumpPlayer(tester, at: _length - const Duration(seconds: 14));
    expect(find.text('下一集').hitTestable(), findsOneWidget);
    expect(find.text('14 秒后自动播放'), findsOneWidget);
    expect(focus(), 'playerNext');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, 'https://video.example/0/1.m3u8');
    expect(find.text('下一集').hitTestable(), findsNothing);
    engine.duration.add(_length);
    await settle(tester);
    expect(engine.seeks, isEmpty, reason: '下一集从头开始');
  });

  testWidgets('倒计时走完自动播下一集', (tester) async {
    await pumpPlayer(tester, at: _length - const Duration(seconds: 14));
    engine.position.add(_length - const Duration(seconds: 5));
    await settle(tester);
    expect(find.text('5 秒后自动播放'), findsOneWidget);
    expect(engine.opens.length, 1);
    engine.position.add(_length);
    await settle(tester);
    expect(engine.opens.last, 'https://video.example/0/1.m3u8');
    expect(find.text('第 2 集'), findsWidgets);
  });

  for (final drag in [false, true]) {
    testWidgets('${drag ? '拖动' : '点击'}时间轴至集尾后自动连播，不对下一集执行旧 seek', (
      tester,
    ) async {
      await pumpPlayer(tester, count: 2);
      final rect = tester.getRect(
        find.byKey(const ValueKey('player-timeline')),
      );
      final end = Offset(rect.right - 32, rect.center.dy);
      if (drag) {
        await tester.dragFrom(rect.center, end - rect.center);
      } else {
        await tester.tapAt(end);
      }
      await settle(tester);
      expect(engine.opens, [
        'https://video.example/0/0.m3u8',
        'https://video.example/0/1.m3u8',
      ]);
      expect(history.saved.single.episodeIndex, 0);
      expect(history.saved.single.positionMs, _length.inMilliseconds);
      await startPlayback(tester, at: const Duration(seconds: 9));
      expect(engine.seeks, isEmpty);
      expect(find.text('00:09'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('遥控器跳过不可播集；抽屉确认空地址保留焦点、当前集和续播', (tester) async {
    await pumpPlayer(
      tester,
      startAtDetails: true,
      episodes: const [_mixedEpisodes],
      episode: 1,
    );
    await key(tester, LogicalKeyboardKey.select);
    await startPlayback(tester);
    expect(find.byKey(const ValueKey('player-previous')), findsNothing);
    await focusAction(tester, 'next');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, _mixedEpisodes[4].url);
    expect(find.byKey(const ValueKey('player-next')), findsNothing);
    expect(focus(), 'playerProgress');
    await key(tester, LogicalKeyboardKey.mediaTrackNext);
    expect(engine.opens.length, 2);
    await key(tester, LogicalKeyboardKey.mediaTrackPrevious);
    expect(engine.opens.last, _mixedEpisodes[1].url);
    await startPlayback(tester);
    expect(engine.seeks, isEmpty);
    await focusAction(tester, 'episodes');
    await key(tester, LogicalKeyboardKey.enter);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.enter);
    expect(drawer('选集'), findsOneWidget);
    expect(focus(), 'playerPanel:2');
    expect(engine.opens.length, 3);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'player:episodes');
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.escape);
    expect(returnedResume?.episodeIndex, 1);
    expect(returnedResume?.positionMs, _at.inMilliseconds);
    expect(history.saved.last.episodeIndex, 1);
    expect(history.saved.last.positionMs, _at.inMilliseconds);
    expect(history.saved.any((h) => h.episodeIndex == 2), isFalse);
  });

  testWidgets('片尾倒计时标出下一可播集；连播后无可播后续时停在播完面板', (tester) async {
    await pumpPlayer(
      tester,
      episodes: const [_mixedEpisodes],
      episode: 1,
      at: _length - const Duration(seconds: 5),
    );
    expect(find.text('第4集').hitTestable(), findsOneWidget);
    expect(focus(), 'playerNext');
    engine.position.add(_length);
    await settle(tester);
    expect(engine.opens, [_mixedEpisodes[1].url, _mixedEpisodes[4].url]);
    await startPlayback(tester, at: _length - const Duration(seconds: 5));
    expect(find.text('下一集').hitTestable(), findsNothing);
    final rect = tester.getRect(find.byKey(const ValueKey('player-timeline')));
    await tester.tapAt(Offset(rect.right - 32, rect.center.dy));
    await settle(tester);
    expect(find.text('第4集看完了'), findsOneWidget);
    expect(focus(), 'playerEnded:replay');
    expect(engine.seeks, [_length], reason: '没有下一集时仍需让当前视频停在结尾');
    await tester.pump(const Duration(seconds: 31));
    expect(find.text('这条线路暂时放不了'), findsNothing);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.enter);
    expect(history.saved.last.episodeIndex, 4);
    expect(history.saved.last.positionMs, _length.inMilliseconds);
    expect(engine.opens.length, 2);
  });

  testWidgets('关闭连播时播完面板指向下一可播集', (tester) async {
    await pumpPlayer(
      tester,
      episodes: const [_mixedEpisodes],
      episode: 1,
      settings: _Settings(autoNext: false),
    );
    engine.position.add(_length);
    await settle(tester);
    expect(find.text('播放第4集'), findsOneWidget);
    expect(focus(), 'playerEnded:next');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, _mixedEpisodes[4].url);
  });

  testWidgets('打开的首集地址为空时显示可操作的失败面板', (tester) async {
    await pumpPlayer(
      tester,
      ready: false,
      episodes: const [
        [Episode(name: '正片', url: '')],
      ],
    );
    expect(engine.opens, isEmpty);
    expect(find.text('这条线路暂时放不了'), findsOneWidget);
    expect(focus(), 'playerError:retry');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await key(tester, LogicalKeyboardKey.enter);
    expect(find.text('详情页'), findsOneWidget);
    expect(history.saved, isEmpty);
  });

  testWidgets('下一集解析期间和失败后忽略旧引擎的进度与时长', (tester) async {
    final api = _ResolvingApi();
    await pumpPlayer(
      tester,
      site: const Site(key: 'jar', name: '插件', type: 3, api: 'csp_Test'),
      startAtDetails: true,
      episodes: const [
        [Episode(name: '第1集', url: 'one'), Episode(name: '第2集', url: 'two')],
      ],
      overrides: [cmsApiProvider.overrideWithValue(api)],
    );
    await key(tester, LogicalKeyboardKey.enter);
    await startPlayback(tester);
    await key(tester, LogicalKeyboardKey.mediaTrackNext);
    expect(api.requests, ['one', 'two']);
    engine.duration.add(_length);
    engine.position.add(_at + const Duration(seconds: 1));
    await settle(tester);
    api.nextResult.complete(const PlayResult(url: ''));
    await settle(tester);
    expect(focus(), 'playerError:retry');
    engine.duration.add(_length);
    engine.position.add(_at + const Duration(seconds: 2));
    await settle(tester);
    await key(tester, LogicalKeyboardKey.escape);
    expect(engine.opens, ['https://video.example/one']);
    expect(history.saved.map((h) => h.episodeIndex), [0]);
    expect(history.saved.single.positionMs, _at.inMilliseconds);
    expect(returnedResume?.episodeIndex, 1);
    expect(returnedResume?.positionMs, 0);
  });

  testWidgets('返回取消倒计时，播完显示面板，可播下一集', (tester) async {
    await pumpPlayer(tester, at: _length - const Duration(seconds: 14));
    expect(focus(), 'playerNext');
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('已取消自动播放下一集'), findsOneWidget);
    expect(find.text('下一集').hitTestable(), findsNothing);
    expect(find.byType(PlayerScreen), findsOneWidget);
    expect(focus(), 'playerProgress');
    engine.position.add(_length);
    await settle(tester);
    expect(engine.opens.length, 1, reason: '取消后不自动播下一集');
    expect(find.text('第 1 集看完了'), findsOneWidget);
    expect(focus(), 'playerEnded:next');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, 'https://video.example/0/1.m3u8');
    expect(find.text('第 1 集看完了'), findsNothing);
  });

  testWidgets('设置里关掉跳过片头：开头不出卡片，焦点留在时间轴', (tester) async {
    await pumpPlayer(
      tester,
      at: const Duration(seconds: 20),
      settings: _Settings(skipIntro: false),
    );
    expect(find.text('跳过片头').hitTestable(), findsNothing);
    expect(focus(), 'playerProgress');
  });

  testWidgets('设置里关掉自动播放下一集：片尾不倒计时，播完显示面板', (tester) async {
    await pumpPlayer(
      tester,
      at: _length - const Duration(seconds: 14),
      settings: _Settings(autoNext: false),
    );
    expect(find.text('下一集').hitTestable(), findsNothing);
    expect(focus(), isNot('playerNext'));
    engine.position.add(_length);
    await settle(tester);
    expect(engine.opens.length, 1, reason: '不自动播下一集');
    expect(find.text('第 1 集看完了'), findsOneWidget);
    expect(focus(), 'playerEnded:next');
  });

  testWidgets('自动字幕可直接关闭，再切到指定轨或恢复自动，焦点跟随当前模式', (tester) async {
    await pumpPlayer(tester);
    expect(find.text('字幕'), findsNothing, reason: '没有字幕轨时不显示入口');
    const zh = SubtitleChoice(id: '1', label: '简体中文');
    const en = SubtitleChoice(id: '2', label: '英文');
    engine.subtitles.add(const [zh, en]);
    await settle(tester);
    await focusAction(tester, 'subtitles');
    await key(tester, LogicalKeyboardKey.select);
    expect(drawer('字幕'), findsOneWidget);
    expect(focus(), 'playerSubtitle:auto');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerSubtitle:off');
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.subtitleCalls, [null], reason: '自动选轨时第一次点关闭就要发送关闭命令');
    expect(find.text('字幕已关闭'), findsOneWidget);

    await focusAction(tester, 'subtitles');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'playerSubtitle:off');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerSubtitle:1');
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.subtitleCalls, [null, zh]);
    expect(find.text('字幕 简体中文'), findsOneWidget);
    expect(drawer('字幕'), findsNothing);
    expect(find.text('简体中文'), findsOneWidget, reason: '按钮显示当前字幕');

    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('字幕'), findsWidgets, reason: '播放设置里也有字幕');
    await key(tester, LogicalKeyboardKey.escape);
    await focusAction(tester, 'subtitles');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'playerSubtitle:1');
    await key(tester, LogicalKeyboardKey.arrowUp);
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'playerSubtitle:auto');
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.subtitleCalls, [null, zh, const SubtitleChoice.auto()]);
    expect(find.text('字幕 自动'), findsOneWidget);
  });

  testWidgets('多音轨时播放设置里出现音轨：焦点在当前音轨，选中后切换并提示', (tester) async {
    await pumpPlayer(tester);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(
      find.byKey(const ValueKey('setting-audio')),
      findsNothing,
      reason: '只有一条音轨（或引擎没报）时不显示入口',
    );
    await key(tester, LogicalKeyboardKey.escape);

    const mandarin = AudioChoice(id: 'a1', label: '国语', detail: 'AAC · 立体声');
    const cantonese = AudioChoice(
      id: 'a2',
      label: '粤语',
      detail: 'AC3 · 5.1 声道',
    );
    engine.audios.add(const [mandarin, cantonese]);
    engine.currentAudio.add(mandarin);
    await settle(tester);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.byKey(const ValueKey('setting-audio')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('setting-audio')));
    await settle(tester);
    expect(drawer('音轨'), findsOneWidget);
    expect(focus(), 'playerAudio:a1');
    expect(find.text('AC3 · 5.1 声道'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerAudio:a2');
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.audioCalls, [cantonese]);
    expect(find.text('音轨 粤语'), findsOneWidget);
    expect(drawer('音轨'), findsNothing);

    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('粤语'), findsOneWidget, reason: '播放设置里显示当前音轨');
    await key(tester, LogicalKeyboardKey.escape);
  });

  testWidgets('填了弹幕服务器：按片名集数找弹幕，控件行进弹幕抽屉，开关和显示方式立即生效', (tester) async {
    final danmaku = DanmakuSettings.memory()..serverUrl = 'http://nas:9321';
    final api = _DanmakuApi();
    await pumpPlayer(
      tester,
      episode: 1,
      overrides: [
        danmakuSettingsProvider.overrideWith((_) => danmaku),
        danmakuApiProvider.overrideWithValue(api),
      ],
    );
    expect(api.queries.single.title, '测试影片：这是一个较长的名字');
    expect(api.queries.single.episode, 2);
    expect(find.byType(DanmakuLayer), findsOneWidget);

    await focusAction(tester, 'danmaku');
    await key(tester, LogicalKeyboardKey.select);
    expect(drawer('弹幕'), findsOneWidget);
    expect(focus(), 'danmaku:toggle');
    expect(find.text('2 条'), findsOneWidget);
    for (var i = 0; i < 3 && focus() != 'danmaku:area'; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'danmaku:area');
    await key(tester, LogicalKeyboardKey.select);
    expect(danmaku.area, 0.75);
    expect(find.text('3/4 屏'), findsOneWidget);
    expect(drawer('弹幕'), findsOneWidget, reason: '调显示方式不关抽屉');
    await key(tester, LogicalKeyboardKey.escape);
    expect(drawer('弹幕'), findsNothing);

    // 换一集：按新的集数找
    await key(tester, LogicalKeyboardKey.mediaTrackNext);
    expect(api.queries.last.episode, 3);

    // 播放设置里也有弹幕，进去关掉
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.byKey(const ValueKey('setting-danmaku')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('setting-danmaku')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('danmaku-toggle')));
    await settle(tester);
    expect(danmaku.enabled, isFalse);
    expect(find.byKey(const ValueKey('danmaku-area')), findsNothing);
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.escape);
  });

  testWidgets('没填弹幕服务器时没有弹幕入口', (tester) async {
    await pumpPlayer(tester);
    expect(find.byKey(const ValueKey('player-danmaku')), findsNothing);
    expect(find.byType(DanmakuLayer), findsNothing);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.byKey(const ValueKey('setting-danmaku')), findsNothing);
    await key(tester, LogicalKeyboardKey.escape);
  });

  testWidgets('选集抽屉定位第88集，每段 30 集，跨段导航到尾集，选中后恢复焦点', (tester) async {
    await pumpPlayer(tester, count: 100, episode: 87);
    await focusAction(tester, 'episodes');
    await key(tester, LogicalKeyboardKey.enter);
    expect(focus(), 'playerPanel:87');
    expect(find.text('61–90'), findsOneWidget);
    expect(find.text('91–100'), findsOneWidget);
    expect(find.text('第 88 集').hitTestable(), findsOneWidget);
    for (var i = 0; i < 14; i++) {
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'playerPanel:99');
    expect(find.text('第 100 集').hitTestable(), findsOneWidget);
    await tester.pump(const Duration(seconds: 6));
    expect(focus(), 'playerPanel:99', reason: '抽屉开着时控件不自动收起');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, 'https://video.example/0/99.m3u8');
    expect(find.text('选集'), findsOneWidget, reason: '只剩操作栏上的选集按钮');
    expect(focus(), 'player:episodes');
    expect(find.byKey(const ValueKey('player-next')), findsNothing);
  });

  testWidgets('设置支持逐层返回并恢复焦点，异步画质发现不改变当前设置项', (tester) async {
    await pumpPlayer(tester, count: 1, groups: 1);
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('播放设置'), findsOneWidget);
    expect(focus(), 'playerSetting:speed');
    await key(tester, LogicalKeyboardKey.enter);
    expect(focus(), 'playerSpeed:1.0×');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerSpeed:1.25×');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'playerSetting:speed', reason: '返回只关上一层');
    await key(tester, LogicalKeyboardKey.enter);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.rates.single, 1.25);
    expect(find.text('播放设置'), findsNothing, reason: '选中后所有抽屉一起关闭');
    expect(focus(), 'playerProgress');
    expect(find.text('1.25×'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.contextMenu);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerSetting:volume');
    expect(find.text('画质'), findsNothing);
    engine.qualities.add(const [
      VideoQuality(id: 'hd', height: 1080),
      VideoQuality(id: 'sd', height: 720),
    ]);
    await settle(tester);
    expect(find.text('画质'), findsOneWidget);
    expect(focus(), 'playerSetting:volume');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'playerProgress');
    expect(engine.toggleCount, 0);
  });

  testWidgets('快速关闭抽屉后连续确认仍进入设置，视频视图不被重建', (tester) async {
    await pumpPlayer(tester, count: 1);
    await focusAction(tester, 'sources');
    await key(tester, LogicalKeyboardKey.enter);
    expect(drawer('线路'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(find.text('播放设置'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await settle(tester);
    expect(focus(), 'playerSpeed:1.0×');
    expect(engine.videoBuildCount, 1);
    expect(engine.toggleCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('切换线路后恢复入口，未知时长的时间轴不会提交跳转', (tester) async {
    await pumpPlayer(tester);
    await openSources(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, 'https://video.example/1/0.m3u8');
    expect(focus(), 'player:sources');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'playerProgress');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await tester.pump(const Duration(seconds: 1));
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.seeks, isEmpty);
  });

  testWidgets('错误时焦点进入重试，重试后焦点仍有效', (tester) async {
    await pumpPlayer(tester, groups: 1);
    engine.errors.add('测试网络失败');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(focus(), 'playerError:retry');
    expect(find.text('这条线路暂时放不了'), findsOneWidget);
    expect(find.textContaining('网络连接中断了'), findsOneWidget);
    expect(find.text('换到 线路 1'), findsNothing);
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.length, 2);
    expect(find.text('这条线路暂时放不了'), findsNothing);
    expect(find.text('正在重新连接 线路 1'), findsOneWidget);
    expect(focus(), 'playerProgress');
    engine.duration.add(_length);
    await settle(tester);
    expect(engine.seeks.last, _at, reason: '重试从刚才的位置接着放');
  });

  testWidgets('线路抽屉标出每条线路有没有这一集', (tester) async {
    await pumpPlayer(
      tester,
      episodes: [
        [
          const Episode(name: '第1集', url: 'https://video.example/a1.m3u8'),
          const Episode(name: '第2集', url: 'https://video.example/a2.m3u8'),
        ],
        [
          const Episode(name: 'EP01', url: 'https://video.example/b1.m3u8'),
          const Episode(name: 'EP02', url: 'https://video.example/b2.m3u8'),
          const Episode(name: 'EP03', url: 'https://video.example/b3.m3u8'),
        ],
        [const Episode(name: '第2集', url: 'https://video.example/c2.m3u8')],
      ],
    );
    await openSources(tester);
    expect(find.text('当前线路'), findsOneWidget);
    expect(find.text('有这一集 · 共 3 集'), findsOneWidget);
    expect(find.text('没有「第1集」'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('抽屉里选中后先打勾，约 0.16 秒后再关上整组抽屉', (tester) async {
    await pumpPlayer(tester, count: 1, groups: 1);
    await focusAction(tester, 'settings');
    await key(tester, LogicalKeyboardKey.enter);
    await key(tester, LogicalKeyboardKey.enter);
    expect(focus(), 'playerSpeed:1.0×');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerSpeed:1.25×');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    expect(engine.rates.last, 1.25, reason: '选中立即生效');
    expect(drawer('播放速度'), findsOneWidget, reason: '先停一下让人看到勾');
    final row = tester.widget<SbOptionRow>(
      find.byKey(const ValueKey('speed-1.25')),
    );
    expect(row.selected, isTrue);
    await settle(tester);
    expect(drawer('播放速度'), findsNothing);
    expect(drawer('播放设置'), findsNothing, reason: '一次关掉整组抽屉');
    expect(focus(), 'player:settings');
    expect(tester.takeException(), isNull);
  });

  testWidgets('控件隐藏、焦点在跳过片头卡片上：上键唤出控件，焦点回到时间轴', (tester) async {
    await pumpPlayer(tester, at: const Duration(seconds: 20));
    expect(focus(), 'playerSkip');
    await tester.pump(const Duration(seconds: 6));
    await settle(tester);
    expect(focus(), 'playerSkip');
    expect(
      find.byKey(const ValueKey('player-settings')).hitTestable(),
      findsNothing,
      reason: '控件已收起',
    );
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'playerProgress');
    expect(
      find.byKey(const ValueKey('player-settings')).hitTestable(),
      findsOneWidget,
    );
    expect(find.text('跳过片头').hitTestable(), findsOneWidget);
    expect(engine.seeks, isEmpty, reason: '上键不触发跳过片头');
  });

  testWidgets('片子太短不出倒计时：播到头也一定出播完面板', (tester) async {
    await pumpPlayer(tester, ready: false);
    await startPlayback(
      tester,
      at: const Duration(seconds: 30),
      duration: const Duration(seconds: 40),
    );
    expect(find.text('下一集').hitTestable(), findsNothing);
    engine.position.add(const Duration(seconds: 40));
    await settle(tester);
    expect(engine.opens.length, 1);
    expect(find.text('第 1 集看完了'), findsOneWidget);
    expect(focus(), 'playerEnded:next');
  });

  testWidgets('停在最后几秒不动（没有暂停、没有缓冲）也算播完', (tester) async {
    await pumpPlayer(tester, ready: false);
    await startPlayback(
      tester,
      at: const Duration(seconds: 38),
      duration: const Duration(seconds: 40),
    );
    engine.playing.add(false);
    await settle(tester);
    expect(find.text('第 1 集看完了'), findsOneWidget);
  });

  List<Override> crossSite(_CrossApi api) => [
    cmsApiProvider.overrideWithValue(api),
    crossSiteSearchSitesProvider.overrideWith((ref) => [_otherSite]),
    crossSiteSitesProvider.overrideWith((ref) => [_otherSite]),
    crossSiteHealthProvider.overrideWith((ref) => const {}),
  ];

  testWidgets('本站只有一条线路：失败后去别的站点找这一集，换过去进度保留，返回带上新站点', (tester) async {
    final api = _CrossApi();
    await pumpPlayer(
      tester,
      groups: 1,
      episode: 1,
      startAtDetails: true,
      overrides: crossSite(api),
    );
    await key(tester, LogicalKeyboardKey.select);
    await startPlayback(tester);
    expect(api.searches, isEmpty, reason: '播放正常时不去别的站点找');
    engine.errors.add('HTTP 404');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('这条线路暂时放不了'), findsOneWidget);
    expect(api.searches, ['片源乙']);
    expect(find.text('换到 片源乙'), findsOneWidget);
    expect(focus(), 'playerError:sources');
    await key(tester, LogicalKeyboardKey.enter);
    expect(engine.opens.last, 'https://other.example/2.m3u8');
    expect(find.text('这条线路暂时放不了'), findsNothing);
    engine.duration.add(_length);
    await settle(tester);
    expect(engine.seeks.last, _at, reason: '换站点后从刚才的位置接着放');
    await key(tester, LogicalKeyboardKey.gameButtonB);
    await key(tester, LogicalKeyboardKey.gameButtonB);
    expect(returnedResume, isA<SourceSwitchResume>());
    final resume = returnedResume! as SourceSwitchResume;
    expect(resume.source.site.name, '片源乙');
    expect(resume.episodeName, '第 2 集');
    expect(resume.episodeIndex, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('别的站点也没有这一集：失败面板退回重试 / 返回', (tester) async {
    final api = _CrossApi(episodes: const ['第 1 集']);
    await pumpPlayer(tester, groups: 1, episode: 1, overrides: crossSite(api));
    engine.errors.add('HTTP 404');
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(api.searches, ['片源乙']);
    expect(find.textContaining('其他片源里也没找到这一集'), findsOneWidget);
    expect(find.textContaining('换到'), findsNothing);
    expect(focus(), 'playerError:retry');
  });

  testWidgets('只有一条线路时「线路」抽屉也能换到别的站点', (tester) async {
    final api = _CrossApi();
    await pumpPlayer(tester, groups: 1, episode: 1, overrides: crossSite(api));
    expect(api.searches, isEmpty);
    await openSources(tester);
    expect(api.searches, ['片源乙'], reason: '打开抽屉才去找');
    expect(find.text('其他片源'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'playerSite:o:m2');
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.opens.last, 'https://other.example/2.m3u8');
    expect(drawer('线路'), findsNothing);
    await startPlayback(tester);
    expect(engine.seeks.last, _at, reason: '换站点后从刚才的位置接着放');
    // 播放时钟连续推进两次才算真正放起来了
    for (final ms in [500, 1000]) {
      engine.position.add(_at + Duration(milliseconds: ms));
      await tester.pump();
    }
    await settle(tester);
    expect(find.text('已换到 片源乙，进度已保留'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('投屏：选好设备后本机暂停，退出后从电视停下的位置接着放', (tester) async {
    final tv = FakeTv();
    await pumpPlayer(
      tester,
      overrides: [
        castDiscoveryFactoryProvider.overrideWithValue(
          () => FakeCastDiscovery([tv.renderer]),
        ),
        castControlFactoryProvider.overrideWithValue((_) => tv),
        castHostProvider.overrideWithValue((_) async => '192.168.1.5'),
      ],
    );
    await focusAction(tester, 'cast');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.tap(find.byKey(ValueKey('cast-device-${tv.renderer.udn}')));
    await settle(tester);
    expect(find.byType(CastControlScreen), findsOneWidget);
    // 公共片源不带请求头：原地址直接给电视
    expect(tv.calls.take(2), ['setUri https://video.example/0/0.m3u8', 'play']);
    expect(find.text('测试影片：这是一个较长的名字'), findsOneWidget);

    // 电视开始放后跳到本机看到的位置
    tv.dur = _length;
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);
    expect(tv.calls, contains('seek ${_at.inSeconds}'));
    tv.pos = const Duration(minutes: 25);
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);

    await tester.tap(find.byKey(const ValueKey('cast-exit')));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(CastControlScreen), findsNothing);
    expect(tv.calls, containsAllInOrder(['stop', 'close']));
    expect(engine.seeks.last, const Duration(minutes: 25));
    expect(history.saved.last.positionMs, 25 * 60 * 1000);
    expect(tester.takeException(), isNull);
  });

  testWidgets('投屏：在电视上换了集，退出后本机换到那一集停住，历史不被旧进度盖掉', (tester) async {
    final tv = FakeTv();
    await pumpPlayer(
      tester,
      overrides: [
        castDiscoveryFactoryProvider.overrideWithValue(
          () => FakeCastDiscovery([tv.renderer]),
        ),
        castControlFactoryProvider.overrideWithValue((_) => tv),
        castHostProvider.overrideWithValue((_) async => '192.168.1.5'),
      ],
    );
    await focusAction(tester, 'cast');
    await key(tester, LogicalKeyboardKey.enter);
    await tester.tap(find.byKey(ValueKey('cast-device-${tv.renderer.udn}')));
    await settle(tester);
    tv.dur = _length;
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);

    // 在电视上换到第 2 集，放到 7 分钟
    await tester.tap(find.byKey(const ValueKey('cast-next')));
    await settle(tester);
    expect(tv.calls, contains('setUri https://video.example/0/1.m3u8'));
    tv.dur = _length;
    tv.pos = const Duration(minutes: 7);
    await tester.pump(const Duration(seconds: 1));
    await settle(tester);

    // 旧播放器迟到的时钟和错误不能触发保存或自动切线。
    final savesBefore = history.saved.length;
    engine.position.add(const Duration(minutes: 12));
    engine.errors.add('旧线路已停');
    await tester.pump(const Duration(seconds: 11));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(engine.opens, hasLength(1));
    expect(
      history.saved.skip(savesBefore).any((h) => h.episodeIndex == 0),
      isFalse,
    );

    await tester.tap(find.byKey(const ValueKey('cast-exit')));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(CastControlScreen), findsNothing);
    expect(engine.opens.last, 'https://video.example/0/1.m3u8');
    // 历史是电视上放到的那一集，不是投屏前本机的第 1 集
    expect(history.saved.last.episodeIndex, 1);
    expect(history.saved.last.positionMs, 7 * 60 * 1000);

    // 换过去的那一集打开后不自己播，按播放才继续
    final pauses = engine.pauseCount;
    engine.duration.add(_length);
    engine.playing.add(true);
    await tester.pump();
    expect(engine.pauseCount, pauses + 1);
    expect(engine.seeks.last, const Duration(minutes: 7));
    engine.position.add(_at);
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    expect(history.saved.last.positionMs, 7 * 60 * 1000);
    expect(tester.takeException(), isNull);
  });

  testWidgets('电视上收到投屏：还在打开的这一集也停下，放掉播放器，不报加载超时', (tester) async {
    await pumpPlayer(tester, ready: false);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(PlayerScreen)),
    );
    container.read(playbackTakeoverProvider.notifier).state++;
    await tester.pump();
    expect(engine.suspendCount, 1);

    // 打开完成、引擎说开始放了：马上又放掉
    engine.duration.add(_length);
    engine.playing.add(true);
    await tester.pump();
    expect(engine.suspendCount, 2);

    // 投屏期间停着不算卡住
    await tester.pump(const Duration(seconds: 31));
    await settle(tester);
    expect(find.textContaining('加载超时'), findsNothing);

    // 回来按播放：接着放，不再被拦
    await key(tester, LogicalKeyboardKey.select);
    expect(engine.suspended, isFalse);
    engine.playing.add(true);
    await tester.pump();
    expect(engine.suspendCount, 2);
    expect(tester.takeException(), isNull);
  });

  for (final size in [
    const Size(320, 640),
    const Size(390, 844),
    const Size(800, 390),
    const Size(960, 540),
  ]) {
    testWidgets('兼容手机竖屏和横屏 $size：触摸拖进度、滚动操作栏及设置抽屉', (tester) async {
      await pumpPlayer(
        tester,
        count: 1,
        size: size,
        mobile: true,
        textScale: 1.3,
      );
      expect(tester.takeException(), isNull);
      await tester.drag(
        find.byKey(const ValueKey('player-timeline')),
        const Offset(20, 0),
      );
      await settle(tester);
      expect(engine.seeks, isNotEmpty);
      // 从时间轴下到操作栏，向右可访问屏幕外的设置按钮
      await focusAction(tester, 'settings');
      expect(
        find.byKey(const ValueKey('player-settings')).hitTestable(),
        findsOneWidget,
      );
      await key(tester, LogicalKeyboardKey.enter);
      await key(tester, LogicalKeyboardKey.enter);
      expect(focus(), 'playerSpeed:1.0×');
      expect(tester.takeException(), isNull);
      await key(tester, LogicalKeyboardKey.escape);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'player:settings');
    });
  }
}

class _Settings extends PlayerSettingsStorage {
  _Settings({this.autoNext = true, this.skipIntro = true});

  @override
  bool get hardwareDecode => true;
  @override
  double get defaultSpeed => 1;
  @override
  bool autoNext;
  @override
  bool skipIntro;
}

class _History extends HistoryStorage {
  final saved = <WatchHistory>[];

  @override
  Future<void> save(WatchHistory history) async => saved.add(history);
}

class _Engine implements VideoEngine, AudioTrackControl, SuspendableEngine {
  Completer<void>? pendingOpen;
  var pauseCount = 0;
  var suspendCount = 0;
  @override
  bool suspended = false;
  final audios = StreamController<List<AudioChoice>>.broadcast();
  final currentAudio = StreamController<AudioChoice?>.broadcast();
  final audioCalls = <AudioChoice>[];
  final position = StreamController<Duration>.broadcast();
  final duration = StreamController<Duration>.broadcast();
  final buffering = StreamController<bool>.broadcast();
  final playing = StreamController<bool>.broadcast();
  final errors = StreamController<String>.broadcast();
  final qualities = StreamController<List<VideoQuality>>.broadcast();
  final subtitles = StreamController<List<SubtitleChoice>>.broadcast();
  final currentSubtitle = StreamController<SubtitleChoice?>.broadcast();
  final subtitleCalls = <SubtitleChoice?>[];
  final opens = <String>[];
  final seeks = <Duration>[];
  final rates = <double>[];
  final volumes = <double>[];
  var toggleCount = 0;
  var videoBuildCount = 0;
  @override
  Stream<Duration> get positionStream => position.stream;
  @override
  Stream<Duration> get durationStream => duration.stream;
  @override
  Stream<bool> get bufferingStream => buffering.stream;
  @override
  Stream<bool> get playingStream => playing.stream;
  @override
  Stream<bool> get completedStream => const Stream.empty();
  @override
  Stream<Duration> get bufferedStream => const Stream.empty();
  @override
  Stream<String> get errorStream => errors.stream;
  @override
  Stream<List<VideoQuality>> get qualitiesStream => qualities.stream;
  @override
  Stream<VideoQuality> get currentQualityStream => const Stream.empty();
  @override
  Widget buildVideoView() {
    videoBuildCount++;
    return const ColoredBox(color: Color(0xFF184B53));
  }

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
  }) async {
    opens.add(url);
    final pending = pendingOpen;
    pendingOpen = null;
    await pending?.future;
  }

  @override
  Future<void> play() async {
    suspended = false;
    playing.add(true);
  }

  @override
  Future<void> pause() async {
    pauseCount++;
    playing.add(false);
  }

  @override
  Future<void> suspend() async {
    suspendCount++;
    suspended = true;
    playing.add(false);
  }

  @override
  Future<void> playOrPause() async {
    suspended = false;
    toggleCount++;
    playing.add(toggleCount.isEven);
  }

  @override
  Future<void> seek(Duration position) async {
    seeks.add(position);
  }

  @override
  Future<void> setRate(double rate) async {
    rates.add(rate);
  }

  @override
  Future<void> setVolume(double v01) async {
    volumes.add(v01);
  }

  @override
  Future<void> setQuality(VideoQuality q) async {}
  @override
  Stream<List<SubtitleChoice>> get subtitlesStream => subtitles.stream;
  @override
  Stream<SubtitleChoice?> get currentSubtitleStream => currentSubtitle.stream;
  @override
  Future<void> setSubtitle(SubtitleChoice? s) async {
    subtitleCalls.add(s);
    currentSubtitle.add(s);
  }

  @override
  Stream<List<AudioChoice>> get audioTracksStream => audios.stream;
  @override
  Stream<AudioChoice?> get currentAudioStream => currentAudio.stream;
  @override
  Future<void> setAudioTrack(AudioChoice a) async {
    audioCalls.add(a);
    currentAudio.add(a);
  }

  @override
  Future<void> dispose() async {
    await Future.wait([
      position.close(),
      duration.close(),
      buffering.close(),
      playing.close(),
      errors.close(),
      qualities.close(),
      subtitles.close(),
      currentSubtitle.close(),
      audios.close(),
      currentAudio.close(),
    ]);
  }
}

const _otherSite = Site(
  key: 'o',
  name: '片源乙',
  type: 3,
  api: 'https://other.example/api',
);

class _ResolvingApi extends CmsApi {
  _ResolvingApi() : super(Dio());
  final nextResult = Completer<PlayResult>();
  final requests = <String>[];

  @override
  Future<PlayResult> resolvePlayUrl({
    required Site site,
    required String flag,
    required String rawUrl,
  }) async {
    requests.add(rawUrl);
    if (rawUrl == 'one') {
      return const PlayResult(url: 'https://video.example/one');
    }
    return nextResult.future;
  }
}

/// 别的站点：搜得到同名影片，详情里集的顺序和本站不一样
class _CrossApi extends CmsApi {
  _CrossApi({this.episodes = const ['第 2 集', '第 1 集']}) : super(Dio());
  final List<String> episodes;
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
        VideoItem(id: 'm2', title: keyword, cover: '', siteKey: site.key),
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
    vodId: 'm2',
    vodName: '测试影片：这是一个较长的名字',
    vodPic: '',
    vodContent: '',
    vodPlayFrom: 'hd',
    vodPlayUrl: [
      for (final name in episodes)
        '$name\$https://other.example/${name.replaceAll(RegExp(r'\D'), '')}.m3u8',
    ].join('#'),
  );
}

/// 假的弹幕服务器：每集两条弹幕
class _DanmakuApi extends DanmakuApi {
  _DanmakuApi() : super(DanmakuServer.parse('http://nas:9321')!);

  final queries = <DanmakuQuery>[];

  @override
  Future<DanmakuResult?> find(DanmakuQuery q, {bool refresh = false}) async {
    queries.add(q);
    const white = Color(0xFFFFFFFF);
    return DanmakuResult(
      DanmakuMatch(
        episodeId: '${q.episode}',
        animeTitle: q.title,
        episodeTitle: '第${q.episode}集',
      ),
      const [
        DanmakuComment(
          time: 0.2,
          text: '前方高能',
          mode: DanmakuMode.scroll,
          color: white,
        ),
        DanmakuComment(
          time: 1,
          text: '好看',
          mode: DanmakuMode.top,
          color: white,
        ),
      ],
    );
  }
}
