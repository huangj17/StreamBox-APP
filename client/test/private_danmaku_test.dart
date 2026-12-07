import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/adapters.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';

/// 本机假服务器：按路径回内容，没有的路径回 404
Future<(Uri, List<HttpRequest>)> _server(Map<String, String> files) async {
  final socket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final seen = <HttpRequest>[];
  socket.listen((req) async {
    seen.add(req);
    final body = files[req.uri.path];
    if (body == null) {
      req.response.statusCode = 404;
    } else {
      req.response.write(body);
    }
    await req.response.close();
  });
  addTearDown(() => socket.close(force: true));
  return (Uri.parse('http://127.0.0.1:${socket.port}/'), seen);
}

const _xml = '''<?xml version="1.0" encoding="UTF-8"?>
<i><d p="2,1,25,16777215,0,0,u,1">第二条</d><d p="1,1,25,16777215,0,0,u,2">第一条</d></i>''';

void main() {
  group('WebDAV 同名弹幕文件', () {
    PrivateAdapter adapter(Uri base) {
      final a = createPrivateAdapter(
        PrivateConnection(
          id: 'dav',
          name: 'NAS',
          kind: PrivateKind.webdav,
          base: base.resolve('/dav'),
          username: 'u',
        ),
        'p',
      );
      addTearDown(a.close);
      return a;
    }

    test('视频旁边的同名 .xml 读成弹幕', () async {
      final (base, seen) = await _server({'/dav/Shows/Foo.S01E02.xml': _xml});
      final result = await privateDanmaku(
        adapter(base),
        const PrivateItem(
          id: 'Shows/Foo.S01E02.mkv',
          title: 'Foo.S01E02.mkv',
          kind: MediaKind.file,
        ),
      );
      expect([for (final c in result!.comments) c.text], ['第一条', '第二条']);
      expect(result.match.label, '服务器上的弹幕');
      expect(seen.single.headers.value('authorization'), startsWith('Basic '));
    });

    test('没有同名 .xml、不是文件时为空，不报错', () async {
      final (base, seen) = await _server({});
      final a = adapter(base);
      expect(
        await privateDanmaku(
          a,
          const PrivateItem(
            id: 'Bar.mp4',
            title: 'Bar.mp4',
            kind: MediaKind.file,
          ),
        ),
        isNull,
      );
      expect(
        await privateDanmaku(
          a,
          const PrivateItem(
            id: 'Shows',
            title: 'Shows',
            kind: MediaKind.folder,
          ),
        ),
        isNull,
      );
      expect([for (final r in seen) r.uri.path], ['/dav/Bar.xml']);
    });
  });

  group('Emby / Jellyfin 弹幕插件', () {
    PrivateAdapter adapter(PrivateKind kind, Uri base) {
      final a = createPrivateAdapter(
        PrivateConnection(
          id: kind.name,
          name: 'NAS',
          kind: kind,
          base: base,
          username: 'u',
          userId: 'u1',
        ),
        'tok',
      );
      addTearDown(a.close);
      return a;
    }

    const ep = PrivateItem(id: 'i1', title: '第 1 集', kind: MediaKind.episode);

    test('Emby 带上令牌取插件存的 XML', () async {
      final (base, seen) = await _server({'/emby/api/danmu/i1/raw': _xml});
      final result = await privateDanmaku(adapter(PrivateKind.emby, base), ep);
      expect(result!.comments, hasLength(2));
      expect(seen.single.headers.value('x-emby-token'), 'tok');
    });

    test('Jellyfin 按反代路径取，没装插件、没有弹幕时为空', () async {
      final (base, seen) = await _server({'/jf/api/danmu/i1/raw': _xml});
      final jf = adapter(PrivateKind.jellyfin, base.resolve('/jf'));
      expect((await privateDanmaku(jf, ep))!.comments.first.text, '第一条');
      expect(
        await privateDanmaku(
          jf,
          const PrivateItem(id: 'i2', title: '没有', kind: MediaKind.movie),
        ),
        isNull,
      );
      // 剧集、文件夹这些不是片子，不去问
      expect(
        await privateDanmaku(
          jf,
          const PrivateItem(id: 's1', title: '剧', kind: MediaKind.series),
        ),
        isNull,
      );
      expect(
        [for (final r in seen) r.uri.path],
        ['/jf/api/danmu/i1/raw', '/jf/api/danmu/i2/raw'],
      );
    });

    test('Emby 插件没有这一集时回空内容', () async {
      final (base, _) = await _server({'/emby/api/danmu/i1/raw': ''});
      expect(await privateDanmaku(adapter(PrivateKind.emby, base), ep), isNull);
    });
  });
}
