import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/data/private_media/media_server.dart'
    show RevocableMediaSession;
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/private_media/private_connections_screen.dart';

import 'support/sb_harness.dart';

class _MemoryStore extends PrivateStore {
  final accounts = <String, PrivateConnection>{};
  final keys = <String, String>{};
  String? active;
  bool uncertain = false;
  @override
  String? get activeId => active;
  @override
  List<PrivateConnection> get connections => accounts.values.toList();
  @override
  Future<String> secret(String id) async => keys[id]!;
  @override
  Future<(PrivateConnection, String)> access(
    PrivateConnection snapshot,
  ) async => (snapshot, keys[snapshot.id]!);
  @override
  Future<(PrivateConnection, String?)?> accessForEdit(
    PrivateConnection snapshot,
  ) async => (snapshot, keys[snapshot.id]);
  @override
  bool matchesAccount(
    PrivateConnection snapshot,
    PrivateConnection candidate,
  ) => PrivateStore.sameAccount(snapshot, candidate);
  @override
  Future<void> add(PrivateConnection c, String secret) async {
    accounts[c.id] = c;
    keys[c.id] = secret;
  }

  @override
  Future<void> replace(
    PrivateConnection expected,
    PrivateConnection c,
    String secret,
  ) async {
    if (uncertain) throw const PrivateCommitUncertain();
    expect(identical(accounts[expected.id], expected), isTrue);
    accounts.remove(expected.id);
    keys.remove(expected.id);
    await add(c, secret);
    if (active == expected.id) active = c.id;
  }

  @override
  Future<void> remove(String id) async {
    accounts.remove(id);
    keys.remove(id);
    if (active == id) active = null;
  }

  @override
  Future<void> select(String? id) async => active = id;
}

class _Login extends Fake implements PrivateAdapter, RevocableMediaSession {
  _Login(this.connection);
  final PrivateConnection connection;
  final result = Completer<(String, String)>();
  String? password;
  int closes = 0;
  int logouts = 0;
  @override
  String sessionToken = '';
  @override
  Future<void> logout() async => logouts++;
  @override
  Future<(String, String)> login(String value) async {
    password = value;
    final response = await result.future;
    sessionToken = response.$2;
    return response;
  }

  @override
  void close() => closes++;
}

String? get _focus => FocusManager.instance.primaryFocus?.debugLabel;
Future<void> _key(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await t.pumpAndSettle();
}

