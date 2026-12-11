import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/media_server.dart'
    show RevocableMediaSession;
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/source/source_manage_page.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/overlays.dart';

import 'support/source_tabs_harness.dart';

class _MemoryStore extends PrivateStore {
  final accounts = <String, PrivateConnection>{};
  String? active;
  @override
  String? get activeId => active;
  @override
  List<PrivateConnection> get connections => accounts.values.toList();
  @override
  Future<void> add(PrivateConnection c, String secret) async =>
      accounts[c.id] = c;
  @override
  Future<void> remove(String id) async {
    accounts.remove(id);
    if (active == id) active = null;
  }

  @override
  Future<void> select(String? id) async => active = id;
}

class _Login extends Fake implements PrivateAdapter, RevocableMediaSession {
  _Login(this.connection);
  final PrivateConnection connection;
  final result = Completer<(String, String)>();
  @override
  String sessionToken = '';
  @override
  Future<void> logout() async {}
  @override
  Future<(String, String)> login(String value) async {
    final response = await result.future;
    sessionToken = response.$2;
    return response;
  }

  @override
  void close() {}
}

PrivateConnection _connection(String id, PrivateKind kind) => PrivateConnection(
  id: id,
  name: '家庭影院 $id',
  kind: kind,
  base: Uri.parse('https://$id.example'),
  username: 'alice',
  userId: 'user-$id',
);

String? get _focus => FocusManager.instance.primaryFocus?.debugLabel;

/// [android]：平台换成电脑时也按 Android 遥控器的键码发（桌面键位表里没有
/// 确认键）
Future<void> _key(
  WidgetTester t,
  LogicalKeyboardKey key, {
  bool android = false,
}) async {
  await t.sendKeyEvent(key, platform: android ? 'android' : null);
  await t.pumpAndSettle();
}

/// 分页上停留超过 400ms 自动切换
Future<void> _dwell(WidgetTester t) async {
  await t.pump(const Duration(milliseconds: 450));
  await t.pumpAndSettle();
}

Future<ProviderContainer> _pump(
  WidgetTester t,
  _MemoryStore store, {
  List<_Login>? attempts,
  bool preferPrivate = false,
}) => pumpSourceTabs(
  t,
  store: store,
  preferPrivate: preferPrivate,
  createAdapter: (c, _) {
    final login = _Login(c);
    attempts?.add(login);
    return login;
  },
);

List<String> _tabLabels(WidgetTester t) {
  final seg = t.widget<SbSegmented<String>>(find.byType(SbSegmented<String>));
  return [for (final id in seg.options) seg.labelOf(id)];
}

