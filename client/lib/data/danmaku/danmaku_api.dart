import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:xml/xml.dart';

/// 弹幕位置：滚动 / 顶部固定 / 底部固定
enum DanmakuMode { scroll, top, bottom }

/// 一条弹幕
class DanmakuComment {
  const DanmakuComment({
    required this.time,
    required this.text,
    this.mode = DanmakuMode.scroll,
    this.color = const Color(0xFFFFFFFF),
  });

  /// 出现时间（片子里的秒数）
  final double time;
  final String text;
  final DanmakuMode mode;
  final Color color;

  /// 弹弹play 格式：`p` = 「时间,模式,颜色,用户」，`m` = 内容。
  /// 模式 1 滚动、4 底部、5 顶部；高级弹幕（7、8）和空内容返回 null。
  static DanmakuComment? parse(Object? raw, {double shift = 0}) {
    if (raw is! Map) return null;
    return fromP(
      (raw['p'] ?? '').toString(),
      (raw['m'] ?? '').toString(),
      shift: shift,
    );
  }

  /// 按 `p` 属性建一条弹幕。认两种排法：弹弹play 的「时间,模式,颜色,用户」，
  /// 和 B 站 XML 的「时间,模式,字号,颜色,发送时间,弹幕池,用户,ID」（服务器
  /// 弹幕插件存的 .xml 是这种，至少 5 段）。
  static DanmakuComment? fromP(String p, String raw, {double shift = 0}) {
    final text = raw.trim();
    var parts = p.split(',');
    // 弹幕插件按服务器的区域格式写时间：小数点是逗号时（944,95400）会多出
    // 一段，拼回去
    if (parts.length == 10) {
      parts = ['${parts[0]}.${parts[1]}', ...parts.skip(2)];
    }
    final time = double.tryParse(parts.first.trim());
    if (text.isEmpty || time == null) return null;
    final mode = switch (parts.length > 1 ? int.tryParse(parts[1]) : 1) {
      4 => DanmakuMode.bottom,
      5 => DanmakuMode.top,
      7 || 8 => null,
      _ => DanmakuMode.scroll,
    };
    if (mode == null) return null;
    final colorAt = parts.length >= 5 ? 3 : 2;
    final rgb = parts.length > colorAt
        ? int.tryParse(parts[colorAt].trim())
        : null;
    return DanmakuComment(
      time: time + shift,
      // 太长的弹幕截短，免得一条占满一行
      text: text.length > 40 ? '${text.substring(0, 40)}…' : text,
      mode: mode,
      color: Color(0xFF000000 | ((rgb ?? 0xFFFFFF) & 0xFFFFFF)),
    );
  }

  /// B 站格式的弹幕 XML（`<i><d p="…">内容</d>…</i>`），按时间排好。
  /// 不是 XML 时抛 [FormatException]。
  static List<DanmakuComment> parseXml(String xml) {
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(xml);
    } on XmlException {
      throw const FormatException('弹幕文件不是有效的 XML');
    }
    return [
      for (final d in doc.findAllElements('d'))
        ?fromP(d.getAttribute('p') ?? '', d.innerText),
    ]..sort((a, b) => a.time.compareTo(b.time));
  }
}

/// 要找弹幕的那一集
class DanmakuQuery {
  const DanmakuQuery({required this.title, this.episode, this.fileName});

  /// 片名（剧集用剧名，不带集数）；只有文件名时为空，不按片名搜
  final String title;

  /// 第几集；电影、单集没有
  final int? episode;

  /// 私人服务器的文件名：没有结构化的剧名 / 集数时按文件名识别
  final String? fileName;

  String get key => '$title|${episode ?? ''}|${fileName ?? ''}';

  /// 给人看的名字（抽屉里「正在查找「…」的弹幕」）
  String get label => title.isNotEmpty ? title : (fileName ?? '');

  /// 从 CMS 的集名里取集数：「第01集」「EP3」「12」「第 5 话」
  static int? episodeOf(String name) {
    final s = name.trim();
    final patterns = [
      RegExp(r'第\s*(\d{1,4})\s*[集话話期]'),
      RegExp(r'^[Ee][Pp]?\s*(\d{1,4})\b'),
      RegExp(r'^(\d{1,4})(?:\D|$)'),
      RegExp(r'[Ee](\d{1,4})\b'),
    ];
    for (final p in patterns) {
      final m = p.firstMatch(s);
      if (m != null) return int.tryParse(m.group(1)!);
    }
    return null;
  }

