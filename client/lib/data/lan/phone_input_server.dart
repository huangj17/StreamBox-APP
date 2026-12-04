import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// 手机输入的用途：决定手机网页上的标题、提示和校验。
enum PhoneInputKind { search, source }

/// 一次手机输入：电视上展示 [url] 的二维码，手机提交的文字从 [submissions]
/// 出来。弹层关闭时调用 [close]。
abstract class PhoneInputSession {
  Uri get url;
  Stream<String> get submissions;
  Future<void> close();
}

/// 没有局域网地址（没连 Wi-Fi / 网线）或端口打不开
class PhoneInputUnavailable implements Exception {
  const PhoneInputUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 电视上的局域网小网页：手机扫码打开，输入片名或配置地址后提交，电视马上
/// 收到。
///
/// - 只监听 IPv4，优先 7788 端口（被占用时随机端口）；
/// - 地址带随机口令，口令不对一律 404；
/// - 只在弹层打开期间运行，关掉弹层就停止监听。
class PhoneInputServer implements PhoneInputSession {
  PhoneInputServer._(this._server, this.url, this._kind) {
    _server.listen(_handle, onError: (_) {});
  }

  static const preferredPort = 7788;
  static const _maxBody = 8 * 1024;

  final HttpServer _server;
  final PhoneInputKind _kind;
  final _submissions = StreamController<String>.broadcast();

  @override
  final Uri url;

  @override
  Stream<String> get submissions => _submissions.stream;

  /// 打开监听。[host] 为空时自动找局域网 IPv4 地址，找不到抛出
  /// [PhoneInputUnavailable]。
  static Future<PhoneInputServer> start(
    PhoneInputKind kind, {
    String? host,
    int port = preferredPort,
  }) async {
    final address = host ?? await lanAddress();
    if (address == null) {
      throw const PhoneInputUnavailable('没有连接局域网，暂时不能用手机输入');
    }
    HttpServer server;
    try {
      server = await HttpServer.bind(InternetAddress.anyIPv4, port);
    } on SocketException {
      try {
        server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      } on SocketException {
        throw const PhoneInputUnavailable('无法打开手机输入，请稍后再试');
      }
    }
    final url = Uri(
      scheme: 'http',
      host: address,
      port: server.port,
      path: '/${_token()}',
    );
    return PhoneInputServer._(server, url, kind);
  }

  /// 本机的局域网 IPv4 地址：优先 192.168 / 10 / 172.16–31，其次任意非回环
  /// 地址；都没有时为 null。
  static Future<String?> lanAddress() async {
    try {
      final interfaces = await NetworkInterface.list(
        type: InternetAddressType.IPv4,
      );
      final all = [
        for (final i in interfaces)
          for (final a in i.addresses)
            if (!a.isLoopback && !a.isLinkLocal) a.address,
      ];
      return all.where(isPrivateIPv4).firstOrNull ?? all.firstOrNull;
    } catch (_) {
      return null;
    }
  }

  static bool isPrivateIPv4(String ip) {
    final p = ip.split('.').map(int.tryParse).toList();
    if (p.length != 4 || p.any((n) => n == null)) return false;
    final a = p[0]!, b = p[1]!;
    return a == 10 || (a == 192 && b == 168) || (a == 172 && b >= 16 && b < 32);
  }

  static String _token() {
    const chars = 'abcdefghjkmnpqrstuvwxyz23456789';
    final r = Random.secure();
    return List.generate(6, (_) => chars[r.nextInt(chars.length)]).join();
  }

  @override
  Future<void> close() async {
    await _server.close(force: true);
    await _submissions.close();
  }

