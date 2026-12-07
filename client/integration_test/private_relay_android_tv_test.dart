// Run with private_relay_runner.py; it generates the media and owns the fixture.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/player/engine/native_engine.dart';
import 'package:streambox/features/player/engine/video_engine_factory.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';
import 'package:video_player/video_player.dart';

import '../test/support/fake_live.dart' show FakeLiveSettings;
import '../test/support/sb_harness.dart';

const _auth = {'Authorization': 'Bearer streambox-fixture-only'};
const _mib = 1024 * 1024;
const _fixture = String.fromEnvironment('PRIVATE_RELAY_FIXTURE');

Uri get _base => Uri.parse(_fixture);

// The fixture is a file server, not Jellyfin. Keep the player page, private
// relay and ExoPlayer real; expose only the server's timeline and bookmark.
class _FixtureAdapter extends Fake implements PrivateAdapter {
  final reports = <(ReportEvent, Duration)>[];
  int resolves = 0;
  @override
  Uri get requestRoot => _base;
  @override
  Map<String, String> get headers => _auth;
  @override
  Future<PrivateStream> resolve(PrivateItem item) async => PrivateStream(
    _base.resolve('movie.mp4'),
    position: Duration(seconds: ++resolves == 1 ? 124 : 128),
  );
  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async => reports.add((event, position));
}

class _FixtureStore extends PrivateStore {
  final writes = <PrivateItem>[];
  @override
  Future<void> checkpoint(String id, PrivateItem item) async =>
      writes.add(item);
}

Future<List<dynamic>> _observations(HttpClient client) async {
  final request = await client.getUrl(_base.resolve('observations'));
  _auth.forEach(request.headers.set);
  final response = await request.close();
  expect(response.statusCode, 200);
  return jsonDecode(await utf8.decoder.bind(response).join()) as List;
}

