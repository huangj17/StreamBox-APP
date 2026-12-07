import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/core/network/url_policy.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/data/private_media/transport.dart';
import 'package:streambox/features/player/engine/native_engine.dart';
import 'package:streambox/features/player/engine/playback_target.dart';
import 'package:streambox/features/player/engine/video_engine_factory.dart';

Future<Uri> _server(FutureOr<void> Function(HttpRequest) handle) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen(handle);
  addTearDown(() => server.close(force: true));
  return Uri.parse('http://127.0.0.1:${server.port}/nas/');
}

PrivateTransport _transport(Uri base) {
  final transport = PrivateTransport(base);
  addTearDown(transport.close);
  return transport;
}

Future<PrivateRelay> _relay(Uri base, Uri media) async {
  final relay = await PrivateRelay.start(base, media, {
    'Authorization': 'secret',
  });
  addTearDown(relay.close);
  return relay;
}

Future<(HttpClientResponse, Uint8List)> _fetch(
  Uri uri, {
  String method = 'GET',
  Map<String, String> headers = const {},
}) async {
  final client = HttpClient()..autoUncompress = false;
  try {
    final request = await client.openUrl(method, uri);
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
  test(
    'PROPFIND follows in-scope 307 with body and credentials intact',
    () async {
      final seen = <String>[];
      final base = await _server((req) async {
        seen.add(
          '${req.method} ${req.uri} ${req.headers.value('depth')} '
          '${req.headers.value('authorization')} ${await utf8.decoder.bind(req).join()}',
        );
        if (req.uri.path == '/nas/dir') {
          await req.response.redirect(Uri.parse('dir/'), status: 307);
        } else {
          req.response
            ..statusCode = 207
            ..write('目录');
          await req.response.close();
        }
      });
      final (status, data) = await _transport(base).request(
        'PROPFIND',
        base.resolve('dir'),
        headers: {'Depth': '1', 'Authorization': 'secret'},
        body: utf8.encode('xml'),
      );
      expect(status, 207);
      expect(utf8.decode(data), '目录');
      expect(seen, [
        'PROPFIND /nas/dir 1 secret xml',
        'PROPFIND /nas/dir/ 1 secret xml',
      ]);
    },
  );

  test(
    'different origin, sibling roots and ambiguous paths never receive credentials',
    () async {
      final stray = <String>[];
      final other = await _server((req) async {
        stray.add('${req.uri} ${req.headers.value('authorization')}');
        await req.response.close();
      });
      final base = await _server((req) async {
        if (req.uri.path == '/nas/bounce') {
          await req.response.redirect(other.resolve('stolen'));
        } else if (req.uri.path == '/nas/up') {
          await req.response.redirect(Uri.parse('../outside'));
        } else {
          stray.add('${req.uri} ${req.headers.value('authorization')}');
          await req.response.close();
        }
      });
      final transport = _transport(base);
      for (final url in [
        base.resolve('bounce'),
        base.resolve('up'),
        other.resolve('file'),
        base.resolve('../nas2/file'),
        base.resolve('%252e%252e/file'),
        base.resolve('part%2fother'),
        base.resolve('part%255cother'),
        base.replace(userInfo: 'user:secret'),
        base.replace(fragment: 'secret'),
      ]) {
        await expectLater(
          transport.request('GET', url, headers: {'Authorization': 'secret'}),
          throwsA(isA<HttpException>()),
        );
      }
      expect(stray, isEmpty);
      await expectLater(
        PrivateRelay.start(base, other, const {}),
        throwsFormatException,
      );
      final relay = await _relay(base, base.resolve('bounce'));
      final (res, body) = await _fetch(relay.uri);
      expect(res.statusCode, 502);
      expect(res.headers.value('location'), isNull);
      expect(body, isEmpty);
      expect(stray, isEmpty);
    },
  );

  test(
    'redirect loops are bounded; 303 discards the original POST entity',
    () async {
      var loop = 0;
      final base = await _server((req) async {
        final payload = await utf8.decoder.bind(req).join();
        if (req.uri.path == '/nas/loop') {
          loop++;
          await req.response.redirect(Uri.parse('loop'));
        } else if (req.uri.path == '/nas/login') {
          expect(payload, 'login-secret');
          await req.response.redirect(Uri.parse('result'), status: 303);
        } else {
          expect(req.method, 'GET');
          expect(payload, isEmpty);
          expect(req.headers.value('content-type'), isNull);
          req.response.write('ok');
          await req.response.close();
        }
      });
      final transport = _transport(base);
      final (ok, bytes) = await transport.request(
        'POST',
        base.resolve('login'),
        headers: {'Content-Type': 'text/plain'},
        body: utf8.encode('login-secret'),
      );
      expect(ok, 200);
      expect(utf8.decode(bytes), 'ok');
      await expectLater(
        transport.request('GET', base.resolve('loop')),
        throwsA(isA<HttpException>()),
      );
      expect(loop, 6);
    },
  );

  test(
    'metadata limits known/chunked bytes and redacts HTTP and I/O failures',
    () async {
      final base = await _server((req) async {
        final response = req.response;
        if (req.uri.path.endsWith('denied')) {
          response
            ..statusCode = 401
            ..write('sensitive-body');
        } else if (req.uri.path.endsWith('gzip')) {
          final data = gzip.encode(Uint8List(128));
          response.headers.set('content-encoding', 'gzip');
          response.contentLength = data.length;
          response.add(data);
        } else {
          if (req.uri.path.endsWith('known')) response.contentLength = 128;
          if (req.method != 'HEAD') response.add(Uint8List(128));
        }
        await response.close();
      });
      final transport = _transport(base);
      for (final suffix in ['known', 'chunked', 'gzip']) {
        await expectLater(
          transport.request('GET', base.resolve(suffix), maxBytes: 127),
          throwsA(isA<HttpException>()),
        );
        final (_, exact) = await transport.request(
          'GET',
          base.resolve(suffix),
          maxBytes: 128,
        );
        expect(exact.length, 128);
      }
      final (_, head) = await transport.request(
        'HEAD',
        base.resolve('known'),
        maxBytes: 0,
      );
      expect(head, isEmpty);
      final denied = base.resolve('denied?api_key=sensitive-query');
      final error = throwsA(
        isA<HttpException>()
            .having((e) => e.toString(), 'HTTP status', contains('401'))
            .having(
              (e) => e.toString(),
              'redacted',
              isNot(matches('sensitive|127\\.0\\.0\\.1|/nas/')),
            ),
      );
      await expectLater(transport.request('GET', denied), error);
      transport.close();
      await expectLater(
        transport.request('GET', denied),
        throwsA(
          isA<HttpException>().having(
            (e) => e.toString(),
            'redacted',
            isNot(contains('sensitive')),
          ),
        ),
      );
    },
  );

  test(
    'relay streams a file above the metadata cap; HEAD/range/416 are byte-exact',
    () async {
      final file = Uint8List.fromList(
        List.generate(5 * 1024 * 1024 + 19, (i) => i % 251),
      );
      final seen = <String>[];
      final base = await _server((req) async {
        final range = req.headers.value('range');
        seen.add(
          '${req.method} $range ${req.headers.value('authorization')} '
          '${req.headers.value('if-range')} ${req.headers.value('x-injected')}',
        );
        final res = req.response;
        res.headers
          ..set('content-type', 'video/mp4')
          ..set('accept-ranges', 'bytes')
          ..set('etag', '"movie"')
          ..set('set-cookie', 'ticket=upstream-secret')
          ..set('x-emby-token', 'upstream-secret');
        if (range == 'bytes=100-199') {
          res
            ..statusCode = 206
            ..contentLength = 100;
          res.headers.set('content-range', 'bytes 100-199/${file.length}');
          res.add(Uint8List.sublistView(file, 100, 200));
        } else if (range != null) {
          res.statusCode = 416;
          res.headers.set('content-range', 'bytes */${file.length}');
          res.add([0, 255]);
        } else {
          res.contentLength = file.length;
          if (req.method != 'HEAD') res.add(file);
        }
        await res.close();
      });
      final relay = await _relay(
        base,
        base.resolve('private-name.mp4?api_key=sensitive'),
      );
      expect(relay.uri.host, '127.0.0.1');
      expect(
        relay.uri.toString(),
        isNot(matches('sensitive|private-name|/nas/')),
      );
      final (full, payload) = await _fetch(relay.uri);
      expect(full.statusCode, 200);
      expect(payload, orderedEquals(file));
      final (head, empty) = await _fetch(relay.uri, method: 'HEAD');
      expect(head.contentLength, file.length);
      expect(empty, isEmpty);
      final (partial, part) = await _fetch(
        relay.uri,
        headers: {
          'Range': 'bytes=100-199',
          'If-Range': '"movie"',
          'Authorization': 'other',
          'X-Injected': 'bad',
        },
      );
      expect(partial.statusCode, 206);
      expect(
        partial.headers.value('content-range'),
        'bytes 100-199/${file.length}',
      );
      expect(partial.headers.value('content-type'), 'video/mp4');
      expect(partial.headers.value('etag'), '"movie"');
      expect(partial.headers.value('accept-ranges'), 'bytes');
      expect(partial.headers.value('set-cookie'), isNull);
      expect(partial.headers.value('x-emby-token'), isNull);
      expect(partial.contentLength, 100);
      expect(part, file.sublist(100, 200));
      final (invalid, invalidBody) = await _fetch(
        relay.uri,
        headers: {'Range': 'bytes=99999999-'},
      );
      expect(invalid.statusCode, 416);
      expect(invalid.headers.value('content-range'), 'bytes */${file.length}');
      expect(invalidBody, [0, 255]);
      expect(seen, [
        'GET null secret null null',
        'HEAD null secret null null',
        'GET bytes=100-199 secret "movie" null',
        'GET bytes=99999999- secret null null',
      ]);
    },
  );

  test(
    'closing metadata transport aborts in-flight reads without logging secrets',
    () async {
      final requested = Completer<void>();
      final disconnected = Completer<void>();
      final base = await _server((req) async {
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.listen(
          (_) {},
          onError: (Object _) {},
          onDone: () {
            disconnected.complete();
            socket.destroy();
          },
        );
        socket.done.ignore();
        socket.write('HTTP/1.1 200 OK\r\nContent-Length: 1000\r\n\r\nX');
        await socket.flush();
        requested.complete();
      });
      final transport = _transport(base);
      final pending = transport.request(
        'GET',
        base.resolve('video?api_key=sensitive'),
      );
      await requested.future.timeout(const Duration(seconds: 4));
      transport.close();
      await expectLater(
        pending,
        throwsA(
          isA<HttpException>().having(
            (e) => e.toString(),
            'redacted',
            isNot(matches('sensitive|127\\.0\\.0\\.1|/nas/')),
          ),
        ),
      );
      await disconnected.future.timeout(const Duration(seconds: 4));
    },
  );

  test(
    'compressed chunked media and exact token, host, method isolation',
    () async {
      final compressed = gzip.encode(utf8.encode('视频内容'));
      var hits = 0;
      final base = await _server((req) async {
        hits++;
        req.response.headers.set('content-encoding', 'gzip');
        req.response.add(compressed);
        await req.response.close();
      });
      final relay = await _relay(base, base.resolve('movie'));
      final second = await _relay(base, base.resolve('movie'));
      expect(second.uri.path, isNot(relay.uri.path));
      for (final wrong in [
        relay.uri.replace(path: second.uri.path),
        relay.uri.replace(path: '${relay.uri.path}/'),
        relay.uri.replace(query: 'target=other'),
      ]) {
        expect((await _fetch(wrong)).$1.statusCode, 404);
      }
      expect(
        (await _fetch(
          relay.uri,
          headers: {'Host': 'other.test'},
        )).$1.statusCode,
        404,
      );
      expect((await _fetch(relay.uri, method: 'POST')).$1.statusCode, 405);
      expect(hits, 0);
      final (res, bytes) = await _fetch(relay.uri);
      expect(res.headers.value('content-encoding'), 'gzip');
      expect(res.headers.chunkedTransferEncoding, isTrue);
      expect(bytes, compressed);
      expect(hits, 1);
      await Future.wait([relay.close(), relay.close()]);
      await expectLater(_fetch(relay.uri), throwsA(isA<SocketException>()));
      expect((await _fetch(second.uri)).$2, compressed);
    },
  );

  test(
    'a truncated chunked upstream does not become a successful short file',
    () async {
      final base = await _server((req) async {
        final socket = await req.response.detachSocket(writeHeaders: false);
        socket.write(
          'HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n',
        );
        await socket.flush();
        socket.destroy(); // Missing terminating chunk.
      });
      final relay = await _relay(base, base.resolve('cut-short'));
      await expectLater(_fetch(relay.uri), throwsA(isA<HttpException>()));
    },
  );

  for (final afterHeaders in [false, true]) {
    for (final closeSession in [false, true]) {
      test(
        'stalled upstream is cancelled: headers=$afterHeaders sessionClose=$closeSession',
        () async {
          final arrived = Completer<void>();
          final disconnected = Completer<void>();
          final base = await _server((req) async {
            final socket = await req.response.detachSocket(writeHeaders: false);
            socket.listen(
              (_) {},
              onError: (Object _) {},
              onDone: () {
                disconnected.complete();
                socket.destroy();
              },
            );
            socket.done.ignore();
            if (afterHeaders) {
              socket.write('HTTP/1.1 200 OK\r\nContent-Length: 10000\r\n\r\nA');
              await socket.flush();
            }
            arrived.complete();
          });
          final relay = await _relay(base, base.resolve('slow'));
          final player = await Socket.connect(relay.uri.host, relay.uri.port);
          addTearDown(player.destroy);
          final gotBody = Completer<void>();
          final received = StringBuffer();
          player.listen((bytes) {
            received.write(latin1.decode(bytes));
            if (!gotBody.isCompleted &&
                received.toString().contains('\r\n\r\nA')) {
              gotBody.complete();
            }
          }, onError: (Object _) {});
          player.write(
            'GET ${relay.uri.path} HTTP/1.1\r\nHost: ${relay.uri.authority}\r\n\r\n',
          );
          await player.flush();
          await arrived.future.timeout(const Duration(seconds: 4));
          if (afterHeaders) {
            await gotBody.future.timeout(const Duration(seconds: 4));
          }
          if (closeSession) {
            await relay.close().timeout(const Duration(seconds: 4));
          } else {
            player.destroy();
          }
          await disconnected.future.timeout(const Duration(seconds: 4));
        },
      );
    }
  }

  test(
    'private engines pin the exact live URI; public policy is never widened',
    () async {
      final base = await _server((req) => req.response.close());
      final relay = await _relay(base, base.resolve('file'));
      final target = PlaybackTarget.privateSession(relay.uri);
      final engine = NativeEngine(target: target);
      addTearDown(engine.dispose);
      final public = NativeEngine();
      addTearDown(public.dispose);
      final url = relay.uri.toString();
      expect(target.require(url), relay.uri);
      for (final other in [
        url.replaceFirst('127.0.0.1', 'localhost'),
        '$url?',
        '$url#',
        '$url/',
        base.toString(),
        'https://public.example/file',
      ]) {
        await expectLater(engine.open(other), throwsFormatException);
      }
      await expectLater(
        engine.open(url, headers: {'Authorization': 'secret'}),
        throwsFormatException,
      );
      await expectLater(public.open(url), throwsFormatException);
      expect(() => UrlPolicy.requirePlaybackUrl(url), throwsFormatException);
      expect(
        const PlaybackTarget.public()
            .require('https://public.example/file')
            .host,
        'public.example',
      );
      expect(
        () => createPrivateVideoEngine(hardwareDecode: true, sessionUri: base),
        throwsFormatException,
      );
      // Revoke while open() is yielding to dispose its previous controller.
      final opening = engine.open(url);
      final closing = relay.close();
      await expectLater(opening, throwsFormatException);
      await closing;
      await expectLater(engine.open(url), throwsFormatException);
      expect(
        () => createPrivateVideoEngine(
          hardwareDecode: false,
          sessionUri: relay.uri,
        ),
        throwsFormatException,
      );
    },
  );
}
