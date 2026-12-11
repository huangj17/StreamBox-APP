import 'package:flutter/material.dart';

import 'appearance.dart';
import 'controls.dart';
import 'focus.dart';
import 'tokens.dart';

/// 让焦点所在元素留在可滚动区域里，只做最小滚动（`ensureVisible`）：
/// 元素已经在 [padStart]…(视口 - [padEnd]) 之间就不动；否则刚好滚到边距处。
/// 0.4s expo.out。
void sbReveal(
  BuildContext context, {
  Axis axis = Axis.vertical,
  double padStart = 60,
  double padEnd = 90,
  bool instant = false,
}) {
  final scrollable = Scrollable.maybeOf(context, axis: axis);
  final box = context.findRenderObject();
  if (scrollable == null || box is! RenderBox || !box.attached) return;
  final position = scrollable.position;
  final viewport = scrollable.context.findRenderObject();
  if (viewport is! RenderBox || !viewport.hasSize) return;
  final topLeft = box.localToGlobal(Offset.zero, ancestor: viewport);
  final vertical = axis == Axis.vertical;
  final start = vertical ? topLeft.dy : topLeft.dx;
  final extent = vertical ? box.size.height : box.size.width;
  final view = vertical ? viewport.size.height : viewport.size.width;
  var delta = 0.0;
  if (start < padStart) {
    delta = start - padStart;
  } else if (start + extent > view - padEnd) {
    delta = start + extent - (view - padEnd);
    // 元素比可视区还大时，优先让开头可见
    if (start - delta < padStart) delta = start - padStart;
  }
  if (delta.abs() < .5) return;
  final target = (position.pixels + delta).clamp(
    position.minScrollExtent,
    position.maxScrollExtent,
  );
  if ((target - position.pixels).abs() < .5) return;
  if (instant || context.sbReduceMotion) {
    position.jumpTo(target);
  } else {
    position.animateTo(
      target,
      duration: SbMotion.page,
      curve: SbMotion.expoOut,
    );
  }
}

/// 焦点进入子树时调用 [sbReveal]。子组件里的 [TvFocusable] 应该关掉自带的
/// `ensureVisibleOnFocus`（它会把元素滚到正中）。
class SbRevealOnFocus extends StatelessWidget {
  const SbRevealOnFocus({
    super.key,
    required this.child,
    this.axis = Axis.vertical,
    this.padStart = 60,
    this.padEnd = 90,
  });

  final Widget child;
  final Axis axis;
  final double padStart;
  final double padEnd;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onFocusChange: (f) {
      // 鼠标带来的焦点不滚动：滚动交给滚轮
      if (f && !SbPointerFocus.active) {
        sbReveal(context, axis: axis, padStart: padStart, padEnd: padEnd);
      }
    },
    child: child,
  );
}

/// 横向片子轨道（`.track`）：左右各留 [pad] 的安全边距；焦点移到边缘时只滚
/// 最少的距离把它拉回边距以内。卡片放大不会被裁切。
class SbTrack extends StatelessWidget {
  const SbTrack({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    required this.height,
    this.pad = SbSize.gutter,
    this.gap = SbSize.cardGap,
    this.controller,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// 轨道高度（卡片高度 + 放大和片名需要的余量由调用方决定）
  final double height;
  final double pad;
  final double gap;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      height: height,
      child: ListView.separated(
        controller: controller,
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        padding: EdgeInsets.symmetric(horizontal: pad),
        physics: const NeverScrollableScrollPhysics(),
        itemCount: itemCount,
        separatorBuilder: (_, _) => SizedBox(width: gap),
        itemBuilder: (context, i) => SbRevealOnFocus(
          axis: Axis.horizontal,
          padStart: pad,
          padEnd: pad,
          child: itemBuilder(context, i),
        ),
      ),
    );
  }
}

/// 片名自适应（`fitTitle`）：一行放不下先缩小字号，缩到 [minSize] 还放不下
/// 就改成两行、字号减半。
class SbFitTitle extends StatelessWidget {
  const SbFitTitle(
    this.text, {
    super.key,
    required this.style,
    this.minSize = 64,
    this.textAlign = TextAlign.start,
  });

