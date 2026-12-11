import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

import '../../core/network/url_policy.dart';
import '../lan/phone_input_server.dart';

/// 本机上和电视同一网段的地址（写进给电视的地址里）。按前三段、前两段匹配，
/// 都不匹配时用任意局域网地址。
Future<String?> localAddressFor(String rendererIp) async {
  final List<String> mine;
  try {
    final nics = await NetworkInterface.list(type: InternetAddressType.IPv4);
    mine = [
      for (final n in nics)
        for (final a in n.addresses)
          if (!a.isLoopback && PhoneInputServer.isPrivateIPv4(a.address))
            a.address,
    ];
  } catch (_) {
    return PhoneInputServer.lanAddress();
  }
  final target = rendererIp.split('.');
  for (final parts in [3, 2]) {
    final prefix = target.take(parts).join('.');
    for (final a in mine) {
      if (a.split('.').take(parts).join('.') == prefix) return a;
    }
  }
  return mine.firstOrNull ?? await PhoneInputServer.lanAddress();
}

/// 改写 m3u8：每条地址（URI 行，以及 `URI="…"` 属性）换成 [proxy] 给的地址。
/// 相对地址按 [base] 补全；不是 http(s) 的（`skd://`、`data:`）原样保留。
String rewritePlaylist(String text, Uri base, String Function(Uri) proxy) {
  String map(String raw) {
    final Uri abs;
    try {
      abs = base.resolve(raw.trim());
    } on FormatException {
      return raw;
    }
    if (abs.scheme != 'http' && abs.scheme != 'https') return raw;
    return proxy(abs);
  }

  final attr = RegExp(r'URI="([^"]*)"');
  final out = StringBuffer();
  final lines = const LineSplitter().convert(text);
  for (var i = 0; i < lines.length; i++) {
    final line = lines[i];
    final t = line.trim();
    if (t.isEmpty) {
      out.write(line);
    } else if (t.startsWith('#')) {
      out.write(line.replaceAllMapped(attr, (m) => 'URI="${map(m[1]!)}"'));
    } else {
      out.write(map(t));
    }
    if (i < lines.length - 1) out.write('\n');
  }
  if (text.endsWith('\n')) out.write('\n');
  return out.toString();
}

/// 投屏时的请求头代理：电视自己拉流时带不了 UA / Referer，这些公共地址由
/// 发送端代为请求。
///
/// - 地址形如 `/c/<签名>/<base64url(原地址)>/<文件名>`，签名是会话密钥的
///   HMAC，不对就 404：不能拿它当开放代理；
/// - 上游地址每一跳（含跳转）都要过 [UrlPolicy.requirePlaybackUrl]，不许
///   私网和本机，不能借它访问发送端所在的局域网；
/// - m3u8（最多 4 MB）改写成同样签过名的地址，分片和 mp4 按 Range 流式转发；
/// - 只接受私网 IPv4 来的连接。投屏结束就关掉。
class CastHeaderProxy {
  CastHeaderProxy._(
    this._server,
    this._host,
    this._headers,
    this._key,
    this._allowLoopback,
    this._check,
  ) {
    _server.listen(_handle, onError: (_) {});
  }

  static const _maxPlaylist = 4 * 1024 * 1024;
  static const _maxRedirects = 5;

