import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';

import '../../core/network/bounded_response.dart';
import 'builtin_spider.dart';

/// Dart port of the TVBox `csp_Jianpian` spider, so it runs on every platform.
///
/// The API origin rotates: like the original plugin, candidates come from a
/// DNS TXT record and the first origin answering `/api/appAuthConfig` wins.
class JianpianSpider implements BuiltinSpider {
  static const api = 'csp_Jianpian';
  static const userAgent =
      'Mozilla/5.0 (Linux; Android 9; V2196A Build/PQ3A.190705.08211809; wv) '
      'AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 '
      'Chrome/91.0.4472.114 Mobile Safari/537.36;webank/h5face;webank/1.0;'
      'netType:NETWORK_WIFI;appVersion:416;packageName:com.jp3.xg3';
  static const dnsUrl =
      'https://dns.alidns.com/resolve?name=swrdsfeiujo25sw.cc&type=TXT';
  static const hostPrefix = 'wangerniu.';
  static const categories = [
    ('1', '电影'),
    ('2', '电视剧'),
    ('3', '动漫'),
    ('4', '综艺'),
    ('50', '纪录片'),
    ('99', 'Netflix'),
  ];

  /// Tag pages are one curated list rather than a paged crumb query.
  static const _tagCategories = {'50', '99', '111'};
  static const _maxBytes = 4 * 1024 * 1024;
  static const _probeTimeout = Duration(seconds: 6);
  static const _requestTimeout = Duration(seconds: 10);
  static final _domainPattern = RegExp(
    r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?(?:\.[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)+$',
  );

  final Dio _dio;
  final Duration originTtl;
  final DateTime Function() _now;
  JianpianOrigin? _origin;
  Future<JianpianOrigin>? _discovering;

  JianpianSpider(
    this._dio, {
    this.originTtl = const Duration(minutes: 30),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  @override
  Future<Map<String, dynamic>> invoke(
    String method, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  }) => switch (method) {
    'home' => Future.value(home()),
    'category' => category(
      params['tid']?.toString() ?? '',
      page: _page(params['page']),
      extend: params['extend'] is Map ? params['extend'] as Map : const {},
      cancelToken: cancelToken,
    ),
    'detail' => detail(
      params['ids'] is List && (params['ids'] as List).isNotEmpty
          ? (params['ids'] as List).first.toString()
          : '',
      cancelToken: cancelToken,
    ),
    'search' => search(
      params['keyword']?.toString() ?? '',
      cancelToken: cancelToken,
    ),
    'play' => play(params['id']?.toString() ?? ''),
    _ => throw FormatException('荐片不支持 $method 调用'),
  };

  Map<String, dynamic> home() => {
    'class': [
      for (final (id, name) in categories) {'type_id': id, 'type_name': name},
    ],
  };

  Future<Map<String, dynamic>> category(
    String tid, {
    int page = 1,
    Map<dynamic, dynamic> extend = const {},
    CancelToken? cancelToken,
  }) async {
    if (!RegExp(r'^\d{1,6}$').hasMatch(tid)) {
      throw const FormatException('荐片分类无效');
    }
    if (_tagCategories.contains(tid)) {
      final data = await _request('/api/dyTag/list', {
        'category_id': tid,
        'page': '$page',
      }, cancelToken);
      final list = [
        for (final group in _maps(data['data']))
          for (final item in _maps(group['dataList'])) _vod(item, data.origin),
      ];
      return {'page': 1, 'pagecount': 1, 'list': list};
    }
    final year = extend['year']?.toString().trim() ?? '';
    final data = await _request('/api/crumb/list', {
      'fcate_pid': tid,
      'area': '0',
      'year': RegExp(r'^\d{4}$').hasMatch(year) ? year : '0',
      'type': '0',
      'sort': 'updata',
      'page': '$page',
      'category_id': '',
    }, cancelToken);
    final list = [
      for (final item in _maps(data['data'])) _vod(item, data.origin),
    ];
    // The API reports no totals; keep paging until a page comes back empty.
    return {
      'page': page,
      'pagecount': list.isEmpty ? page : page + 1,
      'list': list,
    };
  }

  Future<Map<String, dynamic>> detail(
    String id, {
    CancelToken? cancelToken,
  }) async {
    if (!RegExp(r'^\d{1,12}$').hasMatch(id)) {
      throw const FormatException('荐片影片 ID 无效');
    }
    final data = await _request('/api/video/detailv2', {'id': id}, cancelToken);
    final raw = data['data'];
    if (raw is! Map) return {'list': const []};
    final item = Map<String, dynamic>.from(raw);
    final from = <String>[];
    final urls = <String>[];
    for (final source in _maps(item['source_list_source'])) {
      final episodes = [
        for (final episode in _maps(source['source_list']))
          if (_playable(episode['url']))
            '${_label(episode['source_name'], '播放')}\$'
                '${_stripFragment(episode['url'].toString().trim())}',
      ];
      if (episodes.isEmpty) continue;
      from.add(_label(source['name'], '线路${from.length + 1}'));
      urls.add(episodes.join('#'));
    }
    return {
      'list': [
        {
          ..._vod(item, data.origin),
          'vod_area': _text(item['area']),
          'vod_class': _names(item['types']),
          'vod_actor': _names(item['actors']),
          'vod_director': _names(item['directors']),
          'vod_content': _text(item['description']).replaceAll('　', ''),
          'vod_play_from': from.join(r'$$$'),
          'vod_play_url': urls.join(r'$$$'),
        },
      ],
    };
  }

  Future<Map<String, dynamic>> search(
    String keyword, {
    CancelToken? cancelToken,
  }) async {
    final key = keyword.trim();
    if (key.isEmpty) return {'list': const []};
    final data = await _request('/api/v2/search/videoV2', {
      'key': key,
      'category_id': '88',
      'page': '1',
      'pageSize': '20',
    }, cancelToken);
    return {
      'list': [for (final item in _maps(data['data'])) _vod(item, data.origin)],
    };
  }

  /// Episode IDs are already media URLs; the CDN expects the app's headers.
  Future<Map<String, dynamic>> play(String id) async {
    if (!_playable(id)) throw const FormatException('该线路不是可直接播放的地址');
    String? referer;
    try {
      referer = (await _currentOrigin()).base;
    } catch (_) {
      referer = _origin?.base;
    }
    return {
      'parse': 0,
      'url': id.trim(),
      'header': {'User-Agent': userAgent, 'Referer': ?referer},
    };
  }

  Future<_Response> _request(
    String path,
    Map<String, dynamic> query,
    CancelToken? cancelToken, {
    bool retry = true,
  }) async {
    final origin = await _currentOrigin();
    final String text;
    try {
      text = await getBoundedText(
        _dio,
        '${origin.base}$path',
        queryParameters: query,
        headers: {'User-Agent': userAgent, 'Referer': origin.base},
        sendTimeout: _requestTimeout,
        receiveTimeout: _requestTimeout,
        cancelToken: cancelToken,
        maxBytes: _maxBytes,
      );
    } on DioException catch (error) {
      if (CancelToken.isCancel(error) || !retry) rethrow;
      // A dead mirror fails at the transport level; rediscover once while
      // keeping it as a last-resort candidate.
      if (identical(_origin, origin)) _origin = origin.expired();
      return _request(path, query, cancelToken, retry: false);
    }
    final decoded = _decode(text);
    if (decoded == null || !decoded.containsKey('data')) {
      final message = decoded?['msg']?.toString();
      throw FormatException(
        message == null || message.isEmpty ? '荐片返回了无效数据' : '荐片：$message',
      );
    }
    return _Response(decoded, origin);
  }

  Future<JianpianOrigin> _currentOrigin() {
    final origin = _origin;
    if (origin != null && _now().difference(origin.resolvedAt) < originTtl) {
      return Future.value(origin);
    }
    // Shared by concurrent callers and never tied to one caller's cancel token.
    return _discovering ??= _discover().whenComplete(() => _discovering = null);
  }

  Future<JianpianOrigin> _discover() async {
    final candidates = <String>[];
    try {
      final text = await getBoundedText(
        _dio,
        dnsUrl,
        headers: const {'Accept': 'application/dns-json'},
        sendTimeout: _probeTimeout,
        receiveTimeout: _probeTimeout,
        maxBytes: 64 * 1024,
      );
      candidates.addAll(parseTxtDomains(text));
    } catch (_) {
      // Fall back to the last working origin below.
    }
    final previous = _origin;
    final bases = <String>{
      for (final domain in candidates) 'https://$hostPrefix$domain',
      ?previous?.base,
    };
    if (bases.isEmpty) {
      throw const FormatException('荐片域名获取失败，请检查网络后重试');
    }
    final found = await _firstReachable(bases.toList());
    if (found == null) {
      throw const FormatException('荐片服务暂时无法连接，请稍后重试');
    }
    return _origin = found;
  }

  /// Probe every candidate at once; dead mirrors usually hang until timeout.
  Future<JianpianOrigin?> _firstReachable(List<String> bases) {
    final completer = Completer<JianpianOrigin?>();
    var pending = bases.length;
    for (final base in bases) {
      _probe(base)
          .then((origin) {
            if (origin != null && !completer.isCompleted) {
              completer.complete(origin);
            }
          })
          .whenComplete(() {
            if (--pending == 0 && !completer.isCompleted) {
              completer.complete(null);
            }
          });
    }
    return completer.future;
  }

  Future<JianpianOrigin?> _probe(String base) async {
    try {
      final text = await getBoundedText(
        _dio,
        '$base/api/appAuthConfig',
        headers: const {'User-Agent': userAgent},
        sendTimeout: _probeTimeout,
        receiveTimeout: _probeTimeout,
        maxBytes: 256 * 1024,
      ).timeout(_probeTimeout * 2);
      final data = _decode(text)?['data'];
      if (data is! Map) return null;
      final imgDomain = data['imgDomain']?.toString().trim().toLowerCase();
      return JianpianOrigin(
        base: base,
        imgDomain: imgDomain != null && _domainPattern.hasMatch(imgDomain)
            ? imgDomain
            : null,
        resolvedAt: _now(),
      );
    } catch (_) {
      return null;
    }
  }

  /// Extracts mirror domains from an Alibaba DoH JSON answer.
  static List<String> parseTxtDomains(String dohJson) {
    final decoded = _decode(dohJson);
    final domains = <String>[];
    for (final answer in _maps(decoded?['Answer'])) {
      if (answer['type'] != 16) continue;
      final raw = answer['data']?.toString().replaceAll('"', '') ?? '';
      for (final part in raw.split(',')) {
        final domain = part.trim().toLowerCase();
        if (_domainPattern.hasMatch(domain) && !domains.contains(domain)) {
          domains.add(domain);
        }
      }
    }
    return domains;
  }

  Map<String, dynamic> _vod(Map<String, dynamic> item, JianpianOrigin origin) {
    // Search/detail use `thumbnail`; crumb lists now only send `path`/`tvimg`.
    final thumbnail = [
      item['thumbnail'],
      item['path'],
      item['tvimg'],
    ].map(_text).firstWhere((v) => v.isNotEmpty, orElse: () => '');
    final mask = _text(item['mask']);
    final playlist = item['playlist'];
    return {
      'vod_id': _text(item['id']),
      'vod_name': _text(item['title']),
      'vod_pic': thumbnail.isEmpty
          ? ''
          : thumbnail.startsWith('http')
          ? thumbnail
          : origin.imgDomain == null
          ? ''
          : 'http://${origin.imgDomain}$thumbnail',
      'vod_remarks': mask.isNotEmpty
          ? mask
          : playlist is Map
          ? _text(playlist['title'])
          : '',
      // Search aggregation only merges same-title results with a known year.
      'vod_year': ?_year(item),
    };
  }

  /// Detail sends `year`; search sends `years: [{"year": "2023"}]` (or []).
  static String? _year(Map<String, dynamic> item) {
    final years = item['years'];
    for (final value in [
      item['year'],
      if (years is List)
        for (final entry in years) entry is Map ? entry['year'] : entry,
    ]) {
      final year = _text(value);
      if (RegExp(r'^(19|20)\d{2}$').hasMatch(year)) return year;
    }
    return null;
  }

  static Map<String, dynamic>? _decode(String text) {
    try {
      final decoded = jsonDecode(text);
      return decoded is Map<String, dynamic> ? decoded : null;
    } on FormatException {
      return null;
    }
  }

  static Iterable<Map<String, dynamic>> _maps(Object? value) => value is List
      ? value.whereType<Map>().map(Map<String, dynamic>.from)
      : const [];

  static String _text(Object? value) => value?.toString().trim() ?? '';

  static String _names(Object? value) => [
    for (final item in _maps(value))
      if (_text(item['name'] ?? item['title']).isNotEmpty)
        _text(item['name'] ?? item['title']),
  ].join(',');

  /// `$`, `#` and `$$$` are CMS play-list separators.
  static String _label(Object? value, String fallback) {
    final text = _text(value).replaceAll(RegExp(r'[$#]'), ' ').trim();
    return text.isEmpty ? fallback : text;
  }

  /// FTP entries need the vendor's P2P engine, which no player here has.
  static bool _playable(Object? value) {
    final uri = Uri.tryParse(_text(value));
    return uri != null &&
        (uri.scheme == 'https' || uri.scheme == 'http') &&
        uri.host.isNotEmpty;
  }

  static String _stripFragment(String url) => url.split('#').first;

  static int _page(Object? value) {
    final page = int.tryParse(value?.toString() ?? '') ?? 1;
    return page < 1 ? 1 : page;
  }
}

class JianpianOrigin {
  final String base;
  final String? imgDomain;
  final DateTime resolvedAt;

  const JianpianOrigin({
    required this.base,
    required this.imgDomain,
    required this.resolvedAt,
  });

  JianpianOrigin expired() => JianpianOrigin(
    base: base,
    imgDomain: imgDomain,
    resolvedAt: DateTime.fromMillisecondsSinceEpoch(0),
  );
}

class _Response {
  final Map<String, dynamic> body;
  final JianpianOrigin origin;

  const _Response(this.body, this.origin);

  Object? operator [](String key) => body[key];
}
