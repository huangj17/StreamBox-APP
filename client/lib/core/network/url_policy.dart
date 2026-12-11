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

  /// 投屏接收端收到的播放地址：公网 HTTP(S)，或者同一局域网里发送端的私网
  /// IPv4（10 / 172.16–31 / 192.168，发送端的中转）。本机、链路本地、CGNAT、
  /// 组播等一律拒绝：局域网里谁都能投屏，不能借电视访问它本机的服务。
  static Uri requireCastUrl(String raw) {
    final uri = _parse(raw);
    if (uri.scheme != 'https' && uri.scheme != 'http') {
      throw const FormatException('投屏地址只允许 HTTP(S) 协议');
    }
    final host = uri.host;
    if (_isLoopbackHost(host) ||
        (_isPrivateLiteral(host) && !_isLanIPv4(host))) {
      throw const FormatException('投屏地址不允许访问本机');
    }
    return uri;
  }

  /// [requireCastUrl] 之外再看主机名解析到的地址：每个都不能是本机（回环、
  /// 这台设备自己的网卡地址）、链路本地、CGNAT、组播，或 IPv4 映射的 IPv6；
  /// 字面地址也不能是本机网卡地址。[lookup] 和 [ownAddresses] 给测试用。
  ///
  /// 播放器自己跟随的跳转、m3u8 里的分片地址不在这里检查（和公共片源的
  /// 播放一样）。
  static Future<Uri> requireCastTarget(
    String raw, {
    Future<List<InternetAddress>> Function(String host)? lookup,
    Future<Set<String>> Function()? ownAddresses,
  }) async {
    final uri = requireCastUrl(raw);
    final host = uri.host;
    final literal = InternetAddress.tryParse(host);
    final List<InternetAddress> resolved;
    if (literal != null) {
      resolved = [literal];
    } else {
      try {
        resolved = await (lookup ?? InternetAddress.lookup)(
          host,
        ).timeout(const Duration(seconds: 5));
      } catch (_) {
        throw const FormatException('投屏地址解析不到');
      }
      if (resolved.isEmpty) throw const FormatException('投屏地址解析不到');
    }
    final own = await (ownAddresses ?? _ownAddresses)();
    for (final a in resolved) {
      if (own.contains(a.address) || !_castAddressAllowed(a)) {
        throw const FormatException('投屏地址不允许访问本机');
      }
    }
    return uri;
  }

  static bool _castAddressAllowed(InternetAddress a) {
    if (a.type == InternetAddressType.IPv6) {
      final b = a.rawAddress;
      // ::ffff:a.b.c.d / ::a.b.c.d：按里面的 IPv4 走不了这一关，直接拒绝
      if (b.take(10).every((x) => x == 0)) return false;
    }
    final host = a.address;
    return !_isLoopbackHost(host) &&
        (!_isPrivateLiteral(host) || _isLanIPv4(host));
  }

  static Future<Set<String>> _ownAddresses() async {
    try {
      final nics = await NetworkInterface.list(
        includeLoopback: true,
        includeLinkLocal: true,
      );
      return {
        for (final n in nics)
          for (final a in n.addresses) a.address,
      };
    } catch (_) {
      return const {};
    }
  }

  static bool _isLanIPv4(String host) {
    final address = InternetAddress.tryParse(host);
    if (address == null || address.type != InternetAddressType.IPv4) {
      return false;
    }
    final [a, b, ...] = address.rawAddress;
    return a == 10 ||
        (a == 172 && b >= 16 && b <= 31) ||
        (a == 192 && b == 168);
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
