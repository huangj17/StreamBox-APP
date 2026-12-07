import 'dart:typed_data';

/// 开始下载一张图。[onAbort] 登记中止下载的方法。
typedef PrivateImageLoader =
    Future<Uint8List> Function(void Function(void Function() abort) onAbort);

/// 一个账号会话里取过的图片：只在内存里（不落盘），随会话一起丢弃。
///
/// 卡片离开屏幕（滚出列表、切换分类）后再回来直接用已下载的图；同一张图
/// 同时只下载一次，所有等待它的卡片都离开后中止下载。超过 [maxBytes] 时先
/// 丢最久没用过的图。
final class PrivateImageCache {
  PrivateImageCache({this.maxBytes = 40 << 20});

  final int maxBytes;

  // 插入顺序即使用顺序：最前面的最久没用过
  final _done = <Uri, Uint8List>{};
  final _loading = <Uri, _Loading>{};
  int _bytes = 0;
  bool _closed = false;

  int get bytes => _bytes;

  /// 已下载的图（同时记为刚用过）
  Uint8List? peek(Uri url) {
    final hit = _done.remove(url);
    if (hit != null) _done[url] = hit;
    return hit;
  }

  /// [cancel]：这个等待者不再需要这张图。
  ({Future<Uint8List> bytes, void Function() cancel}) fetch(
    Uri url,
    PrivateImageLoader load,
  ) {
    if (_closed) {
      return (bytes: Future.error(StateError('片源已切换')), cancel: () {});
    }
    final hit = peek(url);
    if (hit != null) return (bytes: Future.value(hit), cancel: () {});
    final loading = _loading[url] ?? _start(url, load);
    loading.waiters++;
    var done = false;
    return (
      bytes: loading.future,
      cancel: () {
        if (done) return;
        done = true;
        if (--loading.waiters == 0 && identical(_loading[url], loading)) {
          _loading.remove(url);
          loading.abort?.call();
        }
      },
    );
  }

  _Loading _start(Uri url, PrivateImageLoader load) {
    final loading = _Loading();
    _loading[url] = loading;
    loading.future = Future.sync(() => load((abort) => loading.abort = abort))
        .then((bytes) {
          if (identical(_loading[url], loading)) {
            _loading.remove(url);
            _keep(url, bytes);
          }
          return bytes;
        })
        .whenComplete(() {
          if (identical(_loading[url], loading)) _loading.remove(url);
        });
    // 等待者都取消后没人再听结果，失败不能变成未处理的异常
    loading.future.ignore();
    return loading;
  }

  void _keep(Uri url, Uint8List bytes) {
    // 一张就占去大半的图不留，免得把其他图都挤掉
    if (_closed || bytes.length > maxBytes ~/ 4) return;
    _bytes += bytes.length - (_done.remove(url)?.length ?? 0);
    _done[url] = bytes;
    while (_bytes > maxBytes && _done.isNotEmpty) {
      _bytes -= _done.remove(_done.keys.first)!.length;
    }
  }

  /// 会话结束：丢掉所有图，中止进行中的下载
  void close() {
    _closed = true;
    _done.clear();
    _bytes = 0;
    final loading = _loading.values.toList();
    _loading.clear();
    for (final l in loading) {
      l.abort?.call();
    }
  }
}

final class _Loading {
  late final Future<Uint8List> future;
  void Function()? abort;
  int waiters = 0;
}