  /// 片名里去掉「[HD]」「（2024）」「国语版」这类搜索时会碍事的尾巴
  static String cleanTitle(String title) {
    var s = title
        .replaceAll(RegExp(r'[\[【（(][^\]】）)]*[\]】）)]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    s = s.replaceAll(RegExp(r'\s*(国语|粤语|中字|HD|高清|蓝光)版?$'), '').trim();
    return s.isEmpty ? title.trim() : s;
  }
}

/// 匹配到的那一集
class DanmakuMatch {
  const DanmakuMatch({
    required this.episodeId,
    required this.animeTitle,
    required this.episodeTitle,
    this.shift = 0,
  });

  final String episodeId;
  final String animeTitle;
  final String episodeTitle;

  /// 弹幕整体偏移（秒，负数提前）
  final double shift;

  String get label => episodeTitle.isEmpty || episodeTitle == animeTitle
      ? animeTitle
      : '$animeTitle · $episodeTitle';
}

/// 一集的弹幕
class DanmakuResult {
  const DanmakuResult(this.match, this.comments);
  final DanmakuMatch match;

  /// 按时间排好
  final List<DanmakuComment> comments;
}

/// 弹幕服务器配置。兼容弹弹play 的接口：自建的 danmu_api
/// （`http://IP:9321/TOKEN`）或弹弹play 官方（要 AppId / AppSecret）。
class DanmakuServer {
  const DanmakuServer({
    required this.base,
    this.appId = '',
    this.appSecret = '',
  });

  final Uri base;
  final String appId, appSecret;

  bool get signed => appId.isNotEmpty && appSecret.isNotEmpty;

  /// 设置里填的地址 → 配置；不是 http(s) 地址时为 null
  static DanmakuServer? parse(
    String url, {
    String appId = '',
    String appSecret = '',
  }) {
    var text = url.trim();
    if (text.isEmpty) return null;
    if (!text.contains('://')) text = 'http://$text';
    final uri = Uri.tryParse(text);
    if (uri == null ||
        !(uri.scheme == 'http' || uri.scheme == 'https') ||
        uri.host.isEmpty) {
      return null;
    }
    // 填成 …/api/v2 也认
    var path = uri.path.replaceAll(RegExp(r'/+$'), '');
    path = path.replaceAll(RegExp(r'/api/v2$'), '');
    return DanmakuServer(
      base: uri.replace(path: path, query: null, fragment: null),
      appId: appId.trim(),
      appSecret: appSecret.trim(),
    );
  }

  Uri endpoint(String path, [Map<String, String>? query]) => base.replace(
    path: '${base.path}$path',
    queryParameters: query == null || query.isEmpty ? null : query,
  );

  /// 弹弹play 签名：base64(sha256(AppId + 秒级时间戳 + 路径 + AppSecret))，
  /// 路径不带域名和查询参数。
  Map<String, String> headersFor(Uri uri, {DateTime? now}) {
    if (!signed) return const {};
    final ts = ((now ?? DateTime.now()).toUtc().millisecondsSinceEpoch ~/ 1000)
        .toString();
    final digest = sha256.convert(
      utf8.encode('$appId$ts${uri.path}$appSecret'),
    );
    return {
      'X-AppId': appId,
      'X-Timestamp': ts,
      'X-Signature': base64.encode(digest.bytes),
    };
  }
}

class DanmakuException implements Exception {
  const DanmakuException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 弹弹play 兼容接口的客户端：先按片名 + 集数搜索（没有结构化信息时按文件
/// 名识别），再取这一集的弹幕。结果在内存里缓存（弹弹play 要求客户端缓存）。
class DanmakuApi {
  DanmakuApi(this.server, {Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              receiveTimeout: const Duration(seconds: 20),
            ),
          );

  final DanmakuServer server;
  final Dio _dio;

  static final _cache = <String, (DateTime, DanmakuResult?)>{};
  static const _ttl = Duration(hours: 2);

  /// 测试用
  static void clearCache() => _cache.clear();

  /// 找这一集的弹幕。没找到返回 null；服务器出错抛 [DanmakuException]。
  /// [refresh]：不用缓存（抽屉里的「重新查找」）。
  Future<DanmakuResult?> find(DanmakuQuery q, {bool refresh = false}) async {
    final key = '${server.base}|${q.key}';
    final hit = refresh ? null : _cache[key];
    if (hit != null && DateTime.now().difference(hit.$1) < _ttl) return hit.$2;
    final match = await _locate(q);
    final result = match == null
        ? null
        : DanmakuResult(match, await comments(match));
    _cache[key] = (DateTime.now(), result);
    if (_cache.length > 64) _cache.remove(_cache.keys.first);
    return result;
  }

  /// 有文件名先按文件名识别（能认出季），认不出再按片名 + 集数搜
  Future<DanmakuMatch?> _locate(DanmakuQuery q) async {
    final file = q.fileName;
    if (file != null && file.trim().isNotEmpty) {
      final found = await matchFile(file);
      if (found != null) return found;
    }
    if (q.title.trim().length >= 2) return searchEpisode(q.title, q.episode);
    return null;
  }

  Future<Map<String, dynamic>> _get(Uri uri) async {
    try {
      final res = await _dio.getUri<Object?>(
        uri,
        options: Options(
          headers: server.headersFor(uri),
          responseType: ResponseType.plain,
        ),
      );
      return _body(res.data);
    } on DioException catch (e) {
      throw DanmakuException(_describe(e));
    }
  }

  Future<Map<String, dynamic>> _post(Uri uri, Map<String, Object?> body) async {
    try {
      final res = await _dio.postUri<Object?>(
        uri,
        data: jsonEncode(body),
        options: Options(
          headers: {
            ...server.headersFor(uri),
            'Content-Type': 'application/json',
          },
          responseType: ResponseType.plain,
        ),
      );
      return _body(res.data);
    } on DioException catch (e) {
      throw DanmakuException(_describe(e));
    }
  }

  static Map<String, dynamic> _body(Object? data) {
    Object? json;
    try {
      json = data is String ? jsonDecode(data) : data;
    } on FormatException {
      throw const DanmakuException('弹幕服务器返回的不是弹弹play 格式');
    }
    if (json is! Map<String, dynamic>) {
      throw const DanmakuException('弹幕服务器返回的不是弹弹play 格式');
    }
    if (json['success'] == false) {
      final msg = (json['errorMessage'] ?? '').toString();
      throw DanmakuException(msg.isEmpty ? '弹幕服务器返回错误' : '弹幕服务器：$msg');
    }
    return json;
  }

  static String _describe(DioException e) {
    final code = e.response?.statusCode;
    return switch (code) {
      401 => '弹幕服务器拒绝访问：地址里的 TOKEN 不对',
      403 => '弹幕服务器拒绝访问：AppId / AppSecret 不对或缺少',
      429 => '弹幕服务器繁忙，稍后再试',
      null => '连不上弹幕服务器',
      _ => '弹幕服务器出错（HTTP $code）',
    };
  }

  /// 按片名 + 集数找一集。电影不带集数，取第一个结果的第一集。
  Future<DanmakuMatch?> searchEpisode(String title, int? episode) async {
    final json = await _get(
      server.endpoint('/api/v2/search/episodes', {
        'anime': title,
        'episode': ?episode?.toString(),
      }),
    );
    final animes = [
      for (final a in (json['animes'] as List?) ?? const [])
        if (a is Map && (a['episodes'] as List?)?.isNotEmpty == true) a,
    ];
    if (animes.isEmpty) return null;
    final want = _norm(title);
    final anime =
        animes.where((a) => _norm('${a['animeTitle']}') == want).firstOrNull ??
        animes
            .where((a) => _norm('${a['animeTitle']}').contains(want))
            .firstOrNull ??
        animes.first;
    final episodes = (anime['episodes'] as List).whereType<Map>().toList();
    final ep = episodes.first;
    return DanmakuMatch(
      episodeId: '${ep['episodeId']}',
      animeTitle: '${anime['animeTitle'] ?? title}',
      episodeTitle: '${ep['episodeTitle'] ?? ''}',
    );
  }

  /// 按文件名识别（弹弹play 的 fileNameOnly；danmu_api 会从文件名里解析
  /// 剧名、季、集）
  Future<DanmakuMatch?> matchFile(String fileName) async {
    final name = fileName.replaceAll(RegExp(r'\.[A-Za-z0-9]{2,4}$'), '');
    final json = await _post(server.endpoint('/api/v2/match'), {
      'fileName': name,
      'fileHash': '00000000000000000000000000000000',
      'fileSize': 0,
      'matchMode': 'fileNameOnly',
    });
    final matches = [
      for (final m in (json['matches'] as List?) ?? const [])
        if (m is Map && m['episodeId'] != null) m,
    ];
    // 没认准、只给了几个候选时不乱猜，交给按片名搜
    if (matches.isEmpty || (json['isMatched'] == false && matches.length > 1)) {
      return null;
    }
    final m = matches.first;
    return DanmakuMatch(
      episodeId: '${m['episodeId']}',
      animeTitle: '${m['animeTitle'] ?? name}',
      episodeTitle: '${m['episodeTitle'] ?? ''}',
      shift: (m['shift'] as num?)?.toDouble() ?? 0,
    );
  }

  /// 一集的弹幕（官方接口会 302 到加速服务，Dio 跟随跳转）
  Future<List<DanmakuComment>> comments(DanmakuMatch match) async {
    final json = await _get(
      server.endpoint('/api/v2/comment/${match.episodeId}', {
        'withRelated': 'true',
        'chConvert': '1',
        'format': 'json',
      }),
    );
    final list = [
      for (final c in (json['comments'] as List?) ?? const [])
        ?DanmakuComment.parse(c, shift: match.shift),
    ]..sort((a, b) => a.time.compareTo(b.time));
    return list;
  }

  static String _norm(String s) =>
      s.toLowerCase().replaceAll(RegExp(r'[\s·・:：,，.。!！?？\-_（）()\[\]【】]'), '');
}
