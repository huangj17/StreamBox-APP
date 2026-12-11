import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/core/network/url_policy.dart';
import 'package:streambox/data/cast/cast_media_server.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/features/player/engine/playback_target.dart';

Future<HttpServer> _upstream(
  FutureOr<void> Function(HttpRequest) handle,
) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handle);
  addTearDown(() => server.close(force: true));
  return server;
}

Future<(HttpClientResponse, Uint8List)> _fetch(
  Uri uri, {
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient()..autoUncompress = false;
  try {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    final response = await request.close();
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      bytes.add(chunk);
    }
    return (response, bytes.takeBytes());
  } finally {
    client.close(force: true);
  }
}

void main() {
  group('m3u8 改写', () {
    test('URI 行、KEY / MAP / MEDIA 属性都换成代理地址，非 http 的保留', () {
      const text =
          '#EXTM3U\n'
          '#EXT-X-VERSION:7\n'
          '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="audio/zh.m3u8"\n'
          '#EXT-X-KEY:METHOD=AES-128,URI="key.bin",IV=0x1\n'
          '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://abc"\n'
          '#EXT-X-MAP:URI="/init.mp4"\n'
          '\n'
          '#EXTINF:4.0,\n'
          'seg1.ts?t=1\n'
          '#EXTINF:4.0,\n'
          'https://cdn2.example.com/seg2.ts\n';
      final out = rewritePlaylist(
        text,
        Uri.parse('https://cdn.example.com/v/index.m3u8'),
        (u) => 'P[$u]',
      );
      expect(
        out,
        '#EXTM3U\n'
        '#EXT-X-VERSION:7\n'
        '#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID="a",URI="P[https://cdn.example.com/v/audio/zh.m3u8]"\n'
        '#EXT-X-KEY:METHOD=AES-128,URI="P[https://cdn.example.com/v/key.bin]",IV=0x1\n'
        '#EXT-X-KEY:METHOD=SAMPLE-AES,URI="skd://abc"\n'
        '#EXT-X-MAP:URI="P[https://cdn.example.com/init.mp4]"\n'
        '\n'
        '#EXTINF:4.0,\n'
        'P[https://cdn.example.com/v/seg1.ts?t=1]\n'
        '#EXTINF:4.0,\n'
        'P[https://cdn2.example.com/seg2.ts]\n',
      );
    });
  });

  group('请求头代理', () {
    late HttpServer up;
    final seen = <String>[];

    setUp(() async {
      seen.clear();
      up = await _upstream((req) async {
        seen.add('${req.uri.path} ${req.headers.value('referer')}');
        if (req.headers.value('referer') != 'https://site.example/') {
          req.response.statusCode = 403;
          return req.response.close();
        }
        switch (req.uri.path) {
          case '/v/index.m3u8':
            req.response.headers.contentType = ContentType(
              'application',
              'vnd.apple.mpegurl',
            );
            req.response.write(
              '#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="key.bin"\n'
              '#EXTINF:4,\nseg1.ts\n#EXT-X-ENDLIST\n',
            );
          case '/v/plain':
            // 不写类型、地址也没有后缀的播放列表
            req.response.headers.contentType = ContentType.text;
            req.response.write('#EXTM3U\n#EXTINF:4,\nseg1.ts\n');
          case '/v/seg1.ts':
            final data = List.generate(100, (i) => i);
            final range = req.headers.value('range');
            if (range == 'bytes=10-19') {
              req.response.statusCode = 206;
              req.response.headers
                ..set('content-range', 'bytes 10-19/100')
                ..contentLength = 10;
              req.response.add(data.sublist(10, 20));
            } else {
              req.response.contentLength = 100;
              req.response.add(data);
            }
          case '/v/ranged.m3u8' || '/v/listing':
            // 支持 Range 的播放列表：带 Range 时只回一段
            const list = '#EXTM3U\n#EXTINF:4,\nseg1.ts\n#EXT-X-ENDLIST\n';
            final bytes = utf8.encode(list);
            req.response.headers.contentType = req.uri.path.endsWith('.m3u8')
                ? ContentType('application', 'vnd.apple.mpegurl')
                : ContentType.text;
            if (req.headers.value('range') != null) {
              req.response.statusCode = 206;
              req.response.headers.set(
                'content-range',
                'bytes 0-9/${bytes.length}',
              );
              req.response.add(bytes.sublist(0, 10));
            } else {
              req.response.add(bytes);
            }
          case '/v/text-seg.ts':
            // 伪装成文本的大分片（超过播放列表的 4 MB 上限）
            req.response.headers.contentType = ContentType.text;
            const size = 5 * 1024 * 1024;
            final range = req.headers.value('range');
            if (range == 'bytes=10-19') {
              req.response.statusCode = 206;
              req.response.headers
                ..set('content-range', 'bytes 10-19/$size')
                ..contentLength = 10;
              req.response.add(List.filled(10, 7));
            } else {
              req.response.contentLength = size;
              for (var i = 0; i < 5; i++) {
                req.response.add(Uint8List(1024 * 1024)..fillRange(0, 4, 71));
              }
            }
          case '/v/jump':
            req.response
              ..statusCode = 302
              ..headers.set('location', 'http://10.1.2.3/secret');
          default:
            req.response.statusCode = 404;
        }
        await req.response.close();
      });
    });

    Future<CastHeaderProxy> proxy({bool strict = false}) async {
      final p = await CastHeaderProxy.start(
        const {'Referer': 'https://site.example/'},
        host: '127.0.0.1',
        allowLoopback: true,
        upstreamCheck: strict
            ? UrlPolicy.requirePlaybackUrl
            : (raw) {
                final u = Uri.parse(raw);
                if (u.host != '127.0.0.1' || u.port != up.port) {
                  throw const FormatException('不许');
                }
                return u;
              },
      );
      addTearDown(p.close);
      return p;
    }

    test('带请求头取播放列表并改写，分片按 Range 转发', () async {
      final p = await proxy();
      final entry = p.urlFor(
        Uri.parse('http://127.0.0.1:${up.port}/v/index.m3u8'),
      );
      expect(entry.path, endsWith('/index.m3u8'));
      final (res, body) = await _fetch(entry);
      expect(res.statusCode, 200);
      expect(
        res.headers.contentType?.mimeType,
        'application/vnd.apple.mpegurl',
      );
      final text = utf8.decode(body);
      final lines = text.split('\n');
      final segment = Uri.parse(lines[3]);
      expect(segment.host, '127.0.0.1');
      expect(segment.port, entry.port);
      expect(segment.pathSegments.first, 'c');
      expect(text, contains('URI="http://127.0.0.1:${entry.port}/c/'));

      final (seg, bytes) = await _fetch(
        segment,
        headers: {'range': 'bytes=10-19'},
      );
      expect(seg.statusCode, 206);
      expect(seg.headers.value('content-range'), 'bytes 10-19/100');
      expect(bytes, List.generate(10, (i) => i + 10));
      expect(seen, everyElement(endsWith(' https://site.example/')));
    });

    test('text/plain 的播放列表也认得出来', () async {
      final p = await proxy();
      final (res, body) = await _fetch(
        p.urlFor(Uri.parse('http://127.0.0.1:${up.port}/v/plain')),
      );
      expect(res.statusCode, 200);
      expect(utf8.decode(body), contains('/c/'));
    });

    test('带 Range 请求播放列表：拿整份并改写', () async {
      final p = await proxy();
      for (final path in ['/v/ranged.m3u8', '/v/listing']) {
        final (res, body) = await _fetch(
          p.urlFor(Uri.parse('http://127.0.0.1:${up.port}$path')),
          headers: {'range': 'bytes=0-'},
        );
        expect(res.statusCode, 200, reason: path);
        final text = utf8.decode(body);
        expect(text, startsWith('#EXTM3U'), reason: path);
        expect(text, contains('/c/'), reason: path);
        expect(text, contains('#EXT-X-ENDLIST'), reason: path);
      }
    });

    test('text/plain 的分片照常转发：不受 4 MB 限制，Range 照转', () async {
      final p = await proxy();
      final seg = p.urlFor(
        Uri.parse('http://127.0.0.1:${up.port}/v/text-seg.ts'),
      );
      final (res, body) = await _fetch(seg);
      expect(res.statusCode, 200);
      expect(body.length, 5 * 1024 * 1024);
      expect(body.sublist(0, 4), [71, 71, 71, 71]);

      final (part, bytes) = await _fetch(
        seg,
        headers: {'range': 'bytes=10-19'},
      );
      expect(part.statusCode, 206);
      expect(
        part.headers.value('content-range'),
        endsWith('/${5 * 1024 * 1024}'),
      );
      expect(bytes, List.filled(10, 7));
    });

    test('签名不对、路径不对都是 404，上游一次也不请求', () async {
      final p = await proxy();
      final good = p.urlFor(Uri.parse('http://127.0.0.1:${up.port}/v/seg1.ts'));
      final tampered = good.replace(
        pathSegments: [
          'c',
          'AAAAAAAAAAAAAAAAAAAAAA',
          ...good.pathSegments.skip(2),
        ],
      );
      expect((await _fetch(tampered)).$1.statusCode, 404);
      expect((await _fetch(good.replace(path: '/c/x'))).$1.statusCode, 404);
      expect(seen, isEmpty);
    });

    test('上游是私网或本机地址时拒绝；跳转到私网也拒绝', () async {
      final strict = await proxy(strict: true);
      final (r1, _) = await _fetch(
        strict.urlFor(Uri.parse('http://127.0.0.1:${up.port}/v/seg1.ts')),
      );
      expect(r1.statusCode, 502);
      expect(seen, isEmpty);

      final p = await proxy();
      final (r2, _) = await _fetch(
        p.urlFor(Uri.parse('http://127.0.0.1:${up.port}/v/jump')),
      );
      expect(r2.statusCode, 502);
    });

    test('只接受私网来源：本机来源在正式模式下 404', () async {
      final p = await CastHeaderProxy.start(const {}, host: '127.0.0.1');
      addTearDown(p.close);
      final (res, _) = await _fetch(
        p.urlFor(Uri.parse('https://cdn.example.com/a.mp4')),
      );
      expect(res.statusCode, 404);
    });
  });

  group('私人中转的局域网模式', () {
    test('不算播放会话；只接受私网来源', () async {
      final up = await _upstream((req) async {
        req.response.headers.contentLength = 3;
        req.response.add([1, 2, 3]);
        await req.response.close();
      });
      final base = Uri.parse('http://127.0.0.1:${up.port}/nas/');
      final media = base.resolve('movie.mkv');

      final strict = await PrivateRelay.startLan(base, media, const {
        'Authorization': 'secret',
      }, host: '127.0.0.1');
      addTearDown(strict.close);
      expect(PrivateRelay.owns(strict.uri), isFalse);
      expect(
        () => PlaybackTarget.privateSession(strict.uri),
        throwsFormatException,
      );
      expect((await _fetch(strict.uri)).$1.statusCode, 404);

      final open = await PrivateRelay.startLan(
        base,
        media,
        const {'Authorization': 'secret'},
        host: '127.0.0.1',
        allowLoopback: true,
      );
      addTearDown(open.close);
      final (res, body) = await _fetch(open.uri);
      expect(res.statusCode, 200);
      expect(body, [1, 2, 3]);
    });
  });

  group('投屏播放目标', () {
    test('接收端解析域名：解析到本机、本机网卡地址的一律拒绝', () async {
      final dns = <String, List<String>>{
        'cdn.example.com': ['93.184.216.34'],
        'nas.lan': ['192.168.1.20'],
        'loop.example.com': ['93.184.216.34', '127.0.0.1'],
        'mapped.example.com': ['::ffff:127.0.0.1'],
        'cgnat.example.com': ['100.64.0.9'],
        'self.example.com': ['192.168.1.50'],
      };
      Future<List<InternetAddress>> lookup(String host) async => [
        for (final a in dns[host] ?? const <String>[]) InternetAddress(a),
      ];
      Future<Set<String>> own() async => {'127.0.0.1', '192.168.1.50'};
      Future<Uri> check(String raw) =>
          UrlPolicy.requireCastTarget(raw, lookup: lookup, ownAddresses: own);

      expect(
        (await check('https://cdn.example.com/a.m3u8')).host,
        'cdn.example.com',
      );
      expect((await check('http://nas.lan/v.mkv')).host, 'nas.lan');
      expect((await check('http://192.168.1.3:8000/c/x')).host, '192.168.1.3');
      for (final bad in [
        'http://loop.example.com/a',
        'http://mapped.example.com/a',
        'http://cgnat.example.com/a',
        'http://self.example.com/a',
        // 电视自己的局域网地址
        'http://192.168.1.50:7788/x',
        'http://[::ffff:127.0.0.1]/a',
        // 解析不到
        'http://nowhere.example.com/a',
        'http://127.0.0.1/a',
      ]) {
        await expectLater(check(bad), throwsFormatException, reason: bad);
      }
    });

    test('接收端放行公网和局域网地址，拒绝本机和链路本地', () {
      const t = PlaybackTarget.cast();
      expect(t.isPrivate, isFalse);
      expect(t.probesQualities, isFalse);
      expect(t.require('http://192.168.1.3:8000/c/x').host, '192.168.1.3');
      expect(t.require('http://10.0.0.2/a').host, '10.0.0.2');
      expect(
        t.require('https://cdn.example.com/a.m3u8').host,
        'cdn.example.com',
      );
      for (final bad in [
        'http://127.0.0.1/a',
        'http://localhost:8080/a',
        'http://169.254.0.1/a',
        'http://100.64.0.1/a',
        'http://[::1]/a',
        'http://0.0.0.0/a',
        'file:///a',
      ]) {
        expect(() => t.require(bad), throwsFormatException, reason: bad);
      }
      expect(
        () => t.require('https://cdn.example.com/a', headers: {'a': 'b'}),
        throwsFormatException,
      );
      // 公共播放仍然不许局域网地址
      expect(
        () => const PlaybackTarget.public().require('http://192.168.1.3/a'),
        throwsFormatException,
      );
    });
  });
}
