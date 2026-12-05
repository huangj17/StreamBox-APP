import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/models/video_item.dart';
import '../../features/home/providers/categories_provider.dart';
import '../../ui/overlays.dart';

/// 跳转到视频详情页，统一处理「源已下架/未启用」情况。
///
/// 找不到源时不静默失败：弹确认面板，可以去搜索页跨源搜同名片子
/// （搜索是外壳里的一级页面，用 `go`）。
///
/// 用于：history / favorites / search 最近更新 / home 卡片 / banner 播放等。
Future<void> navigateToVideoDetail(
  BuildContext context,
  WidgetRef ref, {
  required String siteKey,
  required String videoId,
  required String title,
  VideoItem? listing,
  int? initialGroupIndex,
  int? initialEpisodeIndex,
  int? initialPositionMs,
}) async {
  final sites = ref.read(sitesProvider);
  final matched = sites.where((s) => s.key == siteKey).toList();
  if (matched.isEmpty) {
    if (!context.mounted) return;
    // 遥控器够不到 SnackBar 上的按钮：用确认面板问要不要去搜同名片子
    final search = await showSbConfirm(
      context,
      title: '片源已下架或未启用',
      lead: '「$title」所在的片源现在用不了，可以在其他片源里搜同名片子。',
      confirmLabel: '去搜索',
      from: context,
    );
    if (search && context.mounted) {
      context.go('/search', extra: {'keyword': title});
    }
    return;
  }

  if (!context.mounted) return;
  await context.push(
    '/detail',
    extra: {
      'site': matched.first,
      'videoId': videoId,
      'listing': ?listing,
      'initialGroupIndex': ?initialGroupIndex,
      'initialEpisodeIndex': ?initialEpisodeIndex,
      'initialPositionMs': ?initialPositionMs,
    },
  );
}

/// 当前是否还有该 [siteKey] 的活跃源。用于历史/收藏 tile 视觉降级判断。
bool isSiteActive(WidgetRef ref, String siteKey) {
  final sites = ref.read(sitesProvider);
  return sites.any((s) => s.key == siteKey);
}
