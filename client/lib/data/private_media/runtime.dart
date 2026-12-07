import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'adapters.dart';
import 'models.dart';
import 'store.dart';
import 'transport.dart';

final privateStoreProvider = Provider((_) => PrivateStore());
final privateSourceRevisionProvider = StateProvider<int>((_) => 0);
final privateCatalogRevisionProvider = StateProvider.family<int, String>(
  (_, _) => 0,
);

/// Null preserves the existing public catalog, including its selected home site.
/// Connection instances are stable until credentials/identity are replaced.
final activePrivateConnectionProvider = Provider<PrivateConnection?>((ref) {
  ref.watch(privateSourceRevisionProvider);
  final store = ref.watch(privateStoreProvider);
  return store.connections.where((c) => c.id == store.activeId).firstOrNull;
});

/// Exactly one account owns metadata requests, artwork and server credentials.
/// Watching this at the app root also retires the previous session immediately
/// when switching accounts from Settings (no catalog widget mounted).
final currentPrivateAdapterProvider = Provider<PrivateAdapter?>((ref) {
  final c = ref.watch(activePrivateConnectionProvider);
  if (c == null) return null;
  final session = _Session(c, ref.watch(privateStoreProvider));
  ref.onDispose(session.close);
  return session;
});

final privateAdapterProvider =
    Provider.family<PrivateAdapter, PrivateConnection>((ref, c) {
      final session = ref.watch(currentPrivateAdapterProvider);
      if (session == null ||
          !identical(ref.watch(activePrivateConnectionProvider), c)) {
        throw StateError('片源已切换，请重新打开');
      }
      return session;
    });

final privateImageProvider = FutureProvider.autoDispose
    .family<Uint8List, ({PrivateConnection connection, Uri url})>((
      ref,
      request,
    ) async {
      final session = ref.watch(privateAdapterProvider(request.connection));
      PrivateTransport? transport;
      var cancelled = false;
      ref.onDispose(() {
        cancelled = true;
        transport?.close();
      });
      final adapter = session is _Session ? await session.ready : session;
      if (cancelled) throw StateError('封面请求已取消');
      transport = PrivateTransport(adapter.requestRoot);
      final (_, bytes) = await transport.request(
        'GET',
        request.url,
        headers: adapter.headers,
      );
      return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
    });

class _Session implements PrivateAdapter {
  _Session(this.connection, this.store);
  final PrivateConnection connection;
  final PrivateStore store;
  PrivateAdapter? _adapter;
  Future<PrivateAdapter>? _pending;
  bool _closed = false;

  Future<PrivateAdapter> get ready {
    if (_closed) return Future.error(StateError('片源已切换'));
    return _pending ??= _load();
  }

  Future<PrivateAdapter> _load() async {
    try {
      final (account, secret) = await store.access(connection);
      if (_closed) throw StateError('片源已切换');
      return _adapter = createPrivateAdapter(account, secret);
    } finally {
      // Permit retry after the system credential store is unlocked.
      if (_adapter == null) _pending = null;
    }
  }

  @override
  Uri get requestRoot => _adapter!.requestRoot;
  @override
  Map<String, String> get headers => _adapter!.headers;
  @override
  Future<(String, String)> login(String password) =>
      throw UnsupportedError('请通过连接管理重新认证');
  @override
  Future<List<PrivateItem>> browse(String? parent) async =>
      (await ready).browse(parent);
  @override
  Future<List<PrivateItem>> search(String query) async =>
      (await ready).search(query);
  @override
  Future<List<PrivateItem>> resume() async => (await ready).resume();
  @override
  Future<PrivateStream> resolve(PrivateItem item) async =>
      (await ready).resolve(item);
  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async => (await ready).report(item, stream, event, position, paused);
  @override
  void close() {
    _closed = true;
    _adapter?.close();
    _adapter = null;
    _pending = null;
  }
}
