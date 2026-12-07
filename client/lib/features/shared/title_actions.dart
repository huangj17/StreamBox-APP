import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/util/site_navigation.dart';
import '../../data/models/episode.dart';
import '../../data/models/favorite_item.dart';
import '../../data/models/playback_resume.dart';
import '../../data/models/site.dart';
import '../../data/models/video_item.dart';
import '../../data/models/watch_history.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/overlays.dart';
import '../detail/providers/cross_site_provider.dart';
import '../detail/providers/detail_provider.dart';
import '../home/providers/categories_provider.dart';
import '../private_media/private_section.dart';
import '../private_media/private_titles.dart';

/// 片子的公共动作：打开详情、直接播放、快捷菜单（长按 OK / 菜单键）。
///
/// 首页、片库、搜索、我的共用，行为和设计稿一致：
/// - OK：打开详情
/// - 播放键：直接播放（有观看记录就续播）
/// - 长按 OK / 菜单键：快捷菜单（播放 / 查看详情 / 收藏 / 从继续观看移除）

// 私人服务器的片子（[privateTitleOf]）借用同一套卡片，动作交给私人服务器：
// 剧集、文件夹在当前分区里打开下一层，单片打开详情浮层、直接播放、收藏到
// 当前账号。

/// 打开详情页（片源已下架时给出提示和「去搜索」）
Future<void> openTitle(BuildContext context, WidgetRef ref, VideoItem video) {
  final private = privateTitleOf(video);
  if (private != null) return openPrivateTitle(context, ref, private);
  return navigateToVideoDetail(
    context,
    ref,
    siteKey: video.siteKey,
    videoId: video.id,
    title: video.title,
    listing: video,
    initialGroupIndex: video.historyGroupIndex,
    initialEpisodeIndex: video.historyEpisodeIndex,
    initialPositionMs: video.historyPositionMs,
  );
}

/// 这部片子的观看记录
WatchHistory? historyOf(WidgetRef ref, VideoItem video) {
  for (final h in ref.read(historyStorageProvider).getAllUnfiltered()) {
    if (h.videoId == video.id && h.siteKey == video.siteKey) return h;
  }
  return null;
}

/// 正在「直接播放」的那一次（取详情期间连按播放键不会推入两个播放页）
Object? _opening;

/// 直接播放：取详情拿到剧集 → 有记录续播，否则第一集；拿不到可播剧集时
/// 回退到详情页。
///
/// 取详情要等网络：期间再按播放键只提示「正在打开」，不会推入第二个播放页；
/// 慢的时候（0.3 秒还没好）也先提示一下，免得以为没按上。
Future<void> playTitle(
  BuildContext context,
  WidgetRef ref,
  VideoItem video,
) async {
  final private = privateTitleOf(video);
  if (private != null) return playPrivateTitle(context, ref, private);
  if (_opening != null) {
    SbToast.show(
      '正在打开，请稍等',
      icon: Icons.hourglass_top_rounded,
      tone: SbTone.neutral,
    );
    return;
  }
  final sites = ref.read(sitesProvider);
  final matched = sites.where((s) => s.key == video.siteKey).toList();
  if (matched.isEmpty) {
    await openTitle(context, ref, video);
    return;
  }
  final site = matched.first;
  final token = Object();
  _opening = token;
  final notice = Timer(const Duration(milliseconds: 300), () {
    SbToast.show(
      '正在打开「${video.title}」',
      icon: Icons.hourglass_top_rounded,
      tone: SbTone.neutral,
    );
  });
  void release() {
    notice.cancel();
    if (identical(_opening, token)) _opening = null;
  }

  try {
    final detail = await ref.read(
      videoDetailProvider((site: site, videoId: video.id)).future,
    );
    notice.cancel();
    if (!context.mounted) return;
    final groups = detail?.episodeGroups ?? const <List<Episode>>[];
    final target = playTarget(site, groups, historyOf(ref, video));
    if (detail == null || target == null) {
      release();
      await openTitle(context, ref, video);
      return;
    }
    final pushed = context.push(
      '/player',
      extra: {
        'videoId': detail.vodId.toString(),
        'site': site,
        'videoTitle': detail.vodName,
        'cover': detail.vodPic,
        'episodeGroups': groups,
        'sourceNames': detail.sourceNames,
        'initialGroupIndex': target.groupIndex,
        'initialEpisodeIndex': target.episodeIndex,
        'initialPositionMs': target.positionMs,
        'category': detail.vodClass,
        'crossSite': CrossSiteQuery.fromDetail(site, detail, listing: video),
      },
    );
    // go_router 下一帧才把播放页建出来：推上去之后再放开
    await WidgetsBinding.instance.endOfFrame;
    release();
    await pushed;
  } catch (error) {
    debugPrint('直接播放失败，回退详情页: $error');
    release();
    if (context.mounted) await openTitle(context, ref, video);
  } finally {
    release();
  }
}

