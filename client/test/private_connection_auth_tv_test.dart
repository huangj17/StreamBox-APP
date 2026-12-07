import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:streambox/data/private_media/adapters.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/private_media/private_connections_screen.dart';

import 'support/sb_harness.dart';

class _LoopbackHttp extends HttpOverrides {}

class _Vault extends Fake implements FlutterSecureStorage {
  final entries = <String, String>{};
  bool rejectWrite = false;
  @override
  Future<String?> read({
    required key,
    iOptions,
    aOptions,
    lOptions,
    webOptions,
    mOptions,
    wOptions,
  }) async => entries[key];
  @override
  Future<void> write({
    required key,
    required value,
    iOptions,
    aOptions,
    lOptions,
    webOptions,
    mOptions,
    wOptions,
  }) async {
    if (rejectWrite) throw StateError('locked');
    entries[key] = value!;
  }

  @override
  Future<void> delete({
    required key,
    iOptions,
    aOptions,
    lOptions,
    webOptions,
    mOptions,
    wOptions,
  }) async {
    entries.remove(key);
  }
}

// Each successful login invalidates any prior token for *that device*, even
// if the client drops the response. Both media reads and logout require the
// exact original device/token pair, not just a nonempty credential.
class _Jellyfin {
  _Jellyfin(this.server) {
    server.listen(_serve);
  }
  final HttpServer server;
  final devices = <String, String>{};
  final logins = <String>[], logouts = <String>[];
  Completer<void>? holdResponse;
  bool missingUser = false;
  String userId = 'user-1';
  Uri get base => Uri.parse('http://127.0.0.1:${server.port}/nas%26TV');

  Future<void> _serve(HttpRequest request) async {
    final authorization = request.headers.value('Authorization') ?? '';
    String? field(String name) =>
        RegExp('$name="([^"]*)"').firstMatch(authorization)?.group(1);
    final device = field('DeviceId'), token = field('Token');
    final path = request.uri.path;
    final response = request.response;
    try {
      if (device == null || !path.startsWith('/nas%26TV/')) {
        response.statusCode = 404;
      } else if (request.method == 'POST' &&
          path.endsWith('/Users/AuthenticateByName')) {
        await request.drain<void>();
        final next = 'token-${logins.length + 1}';
        logins.add(device);
        devices[device] = next;
        await holdResponse?.future;
        response.write(
          jsonEncode({
            if (!missingUser) 'User': {'Id': userId},
            'AccessToken': next,
          }),
        );
      } else if (token == null || devices[device] != token) {
        response.statusCode = 401;
      } else if (path.endsWith('/Sessions/Logout') &&
          request.method == 'POST') {
        devices.remove(device);
        logouts.add(token);
        response.statusCode = 204;
      } else if (path == '/nas%26TV/Users/$userId/Views' &&
          request.method == 'GET') {
        response.write(
          jsonEncode({
            'Items': [
              {'Id': 'm1', 'Name': '授权影片', 'Type': 'Movie'},
            ],
          }),
        );
      } else if (path == '/nas%26TV/Users/$userId/Items/m1') {
        response.write('{}');
      } else if (path == '/nas%26TV/Items/m1/PlaybackInfo') {
        await request.drain<void>();
        response.write(
          jsonEncode({
            'MediaSources': [
              {'Id': 'source', 'SupportsDirectPlay': true, 'Protocol': 'File'},
            ],
          }),
        );
      } else if (path == '/nas%26TV/Videos/m1/stream' &&
          request.uri.queryParameters['Static'] == 'true' &&
          request.headers.value('Range') == 'bytes=0-1') {
        response.statusCode = 206;
        response.add([1, 2]);
      } else {
        response.statusCode = 404;
      }
    } finally {
      await response.close();
    }
  }
}

// Keep the widget clock deterministic while real loopback / Hive I/O runs.
Future<void> _until(
  WidgetTester t,
  bool Function() condition,
  String reason,
) async {
  final watch = Stopwatch()..start();
  while (!condition() && watch.elapsed < const Duration(seconds: 5)) {
    await t.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 4)),
    );
    await t.pump(const Duration(milliseconds: 16));
  }
  expect(condition(), isTrue, reason: reason);
  await t.pumpAndSettle();
}