  final HttpServer _server;
  final String _host;
  final Map<String, String> _headers;
  final List<int> _key;
  final bool _allowLoopback;
  final Uri Function(String) _check;
  final _client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 10)
    ..autoUncompress = false;
  bool _closed = false;

  /// [host] 是和电视同一网段的本机地址。[allowLoopback] 和 [upstreamCheck]
  /// 只给测试用（测试的上游在本机）。
  static Future<CastHeaderProxy> start(
    Map<String, String> headers, {
    required String host,
    bool allowLoopback = false,
    Uri Function(String)? upstreamCheck,
  }) async {
    final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
    final r = Random.secure();
    return CastHeaderProxy._(
      server,
      host,
      Map.of(headers),
      List.generate(32, (_) => r.nextInt(256)),
      allowLoopback,
      upstreamCheck ?? UrlPolicy.requirePlaybackUrl,
    );
  }

  String _sign(String url) => base64Url
      .encode(Hmac(sha256, _key).convert(utf8.encode(url)).bytes.sublist(0, 16))
      .replaceAll('=', '');

  /// 给电视的地址
  Uri urlFor(Uri upstream) {
    final raw = upstream.toString();
    final enc = base64Url.encode(utf8.encode(raw)).replaceAll('=', '');
    var name = upstream.pathSegments.where((s) => s.isNotEmpty).lastOrNull;
    name = (name == null || name.length > 64)
        ? 'media'
        : name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    return Uri(
      scheme: 'http',
      host: _host,
      port: _server.port,
      pathSegments: ['c', _sign(raw), enc, name],
    );
  }

  Uri? _upstreamOf(Uri request) {
    final s = request.pathSegments;
    if (s.length != 4 || s[0] != 'c') return null;
    final String raw;
    try {
      raw = utf8.decode(base64Url.decode(base64Url.normalize(s[2])));
    } catch (_) {
      return null;
    }
    final expected = utf8.encode(_sign(raw));
    final given = utf8.encode(s[1]);
    if (expected.length != given.length) return null;
    var diff = 0;
    for (var i = 0; i < expected.length; i++) {
      diff |= expected[i] ^ given[i];
    }
    if (diff != 0) return null;
    return Uri.tryParse(raw);
  }

  bool _peerAllowed(HttpRequest req) {
    final peer = req.connectionInfo?.remoteAddress;
    if (peer == null) return false;
    if (peer.isLoopback) return _allowLoopback;
    return peer.type == InternetAddressType.IPv4 &&
        PhoneInputServer.isPrivateIPv4(peer.address);
  }

  static const _forward = {
    'range',
    'if-range',
    'if-none-match',
    'if-modified-since',
  };
  static const _copy = {
    'content-type',
    'content-length',
    'content-range',
    'accept-ranges',
    'etag',
    'last-modified',
    'cache-control',
  };

  static bool _playlistType(String type) => type.contains('mpegurl');
  static bool _playlistPath(Uri u) => u.path.toLowerCase().endsWith('.m3u8');

  /// 开头是不是 `#EXTM3U`（允许 BOM 和空白）
  static bool _looksLikePlaylist(List<int> head) {
    var text = utf8.decode(head, allowMalformed: true);
    if (text.startsWith('\uFEFF')) text = text.substring(1);
    return text.trimLeft().startsWith('#EXTM3U');
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    HttpClientResponse? up;
    StreamIterator<List<int>>? reader;
    try {
      final upstream = _upstreamOf(req.uri);
      if (_closed || !_peerAllowed(req) || upstream == null) {
        res.statusCode = HttpStatus.notFound;
        await res.close();
        return;
      }
      if (req.method != 'GET' && req.method != 'HEAD') {
        res.statusCode = HttpStatus.methodNotAllowed;
        await res.close();
        return;
      }
      // 播放列表要整份改写：不转发 Range（有的电视连 m3u8 也带 Range）
      var (response, finalUrl) = await _open(
        req,
        upstream,
        ranged: !_playlistPath(upstream),
      );
      up = response;
      final type = up.headers.contentType?.mimeType.toLowerCase() ?? '';
      final known = _playlistType(type) || _playlistPath(finalUrl);
      if (known && req.method == 'HEAD') {
        // 改写后长度会变：只给类型
        await up.drain<void>();
        up = null;
        res
          ..statusCode = HttpStatus.ok
          ..headers.contentType = _playlistContentType;
        res.headers.set('cache-control', 'no-cache');
        await res.close();
        return;
      }
      // 地址看不出、类型是 text/* 的（有的线路分片也用 text/plain）：看开头
      // 是不是 #EXTM3U 再决定
      final candidate = known || type.startsWith('text/');
      final status = up.statusCode;
      if (candidate &&
          req.method == 'GET' &&
          (status == HttpStatus.ok || status == HttpStatus.partialContent)) {
        reader = StreamIterator(up);
        up = null;
        final head = await _peek(reader);
        if (_looksLikePlaylist(head)) {
          final List<int> bytes;
          if (status == HttpStatus.partialContent) {
            // 带 Range 拿到的只是一段：不带 Range 重新要整份
            await reader.cancel();
            reader = null;
            final (full, fullUrl) = await _open(req, upstream, ranged: false);
            up = full;
            finalUrl = fullUrl;
            if (full.statusCode != HttpStatus.ok) {
              throw const HttpException('播放列表取不到');
            }
            bytes = await _readCapped(full);
            up = null;
          } else {
            bytes = await _readAll(reader, head);
            reader = null;
          }
          final text = utf8.decode(bytes, allowMalformed: true);
          final List<int> body;
          if (_looksLikePlaylist(bytes)) {
            body = utf8.encode(
              rewritePlaylist(text, finalUrl, (u) => urlFor(u).toString()),
            );
            res.headers.contentType = _playlistContentType;
          } else {
            body = bytes;
            if (type.isNotEmpty) res.headers.set('content-type', type);
          }
          res
            ..statusCode = HttpStatus.ok
            ..contentLength = body.length;
          res.headers.set('cache-control', 'no-cache');
          res.add(body);
          await res.close();
          return;
        }
        // 不是播放列表：照常转发，已经读出来的开头先发
        _copyHeaders(response, res);
        res.add(head);
        final rest = reader;
        reader = null;
        await res.addStream(_rest(rest));
        await res.close();
        return;
      }
      _copyHeaders(up, res);
      if (req.method == 'HEAD') {
        await up.drain<void>();
      } else {
        await res.addStream(up);
      }
      up = null;
      await res.close();
    } catch (_) {
      try {
        res.statusCode = HttpStatus.badGateway;
        await res.close();
      } catch (_) {
        // 已经开始传了：断开就是
      }
    } finally {
      if (reader != null) {
        try {
          await reader.cancel();
        } catch (_) {}
      } else if (up != null) {
        try {
          await up.listen(null).cancel();
        } catch (_) {}
      }
    }
  }

  static final _playlistContentType = ContentType(
    'application',
    'vnd.apple.mpegurl',
    charset: 'utf-8',
  );

  static void _copyHeaders(HttpClientResponse up, HttpResponse res) {
    res.statusCode = up.statusCode;
    up.headers.forEach((name, values) {
      if (_copy.contains(name.toLowerCase())) {
        for (final v in values) {
          res.headers.add(name, v);
        }
      }
    });
    if (up.headers.contentLength < 0) {
      res.headers.chunkedTransferEncoding = true;
    }
  }

  /// 先读开头几十个字节
  static Future<Uint8List> _peek(StreamIterator<List<int>> reader) async {
    final b = BytesBuilder(copy: false);
    while (b.length < 64 && await reader.moveNext()) {
      b.add(reader.current);
    }
    return b.takeBytes();
  }

  static Future<Uint8List> _readAll(
    StreamIterator<List<int>> reader,
    List<int> head,
  ) async {
    final b = BytesBuilder(copy: false)..add(head);
    while (await reader.moveNext()) {
      b.add(reader.current);
      if (b.length > _maxPlaylist) throw const HttpException('播放列表太大');
    }
    return b.takeBytes();
  }

  static Stream<List<int>> _rest(StreamIterator<List<int>> reader) async* {
    while (await reader.moveNext()) {
      yield reader.current;
    }
  }

  /// 一跳一跳跟跳转，每跳都过地址检查。[ranged] 为 false 时不转发 Range。
  Future<(HttpClientResponse, Uri)> _open(
    HttpRequest req,
    Uri start, {
    bool ranged = true,
  }) async {
    var url = _check(start.toString());
    for (var hop = 0; ; hop++) {
      final out = await _client
          .openUrl(req.method, url)
          .timeout(const Duration(seconds: 15));
      out.followRedirects = false;
      _headers.forEach(out.headers.set);
      out.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
      for (final name in _forward) {
        if (!ranged && (name == 'range' || name == 'if-range')) continue;
        final v = req.headers.value(name);
        if (v != null) out.headers.set(name, v);
      }
      final res = await out.close().timeout(const Duration(seconds: 20));
      if (res.isRedirect && hop < _maxRedirects) {
        final location = res.headers.value(HttpHeaders.locationHeader);
        await res.drain<void>();
        if (location == null) throw const HttpException('跳转没有地址');
        url = _check(url.resolve(location).toString());
        continue;
      }
      return (res, url);
    }
  }

  static Future<Uint8List> _readCapped(HttpClientResponse res) async {
    final b = BytesBuilder(copy: false);
    await for (final chunk in res) {
      b.add(chunk);
      if (b.length > _maxPlaylist) throw const HttpException('播放列表太大');
    }
    return b.takeBytes();
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _client.close(force: true);
    await _server.close(force: true);
  }
}
