// Run with: python3 integration_test/private_relay_runner.py --ios <simulator-UDID>
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:streambox/core/router/app_router.dart';
import 'package:streambox/data/local/player_settings_storage.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';
import 'package:streambox/ui/controls.dart';

import '../test/support/sb_harness.dart';

const _fixture = String.fromEnvironment('PRIVATE_RELAY_FIXTURE');
const _user = 'fixture-reader', _password = 'fixture-password';
const _account = 'iPhone touch NAS', _title = 'iOS fixture movie';

Future<void> _until(
  WidgetTester t,
  bool Function() condition,
  String reason,
) async {
  final timer = Stopwatch()..start();
  while (!condition() && timer.elapsed < const Duration(seconds: 25)) {
    if (find.text('无法播放此文件').evaluate().isNotEmpty) {
      fail('Player rejected the fixture: $reason');
    }
    await t.pump(const Duration(milliseconds: 100));
  }
  expect(condition(), isTrue, reason: reason);
}

Future<void> _tap(WidgetTester t, Finder f) async {
  await _until(t, () => f.evaluate().isNotEmpty, 'present: $f');
  await t.ensureVisible(f);
  await _until(t, () => f.hitTestable().evaluate().isNotEmpty, 'touchable: $f');
  await t.tap(f);
  await t.pump();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'iPhone touch: WebDAV login, libmpv authenticated relay/Range, controls and saved history',
    (t) async {
      // The test entry point bypasses main().
      MediaKit.ensureInitialized();
      final base = Uri.parse(_fixture);
      final http = HttpClient()..findProxy = (_) => 'DIRECT';
      addTearDown(() => http.close(force: true));
      final denied = await (await http.headUrl(
        base.resolve('movie.mp4'),
      )).close();
      expect(denied.statusCode, HttpStatus.unauthorized);
      await denied.drain<void>();
      final dir = await Directory.systemTemp.createTemp('ios-touch-nas-');
      Hive.init(dir.path);
      final store = PrivateStore(), settings = PlayerSettingsStorage();
      addTearDown(() async {
        try {
          for (final c in store.connections) {
            await store.remove(c.id);
          }
        } finally {
          await Hive.close();
          await dir.delete(recursive: true);
        }
      });
      await Future.wait([store.init(), settings.init()]);
      // The legacy manager address now opens Settings › 配置源.
      final router = buildAppRouter(initialLocation: '/private-media');
      final container = ProviderContainer(
        overrides: [
          ...sbTestOverrides(),
          privateStoreProvider.overrideWithValue(store),
          playerSettingsStorageProvider.overrideWithValue(settings),
        ],
      );
      addTearDown(container.dispose);
      addTearDown(router.dispose);
      // Text is delivered through the test IME; all buttons are operated by
      // touch on the actual iPhone viewport, without focus requests or key
      // events. Only the hop from Settings to Home goes through the router.
      t.testTextInput.register();
      addTearDown(t.testTextInput.unregister);
      await t.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: sbTestApp(router: router, mobile: true, rootRouter: true),
        ),
      );
      await _tap(t, find.text('新增'));
      await _tap(t, find.text('WebDAV'));
      await _until(
        t,
        () => find.text('新增 WebDAV 配置源').evaluate().isNotEmpty,
        'WebDAV login sheet',
      );
      for (final (i, value) in [_account, _fixture, _user, _password].indexed) {
        final field = find.byType(TextField).at(i);
        await _tap(t, field);
        await t.enterText(field, value);
      }
      await _tap(t, find.text('认证并保存'));
      await _until(
        t,
        () => store.connections.isNotEmpty,
        'real WebDAV login and iOS credential write',
      );
      final c = store.connections.single;
      expect(await store.secret(c.id), _password);
      await _until(
        t,
        () => find.byType(TextField).evaluate().isEmpty,
        'login sheet dismissed',
      );
      // The new server gets its own tab in Settings › 配置源.
      await _tap(t, find.text('使用这个服务器'));
      await _until(t, () => store.activeId == c.id, 'private source selected');
      router.go('/');
      await _tap(t, find.text(_title));
      // Resume in the last third of a throttled movie so libmpv cannot
      // satisfy the seek using just its initial buffer.
      await store.checkpoint(
        c.id,
        const PrivateItem(
          id: 'movie.mp4',
          title: _title,
          kind: MediaKind.file,
          position: Duration(seconds: 92),
          duration: Duration(seconds: 128),
        ),
      );
      await _tap(t, find.text('播放'));
      final view = find.byType(Video);
      await _until(t, () => view.evaluate().isNotEmpty, 'media_kit Video attached');
      final controller = t.widget<Video>(view).controller;
      final player = controller.player;
      await _until(
        t,
        () => player.state.playing && player.state.position.inSeconds >= 93,
        'libmpv playing after saved seek',
      );
      final source = player.state.playlist.medias.single;
      final relay = Uri.parse(source.uri);
      expect(PrivateRelay.owns(relay), isTrue);
      expect(relay.host, InternetAddress.loopbackIPv4.address);
      expect(
        source.httpHeaders ?? const {},
        isEmpty,
        reason: 'libmpv must not receive NAS credentials',
      );
      await controller.waitUntilFirstFrameRendered.timeout(
        const Duration(seconds: 5),
      );
      expect(controller.rect.value!.size, const Size(320, 180));
      expect(player.state.duration.inSeconds, 128);

      await t.tapAt(t.getCenter(find.byType(PrivatePlayerScreen)));
      await _tap(t, find.byIcon(Icons.pause_rounded));
      await _until(t, () => !player.state.playing, 'libmpv pause');
      final paused = player.state.position;
      await t.pump(const Duration(milliseconds: 600));
      expect(
        (player.state.position - paused).inMilliseconds.abs(),
        lessThan(150),
      );
      await _tap(t, find.byIcon(Icons.forward_10_rounded));
      await _until(
        t,
        () => player.state.position > paused + const Duration(seconds: 8),
        'touch seek',
      );
      await _tap(t, find.byIcon(Icons.play_arrow_rounded));
      await _until(
        t,
        () =>
            player.state.playing &&
            player.state.position > paused + const Duration(seconds: 10),
        'resume clock',
      );

      final query = await http.getUrl(base.resolve('observations'));
      query.headers.set(
        'Authorization',
        'Basic ${base64Encode(utf8.encode('$_user:$_password'))}',
      );
      final observations = await query.close();
      expect(observations.statusCode, 200);
      final requests =
          (jsonDecode(await utf8.decoder.bind(observations).join()) as List)
              .cast<Map>();
      expect(
        requests.any((r) => r['method'] == 'GET' && r['start'] == 0),
        isTrue,
      );
      final ranged = requests.firstWhere(
        (r) =>
            r['method'] == 'GET' &&
            r['status'] == 206 &&
            r['range'] != null &&
            (r['start'] as int) > (r['size'] as int) ~/ 2,
      );
      await _tap(
        t,
        find.byWidgetPredicate(
          (w) => w is SbRoundButton && w.tooltip == '退出播放',
        ),
      );
      await _until(
        t,
        () => find.byType(PrivatePlayerScreen).evaluate().isEmpty,
        'touch return to library',
      );
      expect(store.history(c.id).single.position.inSeconds, greaterThan(100));
      expect(PrivateRelay.owns(relay), isFalse);
      expect(t.takeException(), isNull);
      debugPrint(
        'IOS_RELAY 320x180/128s authenticated_range=${ranged['range']} '
        'status=206 checkpoint=${store.history(c.id).single.position.inSeconds}s relay_closed=true',
      );
      await t.pumpWidget(const SizedBox());
      await t.pumpAndSettle();
    },
    skip: !Platform.isIOS || _fixture.isEmpty,
  );
}