void main() {
  late _Vault vault;
  late final _Jellyfin server;
  late final PrivateStore store;
  late final Directory dir;
  late final PrivateConnection old;
  const film = PrivateItem(id: '1', title: '旧记录', kind: MediaKind.movie);
  final network = _LoopbackHttp();
  PrivateAdapter adapter(PrivateConnection c, String secret) =>
      HttpOverrides.runWithHttpOverrides(
        () => createPrivateAdapter(c, secret),
        network,
      );
  setUp(() async {
    vault = _Vault();
    server = _Jellyfin(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));
    dir = await Directory.systemTemp.createTemp('streambox-edit-');
    Hive.init(dir.path);
    store = PrivateStore(secureStorage: vault);
    await store.init();
    old = PrivateConnection.fromMap({
      'id': 'legacy-library', 'name': '片库', 'kind': 'jellyfin',
      'base': server.base.toString(),
      'username': 'alice',
      'userId': server.userId,
      // Archived records did not have authDeviceId.
    });
    final session = adapter(old, '');
    try {
      final (_, secret) = await session.login('original');
      await store.add(old, secret);
    } finally {
      session.close();
    }
    await store.select(old.id);
    await store.checkpoint(old.id, film);
    await store.toggleFavorite(old.id, film);
  });
  tearDown(() async {
    await server.server.close(force: true).timeout(const Duration(seconds: 5));
    await Hive.close().timeout(const Duration(seconds: 5));
    await dir.delete(recursive: true);
  });
  testWidgets('TV 编辑：撤销迟到与未提交的登录，成功后才回收旧设备令牌', (t) async {
    useTvScreen(t);
    final legacyDevice = sha256
        .convert(utf8.encode(old.id))
        .toString()
        .substring(0, 32);
    expect(server.devices, {legacyDevice: 'token-1'});
    final container = ProviderContainer(
      overrides: [
        ...sbTestOverrides(),
        privateStoreProvider.overrideWithValue(store),
      ],
    );
    addTearDown(container.dispose);
    await t.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: sbTestApp(
          home: PrivateConnectionsScreen(createAdapter: adapter),
        ),
      ),
    );
    await t.pumpAndSettle();

    Future<void> key(LogicalKeyboardKey k) async {
      // These button handlers can start socket or disk work. Bind that work
      // to real time so it can also finish once the widget clock stops.
      await t.runAsync(() => t.sendKeyEvent(k));
      await t.pumpAndSettle();
    }

    Future<void> openEditor({String? address}) async {
      if (FocusManager.instance.primaryFocus?.debugLabel == 'private:add') {
        await key(LogicalKeyboardKey.arrowDown);
        await key(LogicalKeyboardKey.arrowDown);
        await key(LogicalKeyboardKey.arrowRight);
      }
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'private:edit:${old.id}',
      );
      await key(LogicalKeyboardKey.select);
      await _until(
        t,
        () => find.byType(TextField).evaluate().length == 4,
        '编辑器读取安全端点',
      );
      expect(
        t.widget<TextField>(find.byType(TextField).at(1)).controller!.text,
        address ?? server.base.toString(),
      );
    }

    Future<void> submit() async {
      await t.enterText(find.byType(TextField).last, 'renewed-password');
      await key(LogicalKeyboardKey.arrowDown);
      await key(LogicalKeyboardKey.select);
    }

    Future<void> verifyPublishedSession() async {
      await t.runAsync(() async {
        final (c, secret) = await store.access(store.connections.single);
        final session = adapter(c, secret);
        try {
          final movie = (await session.browse(null)).single;
          expect(movie.title, '授权影片');
          final stream = await session.resolve(movie);
          final client = HttpOverrides.runWithHttpOverrides(
            HttpClient.new,
            network,
          );
          try {
            final req = await client.getUrl(stream.url);
            session.headers.forEach(req.headers.set);
            req.headers.set('Range', 'bytes=0-1');
            final res = await req.close();
            expect(res.statusCode, 206);
            expect(
              await res.fold(<int>[], (bytes, chunk) => bytes..addAll(chunk)),
              [1, 2],
            );
          } finally {
            client.close(force: true);
          }
        } finally {
          session.close();
        }
      });
    }

    // Cancel *after* the server has already issued a token.
    await openEditor();
    server.holdResponse = Completer<void>();
    await submit();
    await _until(t, () => server.logins.length == 2, '收到迟到登录请求');
    await key(LogicalKeyboardKey.escape);
    server.holdResponse!.complete();
    server.holdResponse = null;
    await _until(t, () => server.logouts.contains('token-2'), '回收已取消的登录');
    expect(server.devices, {legacyDevice: 'token-1'});
    await verifyPublishedSession();

    // A partially malformed response can still contain a usable session.
    await openEditor();
    server.missingUser = true;
    await submit();
    await _until(t, () => server.logouts.contains('token-3'), '回收无用户标识的令牌');
    server.missingUser = false;

    // The local commit fails after remote authentication. A real request
    // using the durable legacy token must still work, not just a vault read.
    vault.rejectWrite = true;
    await submit();
    await _until(t, () => server.logouts.contains('token-4'), '回收未能提交的令牌');
    expect(find.textContaining('保存失败'), findsOneWidget);
    expect(server.devices, {legacyDevice: 'token-1'});
    expect(store.connections.single.authDeviceId, isNull);
    await verifyPublishedSession();

    vault.rejectWrite = false;
    await t.enterText(find.byType(TextField).at(1), '${server.base}/');
    await submit();
    await _until(t, () => server.logouts.contains('token-1'), '成功提交后回收旧令牌');
    final rotated = store.connections.single;
    expect(store.activeId, old.id);
    expect(rotated.id, old.id);
    expect(rotated.authDeviceId, server.logins.last);
    expect(server.logins.toSet(), hasLength(5));
    expect(server.devices, {rotated.authDeviceId: 'token-5'});
    expect(store.history(old.id).single.id, film.id);
    expect(store.favorites(old.id).single.id, film.id);
    await verifyPublishedSession();

    // Same login name now identifies another server user. Keep the newly
    // authenticated device, but neither old local collection may cross over.
    await openEditor(address: '${server.base}/');
    server.userId = 'reassigned-user';
    await submit();
    await _until(t, () => server.logouts.contains('token-5'), '回收已替换账号的令牌');
    final replacement = store.connections.single;
    expect(server.logins, hasLength(6), reason: '新本地 ID 不应触发二次认证');
    expect(replacement.id, isNot(old.id));
    expect(store.activeId, replacement.id);
    expect(replacement.userId, server.userId);
    expect(replacement.authDeviceId, server.logins.last);
    expect(store.history(replacement.id), isEmpty);
    expect(store.favorites(replacement.id), isEmpty);
    expect(server.devices, {replacement.authDeviceId: 'token-6'});
    await verifyPublishedSession();
  });
}