  Future<void> _handle(HttpRequest req) async {
    final res = req.response;
    try {
      res.headers
        ..set(HttpHeaders.cacheControlHeader, 'no-store')
        ..contentType = ContentType.html;
      if (req.uri.path != url.path) {
        res.statusCode = HttpStatus.notFound;
        res.write(_page(error: '二维码已经失效，请在电视上重新打开手机输入。', form: false));
      } else if (req.method == 'GET') {
        res.write(_page());
      } else if (req.method == 'POST') {
        final text = await _readText(req);
        final error = text == null ? '内容太长了' : validate(_kind, text);
        if (error != null) {
          res.statusCode = HttpStatus.badRequest;
          res.write(_page(error: error, value: text ?? ''));
        } else {
          if (!_submissions.isClosed) _submissions.add(text!.trim());
          res.write(_page(done: true, form: false));
        }
      } else {
        res.statusCode = HttpStatus.methodNotAllowed;
      }
    } catch (_) {
      res.statusCode = HttpStatus.internalServerError;
    } finally {
      await res.close().catchError((_) => null);
    }
  }

  /// 表单正文（`text=...`）。超过 [_maxBody] 时为 null。
  static Future<String?> _readText(HttpRequest req) async {
    final bytes = <int>[];
    await for (final chunk in req) {
      bytes.addAll(chunk);
      if (bytes.length > _maxBody) return null;
    }
    final body = utf8.decode(bytes, allowMalformed: true);
    try {
      return Uri.splitQueryString(body)['text'] ?? '';
    } catch (_) {
      return '';
    }
  }

  /// 提交内容的校验，返回错误提示；通过时为 null。
  static String? validate(PhoneInputKind kind, String text) {
    final v = text.trim();
    if (v.isEmpty) {
      return kind == PhoneInputKind.search ? '先输入片名' : '先粘贴配置地址';
    }
    if (kind == PhoneInputKind.source) {
      final uri = Uri.tryParse(v);
      if (uri == null ||
          !(uri.scheme == 'http' || uri.scheme == 'https') ||
          uri.host.isEmpty) {
        return '请粘贴以 http:// 或 https:// 开头的地址';
      }
    } else if (v.length > 100) {
      return '片名太长了';
    }
    return null;
  }

  String _page({
    String? error,
    String value = '',
    bool done = false,
    bool form = true,
  }) {
    final search = _kind == PhoneInputKind.search;
    final title = search ? '搜索片名' : '添加配置源';
    final lead = done
        ? (search ? '已经发给电视，电视正在搜索。' : '已经发给电视，可以关掉这个页面了。')
        : (search ? '输入完整片名，电视会马上开始搜索。' : '粘贴配置地址，电视会自动收到。');
    const esc = HtmlEscape(HtmlEscapeMode.element);
    const attr = HtmlEscape(HtmlEscapeMode.attribute);
    return '''<!DOCTYPE html>
<html lang="zh-CN"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>StreamBox · $title</title>
<style>
body{margin:0;min-height:100vh;background:#0b1014;color:#fff;font:17px/1.5 -apple-system,"PingFang SC","Microsoft YaHei",sans-serif;display:flex;justify-content:center}
main{width:100%;max-width:520px;padding:48px 24px}
h1{font-size:28px;margin:0 0 8px}
p{color:rgba(255,255,255,.7);margin:0 0 28px}
.err{color:#ffb4a8;margin:-12px 0 20px}
input{box-sizing:border-box;width:100%;height:56px;border-radius:28px;border:1.5px solid rgba(255,255,255,.3);background:rgba(255,255,255,.08);color:#fff;font-size:18px;padding:0 22px;outline:none}
input:focus{border-color:#fff}
button{margin-top:18px;width:100%;height:56px;border-radius:28px;border:0;background:#fff;color:#0b1014;font-size:18px;font-weight:600}
</style></head><body><main>
<h1>$title</h1><p>${esc.convert(lead)}</p>
${error == null ? '' : '<p class="err">${esc.convert(error)}</p>'}
${form ? '''<form method="post" action="${url.path}">
<input name="text" value="${attr.convert(value)}" autofocus autocomplete="off" ${search ? 'placeholder="片名" enterkeyhint="search"' : 'placeholder="https://" inputmode="url" enterkeyhint="send"'}>
<button type="submit">${search ? '搜索' : '发送到电视'}</button>
</form>''' : ''}
</main></body></html>''';
  }
}
