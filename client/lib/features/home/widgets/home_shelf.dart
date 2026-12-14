import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/network/source_error_message.dart';
import '../../../data/models/video_item.dart';
import '../../../data/models/watch_history.dart';
import '../../../ui/appearance.dart';
import '../../../ui/cards.dart';
import '../../../ui/controls.dart';
import '../../../ui/glass.dart';
import '../../../ui/layout.dart';
import '../../../ui/tokens.dart';
import '../../../widgets/tv_focus.dart';
import '../../private_media/private_titles.dart';
import '../../shared/title_actions.dart';

/// 首页内容行里的一部片子（继续观看的条目带观看记录）
@immutable
class HomeEntry {
  const HomeEntry(this.video, [this.history]);

  final VideoItem video;
  final WatchHistory? history;

  String get key => WatchHistory.keyFor(video.id, video.siteKey);
  String get debugLabel => 'home-card-${video.id}_${video.siteKey}';
}

/// 内容行的尺寸（原型 `.shelf`：标题 27/700，标题下 20，行底 46）
abstract final class HomeShelfMetrics {
  static const titleHeight = 36.0;
  static const titleGap = 20.0;
  static const bottom = 46.0;
  static const compactBottom = 36.0;

  /// 原型里第一排的海报 212×318，其余排 190×285（下一排的标题能露出来）
  static const firstPoster = Size(SbSize.posterW, SbSize.posterH);
  static const poster = Size(190, 285);
  static const wide = Size(SbSize.wideW, SbSize.wideH);

  static const compactPoster = Size(180, 270);
  static const compactWide = Size(400, 225);

  static double height(double cardHeight, {bool compact = false}) =>
      titleHeight + titleGap + cardHeight + (compact ? compactBottom : bottom);
}

/// 首页的一行（原型 `.shelf`）：行标题 + 横向轨道。
///
/// - [items] 为空表示还不需要加载（离当前行太远），只占位。
/// - 加载中显示骨架卡片；失败只影响这一行，显示原因和「重试」。
/// - [onMore] 不为空时，行尾多一张「查看全部」，进入片库。
class HomeShelf extends StatelessWidget {
  const HomeShelf({
    super.key,
    required this.title,
    this.note,
    required this.group,
    required this.cardSize,
    this.wide = false,
    this.items,
    this.current = true,
    this.past = false,
    this.compact = false,
    this.controller,
    this.collapsing = const {},
    this.onCollapsed,
    this.onEntryFocus,
    this.onOpen,
    this.onPlay,
    this.onMenu,
    this.onRetry,
    this.onMore,
    this.moreLabel,
    this.debugKey = '',
  });

  final String title;

  /// 标题右边的小字（「3 部」）
  final String? note;

  /// 行的焦点组：首页靠它判断焦点在哪一行、在行里找落点
  final FocusNode group;
  final Size cardSize;

  /// 横版继续观看卡片（带进度）
  final bool wide;
  final AsyncValue<List<HomeEntry>>? items;

  /// 当前行（标题不变淡）
  final bool current;

  /// 已经翻过去的行：淡出、点不到
  final bool past;
  final bool compact;
  final ScrollController? controller;

  /// 正在收起的条目（从继续观看移除）
  final Set<String> collapsing;
  final ValueChanged<String>? onCollapsed;

  final ValueChanged<HomeEntry>? onEntryFocus;
  final ValueChanged<HomeEntry>? onOpen;
  final ValueChanged<HomeEntry>? onPlay;
  final void Function(HomeEntry entry, BuildContext from)? onMenu;
  final VoidCallback? onRetry;
  final VoidCallback? onMore;
  final String? moreLabel;
  final String debugKey;

  double get pad => compact ? 48 : SbSize.gutter;

