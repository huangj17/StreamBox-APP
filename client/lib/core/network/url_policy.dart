import 'dart:io';
import '../config/official_sources.dart';
import '../config/live_sources.dart';

/// Untrusted configuration and CMS responses must not select arbitrary local
/// files/protocol handlers or literal private-network endpoints.
class UrlPolicy {
  /// A narrowly scoped exception for the configured official endpoint. Redirects
  /// may upgrade the same host/path to HTTPS, never select another HTTP target.
  static Uri requireOfficialConfigUrl(String raw) {
    final uri = _parse(raw);
    final configured = _parse(OfficialSources.url);
    final exact = uri == configured;
    final httpsUpgrade =
        configured.scheme == 'http' &&
        uri.scheme == 'https' &&
        uri.port == 443 &&
        uri.host == configured.host &&
        uri.path == configured.path &&
        uri.query == configured.query;
    if ((!exact && !httpsUpgrade) ||
        !{'http', 'https'}.contains(uri.scheme) ||
        _isPrivateLiteral(uri.host) ||
        _isLoopbackHost(uri.host)) {
      throw const FormatException('官方配置只允许访问指定服务器的配置文件');
    }
    return uri;
  }

  /// The configured live JSON endpoint has its own pinned HTTP exception.
  /// M3U subscriptions and mirrors still use [requireConfigUrl].
  static Uri requireLiveConfigUrl(String raw) {
    if (raw.length > 2048) throw const FormatException('直播配置地址过长');
    final uri = _parse(raw);
    final configured = _parse(LiveSources.url);
    final exact = uri == configured;
    final httpsUpgrade =
        configured.scheme == 'http' &&
        uri.scheme == 'https' &&
        uri.port == 443 &&
        uri.host == configured.host &&
        uri.path == configured.path &&
        uri.query == configured.query;
    if ((!exact && !httpsUpgrade) ||
        !{'http', 'https'}.contains(uri.scheme) ||
        _isPrivateLiteral(uri.host) ||
        _isLoopbackHost(uri.host)) {
      throw const FormatException('直播配置只允许访问指定服务器的配置文件');
    }
    return uri;
  }

  static Uri requireConfigUrl(String raw) {
    final uri = _parse(raw);
    if (uri.scheme == 'https') return uri;
    if (uri.scheme == 'http' && _isLoopbackHost(uri.host)) return uri;
    throw const FormatException('配置源必须使用 HTTPS；仅本机地址允许 HTTP');
  }

  /// 磁力索引服务器（设置 › 播放 › 磁力，用户自己填）：HTTPS，或本机调试用的
  /// HTTP。不带查询参数，不指向局域网地址；末尾的 `/api/v1` 和斜杠去掉，
  /// 返回的是服务器根地址。
  static Uri requireMagnetIndexUrl(String raw) {
    if (raw.length > 512) throw const FormatException('索引服务器地址过长');
    final uri = _parse(raw);
    final loopback = _isLoopbackHost(uri.host);
    if (uri.scheme != 'https' && !(uri.scheme == 'http' && loopback)) {
      throw const FormatException('索引服务器必须使用 HTTPS；仅本机地址允许 HTTP');
    }
    if (!loopback && _isPrivateLiteral(uri.host)) {
      throw const FormatException('索引服务器不允许局域网地址');
    }
    if (uri.hasQuery) throw const FormatException('索引服务器地址不能带查询参数');
    var path = uri.path;
    while (path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    if (path.endsWith('/api/v1')) {
      path = path.substring(0, path.length - '/api/v1'.length);
    }
    return uri.replace(path: path);
  }

  static Uri requireCmsApiUrl(String raw, {bool allowLoopback = false}) {
    final uri = _parse(raw);
    if (isRetiredBridgeUrl(raw)) {
      throw const FormatException('旧 JAR Bridge 已停用，请在 Android 上导入原始 TVBox 配置');
    }
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw const FormatException('CMS API 只允许 HTTP(S) 地址');
    }
    if (uri.scheme == 'http' && !_isLoopbackHost(uri.host)) {
      throw const FormatException('远程 CMS API 必须使用 HTTPS');
    }
    if (!allowLoopback && _isPrivateLiteral(uri.host)) {
      throw const FormatException('CMS API 不允许访问本机或私网地址');
    }
    return uri;
  }

