import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/features/player/engine/native_engine.dart';
// 假的 video_player 平台实现要用到平台接口（video_player 的依赖）
// ignore: depend_on_referenced_packages
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

/// 记录原生播放器的创建、释放、跳转和播放；打开后马上报初始化完成
class _Platform extends VideoPlayerPlatform {
  var _next = 0;
  final created = <int, String>{};
  final disposed = <int>[];
  final plays = <int>[];
  final seeks = <(int, Duration)>[];
  final _events = <int, StreamController<VideoEvent>>{};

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
    await _events[playerId]?.close();
  }

  @override
  Future<void> setLooping(int playerId, bool looping) async {}
  @override
  Future<void> play(int playerId) async => plays.add(playerId);
  @override
  Future<void> pause(int playerId) async {}
  @override
  Future<void> setVolume(int playerId, double volume) async {}
  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}
  @override
  Future<void> seekTo(int playerId, Duration position) async =>
      seeks.add((playerId, position));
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
