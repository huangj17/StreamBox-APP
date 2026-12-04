import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/models/video_item.dart';
import '../../home/providers/categories_provider.dart';

/// 详情页「相似内容」的查询条件：同一站点、同一个分类（CMS 的 type_name）。
typedef SimilarKey = ({String siteKey, String videoId, String? typeName});

/// 相似内容：只用已有的数据，不额外发起分类列表以外的请求。
///
/// 首页已经加载过分类列表（[categoriesProvider]）时，找到这部片子所在的分类，
/// 取该分类第一页里的其他片子（最多 6 部）。首页没加载过、站点不在首页、
/// 或者分类对不上时返回空列表，详情页就不显示这一行。
final similarTitlesProvider = FutureProvider.autoDispose
    .family<List<VideoItem>, SimilarKey>((ref, key) async {
      final type = key.typeName?.trim();
      if (type == null || type.isEmpty) return const [];
      // 不为了相似内容去拉分类列表：首页没加载过就不显示
      if (!ref.exists(categoriesProvider)) return const [];
      final categories = ref.read(categoriesProvider).valueOrNull;
      if (categories == null) return const [];
      final category = categories
          .where((c) => c.siteKey == key.siteKey && c.name.trim() == type)
          .firstOrNull;
      if (category == null) return const [];
      final result = await ref.watch(
        categoryItemsProvider((
          siteKey: key.siteKey,
          categoryId: category.id,
        )).future,
      );
      return result.items
          .where((v) => v.id != key.videoId && v.title.trim().isNotEmpty)
          .take(6)
          .toList(growable: false);
    });