Future<void> _until(
  WidgetTester tester,
  bool Function() condition,
  String reason,
) async {
  final timer = Stopwatch()..start();
  while (!condition() && timer.elapsed < const Duration(seconds: 15)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(condition(), isTrue, reason: reason);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (_fixture.isEmpty) {
    test(
      'Android TV private relay requires generated HTTP fixtures',
      () {},
      skip:
          'Run integration_test/private_relay_runner.py with an Android TV serial.',
    );
    return;
  }
  testWidgets(
    'Android TV: authenticated ExoPlayer playback, pause, network seek and shutdown',
    (tester) async {
      expect(Platform.isAndroid, isTrue);
      final control = HttpClient();
      addTearDown(() => control.close(force: true));
      final media = _base.resolve('movie.mp4');
      final denied = await (await control.headUrl(media)).close();
      expect(denied.statusCode, 401);
      await denied.drain<void>();
      final relay = await PrivateRelay.start(_base, media, _auth);
      final engine = createPrivateVideoEngine(
        hardwareDecode: true,
        sessionUri: relay.uri,
      );
      expect(engine, isA<NativeEngine>());
      final errors = <String>[];
      final errorSubscription = engine.errorStream.listen(errors.add);
      var disposed = false;
      try {
        await tester.pumpWidget(
          Directionality(
            textDirection: TextDirection.ltr,
            child: engine.buildVideoView(),
          ),
        );
        await engine.open(relay.uri.toString());
        await _until(
          tester,
          () => find.byType(VideoPlayer).evaluate().isNotEmpty,
          'real video surface',
        );
        final controller = tester
            .widget<VideoPlayer>(find.byType(VideoPlayer))
            .controller;
        expect(controller.value.isInitialized, isTrue, reason: '$errors');
        expect(controller.value.size, const Size(320, 180));
        expect(controller.value.duration.inSeconds, 128);
        await _until(
          tester,
          () =>
              controller.value.isPlaying &&
              controller.value.position.inMilliseconds > 1000,
          'media clock advances',
        );
        final initial = controller.value.position.inMilliseconds;
        await engine.pause();
        await _until(tester, () => !controller.value.isPlaying, 'native pause');
        final pause1 = (await controller.position)!.inMilliseconds;
        await tester.pump(const Duration(milliseconds: 850));
        final pause2 = (await controller.position)!.inMilliseconds;
        expect((pause2 - pause1).abs(), lessThanOrEqualTo(80));
        final beforeSeek = await _observations(control);
        expect(
          beforeSeek.any((e) => e['method'] == 'GET' && e['start'] == 0),
          isTrue,
        );
        await engine.seek(const Duration(seconds: 105));
        await engine.play();
        await _until(
          tester,
          () =>
              controller.value.isPlaying &&
              controller.value.position.inSeconds >= 106,
          'seeked playback advances',
        );
        final resumed = controller.value.position.inMilliseconds;
        final requests = (await _observations(control)).skip(beforeSeek.length);
        final sought = requests.firstWhere(
          (e) =>
              e['method'] == 'GET' &&
              e['status'] == 206 &&
              (e['start'] as int) > (e['size'] as int) ~/ 2,
        );
        expect(errors, isEmpty);
        // Remove the real texture before disposing its native controller.
        await tester.pumpWidget(const SizedBox());
        await engine.dispose();
        disposed = true;
        await relay.close();
        expect(PrivateRelay.owns(relay.uri), isFalse);
        await expectLater(
          Socket.connect(relay.uri.host, relay.uri.port),
          throwsA(isA<SocketException>()),
        );
        debugPrint(
          'RELAY_TV_PLAYBACK video=320x180 duration=128s '
          'initial=${initial}ms paused=$pause1..${pause2}ms/850ms '
          'seek_target=105s resumed=${resumed}ms range=${sought['range']} '
          'upstream_status=${sought['status']} closed=refused',
        );
      } finally {
        await errorSubscription.cancel();
        if (!disposed) {
          await tester.pumpWidget(const SizedBox());
          await engine.dispose();
        }
        await relay.close();
      }
    },
  );

  testWidgets(
    'Android TV: EOF ends the session; remote replay starts a fresh one',
    (t) async {
      final adapter = _FixtureAdapter(), store = _FixtureStore();
      final account = PrivateConnection(
        id: 'test',
        name: 'TV',
        kind: PrivateKind.jellyfin,
        base: _base,
      );
      await t.pumpWidget(
        ProviderScope(
          overrides: [
            ...sbTestOverrides(),
            privateStoreProvider.overrideWithValue(store),
            privateAdapterProvider(account).overrideWithValue(adapter),
            playerSettingsStorageProvider.overrideWithValue(FakeLiveSettings()),
          ],
          child: sbTestApp(
            home: PrivatePlayerScreen(
              connection: account,
              item: const PrivateItem(
                id: 'movie',
                title: '测试',
                kind: MediaKind.movie,
              ),
            ),
          ),
        ),
      );
      await _until(
        t,
        () =>
            find.text('播放完毕').evaluate().isNotEmpty && store.writes.isNotEmpty,
        'actual ExoPlayer EOF and final checkpoint',
      );
      expect(store.writes.single.position, const Duration(seconds: 128));
      expect(adapter.reports, [
        (ReportEvent.start, const Duration(seconds: 124)),
        (ReportEvent.stop, const Duration(seconds: 128)),
      ]);
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPause);
      await t.pump();
      expect(adapter.resolves, 1);
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await _until(
        t,
        () => adapter.reports.length == 3,
        'remote OK opens a new playback session',
      );
      expect(adapter.reports.last, (ReportEvent.start, Duration.zero));
      final p = t
          .widget<VideoPlayer>(find.byType(VideoPlayer))
          .controller
          .value
          .position;
      expect(p, greaterThan(Duration.zero));
      expect(p, lessThan(const Duration(seconds: 4)));
      await t.pumpWidget(const SizedBox());
      await _until(t, () => store.writes.length == 2, 'replay stop committed');
      expect(adapter.reports.map((r) => r.$1), [
        ReportEvent.start,
        ReportEvent.stop,
        ReportEvent.start,
        ReportEvent.stop,
      ]);
      debugPrint(
        'TV_CONFIRMED_EOF end_ms=${store.writes.first.position.inMilliseconds} replay_ms=${p.inMilliseconds}',
      );
    },
  );

  testWidgets('Android TV: stream 256 MiB with a sampled process RSS budget', (
    tester,
  ) async {
    final relay = await PrivateRelay.start(
      _base,
      _base.resolve('large.bin'),
      _auth,
    );
    final client = HttpClient()..autoUncompress = false;
    try {
      final warm = await client.getUrl(relay.uri);
      warm.headers.set('Range', 'bytes=0-${16 * _mib - 1}');
      final preflight = await warm.close();
      expect(preflight.statusCode, 206);
      expect(preflight.contentLength, 16 * _mib);
      await preflight.drain<void>();

      final baseline = ProcessInfo.currentRss;
      var peak = baseline;
      void sample() => peak = math.max(peak, ProcessInfo.currentRss);
      final sampler = Timer.periodic(
        const Duration(milliseconds: 25),
        (_) => sample(),
      );
      var total = 0, nextSample = _mib;
      final clock = Stopwatch()..start();
      try {
        final response = await (await client.getUrl(relay.uri)).close();
        expect(response.statusCode, 200);
        expect(response.contentLength, 256 * _mib);
        await for (final bytes in response) {
          total += bytes.length;
          if (total >= nextSample) {
            sample();
            expect(
              bytes.first,
              0,
            ); // Generated sparse file, not a held byte array.
            nextSample = total + _mib;
          }
        }
      } finally {
        sample();
        clock.stop();
        sampler.cancel();
      }
      expect(total, 256 * _mib);
      final seconds = clock.elapsedMicroseconds / 1e6;
      final growth = peak - baseline;
      debugPrint(
        'RELAY_TV_STREAM bytes=$total seconds=${seconds.toStringAsFixed(3)} '
        'MiBps=${(total / _mib / seconds).toStringAsFixed(1)} '
        'baseline_rss_MiB=${(baseline / _mib).toStringAsFixed(1)} '
        'peak_rss_MiB=${(peak / _mib).toStringAsFixed(1)} '
        'delta_rss_MiB=${(growth / _mib).toStringAsFixed(1)}',
      );
      // An empirical process-level guard, not a universal Dart heap bound.
      expect(
        growth,
        lessThan(128 * _mib),
        reason: 'should not buffer the full response',
      );
    } finally {
      client.close(force: true);
      await relay.close();
    }
  });
}
