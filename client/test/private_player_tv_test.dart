import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/danmaku/danmaku_api.dart';
import 'package:streambox/data/local/danmaku_settings.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/player/danmaku/danmaku_layer.dart';
import 'package:streambox/features/cast/cast_control_screen.dart';
import 'package:streambox/features/cast/cast_picker_sheet.dart';
import 'package:streambox/features/player/engine/video_engine.dart';
import 'package:streambox/features/player/playback_takeover.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/overlays.dart';

import 'support/fake_cast.dart';
import 'support/fake_live.dart';
import 'support/sb_harness.dart';

Duration _s(int seconds) => Duration(seconds: seconds);
const _movie = PrivateItem(
  id: 'item',
  title: '私人影片',
  kind: MediaKind.movie,
  position: Duration(seconds: 12),
  duration: Duration(minutes: 8),
);
final _media = Uri.parse('https://nas.test/library/file.mp4');
final _loopback = Uri.parse('http://127.0.0.1:12345/session');

class _Adapter extends Fake implements PrivateAdapter {
  @override
  Uri get requestRoot => _media.resolve('.');
  final events = <(ReportEvent, Duration, bool)>[];
  int resolves = 0;
  final resolved = <String>[];
  final Map<String, String> auth = const {'X-Private': 'server-only'};
  @override
  Map<String, String> get headers => auth;
  Duration resumePoint = _s(72);
  Future<PrivateStream> Function()? resolveOverride;
  Future<void> Function(ReportEvent)? reportOverride;
  @override
  Future<PrivateStream> resolve(PrivateItem item) async {
    resolves++;
    resolved.add(item.id);
    return await resolveOverride?.call() ??
        PrivateStream(_media, position: resumePoint);
  }

  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async {
    events.add((event, position, paused));
    await reportOverride?.call(event);
  }
}

class _Store extends PrivateStore {
  final checkpoints = <(String, PrivateItem)>[];
  PrivateItem local = _movie.at(_s(48), _movie.duration);
  Completer<void>? write;
  @override
  List<PrivateItem> history(String id) => [local];
  @override
  Future<void> checkpoint(String id, PrivateItem item) async {
    await write?.future;
    checkpoints.add((id, item));
    local = item;
  }
}

class _Settings extends FakeLiveSettings {
  @override
  bool autoNext = true;
}

PrivateItem _ep(int n) => PrivateItem(
  id: 'ep$n',
  title: '第 $n 话',
  kind: MediaKind.episode,
  season: 1,
  episode: n,
  duration: const Duration(minutes: 8),
);

class _Engine extends FakeLiveEngine
    implements AudioTrackControl, AudioPresence {
  final audioStatus = StreamController<AudioStatus>.broadcast();
  final subtitleList = StreamController<List<SubtitleChoice>>.broadcast();
  final audioList = StreamController<List<AudioChoice>>.broadcast();
  final currentAudio = StreamController<AudioChoice?>.broadcast();
  final rates = <double>[];
  final volumes = <double>[];
  final subtitlePicks = <SubtitleChoice?>[];
  final audioPicks = <AudioChoice>[];
  @override
  Stream<List<SubtitleChoice>> get subtitlesStream => subtitleList.stream;
  @override
  Stream<AudioStatus> get audioStatusStream => audioStatus.stream;
  @override
  Stream<List<AudioChoice>> get audioTracksStream => audioList.stream;
  @override
  Stream<AudioChoice?> get currentAudioStream => currentAudio.stream;
  @override
  Future<void> setRate(double rate) async => rates.add(rate);
  @override
  Future<void> setVolume(double v01) async => volumes.add(v01);
  @override
  Future<void> setSubtitle(SubtitleChoice? s) async => subtitlePicks.add(s);
  @override
  Future<void> setAudioTrack(AudioChoice a) async => audioPicks.add(a);

  final seeks = <Duration>[];
  final starts = <Duration>[];
  final durations = StreamController<Duration>.broadcast();
  final playing = StreamController<bool>.broadcast();
  final completed = StreamController<bool>.broadcast();
  bool sendMetadata = true;

  /// 解码器读到的时长（默认和服务器元数据一致）
  Duration? decodedDuration;
  int plays = 0;
  @override
  Stream<Duration> get durationStream => durations.stream;
  @override
  Stream<bool> get playingStream => playing.stream;
  @override
  Stream<bool> get completedStream => completed.stream;
  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
  }) async {
    starts.add(start);
    await super.open(url, headers: headers, start: start);
    if (sendMetadata && !durations.isClosed) {
      durations.add(decodedDuration ?? _movie.duration);
    }
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
    await subtitleList.close();
    await audioList.close();
    await audioStatus.close();
    await currentAudio.close();
    await durations.close();
    await playing.close();
    await completed.close();
  }

  @override
  Future<void> seek(Duration p) async {
    seeks.add(p);
  }

  @override
  Future<void> play() async {
    plays++;
  }
}

class _Harness {
  _Harness([PrivateKind kind = PrivateKind.jellyfin])
    : connection = PrivateConnection(
        id: 'account',
        name: '我的服务器',
        kind: kind,
        // After restart the navigation snapshot deliberately has no NAS path.
        base: Uri.parse('https://nas.test'),
      );
  final PrivateConnection connection;
  _Adapter adapter = _Adapter();
  final store = _Store();
  final settings = _Settings();
  final engines = <_Engine>[];
  final relayArgs = <(Uri, Uri, Map<String, String>)>[];
  final engineTargets = <Uri>[];
  var closedRelays = 0;
  Completer<void>? preparingRelay;
  void Function(_Engine engine)? setupEngine;
  List<Override> extra = const [];
  late ProviderContainer container;

  List<Override> get overrides => [
    ...sbTestOverrides(),
    privateStoreProvider.overrideWithValue(store),
    privateAdapterProvider(connection).overrideWithValue(adapter),
    playerSettingsStorageProvider.overrideWithValue(settings),
    privatePlayerRelayProvider.overrideWithValue((base, url, headers) async {
      relayArgs.add((base, url, headers));
      await preparingRelay?.future;
      return (
        uri: _loopback,
        close: () async {
          closedRelays++;
        },
      );
    }),
    privatePlayerEngineFactoryProvider.overrideWithValue(({
      required hardwareDecode,
      required sessionUri,
    }) {
      engineTargets.add(sessionUri);
      final engine = _Engine();
      setupEngine?.call(engine);
      engines.add(engine);
      return engine;
    }),
    ...extra,
  ];