void main() {
  const ok = LogicalKeyboardKey.select,
      down = LogicalKeyboardKey.arrowDown,
      up = LogicalKeyboardKey.arrowUp,
      left = LogicalKeyboardKey.arrowLeft,
      right = LogicalKeyboardKey.arrowRight;

  testWidgets('新增配置源：先选类型，认证保存后成为新分页并选中；删除后回到正在使用的分页', (t) async {
    final store = _MemoryStore()
      ..accounts['A'] = _connection('A', PrivateKind.emby)
      ..active = 'A';
    final attempts = <_Login>[];
    final container = await _pump(t, store, attempts: attempts);
    // 进入时落在正在使用的分页上
    expect(_focus, 'source-tab-A');
    expect(_tabLabels(t), ['公共片源', '家庭影院 A']);
    expect(find.text('正在使用'), findsOneWidget);

    await _key(t, right);
    expect(_focus, 'source-tab-add');
    await _key(t, ok);
    expect(find.byKey(const ValueKey('source-kind-sheet')), findsOneWidget);
    expect(_focus, 'source-kind-emby');
    await _key(t, down);
    expect(_focus, 'source-kind-jellyfin');
    await _key(t, ok);
    expect(find.text('新增 Jellyfin 配置源'), findsOneWidget);
    expect(find.text('Jellyfin'), findsOneWidget);
    for (final (index, value) in [
      '客厅片库',
      'https://nas.example/jellyfin/',
      'bob',
      'secret',
    ].indexed) {
      await t.enterText(find.byType(TextField).at(index), value);
    }
    await t.tap(find.text('认证并保存'));
    await t.pumpAndSettle();
    expect(attempts.single.connection.kind, PrivateKind.jellyfin);
    attempts.single.result.complete(('user-bob', 'token'));
    await t.pumpAndSettle();

    final added = store.connections.singleWhere((c) => c.id != 'A');
    expect(added.name, '客厅片库');
    expect(_tabLabels(t), ['公共片源', '家庭影院 A', '客厅片库']);
    expect(_focus, 'source-tab-${added.id}');
    expect(find.text('使用这个服务器'), findsOneWidget);
    expect(SbToast.current.value?.message, '已新增配置源「客厅片库」');
    // 新增不改变正在使用的配置源
    expect(store.active, 'A');

    await _key(t, down);
    expect(_focus, 'source-private-use');
    await _key(t, down);
    expect(_focus, 'source-private-edit');
    await _key(t, down);
    expect(_focus, 'source-private-remove');
    await _key(t, ok);
    expect(find.text('断开连接？'), findsOneWidget);
    await t.tap(find.text('断开并删除'));
    await t.pumpAndSettle();
    expect(store.connections.map((c) => c.id), ['A']);
    expect(_tabLabels(t), ['公共片源', '家庭影院 A']);
    expect(_focus, 'source-tab-A');
    expect(find.text('正在使用'), findsOneWidget);
    expect(container.read(privateSourceRevisionProvider), 2);
    expect(t.takeException(), isNull);
  });

  testWidgets('磁力索引只在电脑上能新增：只填名称和地址，存索引站的根地址', (t) async {
    final store = _MemoryStore();
    final attempts = <_Login>[];
    await _pump(t, store, attempts: attempts);
    await _key(t, right);
    expect(_focus, 'source-tab-add');
    // 默认的测试平台是 Android：没有这一项
    await _key(t, ok);
    expect(find.text('磁力索引'), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();

    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await _key(t, ok, android: true);
      expect(find.text('影视索引站，磁力边下边播（仅电脑）'), findsOneWidget);
      await t.tap(find.text('磁力索引'));
      await t.pumpAndSettle();
      expect(find.text('新增 磁力索引 配置源'), findsOneWidget);
      // 没有用户名和密码
      expect(find.byType(TextField), findsNWidgets(2));
      expect(find.text('用户名'), findsNothing);
      // 地址栏按下键直接到保存按钮
      await t.tap(find.byType(TextField).at(1));
      await t.pump();
      await _key(t, down, android: true);
      expect(_focus, 'private:form:save');

      await t.enterText(find.byType(TextField).at(0), '书房索引');
      await t.enterText(
        find.byType(TextField).at(1),
        'http://192.168.1.10:4000/api/v1/',
      );
      await t.tap(find.text('连接并保存'));
      await t.pumpAndSettle();
      final login = attempts.single;
      expect(login.connection.kind, PrivateKind.magnet);
      expect(login.connection.base.toString(), 'http://192.168.1.10:4000');
      expect(login.connection.username, '');
      login.result.complete(('', ''));
      await t.pumpAndSettle();
      final added = store.connections.single;
      expect(
        (added.name, added.base.toString()),
        ('书房索引', 'http://192.168.1.10:4000'),
      );
      expect(find.textContaining('磁力索引 · 无需账号'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    expect(t.takeException(), isNull);
  });

  testWidgets('私人分页可直接改用；使用私人服务器时公共片源分页休眠、只提供切回', (t) async {
    final store = _MemoryStore()
      ..accounts['A'] = _connection('A', PrivateKind.emby)
      ..accounts['B'] = _connection('B', PrivateKind.webdav)
      ..active = 'A';
    await _pump(t, store);
    expect(_focus, 'source-tab-A');
    await _key(t, right);
    expect(_focus, 'source-tab-B');
    await _dwell(t);
    expect(find.textContaining('WebDAV · alice @ b.example'), findsOneWidget);
    await _key(t, down);
    expect(_focus, 'source-private-use');
    await _key(t, ok);
    expect(store.active, 'B');
    expect(find.text('正在使用'), findsOneWidget);
    expect(_focus, 'source-private-use');
    expect(SbToast.current.value?.message, '已切换到「家庭影院 B」');

    await _key(t, up);
    expect(_focus, 'source-tab-B');
    await _key(t, left);
    await _key(t, left);
    expect(_focus, 'source-tab-public');
    await _dwell(t);
    expect(find.text('切回公共片源'), findsOneWidget);
    expect(find.textContaining('正在使用「家庭影院 B」'), findsOneWidget);
    expect(find.byType(SourceManagePage), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('从「管理私人连接」跳过来：用着公共片源时先显示第一个私人分页，用着私人服务器时显示它', (t) async {
    final store = _MemoryStore()
      ..accounts['A'] = _connection('A', PrivateKind.emby)
      ..accounts['B'] = _connection('B', PrivateKind.webdav);
    await _pump(t, store, preferPrivate: true);
    expect(_focus, 'source-tab-A');
    expect(find.text('使用这个服务器'), findsOneWidget);
    expect(find.byType(SourceManagePage), findsNothing);
    // 圆点仍标在正在使用的公共片源上
    final seg = t.widget<SbSegmented<String>>(find.byType(SbSegmented<String>));
    expect(seg.markOf!(''), isTrue);
    expect(seg.markOf!('A'), isFalse);

    await t.pumpWidget(const SizedBox());
    store.active = 'B';
    await _pump(t, store, preferPrivate: true);
    expect(_focus, 'source-tab-B');
    expect(find.text('正在使用'), findsOneWidget);
    expect(t.takeException(), isNull);
  });
}
