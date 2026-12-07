import 'dart:io';
import 'dart:typed_data';

/// Whether a media redirect may leave the connection's origin and path.
typedef ForeignMediaCheck = Future<bool> Function(Uri target);

/// A connection's credentials may only travel to its configured HTTP origin
/// and path (including when a reverse proxy redirects a WebDAV request).
final class PrivateTransport {
  PrivateTransport(Uri base) : this._(base, decode: true, foreign: null);

  PrivateTransport._(
    this.base, {
    required bool decode,
    required ForeignMediaCheck? foreign,
  }) : _client = HttpClient(),
       _foreign = foreign {
    checkUrl(base, base);
    _client
      ..autoUncompress = decode
      ..connectionTimeout = const Duration(seconds: 15)
      ..findProxy = (_) => 'DIRECT';
  }

  /// Byte ranges refer to the wire representation, not a decoded gzip body.
  ///
  /// Media servers often answer the static stream with a redirect to another
  /// origin ("302 direct link" setups: a signed CDN or cloud-drive URL). Only
  /// this transport follows such a redirect, and only after [foreign] approves
  /// the target; from then on it sends nothing but [_portableHeaders].
  /// Metadata and artwork stay on the configured origin and path.
  PrivateTransport.media(Uri base, {ForeignMediaCheck foreign = publicHttps})
    : this._(base, decode: false, foreign: foreign);

  final Uri base;
  final HttpClient _client;
  final ForeignMediaCheck? _foreign;
  bool _closed = false;

  /// Request headers that carry no credentials: once a redirect has left the
  /// connection's scope, every other header (auth tokens, cookies, custom
  /// server headers) is dropped for the rest of the chain.
  static const _portableHeaders = {
    'range',
    'if-range',
    'if-none-match',
    'if-modified-since',
    'if-match',
    'if-unmodified-since',
    'accept-encoding',
  };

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

  /// Default [ForeignMediaCheck]: an HTTPS URL without user info whose host
  /// resolves only to public addresses. A server can't steer the player at
  /// this device, the LAN or plain HTTP.
  static Future<bool> publicHttps(Uri url) async {
    if (url.scheme != 'https' ||
        !url.hasAuthority ||
        url.userInfo.isNotEmpty ||
        url.host.isEmpty) {
      return false;
    }
    final host = url.host.toLowerCase();
    if (host == 'localhost' || host.endsWith('.localhost')) return false;
    final literal = InternetAddress.tryParse(host);
    final List<InternetAddress> addresses;
    try {
      addresses = literal != null
          ? [literal]
          : await InternetAddress.lookup(
              host,
            ).timeout(const Duration(seconds: 10));
    } catch (_) {
      return false;
    }
    return addresses.isNotEmpty && addresses.every(_isPublic);
  }

  // Same ranges as UrlPolicy, plus IPv4-mapped IPv6 and multicast. 198.18/15 is
  // left alone: proxy tools answer DNS with fake IPs from it.
  static bool _isPublic(InternetAddress address) {
    var bytes = address.rawAddress;
    if (bytes.length == 16) {
      final mapped =
          bytes.take(10).every((b) => b == 0) &&
          bytes[10] == 0xff &&
          bytes[11] == 0xff;
      if (!mapped) {
        return !(address.isLoopback ||
            address.isLinkLocal ||
            address.isMulticast ||
            (bytes[0] & 0xfe) == 0xfc ||
            bytes.every((b) => b == 0));
      }
      bytes = bytes.sublist(12);
    }
    if (bytes.length != 4) return false;
    final a = bytes[0], b = bytes[1];
    return !(a == 0 ||
        a == 10 ||
        a == 127 ||
        (a == 100 && b >= 64 && b <= 127) ||
        (a == 169 && b == 254) ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168) ||
        a >= 224);
  }

  static bool _inScope(Uri base, Uri url) {
    try {
      checkUrl(base, url);
      return true;
    } on FormatException {
      return false;
    }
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
  ///
  /// [foreign]: [url] is where an earlier redirect chain of this connection
  /// ended outside its scope; it is requested on the same terms as that
  /// chain's later hops (approved by the foreign check, no credentials).
  /// [onForeign] receives the URL of a final response that came from outside
  /// the scope.
  Future<HttpClientResponse> openStream(
    String method,
    Uri url, {
    Map<String, String> headers = const {},
    List<int>? body,
    Duration? headerTimeout,
    bool foreign = false,
    void Function(Uri url)? onForeign,
  }) async {
    var discardEntity = false;
    // Set once a redirect leaves the connection's scope; never cleared, so a
    // later hop back to the server doesn't regain the credentials either.
    var away = foreign;
    for (var hops = 0; ; hops++) {
      if (_closed) throw const HttpException('私有媒体连接已关闭');
      if (hops > 0 && !away && !_inScope(base, url)) away = true;
      if (!away) {
        checkUrl(base, url);
      } else {
        final allow = _foreign;
        // A request entity may itself be private; it never leaves the server.
        if (allow == null || body != null || !await allow(url)) throw _denied;
        if (_closed) throw const HttpException('私有媒体连接已关闭');
      }
      final req = await _client.openUrl(method, url);
      try {
        req.followRedirects = false;
        for (final e in headers.entries) {
          final name = e.key.toLowerCase();
          if (_connectionHeaders.contains(name) ||
              (away && !_portableHeaders.contains(name)) ||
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
        if (!_redirects.contains(res.statusCode)) {
          if (away) onForeign?.call(url);
          return res;
        }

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

  /// [request] 抛出的「服务器上没有这个」（HTTP 404）
  static bool notFound(Object error) =>
      error is HttpException && error.message.endsWith('（HTTP 404）');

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