Future<(ProviderContainer, GoRouter)> _pump(
  WidgetTester t,
  _MemoryStore store,
  List<_Login> attempts,
) async {
  useTvScreen(t);
  final container = ProviderContainer(
    overrides: [
      ...sbTestOverrides(),
      privateStoreProvider.overrideWithValue(store),
    ],
  );
  final router = GoRouter(
    initialLocation: '/private/connections',
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Text('测试首页')),
      GoRoute(
        path: '/private/connections',
        builder: (_, _) => PrivateConnectionsScreen(
          createAdapter: (c, initial) {
            final login = _Login(c);
            if (initial.isEmpty) attempts.add(login);
            return login;
          },
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  addTearDown(router.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: sbTestApp(router: router),
    ),
  );
  await t.pumpAndSettle();
  return (container, router);
}

void main() {
  const ok = LogicalKeyboardKey.select,
      down = LogicalKeyboardKey.arrowDown,
      right = LogicalKeyboardKey.arrowRight;

  testWidgets(
    'remote can add an authenticated account, edit its credentials, select it, and return to public',
    (t) async {
      final store = _MemoryStore(), attempts = <_Login>[];
      final (container, router) = await _pump(t, store, attempts);
      expect(_focus, 'private:add');
      await _key(t, ok);
      expect(_focus, 'private:form:kind');
      await _key(t, ok);
      await _key(t, down);
      await _key(t, ok);
      expect(find.text('Jellyfin'), findsOneWidget);
      for (final (index, value) in [
        '家庭片库',
        'http://192.168.1.3:8096/jellyfin/',
        'alice',
        'typed-pass',
      ].indexed) {
        await _key(t, down);
        final field = t.widget<TextField>(find.byType(TextField).at(index));
        expect(
          field.focusNode!.hasPrimaryFocus,
          isTrue,
          reason: 'remote field $index',
        );
        if (index == 3) expect(field.obscureText, isTrue);
        await t.enterText(find.byType(TextField).at(index), value);
      }
      await _key(t, down);
      expect(_focus, 'private:form:save');
      await _key(t, ok);
      expect(attempts.single.connection.kind, PrivateKind.jellyfin);
      expect(attempts.single.connection.base.path, '/jellyfin/');
      expect(attempts.single.password, 'typed-pass');
      expect(store.accounts, isEmpty);
      attempts.single.result.complete(('server-id', 'server-token'));
      await t.pumpAndSettle();
      final c = store.connections.single;
      expect(c.userId, 'server-id');
      expect(store.keys[c.id], 'server-token');
      expect(attempts.single.closes, 1);
      expect(container.read(privateSourceRevisionProvider), 1);

      await _key(t, down);
      expect(_focus, 'private:public');
      await _key(t, down);
      expect(_focus, 'private:use:${c.id}');
      await _key(t, right);
      expect(_focus, 'private:edit:${c.id}');
      await _key(t, ok);
      expect(
        t.widget<TextField>(find.byType(TextField).last).controller!.text,
        '',
      );
      await t.enterText(find.byType(TextField).last, 'renewed-password');
      await _key(t, down);
      await _key(t, ok);
      attempts.last.result.complete(('server-id', 'rotated-token'));
      await t.pumpAndSettle();
      expect(store.accounts.length, 1);
      expect(store.keys[c.id], 'rotated-token');
      await _key(t, LogicalKeyboardKey.arrowLeft);
      expect(_focus, 'private:use:${c.id}');
      await _key(t, ok);
      expect(store.active, c.id);
      expect(find.text('测试首页'), findsOneWidget);
      router.go('/private/connections');
      await t.pumpAndSettle();
      await _key(t, down);
      await _key(t, ok);
      expect(store.active, isNull);
      expect(store.accounts.length, 1);
      expect(find.text('测试首页'), findsOneWidget);
      expect(container.read(privateSourceRevisionProvider), 4);
    },
  );

  testWidgets(
    'cancel and rejected address cannot publish credentials or a late login',
    (t) async {
      final store = _MemoryStore(), attempts = <_Login>[];
      final (container, _) = await _pump(t, store, attempts);
      await _key(t, ok);
      final url = find.byType(TextField).at(1);
      await t.enterText(url, 'https://nas.example/dav?secret=bad');
      await t.tap(find.text('认证并保存'));
      await t.pumpAndSettle();
      expect(find.textContaining('请输入完整的 HTTP(S)'), findsOneWidget);
      expect(attempts, isEmpty);
      await t.enterText(url, 'https://nas.example/dav');
      await t.tap(find.text('认证并保存'));
      await t.pumpAndSettle();
      await _key(t, LogicalKeyboardKey.escape);
      expect(attempts.single.closes, 1);
      attempts.single.result.complete(('', 'must-not-be-saved'));
      await t.pumpAndSettle();
      expect(store.accounts, isEmpty);
      expect(container.read(privateSourceRevisionProvider), 0);
      expect(_focus, 'private:add');
    },
  );

  testWidgets(
    'a reassigned Jellyfin username gets a new local ID without logging in twice',
    (t) async {
      final store = _MemoryStore(), attempts = <_Login>[];
      final old = PrivateConnection(
        id: 'old',
        name: '家庭片库',
        kind: PrivateKind.jellyfin,
        base: Uri.parse('https://nas.example/jellyfin'),
        username: 'alice',
        userId: 'original-user',
      );
      await store.add(old, 'original-token');
      await store.select(old.id);
      final (container, _) = await _pump(t, store, attempts);
      for (final key in [down, down, right, ok]) {
        await _key(t, key);
      }
      await t.enterText(find.byType(TextField).last, 'password');
      await _key(t, down);
      await _key(t, ok);
      expect(store.active, old.id);
      expect(store.keys[old.id], 'original-token');
      expect(attempts.single.connection.authDeviceId, isNotNull);
      attempts.single.result.complete(('new-user', 'token-for-new-device'));
      await t.pumpAndSettle();
      expect(attempts.single.closes, 1);
      final saved = store.connections.single;
      final freshId = saved.id;
      expect(freshId, isNot('old'));
      expect(store.active, freshId);
      expect(saved.userId, 'new-user');
      expect(saved.authDeviceId, attempts.single.connection.authDeviceId);
      expect(store.keys, {freshId: 'token-for-new-device'});
      expect(container.read(privateSourceRevisionProvider), 1);
    },
  );

  for (final (kind, from, to, newName, keep) in [
    (PrivateKind.webdav, '/dav', '/dav/', 'alice', true),
    (PrivateKind.emby, '/proxy', '/proxy/emby/', 'alice', true),
    (PrivateKind.emby, '/proxy/emby/', '/proxy', 'alice', true),
    (PrivateKind.emby, '/proxy', '/Proxy/emby', 'alice', false),
    (PrivateKind.webdav, '/dav', '/dav//', 'alice', false),
    (PrivateKind.webdav, '/dav', '/dav/', 'bob', false),
    (PrivateKind.jellyfin, '/one', '/two', 'alice', false),
  ]) {
    testWidgets('${kind.name}: $from → $to ($newName) keep=$keep', (t) async {
      final store = _MemoryStore(), attempts = <_Login>[];
      final old = PrivateConnection(
        id: 'existing',
        kind: kind,
        name: '家庭片库',
        base: Uri.parse('https://nas.example$from'),
        username: 'alice',
        // Even the same remote user ID does not bind unrelated API roots.
        userId: kind == PrivateKind.webdav ? '' : 'server-user',
      );
      await store.add(old, 'old-key');
      await store.select(old.id);
      await _pump(t, store, attempts);
      for (final key in [down, down, right, ok]) {
        await _key(t, key);
      }
      await t.enterText(find.byType(TextField).at(1), 'https://nas.example$to');
      await t.enterText(find.byType(TextField).at(2), newName);
      await t.enterText(find.byType(TextField).last, 'new-password');
      await _key(t, down);
      await _key(t, ok);
      attempts.single.result.complete((old.userId, 'new-key'));
      await t.pumpAndSettle();
      final saved = store.connections.single;
      expect(saved.id == old.id, keep);
      expect(saved.base.path, to);
      expect(store.active, saved.id);
      expect(store.keys, {saved.id: 'new-key'});
    });
  }

  testWidgets(
    'uncertain durable publication does not revoke a possibly committed Jellyfin login',
    (t) async {
      final store = _MemoryStore()..uncertain = true;
      final attempts = <_Login>[];
      final old = PrivateConnection(
        kind: PrivateKind.jellyfin,
        id: 'existing',
        name: '电视片库',
        base: Uri.parse('https://nas.example/jellyfin'),
        username: 'alice',
        userId: 'original',
      );
      await store.add(old, 'old-token');
      await _pump(t, store, attempts);
      for (final k in [down, down, right, ok]) {
        await _key(t, k);
      }
      await t.enterText(find.byType(TextField).last, 'pass');
      await _key(t, down);
      await _key(t, ok);
      attempts.single.result.complete(('original', 'trial-token'));
      await t.pumpAndSettle();
      expect(find.textContaining('无法确认保存结果'), findsOneWidget);
      expect(find.textContaining('原连接未更改'), findsNothing);
      expect(attempts.single.logouts, 0);
      expect(attempts.single.closes, 1);
      await _key(t, LogicalKeyboardKey.escape);
      expect(_focus, 'private:edit:existing');
    },
  );

  testWidgets(
    'remote deletion requires confirmation and leaves a valid focus target',
    (t) async {
      final store = _MemoryStore();
      await store.add(
        PrivateConnection(
          id: 'a',
          name: '家庭片库',
          kind: PrivateKind.webdav,
          base: Uri.parse('https://nas.example/dav'),
        ),
        'secret',
      );
      await store.select('a');
      final (container, _) = await _pump(t, store, []);
      for (final key in [down, down, right, right, ok]) {
        await _key(t, key);
      }
      expect(_focus, 'confirm-cancel');
      await _key(t, right);
      await _key(t, ok);
      expect(store.accounts, isEmpty);
      expect(store.active, isNull);
      expect(_focus, 'private:add');
      expect(container.read(privateSourceRevisionProvider), 1);
    },
  );
}
