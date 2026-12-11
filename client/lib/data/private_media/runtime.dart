import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../danmaku/danmaku_api.dart';
import '../magnet/magnet_source_adapter.dart';
import 'adapters.dart';
import 'image_cache.dart';
import 'models.dart';
import 'store.dart';
import 'transport.dart';
import 'webdav.dart';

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
      final (:bytes, :cancel) = loadPrivateImage(session, request.url);
      ref.onDispose(cancel);
      return bytes;
    });

/// 卡片（[wide]：横版卡片、舞台背景）用的封面地址。WebDAV 没有图片接口，
/// 封面是和视频放在一起的图片文件：按条目路径给占位地址，取图时才列目录找，
/// 本机播放记录、收藏里的条目也有封面。
Uri? privateImageOf(
  PrivateConnection c,
  PrivateItem item, {
  bool wide = false,
}) {
  if (c.kind == PrivateKind.webdav) return webDavArtwork(item, wide: wide);
  return wide ? item.backdrop ?? item.image : item.image;
}

/// 这个账号会话已经下载过的图（没有时 null）。界面先查这里，回到页面时不
/// 闪一下占位图。
Uint8List? cachedPrivateImage(PrivateAdapter session, Uri url) =>
    session is _Session ? session.images.peek(url) : null;

/// 用连接自己的凭据和传输层取一张图（只发往这个连接的地址，不落盘、不经过
/// 系统代理）。同一会话里下载过的图直接用内存里的；[cancel] 表示调用方不
/// 再需要它，没有其他人等这张图时中止下载。
({Future<Uint8List> bytes, void Function() cancel}) loadPrivateImage(
  PrivateAdapter session,
  Uri url,
) {
  if (session is _Session) {
    return session.images.fetch(
      url,
      (onAbort) => _downloadImage(session, url, onAbort),
    );
  }
  void Function()? abort;
  var cancelled = false;
  return (
    bytes: _downloadImage(session, url, (a) => abort = a),
    cancel: () {
      if (cancelled) return;
      cancelled = true;
      abort?.call();
    },
  );
}

/// 片源服务器自己的弹幕（Emby / Jellyfin 的弹幕插件、WebDAV 上的同名
/// `.xml`）。服务器没有时为 null。
Future<DanmakuResult?> privateDanmaku(
  PrivateAdapter session,
  PrivateItem item,
) async {
  final a = await _unwrap(session);
  if (a is! PrivateDanmakuSource) return null;
  final xml = await (a as PrivateDanmakuSource).danmakuXml(item);
  if (xml == null) return null;
  final comments = DanmakuComment.parseXml(xml);
  if (comments.isEmpty) return null;
  return DanmakuResult(
    const DanmakuMatch(episodeId: '', animeTitle: '服务器上的弹幕', episodeTitle: ''),
    comments,
  );
}

/// 不能中途取消的取图（舞台背景）
Future<Uint8List> fetchPrivateImage(PrivateAdapter session, Uri url) =>
    loadPrivateImage(session, url).bytes;

Future<Uint8List> _downloadImage(
  PrivateAdapter session,
  Uri url,
  void Function(void Function() abort) onAbort,
) async {
  var aborted = false;
  PrivateTransport? transport;
  onAbort(() {
    aborted = true;
    transport?.close();
  });
  final adapter = session is _Session ? await session.ready : session;
  // 等待凭据期间被取消：不再发请求
  if (aborted) throw StateError('封面请求已取消');
  if (adapter is PrivatePublicArtwork &&
      (adapter as PrivatePublicArtwork).publicImage(url)) {
    return _downloadPublicImage(url, onAbort);
  }
  var target = url;
  if (adapter is PrivateArtworkLookup) {
    final found = await (adapter as PrivateArtworkLookup).artwork(url);
    if (found == null) throw StateError('没有封面');
    if (aborted) throw StateError('封面请求已取消');
    target = found;
  }
  final t = transport = PrivateTransport(adapter.requestRoot);
  try {
    final (status, bytes) = await t.request(
      'GET',
      target,
      headers: adapter.headers,
      // WebDAV 的封面是原图，没有服务器端缩小
      maxBytes: privateImageMaxBytes,
    );
    if (status < 200 || status >= 300) {
      throw StateError('图片请求失败（HTTP $status）');
    }
    return bytes is Uint8List ? bytes : Uint8List.fromList(bytes);
  } finally {
    t.close();
  }
}

