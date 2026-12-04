import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' hide Category;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/category.dart';
import '../../data/models/site.dart';
import '../../data/models/video_item.dart';
import '../../data/sources/cms_api.dart';
import '../home/providers/categories_provider.dart';

/// 片库的排序方式。CMS 接口只按更新时间返回，其余两种只对已经加载的片子
/// 在本机重新排列（和旧分类页的「评分最高」一致）。
enum LibrarySort {
  latest('最近更新'),
  score('评分最高'),
  year('年份最新');

  const LibrarySort(this.label);
  final String label;

  List<VideoItem> apply(List<VideoItem> items) {
    if (this == LibrarySort.latest) return items;
    double keyOf(VideoItem v) => switch (this) {
      LibrarySort.score => double.tryParse(v.score?.trim() ?? '') ?? 0,
      LibrarySort.year => double.tryParse(v.year?.trim() ?? '') ?? 0,
      LibrarySort.latest => 0,
    };
    // 稳定排序：分数相同保持接口顺序
    final indexed =
        [for (var i = 0; i < items.length; i++) (i, keyOf(items[i]), items[i])]
          ..sort((a, b) {
            final c = b.$2.compareTo(a.$2);
            return c != 0 ? c : a.$1.compareTo(b.$1);
          });
    return [for (final e in indexed) e.$3];
  }
}

/// 「全部」：CMS 的 `t` 留空即返回所有分类的最近更新。插件站点没有这个约定，
/// 不提供。
const libraryAllId = '';

Category libraryAllCategory(Site site) => Category(
  id: libraryAllId,
  name: '全部',
  siteKey: site.key,
  type: CategoryType.dynamic,
);

bool siteHasAll(Site site) => !site.isJar;

/// 年份筛选可选的年份（今年往前）
List<String> libraryYears({int? now}) {
  final y = now ?? DateTime.now().year;
  return [for (var i = y; i >= 2010; i--) '$i'];
}

/// 一个分类（站点 + 分类 + 年份）的分页列表。离开片库再回来、从详情页返回
/// 时复用，焦点能直接回到原来的卡片。
class LibraryFeed extends ChangeNotifier {
  LibraryFeed({required this.site, required this.categoryId, this.year});

  final Site site;
  final String categoryId;
  final String? year;

  final List<VideoItem> items = [];
  final _seen = <String>{};
  int _page = 1;
  int _pageCount = 1;
  int total = 0;
  bool loading = false;
  Object? error;
  bool _started = false;
  int _generation = 0;
  DateTime? loadedAt;

  bool get started => _started;
  bool get hasMore => _page <= _pageCount;

  /// 第一页还没回来
  bool get initialLoading => items.isEmpty && (loading || !_started);

  /// 第一页就失败了
  bool get failed => items.isEmpty && error != null && !loading;

  /// 加载成功但一部都没有
  bool get empty => items.isEmpty && _started && !loading && error == null;

  /// 加载下一页（正在加载或已经到底时忽略）
  Future<void> load(CmsApi api) async {
    if (loading || !hasMore) return;
    _started = true;
    final generation = _generation;
    final page = _page;
    loading = true;
    error = null;
    notifyListeners();
    try {
      final result = await api.fetchVideoList(
        site: site,
        categoryId: categoryId,
        page: page,
        year: year,
      );
      if (generation != _generation) return;
      var added = 0;
      for (final v in result.items) {
        if (_seen.add(v.id)) {
          items.add(v);
          added++;
        }
      }
      _pageCount = result.pageCount;
      _page = page + 1;
      // 有的站点 pagecount 不可靠：一页没有新内容就当作已经到底
      if (added == 0) _pageCount = page;
      total = result.total;
      loading = false;
      error = null;
      loadedAt = DateTime.now();
    } catch (e) {
      if (generation != _generation) return;
      debugPrint('片库加载失败: $e');
      loading = false;
      error = e;
    }
    notifyListeners();
  }

  /// 清空重新加载（失败后重试、缓存过期）
  void reset() {
    _generation++;
    items.clear();
    _seen.clear();
    _page = 1;
    _pageCount = 1;
    total = 0;
    loading = false;
    error = null;
    _started = false;
    loadedAt = null;
    notifyListeners();
  }
}

/// 分类列表缓存（最近 12 个）。站点列表变化或超过 10 分钟后重新加载。
class LibraryFeedCache {
  static const _max = 12;
  static const _ttl = Duration(minutes: 10);

  final _feeds = <String, LibraryFeed>{};
  String? _sitesSignature;

  LibraryFeed feed(Site site, String categoryId, {String? year}) {
    final key = '${site.key}|${site.api}|$categoryId|${year ?? ''}';
    final hit = _feeds.remove(key);
    if (hit != null) {
      _feeds[key] = hit;
      final at = hit.loadedAt;
      // 第一次失败的分类重新进入时重试；太旧的缓存重新加载
      if ((hit.failed) ||
          (at != null &&
              DateTime.now().difference(at) > _ttl &&
              !hit.loading)) {
        hit.reset();
      }
      return hit;
    }
    final f = LibraryFeed(site: site, categoryId: categoryId, year: year);
    _feeds[key] = f;
    while (_feeds.length > _max) {
      _feeds.remove(_feeds.keys.first);
    }
    return f;
  }

  /// 启用的站点变了：之前的缓存全部作废
  void syncSites(List<Site> sites) {
    final sig = jsonEncode([for (final s in sites) '${s.key}|${s.api}']);
    if (_sitesSignature != null && sig != _sitesSignature) _feeds.clear();
    _sitesSignature = sig;
  }

  void clear() => _feeds.clear();

  /// 缓存里的分类，最近用过的在前（搜索联想用，只读）
  Iterable<LibraryFeed> get feeds => _feeds.values.toList().reversed;
}

final libraryFeedCacheProvider = Provider<LibraryFeedCache>(
  (ref) => LibraryFeedCache(),
);

/// 片库上次的选择（离开片库再回来时恢复）
@immutable
class LibrarySelection {
  const LibrarySelection({
    this.siteKey,
    this.categoryId,
    this.sort = LibrarySort.latest,
    this.year,
  });

  final String? siteKey;
  final String? categoryId;
  final LibrarySort sort;
  final String? year;
}

final librarySelectionProvider = StateProvider<LibrarySelection>(
  (ref) => const LibrarySelection(),
);

/// 某个站点的分类（不含「全部」和本地固定行）。首页站点直接复用首页的分类请求。
final libraryCategoriesProvider = FutureProvider.autoDispose
    .family<List<Category>, String>((ref, siteKey) async {
      final keepAlive = ref.keepAlive();
      final expiry = Timer(const Duration(minutes: 10), keepAlive.close);
      ref.onDispose(expiry.cancel);
      List<Category> dynamicOf(List<Category> all) => all
          .where((c) => c.type == CategoryType.dynamic && c.siteKey == siteKey)
          .toList();
      final home = ref.watch(homeSitesProvider);
      if (home.any((s) => s.key == siteKey)) {
        return dynamicOf(await ref.watch(categoriesProvider.future));
      }
      final site = ref
          .watch(sitesProvider)
          .where((s) => s.key == siteKey)
          .firstOrNull;
      if (site == null) return const [];
      final all = await ref.read(homeRepositoryProvider).getCategories([site]);
      return dynamicOf(all);
    });
