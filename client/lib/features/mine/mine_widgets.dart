import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/watch_history.dart';
import '../../ui/appearance.dart';
import '../../ui/controls.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../../widgets/resolvable_cover.dart';
import '../home/providers/categories_provider.dart';

/// 播放记录的时间：刚刚 / 12 分钟前 / 今天 20:02 / 昨天 22:14 / 周六 /
/// 11 月 26 日 / 2025 年 11 月 26 日
String agoLabel(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final local = t.toLocal();
  final diff = n.difference(local);
  if (diff.inSeconds < 60 && !diff.isNegative) return '刚刚';
  if (diff.inMinutes < 60 && !diff.isNegative) return '${diff.inMinutes} 分钟前';
  String hm() =>
      '${local.hour.toString().padLeft(2, '0')}:${local.minute.toString().padLeft(2, '0')}';
  final today = DateTime(n.year, n.month, n.day);
  final day = DateTime(local.year, local.month, local.day);
  final days = today.difference(day).inDays;
  if (days == 0) return '今天 ${hm()}';
  if (days == 1) return '昨天 ${hm()}';
  if (days > 1 && days < 7) {
    const names = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
    return names[local.weekday - 1];
  }
  if (local.year == n.year) return '${local.month} 月 ${local.day} 日';
  return '${local.year} 年 ${local.month} 月 ${local.day} 日';
}

/// 看完（进度 ≥ 95%）的记录不再出现在继续观看里
bool isFinished(WatchHistory h) => h.progress >= .95;

/// 「第 6 集  55%」「正片  已看完」
String historySubtitle(WatchHistory h) {
  final ep = h.episodeName.trim().isEmpty
      ? '第 ${h.episodeIndex + 1} 集'
      : h.episodeName.trim();
  if (isFinished(h)) return '$ep  已看完';
  if (h.durationMs <= 0) return ep;
  return '$ep  ${(h.progress * 100).round().clamp(0, 99)}%';
}

/// 移除动画（原型 `dropProgress`）：先缩小淡出（0.3s），再收起所占的位置
/// （0.45s，延迟 0.25s），结束后调用 [onDone]。消失中的条目不能再获得焦点。
class Vanish extends StatefulWidget {
  const Vanish({
    super.key,
    required this.gone,
    required this.child,
    this.axis = Axis.horizontal,
    this.onDone,
  });

  final bool gone;
  final Axis axis;
  final Widget child;
  final VoidCallback? onDone;

  @override
  State<Vanish> createState() => _VanishState();
}

class _VanishState extends State<Vanish> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 700),
  );

  @override
  void initState() {
    super.initState();
    if (widget.gone) _start();
  }

  @override
  void didUpdateWidget(Vanish old) {
    super.didUpdateWidget(old);
    if (widget.gone && !old.gone) _start();
    if (!widget.gone && old.gone) _c.value = 0;
  }

  void _start() {
    if (context.sbReduceMotion) {
      _c.value = 1;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) widget.onDone?.call();
      });
      return;
    }
    _c.forward(from: 0).whenCompleteOrCancel(() {
      if (mounted && _c.isCompleted) widget.onDone?.call();
    });
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: widget.gone,
      child: IgnorePointer(
        ignoring: widget.gone,
        child: AnimatedBuilder(
          animation: _c,
          builder: (context, child) {
            final ms = _c.value * 700;
            final fade = Curves.easeIn.transform((ms / 300).clamp(0.0, 1.0));
            final fold = SbMotion.expoInOut.transform(
              ((ms - 250) / 450).clamp(0.0, 1.0),
            );
            final horizontal = widget.axis == Axis.horizontal;
            return Align(
              alignment: horizontal ? Alignment.centerLeft : Alignment.topLeft,
              widthFactor: horizontal ? 1 - fold : 1,
              heightFactor: horizontal ? 1 : 1 - fold,
              child: Opacity(
                opacity: 1 - fade,
                child: Transform.scale(scale: 1 - .2 * fade, child: child),
              ),
            );
          },
          child: widget.child,
        ),
      ),
    );
  }
}

