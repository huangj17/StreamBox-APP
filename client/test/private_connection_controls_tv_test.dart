import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/media_server.dart'
    show RevocableMediaSession;
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/ui/overlays.dart';

import 'support/source_tabs_harness.dart';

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

class _Login extends Fake
    implements PrivateAdapter, RevocableMediaSession, NamedPrivateServer {
  _Login(this.connection);
  final PrivateConnection connection;
  @override
  String? serverName;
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

/// 分页上停留超过 400ms 自动切换
Future<void> _dwell(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 450));
  await t.pumpAndSettle();
}

/// 设置 › 配置源分页；[attempts] 收集新的登录尝试（不含编辑时回收旧令牌）
Future<ProviderContainer> _pump(
  WidgetTester t,
  _MemoryStore store,
  List<_Login> attempts,
) => pumpSourceTabs(
  t,
  store: store,
  createAdapter: (c, initial) {
    final login = _Login(c);
    if (initial.isEmpty) attempts.add(login);
    return login;
  },
);

void main() {
  const ok = LogicalKeyboardKey.select,
      down = LogicalKeyboardKey.arrowDown,
      up = LogicalKeyboardKey.arrowUp,
      left = LogicalKeyboardKey.arrowLeft,
      right = LogicalKeyboardKey.arrowRight;

  /// 从正在使用的私人分页进入「编辑连接」
  const edit = [down, down, ok];

  testWidgets(
    'remote can add an authenticated account, edit its credentials, select it, and return to public',
    (t) async {
      final store = _MemoryStore(), attempts = <_Login>[];
      final container = await _pump(t, store, attempts);
      expect(_focus, 'source-tab-public');
      await _key(t, right);
      expect(_focus, 'source-tab-add');
      await _key(t, ok);
      expect(_focus, 'source-kind-emby');
      await _key(t, down);
      expect(_focus, 'source-kind-jellyfin');
      await _key(t, ok);
      expect(_focus, 'private:form:kind');
      expect(find.text('新增 Jellyfin 配置源'), findsOneWidget);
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
      // 新增只多一个分页，不改变正在使用的配置源
      expect(_focus, 'source-tab-${c.id}');
      expect(store.active, isNull);

      await _key(t, down);
      expect(_focus, 'source-private-use');
      await _key(t, down);
      expect(_focus, 'source-private-edit');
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
      expect(_focus, 'source-private-edit');
      await _key(t, up);
      expect(_focus, 'source-private-use');
      await _key(t, ok);
      expect(store.active, c.id);
      expect(find.text('正在使用'), findsOneWidget);

      await _key(t, up);
      expect(_focus, 'source-tab-${c.id}');
      await _key(t, left);
      expect(_focus, 'source-tab-public');
      await _dwell(t);
      await _key(t, down);
      expect(_focus, 'source-public-use');
      await _key(t, ok);
      expect(store.active, isNull);
      expect(store.accounts.length, 1);
      expect(SbToast.current.value?.message, '已切回公共片源');
      expect(container.read(privateSourceRevisionProvider), 4);
      expect(t.takeException(), isNull);
    },
  );

  testWidgets(
    'password eye: remote reaches it from the end of the field, taps keep focus',
    (t) async {
      final store = _MemoryStore(), attempts = <_Login>[];
      await _pump(t, store, attempts);
      await _key(t, right);
      await _key(t, ok);
      expect(_focus, 'source-kind-emby');
      await _key(t, ok);
      for (final _ in List.filled(4, 0)) {
        await _key(t, down);
      }
      expect(_focus, 'private:form:password');
      final password = find.byType(TextField).at(3);
      bool obscured() => t.widget<TextField>(password).obscureText;
      await t.enterText(password, 'secret-pass');
      await t.pumpAndSettle();
      expect(obscured(), isTrue);
      expect(find.byIcon(Icons.visibility_outlined), findsOneWidget);

      // 光标在末尾：右键到眼睛上，确认键显示密码，左键回到密码框
      await _key(t, right);
      expect(_focus, 'private:form:reveal');
      await _key(t, ok);
      expect(obscured(), isFalse);
      expect(find.byIcon(Icons.visibility_off_outlined), findsOneWidget);
      await _key(t, left);
      expect(_focus, 'private:form:password');
      expect(obscured(), isFalse);

      // 光标不在末尾时右键只移动光标
      final controller = t.widget<TextField>(password).controller!;
      controller.selection = const TextSelection.collapsed(offset: 0);
      await _key(t, right);
      expect(_focus, 'private:form:password');
      expect(controller.selection.baseOffset, 1);

      // 眼睛上按上下键和密码框一样
      controller.selection = TextSelection.collapsed(
        offset: controller.text.length,
      );
      await _key(t, right);
      await _key(t, down);
      expect(_focus, 'private:form:save');
      await _key(t, up);
      await _key(t, right);
      await _key(t, up);
      expect(_focus, 'private:form:username');

      // 点眼睛只切换显示，焦点留在密码框里
      await t.tap(password);
      await t.pumpAndSettle();
      expect(_focus, 'private:form:password');
      await t.tap(find.byIcon(Icons.visibility_off_outlined));
      await t.pumpAndSettle();
      expect(obscured(), isTrue);
      expect(_focus, 'private:form:password');
      expect(controller.text, 'secret-pass');

      await t.enterText(find.byType(TextField).at(1), 'https://emby.example');
      await t.enterText(find.byType(TextField).at(2), 'golden');
      await t.tap(find.text('认证并保存'));
      await t.pumpAndSettle();
      expect(attempts.single.password, 'secret-pass');
      expect(t.takeException(), isNull);
    },
  );

  testWidgets('a blank name becomes the server name, or the host without one', (
    t,
  ) async {
    final store = _MemoryStore(), attempts = <_Login>[];
    await _pump(t, store, attempts);
    Future<PrivateConnection> add(
      String kind,
      String url,
      String? serverName, {
      String name = '',
    }) async {
      await t.tap(find.text('新增配置源'));
      await t.pumpAndSettle();
      await t.tap(find.text(kind));
      await t.pumpAndSettle();
      final fields = find.byType(TextField);
      await t.enterText(fields.at(0), name);
      await t.enterText(fields.at(1), url);
      await t.enterText(fields.at(2), 'golden');
      await t.enterText(fields.at(3), 'pw');
      await t.tap(find.text('认证并保存'));
      await t.pump();
      attempts.last
        ..serverName = serverName
        ..result.complete(('u${attempts.length}', 't${attempts.length}'));
      await t.pumpAndSettle();
      return store.connections.last;
    }

    expect(
      (await add('Emby', 'https://emby1.example.xyz', '客厅 Emby')).name,
      '客厅 Emby',
    );
    expect(find.text('客厅 Emby'), findsOneWidget, reason: 'tab label');
    final jf = await add('Jellyfin', 'https://jf.example/', null);
    expect(jf.name, 'jf.example');
    expect(
      (await add('Emby', 'https://e.example', '服务器', name: '我的')).name,
      '我的',
    );

    // 自己填的名称编辑时照原样显示
    await t.tap(find.text('客厅 Emby'));
    await t.pumpAndSettle();
    await t.tap(find.text('编辑'));
    await t.pumpAndSettle();
    expect(
      t.widget<TextField>(find.byType(TextField).first).controller!.text,
      '客厅 Emby',
    );
    await t.tap(find.text('取消'));
    await t.pumpAndSettle();

    // 自动起的主机名编辑时显示为空，重新认证后换成服务器名称
    await t.tap(find.text('jf.example'));
    await t.pumpAndSettle();
    await t.tap(find.text('编辑'));
    await t.pumpAndSettle();
    final fields = find.byType(TextField);
    expect(t.widget<TextField>(fields.first).controller!.text, isEmpty);
    await t.enterText(fields.at(3), 'pw');
    await t.tap(find.text('认证并保存'));
    await t.pump();
    attempts.last
      ..serverName = '书房 Jellyfin'
      ..result.complete(('u2', 't-new'));
    await t.pumpAndSettle();
    expect(store.accounts[jf.id]?.name, '书房 Jellyfin');
    expect(store.keys[jf.id], 't-new');
    expect(t.takeException(), isNull);
  });

  testWidgets(
    'cancel and rejected address cannot publish credentials or a late login',
    (t) async {
      final store = _MemoryStore(), attempts = <_Login>[];
      final container = await _pump(t, store, attempts);
      await _key(t, right);
      await _key(t, ok);
      for (final key in [down, down]) {
        await _key(t, key);
      }
      expect(_focus, 'source-kind-webdav');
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
      expect(_focus, 'source-tab-add');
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
      final container = await _pump(t, store, attempts);
      expect(_focus, 'source-tab-old');
      for (final key in edit) {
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
      // 原分页换成新编号的分页，焦点跟过去
      expect(_focus, 'source-tab-$freshId');
      expect(find.text('正在使用'), findsOneWidget);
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
      for (final key in edit) {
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
      expect(_focus, keep ? 'source-private-edit' : 'source-tab-${saved.id}');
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
      await store.select(old.id);
      await _pump(t, store, attempts);
      for (final key in edit) {
        await _key(t, key);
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
      expect(_focus, 'source-private-edit');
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
      final container = await _pump(t, store, []);
      for (final key in [down, down, down]) {
        await _key(t, key);
      }
      expect(_focus, 'source-private-remove');
      await _key(t, ok);
      expect(_focus, 'confirm-cancel');
      await _key(t, right);
      await _key(t, ok);
      expect(store.accounts, isEmpty);
      expect(store.active, isNull);
      // 删掉正在使用的配置源后回到公共片源分页
      expect(_focus, 'source-tab-public');
      expect(container.read(privateSourceRevisionProvider), 1);
      expect(t.takeException(), isNull);
    },
  );
}