  final String text;
  final TextStyle style;
  final double minSize;
  final TextAlign textAlign;

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final base = DefaultTextStyle.of(context).style.merge(style);
        final max = base.fontSize ?? 64;
        final tp = TextPainter(
          text: TextSpan(text: text, style: base),
          maxLines: 1,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final w = tp.width;
        tp.dispose();
        if (!c.hasBoundedWidth || w <= c.maxWidth + 1) {
          return Text(text, style: base, maxLines: 1, textAlign: textAlign);
        }
        final s = (max * c.maxWidth / w).floorToDouble();
        // 字距按 em 跟着字号缩（CSS 的 letter-spacing 写的是 em）
        final ls = base.letterSpacing;
        if (s >= minSize) {
          return Text(
            text,
            style: base.copyWith(
              fontSize: s,
              letterSpacing: ls == null ? null : ls * s / max,
            ),
            maxLines: 1,
            textAlign: textAlign,
          );
        }
        // 两行（`.fit.two`）：字号减半，行高 1.08，字距 -.015em
        final two = (max * .5).roundToDouble();
        return Text(
          text,
          style: base.copyWith(
            fontSize: two,
            height: 1.08,
            letterSpacing: -.015 * two,
          ),
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          textAlign: textAlign,
        );
      },
    );
  }
}

/// 列表状态（`.list-state`）：空、出错、没有片源等。图标 + 标题 + 说明 + 按钮。
class SbStateView extends StatelessWidget {
  const SbStateView({
    super.key,
    required this.icon,
    required this.title,
    this.text,
    this.actions = const [],
    this.tone,
    this.alignment = Alignment.center,
    this.leading,
    this.detail,
  });

  final IconData icon;
  final String title;
  final String? text;

  /// 换掉图标圆（比如 `SbProgressRing`），大小按图标圆的 96
  final Widget? leading;

  /// 说明下面的一行小字（比如加载到了哪一步）
  final String? detail;

  /// 第一个按钮自动获得焦点
  final List<SbStateAction> actions;

  /// 图标颜色（出错时用 [SbColors.bad]）
  final Color? tone;

  /// 在可用空间里的位置（默认居中；放在内容区上方用 [Alignment.topCenter]）
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: alignment,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 820),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            leading ??
                Container(
                  width: 96,
                  height: 96,
                  decoration: const BoxDecoration(
                    shape: BoxShape.circle,
                    color: Color(0x14FFFFFF),
                  ),
                  child: Icon(icon, size: 44, color: tone ?? SbColors.text2),
                ),
            const SizedBox(height: 26),
            Text(title, style: SbText.h2, textAlign: TextAlign.center),
            if (text != null) ...[
              const SizedBox(height: 12),
              Text(text!, style: SbText.body, textAlign: TextAlign.center),
            ],
            if (detail != null) ...[
              const SizedBox(height: 8),
              Text(detail!, style: SbText.sub, textAlign: TextAlign.center),
            ],
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 34),
              Wrap(
                spacing: 20,
                runSpacing: 16,
                alignment: WrapAlignment.center,
                children: [
                  for (var i = 0; i < actions.length; i++)
                    SbButton(
                      // 按钮会随状态增减：带焦点节点的按节点认，前面插进按钮时
                      // 不会把有焦点的那个换掉（焦点丢到页面外）
                      key: actions[i].focusNode == null
                          ? null
                          : ObjectKey(actions[i].focusNode),
                      label: actions[i].label,
                      icon: actions[i].icon,
                      primary: i == 0,
                      autofocus: i == 0 && actions[i].autofocus,
                      focusNode: actions[i].focusNode,
                      debugLabel: actions[i].debugLabel,
                      onPressed: actions[i].onPressed,
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class SbStateAction {
  const SbStateAction({
    required this.label,
    required this.onPressed,
    this.icon,
    this.autofocus = true,
    this.focusNode,
    this.debugLabel,
  });

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final bool autofocus;
  final FocusNode? focusNode;
  final String? debugLabel;
}

/// 页面标题行（片库、我的、设置：`h1` 64/800 + 右侧小字）
class SbPageHeader extends StatelessWidget {
  const SbPageHeader({
    super.key,
    required this.title,
    this.note,
    this.trailing,
  });

  final String title;
  final String? note;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Text(title, style: SbText.pageTitle),
        if (note != null) ...[
          const SizedBox(width: 22),
          Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: Text(note!, style: SbText.sub),
          ),
        ],
        const Spacer(),
        ?trailing,
      ],
    );
  }
}
