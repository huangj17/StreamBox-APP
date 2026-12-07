import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'transport.dart';

/// One loopback capability for one direct-play resource. No client-supplied
/// URL, path, cookie or authorization header selects the upstream request.
final class PrivateRelay {
  PrivateRelay._(
    this._server,
    this._base,
    this._media,
    this._headers,
    this.uri,
  );

  final HttpServer _server;
  final Uri _base, _media;
  final Map<String, String> _headers;
  final Uri uri;
  static final _live = <Uri>{};
  static bool owns(Uri uri) => _live.contains(uri);

  final _sockets = <Socket>{};
  final _clients = <PrivateTransport>{};
  final _handlers = <Future<void>>{};
  Future<void>? _closing;

  static Future<PrivateRelay> start(
    Uri base,
    Uri media,
    Map<String, String> headers,
  ) async {
    PrivateTransport.checkUrl(base, media);
    final random = Random.secure();
    final token = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final uri = Uri(
      scheme: 'http',
      host: server.address.address,
      port: server.port,
      path: '/private-media/$token',
    );
    final relay = PrivateRelay._(server, base, media, Map.of(headers), uri);
    _live.add(uri);
    server.listen(relay._accept);
    return relay;
  }

  void _accept(HttpRequest request) {
    final task = _serve(request);
    _handlers.add(task);
    unawaited(task.whenComplete(() => _handlers.remove(task)));
  }

  static const _requestHeaders = {
    'range',
    'if-range',
    'if-none-match',
    'if-modified-since',
    'if-match',
    'if-unmodified-since',
    'accept-encoding',
  };
  // Only representation/validator metadata belongs on the player connection.
  // Never publish upstream redirects, authentication challenges or cookies.
  static const _responseHeaders = {
    'content-type',
    'content-length',
    'content-range',
    'accept-ranges',
    'content-encoding',
    'content-language',
    'content-disposition',
    'etag',
    'last-modified',
    'cache-control',
    'expires',
    'vary',
    'retry-after',
  };

  static final _lineBreak = RegExp(r'[\r\n]');

  // dart:io decodes HTTP transfer framing. Re-frame an originally chunked
  // response so an upstream failure can't masquerade as a clean end of file.
  static Stream<List<int>> _chunked(HttpClientResponse source) async* {
    await for (final bytes in source) {
      if (bytes.isEmpty) continue;
      yield ascii.encode('${bytes.length.toRadixString(16)}\r\n');
      yield bytes;
      yield const [13, 10];
    }
    yield const [48, 13, 10, 13, 10];
  }

  Future<void> _serve(HttpRequest request) async {
    Socket? downstream;
    PrivateTransport? upstream;
    var started = false;
    try {
      final response = request.response;
      if (_closing != null ||
          request.uri.toString() != uri.path ||
          request.headers.value(HttpHeaders.hostHeader) != uri.authority) {
        response.statusCode = HttpStatus.notFound;
        await response.close();
        return;
      }
      if (request.method != 'GET' && request.method != 'HEAD') {
        response.statusCode = HttpStatus.methodNotAllowed;
        response.headers.set(HttpHeaders.allowHeader, 'GET, HEAD');
        await response.close();
        return;
      }

      // HttpServer pauses its request parser while a response is in progress.
      // Observe the socket itself so cancellation also works while waiting for
      // upstream headers, or while the upstream body is stalled between chunks.
      downstream = await response.detachSocket(writeHeaders: false);
      if (_closing != null) return;
      final socket = downstream;
      _sockets.add(socket);
      final client = upstream = PrivateTransport.media(_base);
      _clients.add(client);
      void disconnect() {
        client.close();
        socket.destroy();
      }

      socket.listen(
        (_) {},
        onError: (Object _) => disconnect(),
        onDone: disconnect,
      );
      socket.done.ignore();

      final headers = {'accept-encoding': 'identity', ..._headers};
      for (final name in _requestHeaders) {
        final values = request.headers[name];
        if (values != null) headers[name] = values.join(', ');
      }
      final source = await client.openStream(
        request.method,
        _media,
        headers: headers,
      );
      final chunked =
          source.headers.chunkedTransferEncoding &&
          request.method != 'HEAD' &&
          source.statusCode >= 200 &&
          source.statusCode != 204 &&
          source.statusCode != 304;
      if (_lineBreak.hasMatch(source.reasonPhrase)) {
        throw const HttpException('无效的媒体响应');
      }
      final head = StringBuffer(
        'HTTP/1.1 ${source.statusCode} ${source.reasonPhrase}\r\n',
      );
      source.headers.forEach((name, values) {
        if (_responseHeaders.contains(name.toLowerCase())) {
          for (final value in values) {
            if (_lineBreak.hasMatch(value)) {
              throw const HttpException('无效的媒体响应头');
            }
            head.write('$name: $value\r\n');
          }
        }
      });
      if (chunked) head.write('Transfer-Encoding: chunked\r\n');
      head.write('Connection: close\r\n\r\n');
      socket.add(latin1.encode(head.toString()));
      started = true;
      await socket.flush();
      await socket.addStream(chunked ? _chunked(source) : source);
      await socket.close();
    } catch (_) {
      if (!started && downstream != null && _closing == null) {
        try {
          downstream.write(
            'HTTP/1.1 502 Bad Gateway\r\nContent-Length: 0\r\nConnection: close\r\n\r\n',
          );
          await downstream.flush();
        } catch (_) {
          // A disconnected player doesn't need a gateway response.
        }
      }
    } finally {
      upstream?.close();
      _clients.remove(upstream);
      downstream?.destroy();
      _sockets.remove(downstream);
    }
  }

  Future<void> close() => _closing ??= _shutdown();

  Future<void> _shutdown() async {
    _live.remove(uri);
    _headers.clear();
    for (final client in _clients) {
      client.close();
    }
    for (final socket in _sockets) {
      socket.destroy();
    }
    await _server.close(force: true);
    await Future.wait(_handlers.toList());
  }
}
