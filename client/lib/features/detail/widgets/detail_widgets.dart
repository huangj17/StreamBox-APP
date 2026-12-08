import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../ui/appearance.dart';
import '../../../ui/cards.dart';
import '../../../ui/controls.dart';
import '../../../ui/design_canvas.dart';
import '../../../ui/glass.dart';
import '../../../ui/tokens.dart';
import '../../../widgets/tv_focus.dart';
import '../../shared/title_page.dart';

/// 详情页的展示组件：收藏、片源按钮，选集卡片，换源面板里的行，加载骨架。
/// 只负责外观，状态和按键逻辑在 `detail_screen.dart`；页面骨架（主推区、
/// 一行行的分区）在 `features/shared/title_page.dart`，和私人服务器共用。

/// 选集每段 30 集
const kEpisodeRange = 30;

/// 选集卡片（公共片源没有分集剧照）：集名最多两行，下面一行是「正在看 ·
/// 剩 21 分钟」「不可播放」和进度条
class DetailEpisodeCard extends StatelessWidget {
  const DetailEpisodeCard({
    super.key,
    required this.name,
    required this.focusNode,
    required this.onPressed,
    this.onLongPress,
    this.current = false,
    this.progress,
    this.note,
    this.disabled = false,
  });

  final String name;
  final FocusNode focusNode;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;

  /// 正在看的那一集（前面画跳动的竖条）
  final bool current;

  /// 0–1；null 不显示进度条（没看过）
  final double? progress;
  final String? note;
  final bool disabled;