  Future<void> open(
    WidgetTester t, {
    bool advanceClock = true,
    PrivateItem item = _movie,
    List<PrivateItem> episodes = const [],
  }) async {
    useTvScreen(t);
    await t.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: sbTestApp(
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PrivatePlayerScreen(
                        connection: connection,
                        item: item,
                        episodes: episodes,
                      ),
                    ),
                  );
                },
                child: const Text('打开影片'),
              ),
            ),
          ),
        ),
      ),
    );
    container = ProviderScope.containerOf(t.element(find.text('打开影片')));
    await t.tap(find.text('打开影片'));
    await t.pumpAndSettle();
    if (advanceClock) await advance(t);
  }

  Future<void> advance(WidgetTester t) async {
    final e = engines.last;
    final from = e.seeks.lastOrNull ?? e.starts.lastOrNull ?? Duration.zero;
    for (final second in [0, 1, 2]) {
      e.positions.add(from + _s(second));
    }
    await t.pumpAndSettle();
  }
}

String? _focus() => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

/// 点抽屉里的一项：选中后 0.16 秒才关上整组抽屉
Future<void> _pick(WidgetTester t, String key) async {
  await t.tap(find.byKey(ValueKey(key)));
  await t.pump(const Duration(milliseconds: 200));
  await t.pumpAndSettle();
}

