import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../ui/appearance.dart';
import '../../../ui/cards.dart';
import '../../../ui/controls.dart';
import '../../../ui/design_canvas.dart';
import '../../../ui/glass.dart';
import '../../../ui/layout.dart';
import '../../../ui/tokens.dart';
import '../../../widgets/tv_focus.dart';

/// 详情页的展示组件（对应原型 `.d-left` `.d-panel` `.src-row` `.ep` 等）。
/// 只负责外观，状态和按键逻辑在 `detail_screen.dart`。

/// 选集每段 30 集
const kEpisodeRange = 30;

/// 剧集行高 78 + 行距 6（`.eps { gap: 6px }`）
const kEpisodeExtent = 84.0;

/// 简介文字颜色 rgba(244,247,251,.84)
const _descColor = Color(0xD6F4F7FB);

/// 左侧信息栏要显示的内容
@immutable
class DetailInfo {
  const DetailInfo({
    required this.title,
    required this.kind,
    required this.series,
    this.region,
    this.score,
    this.year,
    this.genre,
    this.extra,
    this.pill,
    this.description,
    this.director,
    this.actor,
  });

  final String title;

  /// 「国产剧」「电影」
  final String kind;
  final bool series;
  final String? region;
  final String? score;
  final String? year;
  final String? genre;

  /// 「全 36 集」「更新至 20 集」「HD」
  final String? extra;

  /// 画质标签「1080P」
  final String? pill;
  final String? description;
  final String? director;
  final String? actor;
}

/// 左侧信息栏：类型、片名、元信息、简介（最多 4 行）、导演和主演各一行
class DetailInfoColumn extends StatelessWidget {
  const DetailInfoColumn({super.key, required this.info, this.compact = false});

  final DetailInfo info;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final i = info;
    final titleStyle = SbText.detailTitle.copyWith(
      fontSize: compact ? 76 : 120,
      letterSpacing: compact ? -2.4 : -4.8,
      shadows: const [
        Shadow(color: Color(0x66000000), offset: Offset(0, 8), blurRadius: 40),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 30,
          child: Row(
            children: [
              Icon(
                i.series
                    ? Icons.format_list_bulleted_rounded
                    : Icons.play_circle_outline_rounded,
                size: 26,
                color: SbColors.text2,
              ),
              const SizedBox(width: 14),
              Flexible(
                child: Text(
                  [i.kind, if (i.region != null) i.region!].join('   '),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.meta.copyWith(fontSize: 24),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 12),
        SbFitTitle(i.title, style: titleStyle, minSize: compact ? 52 : 80),
        const SizedBox(height: 22),
        DetailMetaRow(info: i),
        if (i.description != null) ...[
          SizedBox(height: compact ? 22 : 28),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 780),
            child: Text(
              i.description!,
              maxLines: compact ? 5 : 4,
              overflow: TextOverflow.ellipsis,
              style: SbText.body.copyWith(
                fontSize: 25,
                height: 1.7,
                color: _descColor,
              ),
            ),
          ),
        ],
        if (i.director != null || i.actor != null) ...[
          const SizedBox(height: 20),
          if (i.director != null) _CrewLine(label: '导演', value: i.director!),
          if (i.actor != null) _CrewLine(label: '主演', value: i.actor!),
        ],
      ],
    );
  }
}

class _CrewLine extends StatelessWidget {
  const _CrewLine({required this.label, required this.value});
  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 780),
    child: Text.rich(
      TextSpan(
        children: [
          TextSpan(
            text: '$label  ',
            style: const TextStyle(
              color: SbColors.text,
              fontWeight: FontWeight.w600,
            ),
          ),
          TextSpan(text: value),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: SbText.meta.copyWith(fontSize: 24, height: 1.7),
    ),
  );
}

/// 元信息（`.meta`）：评分、年份、类型、集数、画质标签
class DetailMetaRow extends StatelessWidget {
  const DetailMetaRow({super.key, required this.info});
  final DetailInfo info;