/// 公开图床上的封面（磁力索引的 TMDB 图片）：不带凭据、不跟随跳转，和公共
/// 片源的封面一样按系统环境的代理设置连接
Future<Uint8List> _downloadPublicImage(
  Uri url,
  void Function(void Function() abort) onAbort,
) async {
  final client = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  onAbort(() => client.close(force: true));
  try {
    final req = await client.getUrl(url);
    req.followRedirects = false;
    final res = await req.close().timeout(const Duration(seconds: 20));
    if (res.statusCode != 200) {
      await res.listen(null).cancel();
      throw StateError('图片请求失败（HTTP ${res.statusCode}）');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in res.timeout(const Duration(seconds: 20))) {
      if (bytes.length + chunk.length > privateImageMaxBytes) {
        throw StateError('图片太大');
      }
      bytes.add(chunk);
    }
    return bytes.takeBytes();
  } finally {
    client.close(force: true);
  }
}

Future<PrivateAdapter> _unwrap(PrivateAdapter a) async =>
    a is _Session ? await a.ready : a;

/// 磁力索引片源的适配器（详情页的资源状态、磁力播放器要用它的接口和缓存）；
/// 别的类型为 null
Future<MagnetIndexAdapter?> privateMagnetOf(PrivateAdapter session) async {
  final a = await _unwrap(session);
  return a is MagnetIndexAdapter ? a : null;
}

/// [parent] 里最近添加的条目。服务器没有这个接口（WebDAV）时取整个目录的前
/// [limit] 项。
Future<List<PrivateItem>> privateLatest(
  PrivateAdapter session,
  String parent, {
  int limit = 24,
}) async {
  final a = await _unwrap(session);
  if (a is PrivateCatalog) {
    return (a as PrivateCatalog).latest(parent, limit: limit);
  }
  return (await a.browse(parent)).take(limit).toList();
}

/// 详情页的完整信息；服务器没有这些接口（WebDAV）时为 null
Future<PrivateDetail?> privateFullDetails(
  PrivateAdapter session,
  String id,
) async {
  final a = await _unwrap(session);
  if (a is! PrivateDetailSource) return null;
  return (a as PrivateDetailSource).fullDetails(id);
}

/// 相似内容；服务器不支持（WebDAV）时为空
Future<List<PrivateItem>> privateSimilar(
  PrivateAdapter session,
  String id,
) async {
  final a = await _unwrap(session);
  if (a is! PrivateDetailSource) return const [];
  return (a as PrivateDetailSource).similar(id);
}

/// [parent] 的一页子项。服务器不能分页（WebDAV）时第一页就返回整个目录、
/// 按名称排列，[total] 等于条目数。
Future<({List<PrivateItem> items, int? total})> privatePage(
  PrivateAdapter session,
  String parent, {
  required int start,
  required int limit,
  PrivateSort sort = PrivateSort.added,
}) async {
  final a = await _unwrap(session);
  if (a is PrivateCatalog) {
    return (a as PrivateCatalog).page(
      parent,
      start: start,
      limit: limit,
      sort: sort,
    );
  }
  final all = await a.browse(parent);
  return (items: all.skip(start).toList(), total: all.length);
}

/// 服务器能不能按 [PrivateSort] 排序、分页（Emby、Jellyfin、磁力索引能，
/// WebDAV 不能）
bool privateCanSort(PrivateConnection c) => c.kind != PrivateKind.webdav;

/// 片库能选的排序，第一个是默认的
List<PrivateSort> privateSortsOf(PrivateConnection c) => switch (c.kind) {
  PrivateKind.webdav => const [PrivateSort.name],
  PrivateKind.jellyfin || PrivateKind.emby => const [
    PrivateSort.added,
    PrivateSort.name,
    PrivateSort.rating,
    PrivateSort.year,
  ],
  PrivateKind.magnet => const [
    PrivateSort.updated,
    PrivateSort.popular,
    PrivateSort.rating,
  ],
};

/// 首页自己排的几行（磁力索引）；按媒体库排「最近添加」的片源为 null
List<PrivateShelf>? privateShelvesOf(PrivateConnection c) =>
    c.kind == PrivateKind.magnet ? MagnetIndexAdapter.homeShelves : null;

class _Session implements PrivateAdapter {
  _Session(this.connection, this.store);
  final PrivateConnection connection;
  final PrivateStore store;
  PrivateAdapter? _adapter;
  Future<PrivateAdapter>? _pending;
  bool _closed = false;

  /// 这个账号取过的图（切换账号时随会话丢弃）
  final images = PrivateImageCache();

  Future<PrivateAdapter> get ready {
    if (_closed) return Future.error(StateError('片源已切换'));
    return _pending ??= _load();
  }

  Future<PrivateAdapter> _load() async {
    try {
      final (account, secret) = await store.access(connection);
      if (_closed) throw StateError('片源已切换');
      return _adapter = createPrivateAdapter(
        account,
        secret,
        history: () => store.history(connection.id),
      );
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
    images.close();
    _adapter?.close();
    _adapter = null;
    _pending = null;
  }
}