  /// Validate catalog metadata only. Public HTTP sources may be listed as
  /// unsupported; actual CMS requests still require [requireCmsApiUrl].
  static Uri requireCatalogApiUrl(String raw) {
    final uri = _parse(raw);
    if (!{'http', 'https'}.contains(uri.scheme)) {
      throw const FormatException('片源接口只允许 HTTP(S) 地址');
    }
    if (_isPrivateLiteral(uri.host) || _isLoopbackHost(uri.host)) {
      throw const FormatException('片源接口不允许本机或私网地址');
    }
    return uri;
  }

  static Uri requirePlaybackUrl(String raw) {
    final uri = _parse(raw);
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw const FormatException('播放地址只允许 HTTP(S) 协议');
    }
    if ((_isPrivateLiteral(uri.host) || _isLoopbackHost(uri.host)) &&
        !_isAndroidProxy(uri)) {
      throw const FormatException('播放地址不允许访问本机或私网地址');
    }
    return uri;
  }

  // Only the origin and token path supplied by the native Android host are
  // eligible. Imported configurations cannot grant themselves loopback access.
  static Uri? _androidProxy;
  static void registerAndroidProxy(String raw) {
    final uri = _parse(raw);
    if (uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        uri.port < 1024 ||
        !RegExp(r'^/spider/[a-f0-9]{32}/$').hasMatch(uri.path) ||
        uri.hasQuery) {
      throw const FormatException('Android 插件代理地址无效');
    }
    _androidProxy = uri;
  }

  static void clearAndroidProxy() => _androidProxy = null;
  static bool _isAndroidProxy(Uri uri) {
    final origin = _androidProxy;
    return origin != null &&
        uri.scheme == origin.scheme &&
        uri.host == origin.host &&
        uri.port == origin.port &&
        uri.path.startsWith(origin.path);
  }

  static bool isRetiredBridgeUrl(String raw) {
    final uri = Uri.tryParse(raw);
    return uri != null &&
        uri.port == 9978 &&
        (uri.path.isEmpty || uri.path == '/' || uri.path.startsWith('/api/'));
  }

  static bool isSafeCmsApi(String raw) {
    try {
      requireCmsApiUrl(raw);
      return true;
    } on FormatException {
      return false;
    }
  }

  /// 本机、局域网地址或只在局域网里解析的主机名（`.local` 等）
  static bool isLocalHost(String host) {
    final h = host.toLowerCase();
    if (_isLoopbackHost(h) || _isPrivateLiteral(h)) return true;
    if (InternetAddress.tryParse(h) != null) return false;
    return !h.contains('.') ||
        const ['.local', '.lan', '.home', '.internal', '.arpa'].any(h.endsWith);
  }

  static Uri _parse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null ||
        !uri.hasScheme ||
        !uri.hasAuthority ||
        uri.host.isEmpty) {
      throw const FormatException('URL 格式无效');
    }
    if (uri.userInfo.isNotEmpty || uri.fragment.isNotEmpty) {
      throw const FormatException('URL 不允许包含账号密码或 fragment');
    }
    return uri;
  }

  static bool _isLoopbackHost(String host) {
    final normalized = host.toLowerCase();
    if (normalized == 'localhost' || normalized.endsWith('.localhost')) {
      return true;
    }
    final address = InternetAddress.tryParse(normalized);
    return address?.isLoopback ?? false;
  }

  static bool _isPrivateLiteral(String host) {
    final address = InternetAddress.tryParse(host);
    if (address == null) return false;
    final bytes = address.rawAddress;
    if (address.type == InternetAddressType.IPv4) {
      final a = bytes[0];
      final b = bytes[1];
      return a == 0 ||
          a == 10 ||
          a == 127 ||
          (a == 100 && b >= 64 && b <= 127) ||
          (a == 169 && b == 254) ||
          (a == 172 && b >= 16 && b <= 31) ||
          (a == 192 && b == 168) ||
          a >= 224;
    }
    return address.isLoopback ||
        address.isLinkLocal ||
        (bytes.isNotEmpty && (bytes[0] & 0xfe) == 0xfc) ||
        bytes.every((byte) => byte == 0);
  }
}
