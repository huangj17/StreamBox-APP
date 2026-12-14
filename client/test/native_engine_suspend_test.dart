import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/features/player/engine/native_engine.dart';
import 'package:streambox/features/player/engine/native_subtitles.dart';
import 'package:streambox/features/player/engine/video_engine.dart';
// 假的 video_player 平台实现要用到平台接口（video_player 的依赖）
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

class _Subtitles extends NativeSubtitles {
  final attached = <int>[];

  @override
  Future<bool> attach(int playerId) async {
    attached.add(playerId);
    return true;
  }
}

enum _Block { seek, rate, volume, dispose }

/// 记录原生播放器的创建、释放、跳转和播放；打开后马上报初始化完成
class _Platform extends VideoPlayerPlatform {
  var _next = 0;
  final created = <int, String>{};
  final disposed = <int>[];
  final plays = <int>[];
  final seeks = <(int, Duration)>[];
  final _events = <int, StreamController<VideoEvent>>{};
  _Block? block;
  final entered = Completer<void>();
  final release = Completer<void>();

  Future<void> _wait(int id, _Block step) async {
    if (id != 0 || block != step) return;
    entered.complete();
    await release.future;
  }

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _next++;
    created[id] = options.dataSource.uri!;
    final events = _events[id] = StreamController<VideoEvent>();
    events.add(
      VideoEvent(
        eventType: VideoEventType.initialized,
        duration: const Duration(minutes: 40),
        size: const Size(1920, 1080),
      ),
    );
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {
    disposed.add(playerId);
    await _wait(playerId, _Block.dispose);
    await _events[playerId]?.close();
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> play(int playerId) async => plays.add(playerId);
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {
    // 跳过 video_player 初始化时下发的默认音量。
    if (volume != 1) await _wait(playerId, _Block.volume);
  }

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) =>
      _wait(playerId, _Block.rate);
  @override
  Future<void> seekTo(int playerId, Duration position) async {
    seeks.add((playerId, position));
    if (block == _Block.rate && playerId == 0) {
      // video_player 暂停状态只缓存倍速，模拟已起播使倍速恢复走到平台侧。
      _events[playerId]!.add(
        VideoEvent(
          eventType: VideoEventType.isPlayingStateUpdate,
          isPlaying: true,
        ),
      );
    }
    await _wait(playerId, _Block.seek);
  }

  @override
  Future<Duration> getPosition(int playerId) async {
    final last = seeks.where((s) => s.$1 == playerId).lastOrNull;
    return last?.$2 ?? Duration.zero;
  }

  @override
  bool isAudioTrackSupportAvailable() => false;
  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Platform platform;

  setUp(() => VideoPlayerPlatform.instance = platform = _Platform());

  for (final step in [_Block.seek, _Block.rate, _Block.volume]) {
    test('恢复 ${step.name} 期间换片，旧任务不接管新字幕或播放', () async {
      final subs = _Subtitles();
      final engine = NativeEngine(subtitles: subs);
      addTearDown(engine.dispose);
      platform.block = step;
      await engine.setVolume(0.5);
      final first = engine.open(
        'https://cdn.example.com/a.mp4',
        start: const Duration(minutes: 4),
      );
      await platform.entered.future;
      await engine.open('https://cdn.example.com/b.mp4');
      platform.release.complete();
      await first;
      expect(subs.attached, [1]);
      expect(platform.plays, [1]);
      expect(platform.disposed, [0]);
    });
  }

  test('销毁后音量恢复才返回，不创建字幕会话或遗留周期计时器', () async {
    final subs = _Subtitles();
    final engine = NativeEngine(subtitles: subs);
    platform.block = _Block.volume;
    await engine.setVolume(0.5);
    final timers = <Timer>[];
    final opening = runZoned(
      () => engine.open('https://cdn.example.com/a.mp4'),
      zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, duration, callback) {
          final timer = parent.createPeriodicTimer(zone, duration, callback);
          timers.add(timer);
          return timer;
        },
      ),
    );
    await platform.entered.future;
    await engine.dispose();
    platform.release.complete();
    await opening;
    expect(timers.where((t) => t.isActive), isEmpty);
    expect(subs.attached, isEmpty);
    expect(platform.plays, isEmpty);
  });

  test('挂起时旧控制器延迟释放，不向新播放器补发暂停状态', () async {
    final engine = NativeEngine();
    addTearDown(engine.dispose);
    final playing = <bool>[];
    engine.playingStream.listen(playing.add);
    await engine.open('https://cdn.example.com/a.mp4');
    platform.block = _Block.dispose;
    final suspending = engine.suspend();
    await platform.entered.future;
    await engine.open('https://cdn.example.com/b.mp4');
    platform.release.complete();
    await suspending;
    await pumpEventQueue();
    expect(engine.suspended, isFalse);
    expect(playing.last, isTrue);
  });

  test('忽略已失效的画质选项，不重开当前片源', () async {
    final engine = NativeEngine();
    addTearDown(engine.dispose);
    await engine.open('https://cdn.example.com/a.mp4');
    await engine.setQuality(const VideoQuality(id: '1920x1080@3000000'));
    expect(platform.created, hasLength(1));
  });

  test('放掉原生播放器，播放时从记下的位置重新打开', () async {
    final engine = NativeEngine();
    addTearDown(engine.dispose);
    final playing = <bool>[];
    engine.playingStream.listen(playing.add);
    const url = 'https://cdn.example.com/v/index.m3u8';
    await engine.open(url);
    await engine.seek(const Duration(minutes: 12));
    expect(platform.created, {0: url});

    await engine.suspend();
    await pumpEventQueue();
    expect(engine.suspended, isTrue);
    expect(platform.disposed, [0]);
    expect(playing.last, isFalse);

    // 放掉的时候跳转：只改记下的位置
    await engine.seek(const Duration(minutes: 15));
    expect(platform.created, hasLength(1));

    await engine.playOrPause();
    expect(engine.suspended, isFalse);
    expect(platform.created, {0: url, 1: url});
    expect(platform.seeks.last, (1, const Duration(minutes: 15)));
    expect(platform.plays, contains(1));
  });

  test('放掉以后换片：记下的作废，按新片子打开', () async {
    final engine = NativeEngine();
    addTearDown(engine.dispose);
    await engine.open('https://cdn.example.com/a.mp4');
    await engine.suspend();
    await engine.open('https://cdn.example.com/b.mp4');
    expect(engine.suspended, isFalse);
    await engine.play();
    expect(platform.created.values, [
      'https://cdn.example.com/a.mp4',
      'https://cdn.example.com/b.mp4',
    ]);
  });
}
