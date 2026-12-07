import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:streambox/core/platform/platform_service.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/private_media/private_connections_screen.dart';

import '../test/support/sb_harness.dart';

const _marker = 'TV-PATH-MARKER';
const _root = '/reverse-proxy/$_marker/Media%26TV';
const _user = 'fixture-reader',
    _old = 'fixture-old-key',
    _new = 'fixture-new-key';
const _history = {
  'id': 'watched.mp4',
  'title': 'Watched',
  'kind': 'file',
  'position': 42000,
  'duration': 120000,
};
const _favorite = {
  'id': 'saved.mkv',
  'title': 'Saved',
  'kind': 'file',
  'position': 0,
  'duration': 0,
};

Future<String> _hiveBytes(Directory dir) async {
  final bytes = <int>[];
  await for (final file in dir.list()) {
    if (file is File && RegExp(r'\.hivec?$').hasMatch(file.path)) {
      bytes.addAll(await file.readAsBytes());
    }
  }
  expect(bytes, isNotEmpty);
  return latin1.decode(bytes);
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('unlocked TV migrates and re-edits an existing WebDAV account', (
    t,
  ) async {
    await PlatformService.init();
    expect(PlatformService.isTv, isTrue);
    // By default this is one self-contained test. To exercise process death:
    // run with --no-uninstall --dart-define=SB_VAULT_SEED=<unique id>, stop
    // the app, then rerun with --dart-define=SB_VAULT_RESUME=<same id>.
    const seed = String.fromEnvironment('SB_VAULT_SEED');
    const resume = String.fromEnvironment('SB_VAULT_RESUME');
    expect(seed.isEmpty || resume.isEmpty, isTrue);
    final id = seed.isNotEmpty
        ? seed
        : resume.isNotEmpty
        ? resume
        : PrivateStore.newId();
    expect(id, matches(r'^[a-zA-Z0-9_-]+$'));
    // A package update between test runs may clear the Android code cache.
    // Keep only this fixture's isolated box under durable app-private storage.
    final support = await getApplicationSupportDirectory();
    final dir = Directory('${support.path}/sb-tv-migration-$id');
    expect(await dir.exists(), resume.isNotEmpty);
    if (resume.isEmpty) await dir.create();
    Hive.init(dir.path);
    const vault = FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false),
    );
    // V1 slots are opaque keys. Reserve a test-only name even for named runs.
    final oldSlot = 'streambox.private.fixture.$id';
    var store = PrivateStore(), keepForRelaunch = false;
    addTearDown(() async {
      try {
        if (!keepForRelaunch) {
          await store.init();
          for (final c in store.connections) {
            await store.remove(c.id);
          }
          await vault.delete(key: oldSlot);
        }
      } finally {
        await Hive.close();
        if (!keepForRelaunch) await dir.delete(recursive: true);
      }
    });

    if (resume.isNotEmpty) await store.init();
    final dav = await HttpServer.bind(
      InternetAddress.loopbackIPv4,
      resume.isEmpty ? 0 : store.connections.single.base.port,
    );
    addTearDown(() => dav.close(force: true));
    final url = 'http://127.0.0.1:${dav.port}$_root';
    var accepted = 0, rejected = 0;
    dav.listen((req) async {
      await req.drain<void>();
      if (req.method == 'PROPFIND' &&
          req.uri.toString() == '$_root/' &&
          req.headers.value('depth') == '0' &&
          req.headers.value('authorization') ==
              'Basic ${base64Encode(utf8.encode('$_user:$_new'))}') {
        accepted++;
        req.response.statusCode = HttpStatus.multiStatus;
        req.response.write('''<d:multistatus xmlns:d="DAV:"><d:response>
<d:href>$_root/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/>
</d:resourcetype></d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat>
</d:response></d:multistatus>''');
      } else {
        rejected++;
        req.response.statusCode = HttpStatus.unauthorized;
      }
      await req.response.close();
    });

    Future<void> reopen() async {
      await Hive.close();
      store = PrivateStore();
      await store.init();
    }

    Future<void> verify(String expectedUrl, String expectedPassword) async {
      final snapshot = store.connections.single;
      expect(snapshot.id, id);
      expect(snapshot.base.toString(), Uri.parse(url).origin);
      expect(store.activeId, id);
      expect(store.history(id).single.toMap(), _history);
      expect(store.favorites(id).single.toMap(), _favorite);
      final (account, password) = await store.access(snapshot);
      expect(account.base.toString(), expectedUrl);
      expect(password, expectedPassword);
      expect(await vault.read(key: oldSlot), isNull);
      final bytes = await _hiveBytes(dir);
      for (final value in [_marker, _old, _new]) {
        expect(bytes, isNot(contains(value)));
      }
    }

    if (resume.isEmpty) {
      // V1 wrote the full URL into 'state' and just the password into the
      // platform slot. Do not construct this fixture through the current store.
      final box = await Hive.openBox<Map>('private_media_v1');
      await vault.write(key: oldSlot, value: _old);
      await box.put('state', {
        'active': id,
        'retired': [],
        'garbage': [],
        'accounts': [
          {
            'id': id,
            'name': 'Fixture NAS',
            'kind': 'webdav',
            'base': url,
            'username': _user,
            'userId': '',
            'slot': oldSlot,
            'history': [_history],
            'favorites': [_favorite],
          },
        ],
      });
      await box.flush();
      expect(await _hiveBytes(dir), contains(_marker));
      await reopen();
      await verify(url, _old);
      if (seed.isNotEmpty) {
        keepForRelaunch = true;
        debugPrint('TV vault migration verified; seed process $pid');
        return;
      }
      await reopen();
    }
    await verify(url, _old);

    t.testTextInput.register();
    addTearDown(t.testTextInput.unregister);
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          privateStoreProvider.overrideWithValue(store),
        ],
        child: sbTestApp(home: const PrivateConnectionsScreen()),
      ),
    );
    await t.pumpAndSettle();
    Future<void> focus(String label) async {
      final timer = Stopwatch()..start();
      while (FocusManager.instance.primaryFocus?.debugLabel != label &&
          timer.elapsed < const Duration(seconds: 10)) {
        await t.pump(const Duration(milliseconds: 50));
      }
      expect(FocusManager.instance.primaryFocus?.debugLabel, label);
    }

    Future<void> key(LogicalKeyboardKey key, String target) async {
      // Optional host-driven run: for each request send
      // `adb -s <serial> shell input dpad keyevent KEYCODE_DPAD_<direction>`.
      if (const bool.fromEnvironment('SB_TV_ADB_DPAD')) {
        final direction = key == LogicalKeyboardKey.select
            ? 'CENTER'
            : key == LogicalKeyboardKey.arrowRight
            ? 'RIGHT'
            : 'DOWN';
        debugPrint('TV_DPAD_REQUEST $direction');
      } else {
        await t.sendKeyEvent(key);
      }
      await t.pump();
      await focus(target);
    }

    const down = LogicalKeyboardKey.arrowDown, ok = LogicalKeyboardKey.select;
    await focus('private:add');
    await key(down, 'private:public');
    await key(down, 'private:use:$id');
    await key(LogicalKeyboardKey.arrowRight, 'private:edit:$id');
    await key(ok, 'private:form:kind');
    await key(down, 'private:form:name');
    await key(down, 'private:form:url');
    expect(
      t.widget<TextField>(find.byType(TextField).at(1)).controller!.text,
      url,
    );
    // The test IME supplies characters only; no taps or programmatic focus.
    t.testTextInput.enterText('$url/');
    await key(down, 'private:form:username');
    await key(down, 'private:form:password');
    t.testTextInput.enterText(_new);
    await key(down, 'private:form:save');
    await key(ok, 'private:edit:$id');
    expect(accepted, 1);
    expect(rejected, 0);
    await t.pumpWidget(const SizedBox());
    await t.pumpAndSettle();
    await reopen();
    await verify('$url/', _new);
    debugPrint('TV vault persisted same-account remote edit; process $pid');
  }, skip: !Platform.isAndroid);
}