  static const width = 300.0;
  static const height = 140.0;
  static const gap = 20.0;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: width,
    child: SbFocusRow(
      focusNode: focusNode,
      height: height,
      radius: 26,
      scale: 1.06,
      padding: const EdgeInsets.fromLTRB(26, 20, 26, 18),
      background: const Color(0x14FFFFFF),
      disabled: disabled,
      ensureVisible: false,
      onPressed: onPressed,
      onPlay: onPressed,
      onLongPress: onLongPress,
      builder: (context, f) {
        final fg = f ? SbColors.ink : SbColors.text;
        final weak = f ? SbColors.ink3 : SbColors.text3;
        // 两行集名 2 × 32.5 + 下面一行 27.3 = 92.3，内边距 38，[height] 留了余量
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            titleCardText(
              name,
              SbText.label.copyWith(fontSize: 25, color: fg),
              height: 1.3,
              maxLines: 2,
            ),
            const Spacer(),
            SizedBox(
              height: 28,
              child: Row(
                children: [
                  if (current) ...[
                    DetailEqBars(color: fg),
                    const SizedBox(width: 6),
                  ],
                  Expanded(
                    child: note == null
                        ? const SizedBox.shrink()
                        : titleCardText(
                            note!,
                            SbText.sub.copyWith(fontSize: 21, color: weak),
                          ),
                  ),
                  if (progress != null) ...[
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 64,
                      child: SbProgressBar(
                        value: progress!,
                        color: fg,
                        track: f
                            ? const Color(0x330D1016)
                            : const Color(0x33FFFFFF),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ],
        );
      },
    ),
  );
}

/// 主推区的「片源」按钮：玻璃胶囊，站点名（和线路）、状态点、说明，按下打开
/// 换源面板
class DetailSourceButton extends StatelessWidget {
  const DetailSourceButton({
    super.key,
    required this.value,
    required this.status,
    required this.focusNode,
    required this.onPressed,
    this.tone = SbDotTone.ok,
    this.pulse = false,
    this.chevron = true,
  });

  /// 「非凡资源 · 线路 2」
  final String value;

  /// 「514 ms · 13 个站点」「正在检查 4/13」
  final String status;
  final SbDotTone tone;
  final bool pulse;
  final bool chevron;
  final FocusNode focusNode;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => TvFocusable(
    focusNode: focusNode,
    onActivate: onPressed,
    ensureVisibleOnFocus: false,
    builder: (context, focused) {
      final fg = focused ? SbColors.ink : SbColors.text;
      return SbFocusScale(
        focused: focused,
        scale: 1.07,
        child: Glass(
          height: SbSize.button,
          radius: SbSize.button / 2,
          lit: focused,
          padding: const EdgeInsets.symmetric(horizontal: 32),
          child: Center(
            widthFactor: 1,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.alt_route_rounded, size: 28, color: fg),
                const SizedBox(width: 14),
                // 手机上放不下时站点名和说明一起缩（站点名多留一些）
                Flexible(
                  flex: 2,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 360),
                    child: Text(
                      value,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.button.copyWith(color: fg),
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                SbDot(tone: tone, pulse: pulse),
                const SizedBox(width: 10),
                Flexible(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 320),
                    child: Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.sub.copyWith(
                        color: focused ? SbColors.ink2 : SbColors.text2,
                      ),
                    ),
                  ),
                ),
                if (chevron) ...[
                  const SizedBox(width: 4),
                  Icon(
                    Icons.chevron_right_rounded,
                    size: 30,
                    color: focused ? SbColors.ink2 : SbColors.text2,
                  ),
                ],
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 正在看的那一集：三根跳动的竖条（`.eq`）。只在「完整」档动，其他档位
/// 静止（整页一直出帧会让叠在背景上的实时模糊每帧重算）。
class DetailEqBars extends StatefulWidget {
  const DetailEqBars({super.key, required this.color});
  final Color color;

  @override
  State<DetailEqBars> createState() => _DetailEqBarsState();
}

class _DetailEqBarsState extends State<DetailEqBars>
    with SingleTickerProviderStateMixin {
  AnimationController? _c;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final animate = context.sbFx == FxTier.full && !context.sbReduceMotion;
    if (animate && _c == null) {
      _c = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1000),
      )..repeat();
    } else if (!animate && _c != null) {
      _c!.dispose();
      _c = null;
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  Widget _bars(double t) {
    double h(double phase) {
      if (_c == null) return const [10.0, 20.0, 14.0][(phase * 3).round() % 3];
      final v = (t + phase) % 1;
      final tri = 1 - (2 * v - 1).abs();
      return 6 + 14 * Curves.easeInOut.transform(tri);
    }

    return SizedBox(
      height: 20,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final p in const [0.0, 1 / 3, 2 / 3]) ...[
            Container(
              width: 4,
              height: h(p),
              decoration: BoxDecoration(
                color: widget.color,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 3),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final c = _c;
    if (c == null) return _bars(0);
    return RepaintBoundary(
      child: AnimatedBuilder(animation: c, builder: (_, _) => _bars(c.value)),
    );
  }
}

/// 收藏按钮：和 [SbButton] 同样的玻璃胶囊；切换时心形图标填充并回弹。
class DetailFavButton extends StatefulWidget {
  const DetailFavButton({
    super.key,
    required this.favorited,
    required this.onPressed,
    this.focusNode,
    this.debugLabel,
    this.over = GlassOver.content,
    this.ensureVisible = false,
  });

  final bool favorited;
  final VoidCallback onPressed;
  final FocusNode? focusNode;
  final String? debugLabel;
  final GlassOver over;
  final bool ensureVisible;

  @override
  State<DetailFavButton> createState() => _DetailFavButtonState();
}

class _DetailFavButtonState extends State<DetailFavButton> {
  int _bounce = 0;

  @override
  void didUpdateWidget(DetailFavButton old) {
    super.didUpdateWidget(old);
    if (old.favorited != widget.favorited) _bounce++;
  }

  @override
  Widget build(BuildContext context) {
    final fav = widget.favorited;
    return TvFocusable(
      focusNode: widget.focusNode,
      debugLabel: widget.debugLabel,
      onActivate: widget.onPressed,
      ensureVisibleOnFocus: widget.ensureVisible,
      builder: (context, focused) {
        final fg = focused ? SbColors.ink : SbColors.text;
        return SbFocusScale(
          focused: focused,
          scale: sbWideFocusScale(context),
          child: Glass(
            height: SbSize.button,
            radius: SbSize.button / 2,
            lit: focused,
            over: widget.over,
            padding: const EdgeInsets.symmetric(horizontal: 30),
            child: Center(
              widthFactor: 1,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TweenAnimationBuilder<double>(
                    key: ValueKey(_bounce),
                    tween: Tween(
                      begin: _bounce == 0 ? 1 : (fav ? .3 : 1.3),
                      end: 1,
                    ),
                    duration: context.sbDur(const Duration(milliseconds: 300)),
                    curve: SbMotion.backOut,
                    builder: (context, s, child) =>
                        Transform.scale(scale: s, child: child),
                    child: Icon(
                      fav
                          ? Icons.favorite_rounded
                          : Icons.favorite_border_rounded,
                      size: 28,
                      color: fg,
                    ),
                  ),
                  const SizedBox(width: 14),
                  Flexible(
                    child: Text(
                      fav ? '已收藏' : '收藏',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.button.copyWith(color: fg),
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

/// 浮层选项左边的方块标记（`.src-ic`）：站点首字或线路序号
class DetailBadge extends StatelessWidget {
  const DetailBadge({super.key, required this.text, required this.seed});
  final String text;
  final String seed;

  @override
  Widget build(BuildContext context) {
    final hue =
        (seed.codeUnits.fold<int>(7, (a, c) => (a * 31 + c) & 0xffff) % 360)
            .toDouble();
    return Container(
      width: 52,
      height: 52,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(15),
        color: HSLColor.fromAHSL(1, hue, .42, .38).toColor(),
      ),
      child: Text(
        text,
        maxLines: 1,
        style: SbText.label.copyWith(
          fontSize: 22,
          fontWeight: FontWeight.w800,
          color: Colors.white,
        ),
      ),
    );
  }
}

/// 换源面板里的一行：方块标记、名称、带状态点的说明、选中勾
class DetailSheetRow extends StatelessWidget {
  const DetailSheetRow({
    super.key,
    required this.badge,
    required this.title,
    required this.status,
    required this.onPressed,
    this.tone,
    this.pulse = false,
    this.selected = false,
    this.disabled = false,
    this.autofocus = false,
    this.debugLabel,
  });

  final Widget badge;
  final String title;
  final String status;

  /// null 不显示状态点
  final SbDotTone? tone;
  final bool pulse;
  final bool selected;
  final bool disabled;
  final bool autofocus;
  final String? debugLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SbFocusRow(
      autofocus: autofocus,
      debugLabel: debugLabel,
      selected: selected,
      disabled: disabled,
      scale: 1.025,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      onPressed: onPressed,
      builder: (context, f) => Row(
        children: [
          badge,
          const SizedBox(width: 20),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SbText.label.copyWith(
                      color: f ? SbColors.ink : SbColors.text,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      if (tone != null) ...[
                        SbDot(tone: tone!, pulse: pulse),
                        const SizedBox(width: 10),
                      ],
                      Expanded(
                        child: Text(
                          status,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SbText.sub.copyWith(
                            color: f ? SbColors.ink2 : SbColors.text3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(width: 12),
          AnimatedOpacity(
            opacity: selected ? 1 : 0,
            duration: context.sbDur(SbMotion.fast),
            child: Icon(
              Icons.check_rounded,
              size: 30,
              color: f ? SbColors.ink : SbColors.text,
            ),
          ),
        ],
      ),
    );
  }
}

/// 面板里分组的小标题（「线路」）
class DetailSheetLabel extends StatelessWidget {
  const DetailSheetLabel(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 26, 6, 12),
    child: Text(
      text,
      style: SbText.label.copyWith(fontSize: 22, color: SbColors.text2),
    ),
  );
}

/// 加载中的骨架：和正式页面同样的版式（主推区左下角的片名、简介、按钮）
class DetailSkeleton extends StatelessWidget {
  const DetailSkeleton({super.key, this.compact = false, this.note});

  final bool compact;

  /// 骨架下方的一行说明（「正在从 3 个片源加载」）
  final String? note;

  @override
  Widget build(BuildContext context) {
    final pad = compact ? 48.0 : SbSize.gutter;
    final screen = context.design.size.height;
    final hero = TitleHero.heightOf(context);
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SbSkeletonCard(width: 220, height: 30),
        const SizedBox(height: 18),
        SbSkeletonCard(width: compact ? 420 : 680, height: compact ? 76 : 110),
        const SizedBox(height: 26),
        const SbSkeletonCard(width: 420, height: 34),
        const SizedBox(height: 28),
        for (var k = 0; k < 3; k++) ...[
          SbSkeletonCard(
            width: k == 2 ? 460 : (compact ? 560 : 900),
            height: 26,
          ),
          const SizedBox(height: 14),
        ],
        const SizedBox(height: 20),
        Wrap(
          spacing: 18,
          runSpacing: 18,
          children: [
            SbSkeletonCard(width: compact ? 300 : 360, height: SbSize.button),
            const SbSkeletonCard(width: 190, height: SbSize.button),
            if (!compact)
              const SbSkeletonCard(width: 300, height: SbSize.button),
          ],
        ),
        if (note != null) ...[
          const SizedBox(height: 22),
          Text(note!, style: SbText.sub.copyWith(color: SbColors.text2)),
        ],
      ],
    );
    return Stack(
      children: [
        Positioned(
          left: pad,
          right: pad,
          bottom: math.max(24, screen - hero + (compact ? 28 : 44)),
          child: info,
        ),
      ],
    );
  }
}