/// 播放记录的一行（`.hist .opt-row`）：缩略图 + 片名 + 集数进度 + 时间，96 高。
class MineHistoryRow extends StatelessWidget {
  const MineHistoryRow({
    super.key,
    required this.history,
    this.stale = false,
    this.onPressed,
    this.onMenu,
    this.onPlay,
    this.onFocusChange,
    this.focusNode,
    this.debugLabel,
  });

  final WatchHistory history;

  /// 片源已下架 / 未启用
  final bool stale;
  final VoidCallback? onPressed;
  final VoidCallback? onMenu;
  final VoidCallback? onPlay;
  final ValueChanged<bool>? onFocusChange;
  final FocusNode? focusNode;
  final String? debugLabel;

  @override
  Widget build(BuildContext context) {
    final h = history;
    return SbFocusRow(
      focusNode: focusNode,
      debugLabel: debugLabel,
      minHeight: 96,
      scale: 1.025,
      padding: const EdgeInsets.symmetric(horizontal: 18),
      background: const Color(0x0DFFFFFF),
      ensureVisible: false,
      onPressed: onPressed,
      onMenu: onMenu,
      onPlay: onPlay,
      onFocusChange: onFocusChange,
      builder: (context, focused) => Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(14),
            child: SizedBox(
              width: 112,
              height: 64,
              child: Opacity(
                opacity: stale ? .45 : 1,
                child: ResolvableCover(
                  directUrl: h.cover,
                  title: h.title,
                  seed: h.title,
                  fit: BoxFit.cover,
                  memCacheWidth: 224,
                  letterScale: .5,
                ),
              ),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  h.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.label.copyWith(
                    color: focused ? SbColors.ink : SbColors.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  stale ? '片源已下架' : historySubtitle(h),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.sub.copyWith(
                    color: focused ? SbColors.ink2 : SbColors.text3,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 12),
          Text(
            agoLabel(h.updatedAt),
            style: SbText.sub.copyWith(
              color: focused ? SbColors.ink2 : SbColors.text2,
            ),
          ),
        ],
      ),
    );
  }
}

/// 清空播放记录（确认后）。返回是否清空了。
Future<bool> confirmClearHistory(
  BuildContext context,
  WidgetRef ref, {
  BuildContext? from,
}) async {
  final ok = await showSbConfirm(
    context,
    from: from,
    title: '清空播放记录？',
    lead: '继续观看和播放记录会一起清空，清空后不能恢复。',
    confirmLabel: '清空',
    destructive: true,
  );
  if (!ok) return false;
  await ref.read(historyStorageProvider).clearAll();
  ref.invalidate(watchHistoryProvider);
  SbToast.show(
    '已清空播放记录',
    icon: Icons.delete_outline_rounded,
    tone: SbTone.neutral,
  );
  return true;
}

/// 清空收藏（确认后）。返回是否清空了。
Future<bool> confirmClearFavorites(
  BuildContext context,
  WidgetRef ref, {
  BuildContext? from,
}) async {
  final ok = await showSbConfirm(
    context,
    from: from,
    title: '清空收藏？',
    lead: '所有收藏的片子都会移除，清空后不能恢复。',
    confirmLabel: '清空',
    destructive: true,
  );
  if (!ok) return false;
  await ref.read(favoriteStorageProvider).clearAll();
  ref.invalidate(favoritesProvider);
  SbToast.show(
    '已清空收藏',
    icon: Icons.delete_outline_rounded,
    tone: SbTone.neutral,
  );
  return true;
}

/// 「我的」分区标题（`.mine-sec h2`：30/700 + 右侧小字）
class MineSectionTitle extends StatelessWidget {
  const MineSectionTitle(this.title, {super.key, this.note});
  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.baseline,
    textBaseline: TextBaseline.alphabetic,
    children: [
      Text(title, style: SbText.rowTitle.copyWith(fontSize: 30)),
      if (note != null) ...[
        const SizedBox(width: 14),
        Text(note!, style: SbText.sub),
      ],
    ],
  );
}

/// 分区空状态（`.mine-empty`）
class MineEmptyText extends StatelessWidget {
  const MineEmptyText(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) =>
      Text(text, style: SbText.body.copyWith(height: 1.5));
}
