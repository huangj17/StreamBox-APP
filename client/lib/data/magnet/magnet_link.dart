import '../../core/network/url_policy.dart';

/// 交给 rqbit 之前清洗磁力链接：infohash 用索引给的（40 位十六进制），
/// 只留片名和公网上的 HTTP(S) / UDP tracker，去掉其他参数（`ws`、`xs`、`x.pe`
/// 之类会让引擎去连任意地址的）。
abstract final class MagnetLink {
  static const maxTrackers = 20;
  static final _hash = RegExp(r'^[0-9a-f]{40}$');

  /// 不合格（infohash 格式不对、和链接里的对不上）时返回 null
  static String? sanitize(String magnet, String infoHash) {
    final hash = infoHash.toLowerCase();
    if (!_hash.hasMatch(hash)) return null;
    final uri = Uri.tryParse(magnet.trim());
    if (uri == null || uri.scheme != 'magnet') return null;
    final Map<String, List<String>> params;
    try {
      params = uri.queryParametersAll;
    } on FormatException {
      return null;
    }
    for (final xt in params['xt'] ?? const <String>[]) {
      final v = xt.toLowerCase();
      if (!v.startsWith('urn:btih:')) continue;
      final given = v.substring('urn:btih:'.length);
      // base32 写法（32 位）不比较；十六进制写法必须一致
      if (given.length == 40 && given != hash) return null;
    }
    final out = StringBuffer('magnet:?xt=urn:btih:$hash');
    final name = params['dn']?.firstOrNull?.trim();
    if (name != null && name.isNotEmpty) {
      final short = name.length > 200 ? name.substring(0, 200) : name;
      out.write('&dn=${Uri.encodeQueryComponent(short)}');
    }
    final seen = <String>{};
    for (final tr in params['tr'] ?? const <String>[]) {
      if (seen.length >= maxTrackers) break;
      final t = tr.trim();
      if (!_publicTracker(t) || !seen.add(t)) continue;
      out.write('&tr=${Uri.encodeQueryComponent(t)}');
    }
    return out.toString();
  }

  static bool _publicTracker(String raw) {
    if (raw.length > 512) return false;
    final uri = Uri.tryParse(raw);
    if (uri == null ||
        !const {'http', 'https', 'udp'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return false;
    }
    return !UrlPolicy.isLocalHost(uri.host);
  }
}