/// 直接播放要播的那一集，和详情页一致：有观看记录按集名找可播的那一集
/// （线路顺序变了、集数对不上都能找到）；没有记录或找不到时，从第一条有可播
/// 剧集的线路的第一集开始。没有可播的剧集返回 null。
({int groupIndex, int episodeIndex, int positionMs})? playTarget(
  Site site,
  List<List<Episode>> groups,
  WatchHistory? history,
) {
  bool playable(Episode ep) => canPlayEpisode(site, ep);
  if (history != null) {
    final match = matchingEpisodeLocation(
      groups,
      history.episodeName,
      preferredGroupIndex: history.groupIndex,
      playable: playable,
    );
    if (match != null) {
      return (
        groupIndex: match.groupIndex,
        episodeIndex: match.episodeIndex,
        positionMs: history.positionMs,
      );
    }
  }
  for (var g = 0; g < groups.length; g++) {
    final e = groups[g].indexWhere(playable);
    if (e >= 0) return (groupIndex: g, episodeIndex: e, positionMs: 0);
  }
  return null;
}

/// 收藏 / 取消收藏，并弹出 Toast。返回新的收藏状态。
Future<bool> toggleFavorite(WidgetRef ref, VideoItem video) async {
  final private = privateTitleOf(video);
  if (private != null) {
    final on = await togglePrivateFavorite(
      ref,
      private.connection,
      private.item,
    );
    return on ??
        ref
            .read(privateStoreProvider)
            .favorites(private.connection.id)
            .any((x) => x.id == private.item.id);
  }
  final storage = ref.read(favoriteStorageProvider);
  final on = !storage.isFavorited(video.id, video.siteKey);
  if (on) {
    await storage.add(
      FavoriteItem(
        videoId: video.id,
        siteKey: video.siteKey,
        title: video.title,
        cover: video.cover,
        year: video.year,
        category: video.category,
        remarks: video.remarks,
        createdAt: DateTime.now(),
      ),
    );
  } else {
    await storage.remove('${video.id}_${video.siteKey}');
  }
  ref.invalidate(favoritesProvider);
  SbToast.show(
    on ? '已加入收藏' : '已从收藏移除',
    icon: on ? Icons.favorite_rounded : Icons.favorite_border_rounded,
    tone: on ? SbTone.ok : SbTone.neutral,
  );
  return on;
}

/// 从继续观看中移除（播放记录一起删除）
Future<void> dropProgress(WidgetRef ref, VideoItem video) async {
  await ref.read(historyStorageProvider).delete('${video.id}_${video.siteKey}');
  ref.invalidate(watchHistoryProvider);
  SbToast.show(
    '已从继续观看中移除',
    icon: Icons.delete_outline_rounded,
    tone: SbTone.neutral,
  );
}

/// 「第 6 集  剩 21 分钟」
String progressLabel(WatchHistory h) {
  final ep = h.episodeName.trim().isEmpty
      ? '第 ${h.episodeIndex + 1} 集'
      : h.episodeName.trim();
  if (h.durationMs <= 0) return ep;
  final left = ((h.durationMs - h.positionMs) / 60000).ceil();
  if (left <= 0) return ep;
  return '$ep  剩 $left 分钟';
}

/// 片子的快捷菜单（长按 OK / 菜单键）。[from] 为卡片的 context，菜单从卡片
/// 放大出来。[onDropped] 在「从继续观看移除」后调用（页面把卡片收起）。
Future<void> showTitleMenu(
  BuildContext context,
  WidgetRef ref,
  VideoItem video, {
  BuildContext? from,
  VoidCallback? onDropped,
}) {
  final private = privateTitleOf(video);
  if (private != null) {
    return showPrivateTitleMenu(context, ref, private, from: from);
  }
  final h = historyOf(ref, video);
  final fav = ref
      .read(favoriteStorageProvider)
      .isFavorited(video.id, video.siteKey);
  final meta = [
    video.mediaType ?? video.category,
    video.year,
    video.remarks,
  ].whereType<String>().where((s) => s.trim().isNotEmpty).join('  ');
  return showSbQuickMenu(
    context,
    from: from,
    title: video.title,
    meta: meta,
    imageUrl: video.cover,
    year: video.year,
    items: [
      SbMenuItem(
        icon: Icons.play_arrow_rounded,
        filled: true,
        title: h != null ? '继续播放' : '播放',
        subtitle: h != null ? progressLabel(h) : null,
        debugLabel: 'menu-play',
        onSelected: () => playTitle(context, ref, video),
      ),
      SbMenuItem(
        icon: Icons.info_outline_rounded,
        title: '查看详情',
        debugLabel: 'menu-info',
        onSelected: () => openTitle(context, ref, video),
      ),
      SbMenuItem(
        icon: fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        filled: fav,
        title: fav ? '取消收藏' : '加入收藏',
        debugLabel: 'menu-fav',
        onSelected: () => toggleFavorite(ref, video),
      ),
      if (h != null)
        SbMenuItem(
          icon: Icons.delete_outline_rounded,
          title: '从继续观看中移除',
          subtitle: '播放记录会一起删除',
          debugLabel: 'menu-drop',
          onSelected: () async {
            await dropProgress(ref, video);
            onDropped?.call();
          },
        ),
    ],
  );
}