void main() {
  test('路由参数：只有片子的旧写法和带分集的写法都认', () {
    final c = PrivateConnection(
      id: 'a',
      name: 'NAS',
      kind: PrivateKind.webdav,
      base: Uri.parse('https://nas.test'),
    );
    expect(privatePlaybackOf((connection: c, item: _movie))?.episodes, []);
    final eps = [_ep(1), _ep(2)];
    final PrivatePlayback full = (connection: c, item: eps[1], episodes: eps);
    expect(privatePlaybackOf(full)?.item.id, 'ep2');
    expect(privatePlaybackOf(full)?.episodes, eps);
    expect(privatePlaybackOf(_movie), isNull);
    expect(privatePlaybackOf(null), isNull);
  });

  testWidgets('菜单键打开播放设置：倍速、字幕、音轨、音量生效，开着抽屉控件不隐藏', (t) async {
    final h = _Harness();
    await h.open(t);
    final e = h.engines.single;
    e.subtitleList.add(const [
      SubtitleChoice(id: '1', label: '简体中文'),
      SubtitleChoice(id: '2', label: '英文'),
    ]);
    e.audioList.add(const [
      AudioChoice(id: 'a1', label: '国语', detail: 'AAC · 立体声'),
      AudioChoice(id: 'a2', label: '粤语'),
    ]);
    e.currentAudio.add(const AudioChoice(id: 'a1', label: '国语'));
    await t.pump();

    await _key(t, LogicalKeyboardKey.contextMenu);
    expect(find.text('播放设置'), findsOneWidget);
    // 没有分集时不出选集
    expect(
      find.byKey(const ValueKey('private-setting-episodes')),
      findsNothing,
    );
    expect(find.byKey(const ValueKey('private-setting-audio')), findsOneWidget);
    // 抽屉开着时控件不自动隐藏
    await t.pump(_s(8));
    await t.pumpAndSettle();
    expect(find.text('播放设置'), findsOneWidget);
    expect(
      find.byWidgetPredicate((w) => w is SbRoundButton && w.tooltip == '退出播放'),
      findsOneWidget,
    );

    await _pick(t, 'private-setting-speed');
    await _pick(t, 'private-speed-1.5');
    expect(e.rates, [1.5]);
    expect(find.text('播放设置'), findsNothing);

    await _key(t, LogicalKeyboardKey.contextMenu);
    await _pick(t, 'private-setting-audio');
    expect(find.text('AAC · 立体声'), findsOneWidget);
    await _pick(t, 'private-audio-a2');
    expect(e.audioPicks.single.id, 'a2');

    // 控件行上的字幕按钮直接进字幕抽屉
    await _pick(t, 'private-player-subtitles');
    await _pick(t, 'private-subtitle-2');
    expect(e.subtitlePicks.single?.id, '2');
    expect(find.text('英文'), findsOneWidget); // 控件行按钮显示当前字幕

    await _key(t, LogicalKeyboardKey.contextMenu);
    await _pick(t, 'private-setting-volume');
    await _pick(t, 'private-volume-0');
    expect(e.volumes, [0.0]);

    await _key(t, LogicalKeyboardKey.escape);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开影片'), findsOneWidget);
  });

  testWidgets('填了弹幕服务器：按剧名季集找弹幕，没找到时可以重新查找、关掉', (t) async {
    final h = _Harness();
    final danmaku = DanmakuSettings.memory()..serverUrl = 'http://nas:9321';
    final api = _DanmakuApi();
    h.extra = [
      danmakuSettingsProvider.overrideWith((_) => danmaku),
      danmakuApiProvider.overrideWithValue(api),
    ];
    const item = PrivateItem(
      id: 'e5',
      title: '第 5 集',
      kind: MediaKind.episode,
      seriesName: '漫长的季节',
      season: 1,
      episode: 5,
      duration: Duration(minutes: 8),
    );
    await h.open(t, item: item);
    expect(api.calls.single.$1.fileName, '漫长的季节 S01E05');
    expect(api.calls.single.$1.episode, 5);

    await _key(t, LogicalKeyboardKey.select);
    expect(
      find.byKey(const ValueKey('private-player-danmaku')),
      findsOneWidget,
    );
    await _key(t, LogicalKeyboardKey.contextMenu);
    expect(find.text('没有弹幕'), findsOneWidget);
    await _pick(t, 'private-setting-danmaku');
    expect(find.text('没有找到「漫长的季节」的弹幕'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('danmaku-source')));
    await t.pumpAndSettle();
    expect(api.calls.last.$2, isTrue, reason: '重新查找不走缓存');

    await t.tap(find.byKey(const ValueKey('danmaku-toggle')));
    await t.pumpAndSettle();
    expect(danmaku.enabled, isFalse);
    expect(find.byKey(const ValueKey('danmaku-area')), findsNothing);
    for (var i = 0; i < 4 && find.text('打开影片').evaluate().isEmpty; i++) {
      await _key(t, LogicalKeyboardKey.escape);
    }
    expect(find.text('打开影片'), findsOneWidget);
  });

  testWidgets('服务器自带弹幕（弹幕插件）：没填弹幕服务器也出弹幕入口', (t) async {
    final h = _Harness();
    // 关着弹幕：照样看服务器有没有，但不跑弹幕动画（pumpAndSettle 才停得下）
    final danmaku = DanmakuSettings.memory()..enabled = false;
    final server = _DanmakuAdapter();
    h.adapter = server;
    h.extra = [danmakuSettingsProvider.overrideWith((_) => danmaku)];
    await h.open(t);
    expect(server.asked, ['item']);
    expect(find.byType(DanmakuLayer), findsOneWidget);

    await _key(t, LogicalKeyboardKey.select);
    await _pick(t, 'private-player-danmaku');
    expect(find.text('打开后查找这一集的弹幕'), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('danmaku-toggle')));
    await t.pump();
    expect(danmaku.enabled, isTrue);
    expect(find.text('服务器上的弹幕 · 2 条'), findsOneWidget);
    // 关回去再退出，免得弹幕动画让 pumpAndSettle 停不下
    await t.tap(find.byKey(const ValueKey('danmaku-toggle')));
    await t.pumpAndSettle();
    for (var i = 0; i < 4 && find.text('打开影片').evaluate().isEmpty; i++) {
      await _key(t, LogicalKeyboardKey.escape);
    }
    expect(find.text('打开影片'), findsOneWidget);
  });

  testWidgets('剧集：上下集键和选集抽屉换集，倍速跟着走，播完自动播下一集', (t) async {
    final h = _Harness();
    final eps = [_ep(1), _ep(2), _ep(3)];
    await h.open(t, item: eps[0], episodes: eps);
    expect(h.adapter.resolved, ['ep1']);
    await _key(t, LogicalKeyboardKey.contextMenu);
    await _pick(t, 'private-setting-speed');
    await _pick(t, 'private-speed-1.25');

    await _key(t, LogicalKeyboardKey.mediaTrackNext);
    await h.advance(t);
    expect(h.adapter.resolved, ['ep1', 'ep2']);
    expect(h.engines.first.disposed, isTrue);
    expect(
      h.adapter.events.where((e) => e.$1 == ReportEvent.stop),
      hasLength(1),
    );
    // 新一集的解码器沿用这次选的倍速
    expect(h.engines.last.rates, [1.25]);

    await _key(t, LogicalKeyboardKey.mediaTrackPrevious);
    await h.advance(t);
    expect(h.adapter.resolved.last, 'ep1');
    // 第一集再往前：提示，不换
    await _key(t, LogicalKeyboardKey.mediaTrackPrevious);
    expect(h.adapter.resolved, hasLength(3));

    await _key(t, LogicalKeyboardKey.select);
    await _pick(t, 'private-player-episodes');
    expect(find.textContaining('共 3 集'), findsOneWidget);
    await _pick(t, 'private-episode-ep3');
    await h.advance(t);
    expect(h.adapter.resolved.last, 'ep3');
    expect(find.text('第 3 话'), findsNothing); // 控件已收起

    // 最后一集播完：没有下一集，显示播完面板
    h.engines.last.completed.add(true);
    await t.pumpAndSettle();
    expect(find.text('播放完毕'), findsOneWidget);
    expect(find.text('播放下一集'), findsNothing);

    // 从第二集播完：自动接着放第三集
    await _key(t, LogicalKeyboardKey.escape);
    await h.open(t, item: eps[1], episodes: eps);
    h.engines.last.completed.add(true);
    await t.pumpAndSettle();
    expect(find.text('播放完毕'), findsNothing);
    expect(h.adapter.resolved.last, 'ep3');
    await t.pump(_s(5));
    await t.pumpAndSettle();
  });

  testWidgets('关掉自动播放下一集：播完停在播完面板，OK 播下一集', (t) async {
    final h = _Harness()..settings.autoNext = false;
    final eps = [_ep(1), _ep(2)];
    await h.open(t, item: eps[0], episodes: eps);
    h.engines.last.completed.add(true);
    await t.pumpAndSettle();
    expect(find.text('播放完毕'), findsOneWidget);
    expect(find.text('播放下一集'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:play',
    );
    await _key(t, LogicalKeyboardKey.select);
    await h.advance(t);
    expect(h.adapter.resolved, ['ep1', 'ep2']);
    expect(find.text('播放完毕'), findsNothing);
  });

  testWidgets('快速双击片子只打开一个播放器；退出后可以再打开', (t) async {
    final h = _Harness();
    useTvScreen(t);
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Consumer(
            builder: (context, ref, _) => Center(
              child: TextButton(
                onPressed: () => playPrivateTitle(context, ref, (
                  connection: h.connection,
                  item: _movie,
                )),
                child: const Text('播放影片'),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/private-player',
          builder: (_, state) {
            final args = privatePlaybackOf(state.extra)!;
            return PrivatePlayerScreen(
              connection: args.connection,
              item: args.item,
              episodes: args.episodes,
            );
          },
        ),
      ],
    );
    addTearDown(router.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: h.overrides,
        child: sbTestApp(router: router),
      ),
    );
    h.container = ProviderScope.containerOf(t.element(find.text('播放影片')));
    // 第一下推入播放器后它就挂上了（进场动画期间）；第二下仍落在同一张卡片上
    final press = t.widget<TextButton>(find.byType(TextButton)).onPressed!;
    press();
    await t.pump();
    expect(PrivatePlayerScreen.showing, isTrue);
    press();
    await t.pumpAndSettle();
    expect(find.byType(PrivatePlayerScreen), findsOneWidget);
    expect(h.engines, hasLength(1));
    expect(h.adapter.resolves, 1);
    await h.advance(t);
    await _key(t, LogicalKeyboardKey.escape);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.byType(PrivatePlayerScreen), findsNothing);
    expect(PrivatePlayerScreen.showing, isFalse);
    await t.tap(find.text('播放影片'));
    await t.pumpAndSettle();
    expect(h.engines, hasLength(2));
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('WebDAV 按本机记录续播；恢复前不写零，遥控器快进、暂停、退出', (t) async {
    final h = _Harness(PrivateKind.webdav)
      ..setupEngine = (e) => e.sendMetadata = false;
    await h.open(t, advanceClock: false);
    final engine = h.engines.single;
    expect(h.relayArgs.single, (h.adapter.requestRoot, _media, h.adapter.auth));
    expect(h.adapter.requestRoot, isNot(h.connection.base));
    expect(h.engineTargets.single, _loopback);
    expect(engine.opens, [_loopback.toString()]);
    expect(engine.headers, [null]); // NAS 凭证不能进入引擎。
    // 打开时就从续播点开始，不在文件打开后再 seek（多一次读取）。
    expect(engine.starts, [_s(48)]);
    expect(engine.seeks, isEmpty);
    engine.durations.add(_movie.duration);
    await t.pump();
    expect(engine.seeks, isEmpty);
    engine.positions.add(Duration.zero);
    await t.pump(_s(11));
    expect(h.adapter.events, isEmpty);
    expect(h.store.checkpoints, isEmpty);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:back',
    );
    await t.pumpAndSettle();
    expect(h.adapter.events, isEmpty);
    await h.advance(t);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:screen',
    );
    engine.positions.add(Duration.zero); // 延迟到达的旧位置也不能覆盖续播点。
    await t.pump();
    await t.pump(_s(10));
    expect(h.store.checkpoints.single.$2.position, _s(50));
    expect(h.adapter.events.first, (ReportEvent.start, _s(48), false));
    // 控件隐藏时右键先预览：唤出控件、焦点到进度条，松手 0.65 秒后才跳转
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await t.pump(const Duration(milliseconds: 100));
    expect(_focus(), 'privatePlayer:seek');
    expect(find.text('前进 0:10'), findsOneWidget);
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 400));
    expect(engine.seeks, isEmpty, reason: '松手后 0.65 秒内还能继续累加');
    await t.pump(const Duration(milliseconds: 300));
    expect(engine.seeks.single, _s(60));
    engine.positions.add(_s(51)); // 快进前缓存的采样不能覆盖新进度。
    await t.pumpAndSettle();
    // 进度条上没有在预览时 OK 是暂停
    await _key(t, LogicalKeyboardKey.select);
    expect(engine.pauseCount, 1);
    expect(h.adapter.events.last, (ReportEvent.progress, _s(60), true));
    // 下键回到播放按钮；控件展开时左右键是在按钮间移动，OK 才实际快退。
    await _key(t, LogicalKeyboardKey.arrowDown);
    expect(_focus(), 'privatePlayer:play');
    await _key(t, LogicalKeyboardKey.arrowRight);
    await _key(t, LogicalKeyboardKey.select);
    expect(engine.seeks.last, _s(50));
    engine.positions.add(_s(61)); // 快退后同样要过滤旧采样。
    await t.pump();
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('退出播放'), findsNothing);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开影片'), findsOneWidget);
    expect(h.store.checkpoints.last.$1, h.connection.id);
    expect(h.store.checkpoints.last.$2.position, _s(50));
    expect(h.adapter.events.last, (ReportEvent.stop, _s(50), true));
    expect(h.closedRelays, 1);
    expect(engine.disposed, isTrue);
  });

  testWidgets('遥控器按住快进逐级加速，松手才跳一次；返回键先只取消预览', (t) async {
    final h = _Harness();
    await h.open(t);
    final engine = h.engines.single;
    expect(engine.seeks, isEmpty);
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    for (var i = 0; i < 9; i++) {
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(milliseconds: 40));
    }
    // 前 8 步每步 10 秒，之后每步 30 秒
    expect(find.text('前进 2:20'), findsOneWidget);
    expect(_focus(), 'privatePlayer:seek');
    await t.pump(const Duration(seconds: 6));
    expect(engine.seeks, isEmpty, reason: '按住多久都不跳转');
    expect(find.text('前进 2:20'), findsOneWidget, reason: '预览时控件不自动隐藏');
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 700));
    expect(engine.seeks.single, _s(74 + 140));
    await t.pumpAndSettle();
    expect(find.text('前进 2:20'), findsNothing);

    // 预览中按返回：只取消预览，控件和焦点还在；仍按着的键松开也不跳转
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump();
    expect(find.text('后退 0:10'), findsOneWidget);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('后退 0:10'), findsNothing);
    expect(_focus(), 'privatePlayer:seek');
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowLeft);
    await t.pump(const Duration(seconds: 1));
    expect(engine.seeks.length, 1);

    // 播放按钮上按上键回到进度条，OK 暂停
    await _key(t, LogicalKeyboardKey.arrowDown);
    expect(_focus(), 'privatePlayer:play');
    await _key(t, LogicalKeyboardKey.arrowUp);
    expect(_focus(), 'privatePlayer:seek');
    await _key(t, LogicalKeyboardKey.select);
    expect(engine.pauseCount, 1);

    // 快进键在按钮上也能用，焦点不动
    await _key(t, LogicalKeyboardKey.arrowDown);
    await t.sendKeyDownEvent(LogicalKeyboardKey.mediaFastForward);
    await t.sendKeyUpEvent(LogicalKeyboardKey.mediaFastForward);
    await t.pump();
    expect(_focus(), 'privatePlayer:play');
    await t.pump(const Duration(milliseconds: 700));
    expect(engine.seeks.last, _s(74 + 140 + 10));
  });

  for (final (kind, position) in [
    (PrivateKind.emby, 72),
    (PrivateKind.jellyfin, 460), // 已过 95%，仍尊重服务端。
    (PrivateKind.jellyfin, 0),
  ]) {
    testWidgets('$kind 使用新 resolve 的服务端位置（包括从头开始）', (t) async {
      final h = _Harness(kind);
      h.adapter.resumePoint = _s(position);
      await h.open(t);
      expect(h.engines.single.starts, [_s(position)]);
      expect(h.engines.single.seeks, isEmpty);
      expect(h.adapter.events.single, (ReportEvent.start, _s(position), false));
      await _key(t, LogicalKeyboardKey.escape);
    });
  }

  testWidgets('解码器读到的时长更短：打开时按服务器位置，读到时长后收回到片尾', (t) async {
    final h = _Harness()..setupEngine = ((e) => e.decodedDuration = _s(400));
    h.adapter.resumePoint = _s(450);
    await h.open(t);
    expect(h.engines.single.starts, [_s(450)]);
    expect(h.engines.single.seeks, [_s(400)]);
    expect(h.adapter.events.single, (ReportEvent.start, _s(400), false));
    await _key(t, LogicalKeyboardKey.escape);
  });

  for (final position in [0, 72]) {
    testWidgets('仅有元数据或停滞在 $position 秒：不宣告开播，超时可用遥控器重试', (t) async {
      final h = _Harness();
      h.adapter.resumePoint = _s(position);
      await h.open(t, advanceClock: false);
      final e = h.engines.single;
      e.playing.add(true); // isPlaying 也不是画面/时钟推进。
      if (position != 0) {
        // seek 的落点、迟到的旧时钟以及相同落点，不能被拼成时钟推进。
        for (final sample in [position, 0, 1, 2, position, position]) {
          e.positions.add(_s(sample));
        }
      }
      await t.pump();
      expect(find.text('正在打开私人影片'), findsOneWidget);
      await t.pump(_s(31));
      await t.pumpAndSettle();
      expect(find.textContaining('读取超时'), findsOneWidget);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'privatePlayer:retry',
      );
      expect(h.adapter.events, isEmpty);
      expect(h.store.checkpoints, isEmpty);
      expect(e.disposed, isTrue);
      await _key(t, LogicalKeyboardKey.select);
      expect(h.engines.length, 2);
      await h.advance(t);
      expect(h.adapter.events.single, (ReportEvent.start, _s(position), false));
      expect(find.text('正在打开私人影片'), findsNothing);
      await _key(t, LogicalKeyboardKey.escape);
    });
  }

  testWidgets('超时的打开在重试后才返回，不能启动或取消新会话的计时', (t) async {
    final oldOpen = Completer<void>();
    final h = _Harness()..setupEngine = (e) => e.pendingOpen = oldOpen;
    await h.open(t, advanceClock: false);
    expect(h.engines.single.starts, [_s(72)]);
    await t.pump(_s(31));
    await t.pumpAndSettle();
    h.setupEngine = null;
    await _key(t, LogicalKeyboardKey.select);
    expect(h.engines.length, 2);
    oldOpen.complete();
    await t.pump();
    await t.pump(_s(31));
    await t.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:retry',
    );
    expect(h.adapter.events, isEmpty);
    expect(h.store.checkpoints, isEmpty);
    expect(h.closedRelays, 2);
    await _key(t, LogicalKeyboardKey.escape);
  });

  for (final (position, target) in [
    (
      const Duration(milliseconds: 455999),
      const Duration(milliseconds: 455999),
    ),
    (_s(456), Duration.zero), // 恰好 95%
    (Duration.zero, Duration.zero), // 不能退回入口旧快照里的 12 秒
  ]) {
    testWidgets('WebDAV 按本地 $position 决定重看或续播', (t) async {
      final h = _Harness(PrivateKind.webdav);
      h.store.local = _movie.at(position, _movie.duration);
      await h.open(t);
      expect(h.engines.single.starts, [target]);
      expect(h.engines.single.seeks, isEmpty);
      expect(h.adapter.events.single, (ReportEvent.start, target, false));
      await _key(t, LogicalKeyboardKey.escape);
    });
  }

  testWidgets('WebDAV 自然播到 EOF 后退出，从目录再次打开并从零起播', (t) async {
    final h = _Harness(PrivateKind.webdav);
    await h.open(t);
    final first = h.engines.single;
    first.positions.add(_s(479));
    first.playing.add(false);
    await t.pump();
    await t.pump(_s(10));
    expect(h.adapter.events.last, (ReportEvent.progress, _s(479), false));
    expect(find.text('播放完毕'), findsNothing); // >95% and buffering is not EOF.
    first.completed.add(true); // EOF arrives before the final clock tick.
    first.completed.add(true);
    first.positions.add(Duration.zero);
    await t.pumpAndSettle();
    expect(find.text('播放完毕'), findsOneWidget);
    expect(find.bySemanticsLabel('暂停'), findsNothing);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:play',
    );
    expect(first.disposed, isTrue);
    expect(h.adapter.events.last, (ReportEvent.stop, _movie.duration, false));
    expect(h.store.local.position, _movie.duration);
    final events = [...h.adapter.events], writes = h.store.checkpoints.length;
    await _key(
      t,
      LogicalKeyboardKey.mediaPause,
    ); // Idempotent: never replays EOF.
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pump(_s(30));
    expect(find.text('从头重看'), findsOneWidget);
    expect(h.engines, hasLength(1));
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开影片'), findsOneWidget);
    expect(
      h.adapter.events,
      events,
    ); // No periodic progress and no second stop.
    expect(h.store.checkpoints, hasLength(writes));
    await t.tap(find.text('打开影片'));
    await t.pumpAndSettle();
    expect(h.engines.last.seeks, isEmpty);
    expect(h.adapter.events.last.$1, ReportEvent.stop);
    await h.advance(t);
    expect(h.adapter.events.last, (ReportEvent.start, Duration.zero, false));
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.store.local.position, _s(2));
  });

  testWidgets('EOF 后遥控重看等待本机和服务端最终写入，旧书签不会令新场次跳回片尾', (t) async {
    final h = _Harness();
    final stop = Completer<void>(), written = Completer<void>();
    h.adapter.reportOverride = (e) async {
      if (e == ReportEvent.stop) await stop.future;
    };
    await h.open(t);
    h.store.write = written;
    h.engines.single.completed.add(true);
    await t.pumpAndSettle();
    expect(h.adapter.events.map((it) => it.$1), [
      ReportEvent.start,
      ReportEvent.stop,
    ]);
    expect(h.store.checkpoints, isEmpty);
    h.adapter.resumePoint = _movie.duration;
    await _key(t, LogicalKeyboardKey.select); // Replays from zero, new resolve.
    await t.pump(_s(3));
    expect(h.adapter.resolves, 1);
    written.complete();
    await t.pump();
    await t.pump(
      _s(3),
    ); // The route wait is bounded, but the write fence isn't.
    expect(h.adapter.resolves, 1);
    stop.complete();
    await t.pumpAndSettle();
    expect(h.adapter.resolves, 2);
    expect(h.engines.last.seeks, isEmpty);
    expect(h.store.local.position, _movie.duration);
    await h.advance(t);
    expect(h.adapter.events.last, (ReportEvent.start, Duration.zero, false));
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.adapter.events.map((it) => it.$1), [
      ReportEvent.start,
      ReportEvent.stop,
      ReportEvent.start,
      ReportEvent.stop,
    ]);
    expect(h.store.local.position, _s(2));
  });

  testWidgets('媒体播放键在片尾发起重看，等待旧 stop 时返回能取消重看', (t) async {
    final h = _Harness();
    final stop = Completer<void>();
    h.adapter.reportOverride = (e) async {
      if (e == ReportEvent.stop) await stop.future;
    };
    await h.open(t);
    h.engines.single.completed.add(true);
    await t.pumpAndSettle();
    await _key(t, LogicalKeyboardKey.mediaPlay);
    expect(find.text('正在打开私人影片'), findsOneWidget);
    await t.pump(_s(3));
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开影片'), findsOneWidget);
    stop.complete();
    await t.pumpAndSettle();
    expect(h.adapter.resolves, 1);
    expect(h.engines, hasLength(1));
    expect(h.adapter.events.map((it) => it.$1), [
      ReportEvent.start,
      ReportEvent.stop,
    ]);
    expect(h.store.checkpoints.single.$2.position, _movie.duration);
  });

  testWidgets('后台收到解码器 EOF，回到前台只恢复重看焦点，不恢复旧播放器', (t) async {
    final h = _Harness();
    await h.open(t);
    final engine = h.engines.single;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump();
    engine.completed.add(true);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(find.text('播放完毕'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:play',
    );
    expect(engine.plays, 0);
    expect(h.adapter.resolves, 1);
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.adapter.events.map((it) => it.$1), [
      ReportEvent.start,
      ReportEvent.progress,
      ReportEvent.stop,
    ]);
  });

  testWidgets('开启连播时后台 EOF 只收尾一次，前台按确认才播下一集', (t) async {
    final h = _Harness();
    final eps = [_ep(1), _ep(2)];
    await h.open(t, item: eps.first, episodes: eps);
    final engine = h.engines.single;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    engine.completed
      ..add(true)
      ..add(true);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();

    expect(engine.disposed, isTrue);
    expect(engine.plays, 0);
    expect(h.closedRelays, 1);
    expect(h.adapter.resolved, ['ep1']);
    expect(find.text('播放完毕'), findsOneWidget);
    expect(_focus(), 'privatePlayer:play');
    await _key(t, LogicalKeyboardKey.select);
    expect(h.adapter.resolved, ['ep1', 'ep2']);
    expect(h.adapter.events.where((e) => e.$1 == ReportEvent.stop).single, (
      ReportEvent.stop,
      eps.first.duration,
      true,
    ));
    expect(h.store.checkpoints.map((c) => c.$2.position), [
      _s(74), // 退后台时的暂停进度
      eps.first.duration,
    ]);
  });

  testWidgets('恢复点已在 EOF、时钟未推进：可以重看，不伪造起播或覆盖历史', (t) async {
    final h = _Harness()..adapter.resumePoint = _movie.duration;
    await h.open(t, advanceClock: false);
    final first = h.engines.single;
    expect(first.starts, [_movie.duration]);
    first.completed.add(true);
    await t.pumpAndSettle();
    expect(find.text('从头重看'), findsOneWidget);
    expect(h.adapter.events, isEmpty);
    expect(h.store.checkpoints, isEmpty);
    await _key(t, LogicalKeyboardKey.mediaPlayPause);
    expect(h.engines.last.starts, [Duration.zero]);
    expect(h.engines.last.seeks, isEmpty);
    await h.advance(t);
    expect(h.adapter.events.single, (ReportEvent.start, Duration.zero, false));
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('服务端进度串行、断网仍写本机；stop 与最终存盘完成后才更新片库', (t) async {
    final h = _Harness();
    final reported = Completer<void>(), written = Completer<void>();
    h.adapter.reportOverride = (e) async {
      if (e == ReportEvent.progress) await reported.future;
    };
    await h.open(t);
    h.engines.single.positions.add(_s(90));
    await t.pump();
    await t.pump(_s(10));
    expect(h.adapter.events.last.$1, ReportEvent.progress);
    expect(h.store.checkpoints.single.$2.position, _s(90));
    h.engines.single.positions.add(_s(94));
    await t.pump();
    h.store.write = written;
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.engines.single.disposed, isTrue);
    expect(h.adapter.events.where((e) => e.$1 == ReportEvent.stop), isEmpty);
    reported.completeError(Exception('offline'));
    await t.pump();
    expect(h.adapter.events.last, (ReportEvent.stop, _s(94), false));
    expect(
      h.container.read(privateCatalogRevisionProvider(h.connection.id)),
      0,
    );
    written.complete();
    await t.pumpAndSettle();
    expect(h.store.checkpoints.last.$2.position, _s(94));
    expect(
      h.container.read(privateCatalogRevisionProvider(h.connection.id)),
      1,
    );
    expect(find.text('打开影片'), findsOneWidget);
  });

  testWidgets('服务端失联时不积压周期上报，也不会把用户困在退出页', (t) async {
    final h = _Harness();
    final offline = Completer<void>();
    h.adapter.reportOverride = (e) async {
      if (e == ReportEvent.progress) await offline.future;
    };
    await h.open(t);
    for (final second in [82, 92, 102]) {
      h.engines.single.positions.add(_s(second));
      await t.pump();
      await t.pump(_s(10));
    }
    expect(h.adapter.events.map((e) => e.$1), [
      ReportEvent.start,
      ReportEvent.progress,
    ]);
    await _key(t, LogicalKeyboardKey.escape);
    await t.pump(_s(3));
    await t.pumpAndSettle();
    expect(find.text('打开影片'), findsOneWidget);
    expect(h.store.checkpoints.last.$2.position, _s(102));
    offline.complete();
    await t.pump();
    expect(h.adapter.events.last, (ReportEvent.stop, _s(102), false));
  });

  testWidgets('慢网快速退出再打开：上次 stop 确认后才读取服务器续播点', (t) async {
    final h = _Harness();
    final progress = Completer<void>(), stop = Completer<void>();
    var serverPosition = _s(72);
    final reads = <Duration>[];
    h.adapter.resolveOverride = () async {
      reads.add(serverPosition);
      return PrivateStream(_media, position: serverPosition);
    };
    h.adapter.reportOverride = (e) async {
      final p = h.adapter.events.last.$2;
      if (e == ReportEvent.progress) await progress.future;
      if (e == ReportEvent.stop) {
        await stop.future;
        serverPosition = p;
      }
    };
    await h.open(t);
    h.engines.single.positions.add(_s(88));
    await t.pump();
    await t.pump(_s(10)); // progress in flight; stop is queued behind it
    h.engines.single.positions.add(_s(94));
    await t.pump();
    await _key(t, LogicalKeyboardKey.escape);
    await t.pump(_s(3));
    await t.pumpAndSettle();
    expect(h.store.local.position, _s(94));
    await t.tap(find.text('打开影片'));
    await t.pumpAndSettle();
    expect(reads, [_s(72)]);
    // Abandon an open waiting for the old stop. Its eventual continuation
    // must not request the item or create a third server session.
    await _key(t, LogicalKeyboardKey.escape);
    await t.tap(find.text('打开影片'));
    await t.pumpAndSettle();
    progress.complete();
    await t.pump();
    expect(h.adapter.events.last.$1, ReportEvent.stop);
    expect(reads, [_s(72)]);
    stop.complete();
    await t.pumpAndSettle();
    expect(reads, [_s(72), _s(94)]);
    expect(h.engines, hasLength(2));
    expect(h.engines.last.starts, [_s(94)]);
    await h.advance(t);
    expect(h.adapter.events.map((e) => e.$1), [
      ReportEvent.start,
      ReportEvent.progress,
      ReportEvent.stop,
      ReportEvent.start,
    ]);
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('退到后台暂停写盘，回前台不打断用户手动暂停', (t) async {
    final h = _Harness();
    await h.open(t);
    final e = h.engines.single;
    e.positions.add(_s(90));
    e.buffers.add(true);
    e.playing.add(false); // 缓冲中的用户播放意图仍需在前台恢复。
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump();
    expect(e.pauseCount, 1);
    expect(h.adapter.events.last, (ReportEvent.progress, _s(90), true));
    expect(h.store.checkpoints.single.$2.position, _s(90));
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    e.buffers.add(false);
    await t.pumpAndSettle();
    expect(e.plays, 1);
    await _key(t, LogicalKeyboardKey.mediaPause);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(e.plays, 1);
    await _key(t, LogicalKeyboardKey.escape);
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('投屏期间锁屏再回来：不在投屏页下面重新开始放，退出投屏才接着放', (t) async {
    final tv = FakeTv();
    final h = _Harness()
      ..extra = [
        castDiscoveryFactoryProvider.overrideWithValue(
          () => FakeCastDiscovery([tv.renderer]),
        ),
        castControlFactoryProvider.overrideWithValue((_) => tv),
        // 不真的开局域网中转：投屏页停在「连接失败」就够了
        castHostProvider.overrideWithValue((_) async => null),
      ];
    await h.open(t);
    h.engines.single.positions.add(_s(90));
    await t.pump();
    await _key(t, LogicalKeyboardKey.arrowUp);
    await t.tap(find.byKey(const ValueKey('private-player-cast')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('cast-device-${tv.renderer.udn}')));
    await t.pumpAndSettle();
    expect(find.byType(CastControlScreen), findsOneWidget);
    expect(h.relayArgs, hasLength(1));

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(h.engines, hasLength(1), reason: '投屏时不能在本机重新打开');
    expect(h.relayArgs, hasLength(1));

    await t.tap(find.byKey(const ValueKey('cast-exit')));
    await t.pumpAndSettle();
    expect(find.byType(CastControlScreen), findsNothing);
    expect(h.engines, hasLength(2));
    expect(h.engines.last.starts.single, _s(90));
  });

  testWidgets('电视上收到投屏时还没开始放：开始放时马上停下', (t) async {
    final h = _Harness();
    await h.open(t, advanceClock: false);
    h.container.read(playbackTakeoverProvider.notifier).state++;
    await t.pump();
    final e = h.engines.single;
    expect(e.pauseCount, 0);
    await h.advance(t);
    expect(e.pauseCount, 1);
    // 按播放继续
    await _key(t, LogicalKeyboardKey.mediaPlay);
    expect(e.plays, 1);
    await _key(t, LogicalKeyboardKey.escape);
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('缓冲期间按暂停会下达引擎命令，迟到的 playing 不能覆盖遥控器意图', (t) async {
    final h = _Harness();
    await h.open(t);
    final e = h.engines.single;
    e.buffers.add(true);
    e.playing.add(false);
    await t.pump();
    expect(h.adapter.events.map((it) => it.$1), [ReportEvent.start]);
    expect(find.text('退出播放'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.mediaPause);
    await t.pump();
    await t.pump();
    expect(e.pauseCount, 1);
    expect(h.adapter.events.last, (ReportEvent.progress, _s(74), true));
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:play',
    );
    e.playing.add(true);
    e.buffers.add(false);
    await t.pumpAndSettle();
    expect(find.bySemanticsLabel('继续播放'), findsOneWidget);
    await _key(t, LogicalKeyboardKey.select);
    expect(e.plays, 1);
    await _key(t, LogicalKeyboardKey.mediaPlayPause);
    expect(e.pauseCount, 2);
    await _key(t, LogicalKeyboardKey.mediaPlay);
    expect(e.plays, 2);
    await _key(t, LogicalKeyboardKey.escape);
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('解码失败明示直放限制、重试获得焦点；失败会话结束一次', (t) async {
    final h = _Harness();
    await h.open(t);
    final original = h.engines.single;
    original.errors.add('credentials-that-must-not-be-displayed');
    await t.pumpAndSettle();
    expect(find.textContaining('不会请求服务器转码'), findsOneWidget);
    expect(
      find.textContaining('credentials-that-must-not-be-displayed'),
      findsNothing,
    );
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:retry',
    );
    await _key(t, LogicalKeyboardKey.select);
    expect(h.engines.length, 2);
    await h.advance(t);
    expect(original.disposed, isTrue);
    expect(h.adapter.events.map((e) => e.$1), [
      ReportEvent.start,
      ReportEvent.stop,
      ReportEvent.start,
    ]);
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.closedRelays, 2);
  });

  testWidgets('音轨解不出来时画面照放，只提示没有声音', (t) async {
    final h = _Harness();
    await h.open(t);
    final e = h.engines.single;
    e.audioStatus.add(AudioStatus.available);
    await t.pump();
    expect(find.textContaining('声音'), findsNothing);
    e.audioStatus.add(AudioStatus.undecodable);
    await t.pump();
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('这个文件没有能播放的声音'), findsOneWidget);
    // 有别的音轨可换；换了还是放不出来要再说一次
    e.audioList.add(const [
      AudioChoice(id: 'a1', label: '国语'),
      AudioChoice(id: 'a2', label: '英语'),
    ]);
    await t.pump();
    for (var i = 0; i < 2; i++) {
      SbToast.current.value = null;
      e.audioStatus.add(AudioStatus.undecodable);
      await t.pump();
      expect(SbToast.current.value?.message, '这条音轨放不出声音，可以换一条音轨');
    }
    e.audioStatus.add(AudioStatus.deviceFailed);
    await t.pump();
    expect(SbToast.current.value?.message, '系统的声音输出打不开，请检查音频设备');
    expect(find.textContaining('不会请求服务器转码'), findsNothing);
    expect(e.disposed, isFalse);
    await t.pump(_s(10));
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('从续播点打开返回前退场，只回收资源，不上报 start 或覆盖旧进度', (t) async {
    final restoring = Completer<void>();
    final h = _Harness()..setupEngine = (e) => e.pendingOpen = restoring;
    await h.open(t, advanceClock: false);
    final engine = h.engines.single;
    expect(engine.starts, [_s(72)]);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开影片'), findsOneWidget);
    expect(engine.disposed, isTrue);
    expect(h.closedRelays, 1);
    restoring.complete();
    await t.pump(_s(20));
    expect(h.adapter.events, isEmpty);
    expect(h.store.checkpoints, isEmpty);
    expect(t.takeException(), isNull);
  });

  testWidgets('加载中返回，迟到的转发会话关闭且不启动引擎', (t) async {
    final h = _Harness()..preparingRelay = Completer<void>();
    await h.open(t, advanceClock: false);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:back',
    );
    await _key(t, LogicalKeyboardKey.select);
    expect(find.text('打开影片'), findsOneWidget);
    h.preparingRelay!.complete();
    await t.pump();
    expect(h.closedRelays, 1);
    expect(h.engines, isEmpty);
    expect(h.adapter.events, isEmpty);
    expect(h.store.checkpoints, isEmpty);
  });

  testWidgets('打开时按步骤显示百分比，只进不退，开播后收起', (t) async {
    final resolving = Completer<PrivateStream>();
    final h = _Harness()
      ..preparingRelay = Completer<void>()
      ..setupEngine = ((e) => e.sendMetadata = false);
    h.adapter.resolveOverride = () => resolving.future;
    await h.open(t, advanceClock: false);
    expect(find.text('正在打开私人影片'), findsOneWidget);
    expect(find.text('正在读取播放信息'), findsOneWidget);
    expect(find.text('30%'), findsOneWidget);

    resolving.complete(PrivateStream(_media, position: _s(72)));
    await t.pumpAndSettle();
    expect(find.text('正在连接服务器'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);

    h.preparingRelay!.complete();
    await t.pumpAndSettle();
    expect(find.text('正在读取影片'), findsOneWidget);
    expect(find.text('80%'), findsOneWidget);

    h.engines.single.durations.add(_movie.duration);
    await t.pumpAndSettle();
    expect(find.text('即将开始播放'), findsOneWidget);
    expect(find.text('96%'), findsOneWidget);

    await h.advance(t);
    expect(find.text('正在打开私人影片'), findsNothing);
    expect(find.textContaining('%'), findsNothing);
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('后台中止未完成的 resolve；前台重新解析，不启动旧会话', (t) async {
    final h = _Harness();
    final lateStream = Completer<PrivateStream>();
    h.adapter.resolveOverride = () => lateStream.future;
    await h.open(t, advanceClock: false);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    h.adapter.resolveOverride = null;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    await h.advance(t);
    lateStream.complete(PrivateStream(_media, position: _s(1)));
    await t.pump();
    expect(h.adapter.resolves, 2);
    expect(h.engines.length, 1);
    expect(h.adapter.events.single, (ReportEvent.start, _s(72), false));
    await _key(t, LogicalKeyboardKey.escape);
  });
}

/// 假的弹幕服务器：什么都找不到
class _DanmakuApi extends DanmakuApi {
  _DanmakuApi() : super(DanmakuServer.parse('http://nas:9321')!);

  final calls = <(DanmakuQuery, bool)>[];

  @override
  Future<DanmakuResult?> find(DanmakuQuery q, {bool refresh = false}) async {
    calls.add((q, refresh));
    return null;
  }
}

/// 装了弹幕插件的服务器：每个片子两条弹幕
class _DanmakuAdapter extends _Adapter implements PrivateDanmakuSource {
  final asked = <String>[];

  @override
  Future<String?> danmakuXml(PrivateItem item) async {
    asked.add(item.id);
    return '<i><d p="1,1,25,16777215,0,0,u,1">一</d>'
        '<d p="2,1,25,16777215,0,0,u,2">二</d></i>';
  }
}
