import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';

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
  final Map<String, String> auth = const {'X-Private': 'server-only'};
  @override
  Map<String, String> get headers => auth;
  Duration resumePoint = _s(72);
  Future<PrivateStream> Function()? resolveOverride;
  Future<void> Function(ReportEvent)? reportOverride;
  @override
  Future<PrivateStream> resolve(PrivateItem item) async {
    resolves++;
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

class _Engine extends FakeLiveEngine {
  final seeks = <Duration>[];
  final durations = StreamController<Duration>.broadcast();
  final playing = StreamController<bool>.broadcast();
  final completed = StreamController<bool>.broadcast();
  bool sendMetadata = true;
  Completer<void>? restore;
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
    await super.open(url, headers: headers, start: start);
    if (sendMetadata) durations.add(_movie.duration);
  }

  @override
  Future<void> dispose() async {
    await super.dispose();
    await durations.close();
    await playing.close();
    await completed.close();
  }

  @override
  Future<void> seek(Duration p) async {
    seeks.add(p);
    await restore?.future;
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
  final adapter = _Adapter();
  final store = _Store();
  final engines = <_Engine>[];
  final relayArgs = <(Uri, Uri, Map<String, String>)>[];
  final engineTargets = <Uri>[];
  var closedRelays = 0;
  Completer<void>? preparingRelay;
  void Function(_Engine engine)? setupEngine;
  late ProviderContainer container;

  Future<void> open(WidgetTester t, {bool advanceClock = true}) async {
    useTvScreen(t);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          privateStoreProvider.overrideWithValue(store),
          privateAdapterProvider(connection).overrideWithValue(adapter),
          playerSettingsStorageProvider.overrideWithValue(FakeLiveSettings()),
          privatePlayerRelayProvider.overrideWithValue((
            base,
            url,
            headers,
          ) async {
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
        ],
        child: sbTestApp(
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => PrivatePlayerScreen(
                        connection: connection,
                        item: _movie,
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
    final from = e.seeks.lastOrNull ?? Duration.zero;
    for (final second in [0, 1, 2]) {
      e.positions.add(from + _s(second));
    }
    await t.pumpAndSettle();
  }
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('WebDAV 按本机记录续播；恢复前不写零，遥控器快进、暂停、退出', (t) async {
    final restoring = Completer<void>();
    final h = _Harness(PrivateKind.webdav)
      ..setupEngine = (e) {
        e.sendMetadata = false;
        e.restore = restoring;
      };
    await h.open(t, advanceClock: false);
    final engine = h.engines.single;
    expect(h.relayArgs.single, (h.adapter.requestRoot, _media, h.adapter.auth));
    expect(h.adapter.requestRoot, isNot(h.connection.base));
    expect(h.engineTargets.single, _loopback);
    expect(engine.opens, [_loopback.toString()]);
    expect(engine.headers, [null]); // NAS 凭证不能进入引擎。
    expect(engine.seeks, isEmpty); // libmpv 选中条目时，实际文件可能尚未打开。
    engine.durations.add(_movie.duration);
    await t.pump();
    expect(engine.seeks, [_s(48)]);
    engine.positions.add(Duration.zero);
    await t.pump(_s(11));
    expect(h.adapter.events, isEmpty);
    expect(h.store.checkpoints, isEmpty);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:back',
    );
    restoring.complete();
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
    await _key(t, LogicalKeyboardKey.arrowRight);
    expect(engine.seeks.last, _s(60));
    await _key(t, LogicalKeyboardKey.select);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'privatePlayer:play',
    );
    await _key(t, LogicalKeyboardKey.select);
    expect(engine.pauseCount, 1);
    expect(h.adapter.events.last, (ReportEvent.progress, _s(60), true));
    // 控件展开时左右键是在按钮间移动，OK 才实际快退。
    await _key(t, LogicalKeyboardKey.arrowRight);
    await _key(t, LogicalKeyboardKey.select);
    expect(engine.seeks.last, _s(50));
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

  for (final (kind, position) in [
    (PrivateKind.emby, 72),
    (PrivateKind.jellyfin, 460), // 已过 95%，仍尊重服务端。
    (PrivateKind.jellyfin, 0),
  ]) {
    testWidgets('$kind 使用新 resolve 的服务端位置（包括从头开始）', (t) async {
      final h = _Harness(kind);
      h.adapter.resumePoint = _s(position);
      await h.open(t);
      expect(h.engines.single.seeks, position == 0 ? isEmpty : [_s(position)]);
      expect(h.adapter.events.single, (ReportEvent.start, _s(position), false));
      await _key(t, LogicalKeyboardKey.escape);
    });
  }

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

  testWidgets('超时的 seek 在重试后才返回，不能启动或取消新会话的计时', (t) async {
    final oldSeek = Completer<void>();
    final h = _Harness()..setupEngine = (e) => e.restore = oldSeek;
    await h.open(t, advanceClock: false);
    expect(h.engines.single.seeks, [_s(72)]);
    await t.pump(_s(31));
    await t.pumpAndSettle();
    h.setupEngine = null;
    await _key(t, LogicalKeyboardKey.select);
    expect(h.engines.length, 2);
    oldSeek.complete();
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
      expect(
        h.engines.single.seeks,
        target == Duration.zero ? isEmpty : [target],
      );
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

  testWidgets('恢复点已在 EOF、时钟未推进：可以重看，不伪造起播或覆盖历史', (t) async {
    final h = _Harness()..adapter.resumePoint = _movie.duration;
    await h.open(t, advanceClock: false);
    final first = h.engines.single;
    expect(first.seeks, [_movie.duration]);
    first.completed.add(true);
    await t.pumpAndSettle();
    expect(find.text('从头重看'), findsOneWidget);
    expect(h.adapter.events, isEmpty);
    expect(h.store.checkpoints, isEmpty);
    await _key(t, LogicalKeyboardKey.mediaPlayPause);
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
    expect(h.engines.last.seeks, [_s(94)]);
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

  testWidgets('恢复 seek 返回前退场，只回收资源，不上报 start 或覆盖旧进度', (t) async {
    final restoring = Completer<void>();
    final h = _Harness()..setupEngine = (e) => e.restore = restoring;
    await h.open(t, advanceClock: false);
    final engine = h.engines.single;
    expect(engine.seeks, [_s(72)]);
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
