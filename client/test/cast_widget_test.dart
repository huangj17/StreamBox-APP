import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/data/cast/cast_settings.dart';
import 'package:streambox/data/cast/dlna_device.dart';
import 'package:streambox/data/cast/dlna_xml.dart';
import 'package:streambox/data/cast/renderer/dlna_renderer_server.dart';
import 'package:streambox/features/cast/cast_picker_sheet.dart';
import 'package:streambox/features/cast/cast_receiver.dart';
import 'package:streambox/features/cast/cast_receiver_screen.dart';
import 'package:streambox/features/player/engine/video_engine.dart';
import 'package:streambox/features/player/playback_takeover.dart';

import 'support/fake_cast.dart';
import 'support/sb_harness.dart';

/// 接收页用的假播放器
class _Engine implements VideoEngine {
  final opens = <String>[];
  final calls = <String>[];
  final position = StreamController<Duration>.broadcast();
  final duration = StreamController<Duration>.broadcast();
  final playing = StreamController<bool>.broadcast();
  final completed = StreamController<bool>.broadcast();
  final errors = StreamController<String>.broadcast();
  bool disposed = false;

  @override
  Stream<Duration> get positionStream => position.stream;
  @override
  Stream<Duration> get durationStream => duration.stream;
  @override
  Stream<bool> get bufferingStream => const Stream.empty();
  @override
  Stream<Duration> get bufferedStream => const Stream.empty();
  @override
  Stream<bool> get playingStream => playing.stream;
  @override
  Stream<bool> get completedStream => completed.stream;
  @override
  Stream<String> get errorStream => errors.stream;
  @override
  Stream<List<VideoQuality>> get qualitiesStream => const Stream.empty();
  @override
  Stream<VideoQuality> get currentQualityStream => const Stream.empty();
  @override
  Stream<List<SubtitleChoice>> get subtitlesStream => const Stream.empty();
  @override
  Stream<SubtitleChoice?> get currentSubtitleStream => const Stream.empty();

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
  }) async => opens.add(url);
  @override
  Future<void> play() async => calls.add('play');
  @override
  Future<void> pause() async => calls.add('pause');
  @override
  Future<void> playOrPause() async => calls.add('toggle');
  @override
  Future<void> seek(Duration position) async =>
      calls.add('seek ${position.inSeconds}');
  @override
  Future<void> setRate(double rate) async {}
  @override
  Future<void> setVolume(double v01) async => calls.add('volume $v01');
  @override
  Future<void> setQuality(VideoQuality q) async {}
  @override
  Future<void> setSubtitle(SubtitleChoice? s) async {}
  @override
  Future<void> dispose() async => disposed = true;
  @override
  Widget buildVideoView() => const ColoredBox(color: Color(0xFF123456));
}