  @override
  Widget build(BuildContext context) {
    final i = info;
    final items = <Widget>[
      if (i.score != null)
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Icon(Icons.star_rounded, size: 26, color: SbColors.text),
            const SizedBox(width: 6),
            Text(
              i.score!,
              style: SbText.label.copyWith(fontSize: 26, height: 1.2),
            ),
          ],
        ),
      if (i.year != null) Text(i.year!, style: SbText.meta),
      if (i.genre != null)
        Flexible(
          child: Text(
            i.genre!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.meta,
          ),
        ),
      if (i.extra != null)
        Flexible(
          child: Text(
            i.extra!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.meta,
          ),
        ),
      if (i.pill != null)
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: const Color(0x66FFFFFF), width: 1.5),
          ),
          child: Text(
            i.pill!,
            style: SbText.tiny.copyWith(
              fontSize: 20,
              color: SbColors.text,
              height: 1.2,
            ),
          ),
        ),
    ];
    final row = <Widget>[];
    for (var k = 0; k < items.length; k++) {
      if (k > 0) row.add(const SizedBox(width: 22));
      row.add(items[k]);
    }
    return SizedBox(height: 36, child: Row(children: row));
  }
}

/// 片源行（`.src-row`）：84 高，左边「片源 / 站点名」，右边状态点、说明和箭头
class DetailSourceRow extends StatelessWidget {
  const DetailSourceRow({
    super.key,
    required this.value,
    required this.status,
    required this.focusNode,
    required this.onPressed,
    this.label = '片源',
    this.tone = SbDotTone.ok,
    this.pulse = false,
    this.chevron = true,
    this.onKeyEvent,
    this.ensureVisible = false,
  });

  final String label;
  final String value;
  final String status;
  final SbDotTone tone;
  final bool pulse;
  final bool chevron;
  final FocusNode focusNode;
  final VoidCallback onPressed;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final bool ensureVisible;

  @override
  Widget build(BuildContext context) {
    return SbFocusRow(
      focusNode: focusNode,
      height: 84,
      radius: 26,
      padding: const EdgeInsets.symmetric(horizontal: 24),
      background: SbColors.faint,
      onPressed: onPressed,
      onKeyEvent: onKeyEvent,
      ensureVisible: ensureVisible,
      builder: (context, f) => Row(
        children: [
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: SbText.sub.copyWith(
                    color: f ? SbColors.ink2 : SbColors.text3,
                    height: 1.25,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.label.copyWith(
                    fontSize: 23,
                    height: 1.25,
                    color: f ? SbColors.ink : SbColors.text,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 16),
          SbDot(tone: tone, pulse: pulse),
          const SizedBox(width: 10),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 240),
            child: Text(
              status,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SbText.sub.copyWith(
                color: f ? SbColors.ink2 : SbColors.text2,
              ),
            ),
          ),
          if (chevron) ...[
            const SizedBox(width: 6),
            Icon(
              Icons.chevron_right_rounded,
              size: 30,
              color: f ? SbColors.ink2 : SbColors.text2,
            ),
          ],
        ],
      ),
    );
  }
}

/// 选集标题（`.d-panel h3`）：「选集」+ 右侧「共 36 集」
class DetailSectionTitle extends StatelessWidget {
  const DetailSectionTitle({super.key, required this.title, this.note});
  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 4),
    child: Row(
      children: [
        Text(title, style: SbText.label.copyWith(fontSize: 22, height: 1.2)),
        const Spacer(),
        if (note != null) Text(note!, style: SbText.sub.copyWith(height: 1.2)),
      ],
    ),
  );
}

/// 剧集行（`.ep`）：序号 / 正在看的波形、集名、进度、右侧说明
class DetailEpisodeRow extends StatelessWidget {
  const DetailEpisodeRow({
    super.key,
    required this.number,
    required this.name,
    required this.onPressed,
    this.current = false,
    this.progress,
    this.trailing,
    this.disabled = false,
    this.focusNode,
    this.debugLabel,
    this.onLongPress,
    this.onPlay,
    this.onFocusChange,
    this.onKeyEvent,
    this.reveal = true,
  });

  final int number;
  final String name;
  final bool current;

  /// 0–1；null 不显示进度条（没看过）
  final double? progress;
  final String? trailing;
  final bool disabled;
  final FocusNode? focusNode;
  final String? debugLabel;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;
  final VoidCallback? onPlay;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;

  /// 在自己的滚动列表里：最小滚动（上 10 / 下 110），不滚到正中
  final bool reveal;

