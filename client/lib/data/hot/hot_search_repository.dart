import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// 搜索页「大家都在搜」里的一条：只有片名，OK 后用片名去所有站点搜索。
@immutable
class HotTitle {
  const HotTitle({required this.title, required this.kind, this.rate});

  final String title;

  /// 「剧集」或「电影」
  final String kind;

  /// 豆瓣评分（没有评分时为 null）
  final String? rate;

  @override
  bool operator ==(Object other) =>
      other is HotTitle && other.title == title && other.kind == kind;

  @override
  int get hashCode => Object.hash(title, kind);
}

/// 热搜：取豆瓣「热门」剧集和电影（movie.douban.com/j/search_subjects，无需
/// API key，封面查询也用豆瓣，见 `data/cover/douban_cover_resolver.dart`）。
///
/// 剧集和电影交替排列、按片名去重。任何失败都返回空列表，搜索页退回到
/// 「最近更新」。
class HotSearchRepository {
  HotSearchRepository(this._dio);

  static const _endpoint = 'https://movie.douban.com/j/search_subjects';
  static const _userAgent =
      'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) '
      'AppleWebKit/537.36 (KHTML, like Gecko) '
      'Chrome/122.0.0.0 Safari/537.36';

  final Dio _dio;

  Future<List<HotTitle>> fetch({int limit = 10}) async {
    final lists = await Future.wait([
      _fetch('tv', '剧集', limit),
      _fetch('movie', '电影', limit),
    ]);
    return mergeHotTitles(lists[0], lists[1], limit: limit);
  }

  Future<List<HotTitle>> _fetch(String type, String kind, int limit) async {
    try {
      final res = await _dio.get<String>(
        _endpoint,
        queryParameters: {
          'type': type,
          'tag': '热门',
          'page_limit': '$limit',
          'page_start': '0',
        },
        options: Options(
          receiveTimeout: const Duration(seconds: 6),
          sendTimeout: const Duration(seconds: 6),
          headers: {
            'User-Agent': _userAgent,
            'Referer': 'https://movie.douban.com/',
            'Accept': 'application/json, text/plain, */*',
          },
          // 豆瓣偶尔返回 content-type: text/html 但内容是 JSON
          responseType: ResponseType.plain,
        ),
      );
      return parseHotTitles(res.data ?? '', kind);
    } catch (e) {
      if (kDebugMode) print('[HotSearch] $type: $e');
      return const [];
    }
  }
}

/// 解析 search_subjects 的返回（`{"subjects":[{"title":..,"rate":..}]}`）。
/// 格式不对时返回空列表。
List<HotTitle> parseHotTitles(String raw, String kind) {
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! Map || decoded['subjects'] is! List) return const [];
    return [
      for (final s in decoded['subjects'] as List)
        if (s is Map &&
            s['title'] is String &&
            (s['title'] as String).trim() != '')
          HotTitle(
            title: (s['title'] as String).trim(),
            kind: kind,
            rate: switch (s['rate']) {
              final String r when r.trim().isNotEmpty => r.trim(),
              _ => null,
            },
          ),
    ];
  } catch (_) {
    return const [];
  }
}

/// 剧集、电影交替排列（剧集在前），按片名去重，最多 [limit] 条。
List<HotTitle> mergeHotTitles(
  List<HotTitle> tv,
  List<HotTitle> movie, {
  int limit = 10,
}) {
  final seen = <String>{};
  final out = <HotTitle>[];
  for (var i = 0; i < tv.length || i < movie.length; i++) {
    for (final list in [tv, movie]) {
      if (i < list.length && seen.add(list[i].title)) out.add(list[i]);
    }
  }
  return out.take(limit).toList();
}
