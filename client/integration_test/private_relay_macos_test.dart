// From client/: python3 integration_test/private_relay_runner.py macos
import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:streambox/data/local/player_settings_storage.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';
import 'package:window_manager/window_manager.dart';

import '../test/support/sb_harness.dart';

const _fixture = String.fromEnvironment('PRIVATE_RELAY_FIXTURE');

Future<void> _until(
  WidgetTester t,
  bool Function() condition,
  String reason,
) async {
  final timer = Stopwatch()..start();
  while (!condition() && timer.elapsed < const Duration(seconds: 20)) {
    if (find.text('无法播放此文件').evaluate().isNotEmpty) {
      fail('Private player reported a playback failure: $reason');
    }
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(condition(), isTrue, reason: reason);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('macOS WebDAV: libmpv decodes a real file through the private relay', (
    t,
  ) async {
    MediaKit.ensureInitialized();
    // The test entry point bypasses main(). MainFlutterWindow hides itself
    // until the window manager shows it; a hidden window may not pump frames.
    await windowManager.ensureInitialized();
    await windowManager.show();
    final dir = await Directory.systemTemp.createTemp('desktop-relay-');
    Hive.init(dir.path);
    final store = PrivateStore(), settings = PlayerSettingsStorage();
    final base = Uri.parse(_fixture);
    final http = HttpClient()..findProxy = (_) => 'DIRECT';
    final account = PrivateConnection(
      id: PrivateStore.newId(),
      name: 'Desktop test',
      kind: PrivateKind.webdav,
      base: base,
      username: 'fixture-reader',
    );
    final container = ProviderContainer(
      overrides: [
        ...sbTestOverrides(),
        privateStoreProvider.overrideWithValue(store),
        playerSettingsStorageProvider.overrideWithValue(settings),
      ],
    );
    try {
      await Future.wait([store.init(), settings.init()]);
      final denied = await (await http.headUrl(
        base.resolve('movie.mp4'),
      )).close();
      expect(denied.statusCode, 401);
      await denied.drain<void>();
      await store.add(account, 'fixture-password');
      await store.select(account.id);
      final adapter = container.read(privateAdapterProvider(account));
      final movie = (await adapter.browse(
        null,
      )).singleWhere((e) => e.id == 'movie.mp4');
      await store.checkpoint(
        account.id,
        movie.at(const Duration(seconds: 92), const Duration(seconds: 128)),
      );
      // Real screen, adapter, session, engine factory and video texture. Only
      // the launching library button and isolated storage are test scaffolding.
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: sbTestApp(
            home: Builder(
              builder: (context) => Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) =>
                          PrivatePlayerScreen(connection: account, item: movie),
                    ),
                  ),
                  child: const Text('测试文件'),
                ),
              ),
            ),
          ),
        ),
      );
      await t.tap(find.text('测试文件'), kind: PointerDeviceKind.mouse);
      final video = find.byType(Video);
      await _until(
        t,
        () => video.evaluate().isNotEmpty,
        'media_kit Video attached',
      );
      final controller = t.widget<Video>(video).controller;
      final player = controller.player;
      final mpv = player.platform! as NativePlayer;
      await _until(
        t,
        () => player.state.playing && player.state.position.inSeconds >= 93,
        'actual decoder resumed from stored position',
      );
      await controller.waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 5),
      );
      final texture = controller.rect.value!;
      expect(texture.size, const Size(320, 180));
      final codec = await mpv.getProperty('video-format');
      expect(codec, 'h264');
      final hwdec = await mpv.getProperty('hwdec-current');
      final frame = await mpv.getProperty('estimated-frame-number');
      expect(int.tryParse(frame), greaterThan(0));
      expect(player.state.duration.inSeconds, 128);
      final source = player.state.playlist.medias.single;
      final relay = Uri.parse(source.uri);
      expect(relay.host, InternetAddress.loopbackIPv4.address);
      expect(PrivateRelay.owns(relay), isTrue);
      expect(source.httpHeaders ?? const {}, isEmpty);

      await t.sendKeyEvent(LogicalKeyboardKey.space);
      await _until(t, () => !player.state.playing, 'keyboard pause');
      final paused = player.state.position;
      await t.pump(const Duration(milliseconds: 850));
      final pauseDrift = (player.state.position - paused).inMilliseconds.abs();
      expect(pauseDrift, lessThan(150));
      await t.tap(
        find.byIcon(Icons.forward_10_rounded),
        kind: PointerDeviceKind.mouse,
      );
      await _until(
        t,
        () => player.state.position > paused + const Duration(seconds: 8),
        'private player seek control',
      );
      await t.tap(
        find.byIcon(Icons.play_arrow_rounded),
        kind: PointerDeviceKind.mouse,
      );
      await _until(
        t,
        () =>
            player.state.playing &&
            player.state.position > paused + const Duration(seconds: 11),
        'resumed playback',
      );
      final resumed = player.state.position;
      final query = await http.getUrl(base.resolve('observations'));
      adapter.headers.forEach(query.headers.set);
      final response = await query.close();
      expect(response.statusCode, 200);
      final requests =
          (jsonDecode(await utf8.decoder.bind(response).join()) as List)
              .cast<Map>();
      expect(
        requests.any((r) => r['method'] == 'GET' && r['start'] == 0),
        isTrue,
      );
      final ranged = requests.firstWhere(
        (r) =>
            r['method'] == 'GET' &&
            r['status'] == 206 &&
            (r['start'] as int) > (r['size'] as int) ~/ 2,
      );

      await player.seek(const Duration(seconds: 126));
      await _until(
        t,
        () =>
            find.text('播放完毕').evaluate().isNotEmpty &&
            mpv.disposed &&
            store.history(account.id).single.position.inSeconds == 128,
        'confirmed libmpv EOF, final checkpoint and disposal',
      );
      expect(PrivateRelay.owns(relay), isFalse);
      await expectLater(
        Socket.connect(relay.host, relay.port),
        throwsA(isA<SocketException>()),
      );
      expect(find.text('从头重看'), findsOneWidget);
      await t.sendKeyEvent(LogicalKeyboardKey.enter);
      await _until(
        t,
        () =>
            video.evaluate().isNotEmpty &&
            FocusManager.instance.primaryFocus?.debugLabel ==
                'privatePlayer:screen',
        'new confirmed session after replay',
      );
      final replay = t.widget<Video>(video).controller.player;
      final rewatch = replay.state.position;
      expect(rewatch, greaterThan(Duration.zero));
      expect(rewatch, lessThan(const Duration(seconds: 5)));
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await _until(
        t,
        () => find.byType(PrivatePlayerScreen).evaluate().isEmpty,
        'exit replay session',
      );
      expect(t.takeException(), isNull);
      debugPrint(
        'MAC_RELAY codec=$codec hwdec=$hwdec texture=${texture.size} frame=$frame '
        'pause_ms=${paused.inMilliseconds} drift_ms=$pauseDrift resumed_ms=${resumed.inMilliseconds} '
        'range=${ranged['range']} status=206 mpv_disposed=${mpv.disposed} relay=refused '
        'confirmed_eof_s=128 replay_ms=${rewatch.inMilliseconds}',
      );
    } finally {
      await t.pumpWidget(const SizedBox());
      container.dispose();
      http.close(force: true);
      await store.remove(account.id);
      await Hive.close();
      await dir.delete(recursive: true);
    }
  }, skip: !Platform.isMacOS || _fixture.isEmpty);
}
