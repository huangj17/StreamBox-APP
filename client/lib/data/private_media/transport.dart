import 'dart:io';
import 'dart:typed_data';

/// A connection's credentials may only travel to its configured HTTP origin
/// and path (including when a reverse proxy redirects a WebDAV request).
final class PrivateTransport {
  PrivateTransport(Uri base) : this._(base, decode: true);

  PrivateTransport._(this.base, {required bool decode})
    : _client = HttpClient() {
    checkUrl(base, base);
    _client
      ..autoUncompress = decode
      ..connectionTimeout = const Duration(seconds: 15)
      ..findProxy = (_) => 'DIRECT';
  }

  /// Byte ranges refer to the wire representation, not a decoded gzip body.
  PrivateTransport.media(Uri base) : this._(base, decode: false);

  final Uri base;
  final HttpClient _client;
  bool _closed = false;

  static const _denied = FormatException('地址不在私有媒体连接的范围内');
  static const _metadataTimeout = Duration(seconds: 20);
  static const _redirects = {301, 302, 303, 307, 308};
  static const _connectionHeaders = {
    'host',
    'connection',
    'content-length',
    'transfer-encoding',
    'proxy-authorization',
    'proxy-connection',
    'upgrade',
  };
  static final _unsafeChar = RegExp(r'[/\\\x00-\x1f\x7f]');
  static final _encodedChar = RegExp(r'%([0-9a-fA-F]{2})');

  static List<String> _path(Uri uri) {
    final parts = uri.pathSegments.toList();
    for (final part in parts) {
      // Some proxies decode more than once. Reject ambiguous separators and
      // dot components without disallowing ordinary filenames containing %.
      var value = part;
      for (var depth = 0; ; depth++) {
        if (value == '.' || value == '..' || _unsafeChar.hasMatch(value)) {
          throw _denied;
        }
        final next = value.replaceAllMapped(
          _encodedChar,
          (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)),
        );
        if (next == value) break;
        if (depth >= 4) throw _denied;
        value = next;
      }
    }
    if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();
    return parts;
  }

  static void checkUrl(Uri base, Uri url) {
    try {
      if (!{'http', 'https'}.contains(url.scheme) ||
          !url.hasAuthority ||
          url.host.isEmpty ||
          base.userInfo.isNotEmpty ||
          base.hasFragment ||
          url.userInfo.isNotEmpty ||
          url.hasFragment ||
          url.scheme != base.scheme ||
          url.host != base.host ||
          url.port != base.port) {
        throw _denied;
      }
      final prefix = _path(base);
      final target = _path(url);
      if (target.length < prefix.length) throw _denied;
      for (var i = 0; i < prefix.length; i++) {
        if (prefix[i] != target[i]) throw _denied;
      }
    } on FormatException {
      // URI decoding exceptions may contain the entire input.
      throw _denied;
    }
  }

  /// Streaming counterpart for the relay. The owner must consume or cancel
  /// the response, or close this transport on player disconnect.
  Future<HttpClientResponse> openStream(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    List<int>? body,
    Duration? headerTimeout,
  }) async {
    var discardEntity = false;
    for (var hops = 0; ; hops++) {
      if (_closed) throw const HttpException('私有媒体连接已关闭');
      checkUrl(base, url);
      final req = await _client.openUrl(method, url);
      try {
        req.followRedirects = false;
        for (final e in headers.entries) {
          final name = e.key.toLowerCase();
          if (_connectionHeaders.contains(name) ||
              (discardEntity && name.startsWith('content-'))) {
            continue;
          }
          req.headers.set(name, e.value);
        }
        if (body != null) {
          req.contentLength = body.length;
          req.add(body);
        }
        final pending = req.close();
        final res = await (headerTimeout == null
            ? pending
            : pending.timeout(headerTimeout));
        if (!_redirects.contains(res.statusCode)) return res;

        // Do not download a potentially unbounded redirect body.
        await res.listen(null).cancel();
        final location = res.headers.value(HttpHeaders.locationHeader);
        if (location == null || hops >= 5) {
          throw const HttpException('私有媒体重定向无效');
        }
        url = url.resolve(location);
        if ((res.statusCode == 303 && method != 'HEAD') ||
            ((res.statusCode == 301 || res.statusCode == 302) &&
                method == 'POST')) {
          method = 'GET';
          body = null;
          discardEntity = true;
        }
      } catch (_) {
        req.abort();
        rethrow;
      }
    }
  }

  Future<(int, List<int>)> request(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    List<int>? body,
    int maxBytes = 4194304,
  }) async {
    if (maxBytes < 0) throw RangeError.value(maxBytes, 'maxBytes');
    final HttpClientResponse res;
    try {
      res = await openStream(
        method,
        url,
        headers: headers,
        body: body,
        headerTimeout: _metadataTimeout,
      );
    } catch (_) {
      // IO, parsing and header exceptions may echo URLs, bodies or tokens.
      throw const HttpException('私有媒体请求失败');
    }
    final status = res.statusCode;
    if (status < 200 || status >= 300) {
      await res.listen(null).cancel();
      throw HttpException('私有媒体请求失败（HTTP $status）');
    }
    final bytes = BytesBuilder(copy: false);
    const tooLarge = HttpException('私有媒体响应超过大小限制');
    if (method != 'HEAD' &&
        res.compressionState !=
            HttpClientResponseCompressionState.decompressed &&
        res.contentLength > maxBytes) {
      await res.listen(null).cancel();
      throw tooLarge;
    }
    try {
      await for (final chunk in res.timeout(_metadataTimeout)) {
        if (chunk.length > maxBytes - bytes.length) throw tooLarge;
        bytes.add(chunk);
      }
    } catch (e) {
      if (identical(e, tooLarge)) rethrow;
      throw const HttpException('私有媒体响应读取失败');
    }
    return (status, bytes.takeBytes());
  }

  void close() {
    _closed = true;
    _client.close(force: true);
  }
}