  @override
  Widget build(BuildContext context) {
    final dur = context.sbDur(const Duration(milliseconds: 300));
    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: HomeShelfMetrics.titleHeight,
          child: Padding(
            padding: EdgeInsets.only(left: pad, right: pad),
            child: AnimatedOpacity(
              opacity: current ? 1 : .6,
              duration: context.sbDur(const Duration(milliseconds: 250)),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.rowTitle,
                    ),
                  ),
                  if (note != null) ...[
                    const SizedBox(width: 14),
                    Text(note!, style: SbText.sub),
                  ],
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: HomeShelfMetrics.titleGap),
        SizedBox(height: cardSize.height, child: _track(context)),
        SizedBox(
          height: compact
              ? HomeShelfMetrics.compactBottom
              : HomeShelfMetrics.bottom,
        ),
      ],
    );
    return Focus(
      focusNode: group,
      canRequestFocus: false,
      skipTraversal: true,
      child: IgnorePointer(
        ignoring: past,
        child: AnimatedOpacity(
          opacity: past ? 0 : 1,
          duration: dur,
          curve: SbMotion.ease,
          child: body,
        ),
      ),
    );
  }

  Widget _track(BuildContext context) {
    final items = this.items;
    if (items == null) return const SizedBox.shrink();
    return items.when(
      skipLoadingOnRefresh: true,
      data: (list) => _cards(list),
      loading: _skeleton,
      error: (e, _) => _ShelfError(
        pad: pad,
        message: sourceErrorMessage(e),
        onRetry: onRetry,
        debugKey: debugKey,
      ),
    );
  }

  Widget _skeleton() => ListView.separated(
    scrollDirection: Axis.horizontal,
    physics: const NeverScrollableScrollPhysics(),
    padding: EdgeInsets.symmetric(horizontal: pad),
    itemCount: 8,
    separatorBuilder: (_, _) => const SizedBox(width: SbSize.cardGap),
    itemBuilder: (_, _) =>
        SbSkeletonCard(width: cardSize.width, height: cardSize.height),
  );

  Widget _cards(List<HomeEntry> list) {
    final count = list.length + (onMore != null ? 1 : 0);
    Widget item(BuildContext context, int i) {
      // 间距放在卡片左边，收起时连同间距一起收掉
      final gap = i == 0 ? 0.0 : SbSize.cardGap;
      if (i >= list.length) {
        return Padding(
          padding: EdgeInsets.only(left: gap),
          child: _MoreTile(
            size: cardSize,
            label: moreLabel ?? title,
            onPressed: onMore!,
            debugLabel: 'home-more-$debugKey',
          ),
        );
      }
      final e = list[i];
      final card = Padding(
        padding: EdgeInsets.only(left: gap),
        child: Builder(builder: (ctx) => _card(ctx, e)),
      );
      if (collapsing.isEmpty || !collapsing.contains(e.key)) return card;
      return _Collapse(
        key: ValueKey('collapse-${e.key}'),
        onEnd: () => onCollapsed?.call(e.key),
        child: card,
      );
    }

    if (!compact && !wide) {
      return SbTrack(
        height: cardSize.height,
        gap: 0,
        controller: controller,
        itemCount: count,
        itemBuilder: item,
      );
    }
    // 续播后记录会移到行首。按影片而不是旧序号复用卡片，返回时焦点仍在原片上。
    final historyIndices = wide
        ? {for (var i = 0; i < list.length; i++) ValueKey(list[i].key): i}
        : null;
    return ListView.builder(
      controller: controller,
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      padding: EdgeInsets.symmetric(horizontal: pad),
      physics: compact ? null : const NeverScrollableScrollPhysics(),
      itemCount: count,
      findChildIndexCallback: historyIndices == null
          ? null
          : (key) => historyIndices[key],
      itemBuilder: (context, i) => SbRevealOnFocus(
        key: wide && i < list.length ? ValueKey(list[i].key) : null,
        axis: Axis.horizontal,
        padStart: pad,
        padEnd: pad,
        child: item(context, i),
      ),
    );
  }

  Widget _card(BuildContext ctx, HomeEntry e) {
    final v = e.video;
    void focus(bool f) {
      if (f) onEntryFocus?.call(e);
    }

    final open = onOpen == null ? null : () => onOpen!(e);
    final play = onPlay == null ? null : () => onPlay!(e);
    final menu = onMenu == null ? null : () => onMenu!(e, ctx);
    if (wide) {
      final h = e.history;
      return SbPosterCard(
        title: v.title,
        imageUrl: v.cover,
        image: privateArtworkOf(v, wide: true),
        year: v.year,
        wide: true,
        width: cardSize.width,
        height: cardSize.height,
        showTitle: false,
        progress: h == null || h.durationMs <= 0 ? null : h.progress,
        progressLabel: h == null ? null : progressLabel(h),
        debugLabel: e.debugLabel,
        onPressed: open,
        onPlay: play,
        onMenu: menu,
        onFocusChange: focus,
      );
    }
    final sub = [
      v.mediaType,
      v.year,
    ].whereType<String>().where((s) => s.trim().isNotEmpty && s != '0');
    return SbPosterCard.poster(
      title: v.title,
      imageUrl: v.cover,
      image: privateArtworkOf(v),
      year: v.year,
      subtitle: sub.isEmpty ? null : sub.join('  '),
      width: cardSize.width,
      height: cardSize.height,
      titleSize: compact ? 22 : 24,
      debugLabel: e.debugLabel,
      onPressed: open,
      onPlay: play,
      onMenu: menu,
      onFocusChange: focus,
    );
  }
}

