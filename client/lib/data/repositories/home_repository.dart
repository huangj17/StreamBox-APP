import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';

import '../sources/cms_api.dart';
import '../models/site.dart';
import '../models/category.dart';
import '../models/video_list_result.dart';

/// Home 模块数据组装层
class HomeRepository {
  // 首页只有一个片源：预算和 Dio 的连接 / 读取超时一致，不再提前放弃慢的源
  static const _categoryLoadBudget = Duration(seconds: 8);
  static const _jarCategoryLoadBudget = Duration(seconds: 40);
  static const _maxConcurrentCategoryRequests = 4;

  final CmsApi _api;

  HomeRepository(this._api);

  /// 获取合并后的分类列表（固定行 + 动态行）
  /// [categoryWeights] 来自观看历史，key=分类名 value=观看次数
  ///
  /// 一个站点都没取到分类（超时或出错）时抛出错误，让首页显示「重试」；
  /// 站点正常返回了空分类才是「没有可浏览的分类」。
  Future<List<Category>> getCategories(
    List<Site> sites, {
    Map<String, int> categoryWeights = const {},
  }) async {
    // 固定行
    final fixed = <Category>[FixedCategories.watchHistory];

    var load = await _fetchCategories(sites);
    // 冷启动时 DNS / TLS 还没准备好、刚切换网络、启动时和片源检测抢网络，
    // 第一次常常超时，再请求一次通常就好了。CMS 自动再试一次；JAR 的错误
    // 多是插件初始化失败，重试也一样，直接报给首页。
    if (load.error != null && !sites.any((s) => s.isJar)) {
      load = await _fetchCategories(sites);
    }
    final error = load.error;
    if (error != null) throw error;
    final results = load.results;

    // 苹果 CMS 分类是两级结构：
    // typePid == 0 → 顶级父分类（电影/电视剧/动漫），无直接内容
    // typePid >  0 → 子分类（动作片/爱情片等），有实际内容
    // 必须逐站点判断：一个两级站点不能把另一个单层站点的全部分类过滤掉。
    // 不按名称跨站去重；同名分类属于不同数据源，身份是 siteKey + id。
    final dynamic = <Category>[];
    for (final categories in results) {
      final hasSubs = categories.any((c) => c.typePid > 0);
      dynamic.addAll(
        hasSubs ? categories.where((c) => c.typePid > 0) : categories,
      );
    }

    // 按用户观看历史排序：观看 ≥3 次的分类靠前，按次数降序
    if (categoryWeights.isNotEmpty) {
      dynamic.sort((a, b) {
        final wa = categoryWeights[a.name] ?? 0;
        final wb = categoryWeights[b.name] ?? 0;
        final ba = wa >= 3 ? 1 : 0;
        final bb = wb >= 3 ? 1 : 0;
        if (ba != bb) return bb.compareTo(ba); // 达标的排前面
        if (ba == 1 && bb == 1) return wb.compareTo(wa); // 都达标按次数排
        return 0; // 都不达标保持原顺序
      });
    }

    return [...fixed, ...dynamic];
  }

  /// 并发取各站点的分类。没有任何站点成功时 `error` 是第一个失败原因。
  Future<({List<List<Category>> results, Object? error})> _fetchCategories(
    List<Site> sites,
  ) async {
    // 使用固定 worker 数与整批截止时间：坏源不会把首页拖到 Dio 重试结束，
    // 大型多源配置也不会一次性创建无上限的网络连接。
    final results = List<List<Category>>.generate(sites.length, (_) => []);
    final budget = sites.any((s) => s.isJar)
        ? _jarCategoryLoadBudget
        : _categoryLoadBudget;
    final deadline = DateTime.now().add(budget);
    var nextIndex = 0;
    var succeeded = false;
    Object? firstError;

    Future<void> worker() async {
      while (nextIndex < sites.length) {
        final index = nextIndex++;
        final remaining = deadline.difference(DateTime.now());
        if (remaining <= Duration.zero) {
          firstError ??= TimeoutException('首页分类加载超时', budget);
          return;
        }

        final cancelToken = CancelToken();
        try {
          results[index] = await _api
              .fetchCategories(sites[index], cancelToken: cancelToken)
              .timeout(
                remaining,
                onTimeout: () {
                  cancelToken.cancel('首页分类加载超时');
                  throw TimeoutException('首页分类加载超时', budget);
                },
              );
          succeeded = true;
        } catch (error) {
          firstError ??= error;
          results[index] = [];
        }
      }
    }

    await Future.wait(
      List.generate(
        math.min(_maxConcurrentCategoryRequests, sites.length),
        (_) => worker(),
      ),
    );
    return (results: results, error: succeeded ? null : firstError);
  }

  /// 获取某分类的内容列表（首页只取第 1 页）
  Future<VideoListResult> getCategoryItems({
    required Site site,
    required String categoryId,
  }) => _api.fetchVideoList(site: site, categoryId: categoryId, page: 1);
}