  @override
  Widget build(BuildContext context) {
    final row = SbFocusRow(
      focusNode: focusNode,
      debugLabel: debugLabel,
      height: 78,
      radius: 24,
      padding: const EdgeInsets.symmetric(horizontal: 22),
      disabled: disabled,
      onPressed: onPressed,
      onLongPress: onLongPress,
      onPlay: onPlay,
      onFocusChange: onFocusChange,
      onKeyEvent: onKeyEvent,
      ensureVisible: !reveal,
      builder: (context, f) {
        final fg = f ? SbColors.ink : SbColors.text;
        final weak = f ? SbColors.ink3 : SbColors.text3;
        return Row(
          children: [
            SizedBox(
              width: 44,
              child: current
                  ? DetailEqBars(color: fg)
                  : Text(
                      number.toString().padLeft(2, '0'),
                      style: SbText.label.copyWith(
                        fontSize: 22,
                        fontWeight: FontWeight.w700,
                        color: weak,
                      ),
                    ),
            ),
            const SizedBox(width: 20),
            Expanded(
              child: Row(
                children: [
                  Flexible(
                    child: Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.label.copyWith(fontSize: 23, color: fg),
                    ),
                  ),
                  if (progress != null) ...[
                    const SizedBox(width: 20),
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
            if (trailing != null) ...[
              const SizedBox(width: 16),
              Text(
                trailing!,
                maxLines: 1,
                style: SbText.sub.copyWith(color: weak),
              ),
            ],
          ],
        );
      },
    );
    if (!reveal) return row;
    return SbRevealOnFocus(padStart: 10, padEnd: 110, child: row);
  }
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

/// 骨架块
class _Bone extends StatelessWidget {
  const _Bone(this.width, this.height);
  final double width;
  final double height;

  @override
  Widget build(BuildContext context) =>
      SbSkeletonCard(width: width, height: height);
}

/// 加载中的骨架：和正式页面同样的版式
class DetailSkeleton extends StatelessWidget {
  const DetailSkeleton({super.key, this.compact = false, this.note});

  final bool compact;

  /// 骨架下方的一行说明（「正在从 3 个片源加载」）
  final String? note;

  @override
  Widget build(BuildContext context) {
    final noteText = note == null
        ? null
        : Text(note!, style: SbText.sub.copyWith(color: SbColors.text2));
    final info = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        const _Bone(220, 30),
        const SizedBox(height: 18),
        _Bone(compact ? 420 : 680, compact ? 76 : 110),
        const SizedBox(height: 26),
        const _Bone(420, 30),
        const SizedBox(height: 32),
        for (var k = 0; k < 4; k++) ...[
          _Bone(k == 3 ? 460 : (compact ? 560 : 760), 26),
          const SizedBox(height: 16),
        ],
        if (noteText != null) ...[const SizedBox(height: 18), noteText],
      ],
    );
    final panel = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const _Bone(568, 72),
        const SizedBox(height: 16),
        const Row(
          children: [
            Expanded(child: _Bone(276, 72)),
            SizedBox(width: 16),
            Expanded(child: _Bone(276, 72)),
          ],
        ),
        const SizedBox(height: 26),
        const _Bone(568, 84),
        const SizedBox(height: 34),
        const Align(alignment: Alignment.centerLeft, child: _Bone(120, 26)),
        const SizedBox(height: 22),
        for (var k = 0; k < 5; k++) ...[
          const _Bone(568, 72),
          const SizedBox(height: 12),
        ],
      ],
    );
    if (compact) {
      return SingleChildScrollView(
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.fromLTRB(
          48,
          math.max(60, context.sbStatusBar + 24),
          48,
          60,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            info,
            const SizedBox(height: 36),
            Glass(
              radius: 40,
              dark: true,
              padding: const EdgeInsets.all(28),
              child: panel,
            ),
          ],
        ),
      );
    }
    return Stack(
      children: [
        Positioned(left: 120, top: 168, width: 900, child: info),
        Positioned(
          right: 96,
          top: 60,
          bottom: 60,
          width: 640,
          child: Glass(
            radius: 48,
            dark: true,
            padding: const EdgeInsets.fromLTRB(36, 40, 36, 0),
            child: ClipRect(
              child: OverflowBox(
                alignment: Alignment.topCenter,
                maxHeight: double.infinity,
                child: panel,
              ),
            ),
          ),
        ),
      ],
    );
  }
}