/// 行尾的「查看全部」：进入片库并选中这个分类
class _MoreTile extends StatelessWidget {
  const _MoreTile({
    required this.size,
    required this.label,
    required this.onPressed,
    this.debugLabel,
  });

  final Size size;
  final String label;
  final VoidCallback onPressed;
  final String? debugLabel;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      debugLabel: debugLabel,
      ensureVisibleOnFocus: false,
      onActivate: onPressed,
      builder: (context, focused) {
        final fg = focused ? SbColors.ink : SbColors.text;
        return SbFocusScale(
          focused: focused,
          scale: 1.06,
          child: Glass(
            width: size.width,
            height: size.height,
            radius: SbSize.cardRadius,
            lit: focused,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 18),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.grid_view_rounded, size: 44, color: fg),
                  const SizedBox(height: 18),
                  Text('查看全部', style: SbText.label.copyWith(color: fg)),
                  const SizedBox(height: 8),
                  Text(
                    label,
                    maxLines: 2,
                    textAlign: TextAlign.center,
                    overflow: TextOverflow.ellipsis,
                    style: SbText.sub.copyWith(
                      color: focused ? SbColors.ink2 : SbColors.text3,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 这一行没有加载出来：原因 + 「重试」，只影响这一行
class _ShelfError extends StatelessWidget {
  const _ShelfError({
    required this.pad,
    required this.message,
    required this.onRetry,
    required this.debugKey,
  });

  final double pad;
  final String message;
  final VoidCallback? onRetry;
  final String debugKey;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(left: pad, right: pad),
      child: Row(
        children: [
          Container(
            width: 72,
            height: 72,
            decoration: const BoxDecoration(
              shape: BoxShape.circle,
              color: Color(0x14FFFFFF),
            ),
            child: const Icon(
              Icons.cloud_off_rounded,
              size: 34,
              color: SbColors.text2,
            ),
          ),
          const SizedBox(width: 24),
          Flexible(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('这一行没有加载出来', style: SbText.label),
                const SizedBox(height: 6),
                Text(
                  message,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.sub,
                ),
              ],
            ),
          ),
          const SizedBox(width: 36),
          if (onRetry != null)
            SbButton(
              label: '重试',
              icon: Icons.refresh_rounded,
              debugLabel: 'home-retry-$debugKey',
              ensureVisible: false,
              onPressed: onRetry,
            ),
        ],
      ),
    );
  }
}

/// 从继续观看移除（原型 `dropProgress`）：卡片先缩小淡出（0.3 秒），
/// 0.25 秒起连同左边的间距横向收起（0.45 秒）
class _Collapse extends StatelessWidget {
  const _Collapse({super.key, required this.child, required this.onEnd});
  final Widget child;
  final VoidCallback onEnd;

  static const _total = 700.0;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: context.sbDur(Duration(milliseconds: _total.toInt())),
      onEnd: onEnd,
      builder: (context, t, child) {
        final ms = t * _total;
        final fade = Curves.easeInQuad.transform((ms / 300).clamp(0.0, 1.0));
        final shut = SbMotion.expoInOut.transform(
          ((ms - 250) / 450).clamp(0.0, 1.0),
        );
        return ClipRect(
          child: Align(
            alignment: Alignment.centerLeft,
            widthFactor: 1 - shut,
            child: Opacity(
              opacity: 1 - fade,
              child: Transform.scale(scale: 1 - .2 * fade, child: child),
            ),
          ),
        );
      },
      child: child,
    );
  }
}