void main() {
  setUp(() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMessageHandler(
      'dev.flutter.pigeon.wakelock_plus_platform_interface.WakelockPlusApi.toggle',
      (_) async => const StandardMessageCodec().encodeMessage([null]),
    );
  });

  Future<void> settle(WidgetTester tester) async {
    for (final ms in [0, 16, 200, 16, 300]) {
      await tester.pump(Duration(milliseconds: ms));
    }
  }

  group('选设备', () {
    testWidgets('StreamBox 排在前面；选中后记住这台设备', (tester) async {
      useTvScreen(tester);
      final settings = CastSettings.memory()
        ..rememberDevice(Uri.parse('http://192.168.1.7:1/d.xml'), '旧电视');
      final discovery = FakeCastDiscovery([
        fakeRenderer('20', '客厅小米电视'),
        fakeRenderer(
          '30',
          'StreamBox · 卧室',
          maker: DlnaRenderer.streamBoxManufacturer,
        ),
      ]);
      DlnaRenderer? picked;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...sbTestOverrides(),
            castSettingsProvider.overrideWith((_) => settings),
            castDiscoveryFactoryProvider.overrideWithValue(() => discovery),
          ],
          child: sbTestApp(
            home: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () async => picked = await showCastPicker(context),
                  child: const Text('投屏'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('投屏'));
      await settle(tester);

      expect(discovery.remembered, Uri.parse('http://192.168.1.7:1/d.xml'));
      final rows = [
        tester.getTopLeft(find.byKey(const ValueKey('cast-device-uuid:30'))),
        tester.getTopLeft(find.byKey(const ValueKey('cast-device-uuid:20'))),
      ];
      expect(rows[0].dy, lessThan(rows[1].dy));

      await tester.tap(find.byKey(const ValueKey('cast-device-uuid:20')));
      await settle(tester);
      expect(picked?.name, '客厅小米电视');
      expect(settings.lastDeviceName, '客厅小米电视');
      expect(settings.lastDevice?.host, '192.168.1.20');
    });
  });

  group('电视接收', () {
    late _Engine engine;
    late ProviderContainer container;
    late GoRouter router;

    Future<void> pumpTv(WidgetTester tester) async {
      useTvScreen(tester);
      engine = _Engine();
      router = GoRouter(
        routes: [
          GoRoute(path: '/', builder: (_, _) => const Text('首页')),
          GoRoute(
            path: '/cast-receiver',
            builder: (_, _) => const CastReceiverScreen(),
          ),
        ],
      );
      container = ProviderContainer(
        overrides: [
          ...sbTestOverrides(),
          castReceiverEngineProvider.overrideWithValue(() => engine),
          castReceiverOpenerProvider.overrideWithValue(
            () => unawaited(router.push('/cast-receiver')),
          ),
        ],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: sbTestApp(router: router),
        ),
      );
      await settle(tester);
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(seconds: 10));
        container.dispose();
        router.dispose();
      });
    }

    RendererMedia media(String name) {
      final url = 'http://192.168.1.5:9000/$name.mp4';
      return RendererMedia(
        Uri.parse(url),
        didlLite(id: name, title: '测试片 $name', url: url, mime: 'video/mp4'),
      );
    }

    testWidgets('控制端播放：先停下别的播放器，打开接收页播放', (tester) async {
      await pumpTv(tester);
      final receiver = container.read(castReceiverProvider);
      // 只设地址不播放：不打开
      receiver.debugCommand(RendererLoad(media('a'), autoplay: false));
      await settle(tester);
      expect(find.byType(CastReceiverScreen), findsNothing);
      expect(container.read(playbackTakeoverProvider), 0);

      receiver.debugCommand(RendererPlay(media('a')));
      await settle(tester);
      expect(container.read(playbackTakeoverProvider), 1);
      expect(find.byType(CastReceiverScreen), findsOneWidget);
      expect(engine.opens, ['http://192.168.1.5:9000/a.mp4']);
      expect(find.text('测试片 a'), findsOneWidget);
      expect(find.text('正在打开…'), findsOneWidget);

      engine
        ..duration.add(const Duration(minutes: 30))
        ..playing.add(true)
        ..position.add(const Duration(minutes: 1));
      await settle(tester);
      expect(find.text('播放中'), findsOneWidget);
    });

    testWidgets('暂停、跳转、换片；停止时关掉接收页', (tester) async {
      await pumpTv(tester);
      final receiver = container.read(castReceiverProvider);
      receiver.debugCommand(RendererPlay(media('a')));
      await settle(tester);
      engine
        ..duration.add(const Duration(minutes: 30))
        ..playing.add(true);
      await settle(tester);

      receiver.debugCommand(const RendererPause());
      await settle(tester);
      expect(engine.calls, contains('pause'));
      expect(find.text('已暂停'), findsOneWidget);

      receiver.debugCommand(const RendererSeek(Duration(minutes: 12)));
      await settle(tester);
      expect(engine.calls, contains('seek 720'));
      expect(find.text('12:00'), findsOneWidget);

      receiver.debugCommand(RendererPlay(media('a')));
      await settle(tester);
      expect(engine.calls.last, 'play');

      // 换片：等「播放」再开
      receiver.debugCommand(RendererLoad(media('b'), autoplay: false));
      await settle(tester);
      expect(find.text('等待播放…'), findsWidgets);
      receiver.debugCommand(RendererPlay(media('b')));
      await settle(tester);
      expect(engine.opens.last, 'http://192.168.1.5:9000/b.mp4');

      receiver.debugCommand(const RendererStop());
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CastReceiverScreen), findsNothing);
      expect(find.text('首页'), findsOneWidget);
    });

    testWidgets('遥控器：OK 暂停 / 继续，返回键停止并关掉', (tester) async {
      await pumpTv(tester);
      final receiver = container.read(castReceiverProvider);
      receiver.debugCommand(RendererPlay(media('a')));
      await settle(tester);
      engine
        ..duration.add(const Duration(minutes: 30))
        ..playing.add(true);
      await settle(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await settle(tester);
      expect(engine.calls, contains('pause'));
      await tester.sendKeyEvent(LogicalKeyboardKey.mediaPlayPause);
      await settle(tester);
      expect(engine.calls.last, 'play');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(CastReceiverScreen), findsNothing);
      expect(engine.disposed, isTrue);

      // 关掉后控制端再「播放」：重新打开
      receiver.debugCommand(RendererPlay(media('a')));
      await settle(tester);
      expect(find.byType(CastReceiverScreen), findsOneWidget);
      expect(container.read(playbackTakeoverProvider), 2);
    });

    testWidgets('放完停在接收页等下一集，没等到就关掉', (tester) async {
      await pumpTv(tester);
      final receiver = container.read(castReceiverProvider);
      receiver.debugCommand(RendererPlay(media('a')));
      await settle(tester);
      engine
        ..duration.add(const Duration(minutes: 30))
        ..playing.add(true);
      await settle(tester);
      engine.completed.add(true);
      await settle(tester);
      expect(find.text('播放完毕'), findsWidgets);

      await tester.pump(const Duration(seconds: 9));
      await settle(tester);
      expect(find.byType(CastReceiverScreen), findsNothing);
    });
  });
}
