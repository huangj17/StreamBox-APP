import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/image_cache.dart';

Uri _u(String name) => Uri.parse('https://nas.test/Items/$name/Images/Primary');

/// 手动完成的下载，记录开始和中止的次数
class _Loads {
  final started = <Uri>[];
  final aborted = <Uri>[];
  final _pending = <Uri, Completer<Uint8List>>{};

  PrivateImageLoader of(Uri url) => (onAbort) {
    started.add(url);
    final done = Completer<Uint8List>();
    _pending[url] = done;
    onAbort(() {
      aborted.add(url);
      if (!done.isCompleted) done.completeError(StateError('aborted'));
    });
    return done.future;
  };

  void finish(Uri url, int length) =>
      _pending.remove(url)!.complete(Uint8List(length));
  void fail(Uri url) => _pending.remove(url)!.completeError(StateError('离线'));
}

void main() {
  test('同一张图同时只下载一次，下载完后直接用内存里的同一份', () async {
    final cache = PrivateImageCache();
    final loads = _Loads();
    final a = _u('a');
    final first = cache.fetch(a, loads.of(a));
    final second = cache.fetch(a, loads.of(a));
    expect(loads.started, [a]);
    loads.finish(a, 3);
    final bytes = await first.bytes;
    expect(identical(await second.bytes, bytes), isTrue);
    // 卡片离开屏幕再回来：不再请求服务器，也是同一份（解码缓存可复用）
    expect(identical(cache.peek(a), bytes), isTrue);
    expect(identical(await cache.fetch(a, loads.of(a)).bytes, bytes), isTrue);
    expect(loads.started, [a]);
    first.cancel(); // 下载完后再取消不影响缓存
    expect(cache.peek(a), isNotNull);
  });

  test('等这张图的卡片都离开后才中止下载；之后重新请求', () async {
    final cache = PrivateImageCache();
    final loads = _Loads();
    final a = _u('a');
    final first = cache.fetch(a, loads.of(a));
    final second = cache.fetch(a, loads.of(a));
    final failed = expectLater(first.bytes, throwsStateError);
    first.cancel();
    first.cancel(); // 重复取消只算一次
    expect(loads.aborted, isEmpty);
    second.cancel();
    expect(loads.aborted, [a]);
    await failed;
    final again = cache.fetch(a, loads.of(a));
    expect(loads.started, [a, a]);
    loads.finish(a, 2);
    expect(await again.bytes, hasLength(2));
  });

  test('下载失败不留在缓存里，下次重新请求', () async {
    final cache = PrivateImageCache();
    final loads = _Loads();
    final a = _u('a');
    final failed = cache.fetch(a, loads.of(a));
    loads.fail(a);
    await expectLater(failed.bytes, throwsStateError);
    expect(cache.peek(a), isNull);
    final again = cache.fetch(a, loads.of(a));
    loads.finish(a, 1);
    expect(await again.bytes, hasLength(1));
    expect(loads.started, [a, a]);
  });

  test('超过上限时先丢最久没用过的图；过大的单张图不留', () async {
    final cache = PrivateImageCache(maxBytes: 40);
    final loads = _Loads();
    Future<void> load(String name, int length) async {
      final url = _u(name);
      final r = cache.fetch(url, loads.of(url));
      loads.finish(url, length);
      await r.bytes;
    }

    await load('a', 10);
    await load('b', 10);
    await load('c', 10);
    expect(cache.peek(_u('a')), isNotNull); // a 刚用过，b 最久没用
    await load('d', 10);
    await load('e', 10);
    expect(cache.peek(_u('b')), isNull);
    expect(cache.peek(_u('a')), isNotNull);
    expect(cache.bytes, lessThanOrEqualTo(40));
    await load('huge', 11);
    expect(cache.peek(_u('huge')), isNull);
  });

  test('会话结束：丢掉所有图，中止进行中的下载，之后不再下载', () async {
    final cache = PrivateImageCache();
    final loads = _Loads();
    final a = _u('a'), b = _u('b');
    final done = cache.fetch(a, loads.of(a));
    loads.finish(a, 4);
    await done.bytes;
    final pending = cache.fetch(b, loads.of(b));
    final failed = expectLater(pending.bytes, throwsStateError);
    cache.close();
    expect(loads.aborted, [b]);
    await failed;
    expect(cache.peek(a), isNull);
    expect(cache.bytes, 0);
    await expectLater(cache.fetch(a, loads.of(a)).bytes, throwsStateError);
    expect(loads.started, [a, b]);
  });
}
