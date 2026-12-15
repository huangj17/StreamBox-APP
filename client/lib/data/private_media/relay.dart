import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../lan/phone_input_server.dart';
import 'transport.dart';

/// 本机播放可观察实际响应的偏移、处理流式正文。必须保持字节数和偏移不变。
typedef RelayBody =
    Stream<List<int>> Function(int offset, Stream<List<int>> source);

/// One loopback capability for one direct-play resource. No client-supplied
/// URL, path, cookie or authorization header selects the upstream request.
/// The server's own redirects may leave its origin, without credentials (see
/// [PrivateTransport.media]).
final class PrivateRelay {
  PrivateRelay._(
    this._server,
    this._base,
    this._media,
    this._headers,
    this._foreign,
    this.uri, {
    RelayBody? mapBody,
    bool lan = false,
    bool allowLoopback = false,
  }) : _mapBody = mapBody,
       _lan = lan,
       _allowLoopback = allowLoopback;

  final HttpServer _server;
  final Uri _base, _media;
  final Map<String, String> _headers;
  final ForeignMediaCheck _foreign;
  final Uri uri;
  final RelayBody? _mapBody;

  /// 投屏用的局域网中转：只接受私网 IPv4 来的连接，不算播放会话
  final bool _lan;
  final bool _allowLoopback;
  static final _live = <Uri>{};
  static bool owns(Uri uri) => _live.contains(uri);

  final _sockets = <Socket>{};
  final _clients = <PrivateTransport>{};
  final _handlers = <Future<void>>{};
  Future<void>? _closing;

  /// [foreign] is only replaced by tests, whose loopback servers stand in
  /// for public HTTPS hosts.
  static Future<PrivateRelay> start(
    Uri base,
    Uri media,
    Map<String, String> headers, {
    ForeignMediaCheck foreign = PrivateTransport.publicHttps,
    RelayBody? mapBody,
  }) async {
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
    final relay = PrivateRelay._(
      server,
      base,
      media,
      Map.of(headers),
      foreign,
      uri,
      mapBody: mapBody,
    );
    _live.add(uri);
    server.listen(relay._accept);
    return relay;
  }

  /// 投屏：给同一局域网里的电视用的中转。监听所有网卡，对外地址用 [host]
  /// （和电视同一网段的本机地址）；只接受私网 IPv4 来的连接；不登记成播放
  /// 会话（[owns] 不认它，本机播放器不能拿它当私人会话）。上游凭据仍只在
  /// 中转里。[allowLoopback] 只给测试用。
  static Future<PrivateRelay> startLan(
    Uri base,
    Uri media,
    Map<String, String> headers, {
    required String host,
    bool allowLoopback = false,
    ForeignMediaCheck foreign = PrivateTransport.publicHttps,
  }) async {
    PrivateTransport.checkUrl(base, media);
    final random = Random.secure();
    final token = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    final uri = Uri(
      scheme: 'http',
      host: host,
      port: server.port,
      path: '/private-media/$token',
    );
    final relay = PrivateRelay._(
      server,
      base,
      media,
      Map.of(headers),
      foreign,
      uri,
      lan: true,
      allowLoopback: allowLoopback,
    );
    server.listen(relay._accept);
    return relay;
  }

  bool _peerAllowed(HttpRequest request) {
    if (!_lan) return true;
    final peer = request.connectionInfo?.remoteAddress;
    if (peer == null) return false;
    if (peer.isLoopback) return _allowLoopback;
    return peer.type == InternetAddressType.IPv4 &&
        PhoneInputServer.isPrivateIPv4(peer.address);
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
  static Stream<List<int>> _chunked(Stream<List<int>> source) async* {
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
          !_peerAllowed(request) ||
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
      final client = upstream = PrivateTransport.media(
        _base,
        foreign: _foreign,
      );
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
      final source = await _open(client, request.method, headers);
      Stream<List<int>> body = source;
      if (_mapBody != null && request.method == 'GET') {
        final encoding = source.headers.value(
          HttpHeaders.contentEncodingHeader,
        );
        if (encoding == null || encoding == 'identity') {
          if (source.statusCode == HttpStatus.ok) {
            body = _mapBody(0, source);
          } else if (source.statusCode == HttpStatus.partialContent) {
            final range = source.headers.value(HttpHeaders.contentRangeHeader);
            final start = RegExp(r'^bytes (\d+)-').firstMatch(range ?? '')?[1];
            final offset = int.tryParse(start ?? '');
            if (offset != null) body = _mapBody(offset, source);
          }
        }
      }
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
      await socket.addStream(chunked ? _chunked(body) : body);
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

  /// Where the server's redirects last delivered the media outside its origin
  /// (a signed CDN or cloud-drive URL). A player reads one file with many
  /// range requests; each would otherwise walk the whole chain again, often
  /// seconds per request. Later requests go straight there, on the same terms
  /// as the chain's foreign hops; once it stops answering (an expired
  /// signature) they start from the server again.
  Uri? _direct;

  static bool _delivers(HttpClientResponse res) =>
      res.statusCode >= 200 && res.statusCode < 300;

  Future<HttpClientResponse> _open(
    PrivateTransport client,
    String method,
    Map<String, String> headers,
  ) async {
    Uri? landed;
    final direct = _direct;
    if (direct != null) {
      try {
        final res = await client.openStream(
          method,
          direct,
          headers: headers,
          foreign: true,
          onForeign: (url) => landed = url,
        );
        if (_delivers(res)) {
          if (landed != direct) _direct = landed;
          return res;
        }
        await res.listen(null).cancel();
      } catch (_) {
        if (_closing != null) rethrow;
      }
      if (_direct == direct) _direct = null;
      landed = null;
    }
    final res = await client.openStream(
      method,
      _media,
      headers: headers,
      onForeign: (url) => landed = url,
    );
    if (_delivers(res) && landed != null) _direct = landed;
    return res;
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
