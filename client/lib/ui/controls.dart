import 'dart:async';

import 'package:flutter/material.dart';

import '../widgets/tv_focus.dart';
import 'appearance.dart';
import 'design_canvas.dart';
import 'focus.dart';
import 'glass.dart';
import 'tokens.dart';

/// 聚焦时的放大（`.is-f` 的 scale），回弹曲线，200ms 内完成。
class SbFocusScale extends StatelessWidget {
  const SbFocusScale({
    super.key,
    required this.focused,
    required this.scale,
    required this.child,
  });

  final bool focused;
  final double scale;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedScale(
    scale: focused ? scale : 1,
    duration: context.sbDur(SbMotion.focus),
    curve: SbMotion.spring,
    child: child,
  );
}

/// 撑满一行的按钮（详情页面板里的播放、收藏）聚焦时放大多少。手机上不放大：
/// 触屏不靠放大找焦点，放大了会比同一列的其他按钮宽一圈。
double sbWideFocusScale(BuildContext context) =>
    context.design.mobile ? 1 : 1.07;

/// 玻璃按钮（`.btn`）：72 高的胶囊，聚焦时变成亮白玻璃配深色字并放大 1.07
/// （撑满一行的按钮在手机上不放大，见 [sbWideFocusScale]）。
class SbButton extends StatelessWidget {
  const SbButton({
    super.key,
    required this.label,
    this.icon,
    this.sub,
    this.onPressed,
    this.onLongPress,
    this.onMenu,
    this.onPlay,
    this.primary = false,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
    this.height = SbSize.button,
    this.expand = false,
    this.over = GlassOver.backdrop,
    this.dark = false,
    this.iconFilled = false,
    this.onFocusChange,
    this.onKeyEvent,
    this.ensureVisible = true,
  });

  final String label;
  final IconData? icon;

  /// 按钮右侧的弱化说明（`.sub`）
  final String? sub;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final VoidCallback? onMenu;
  final VoidCallback? onPlay;

  /// 主按钮：更亮的玻璃、更粗的字
  final bool primary;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;
  final double height;

  /// 撑满父级宽度、内容居中（详情页右侧面板）
  final bool expand;
  final GlassOver over;
  final bool dark;
  final bool iconFilled;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final bool ensureVisible;

  @override
  Widget build(BuildContext context) {
    final compact = height < 66;
    return TvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      debugLabel: debugLabel,
      onActivate: onPressed,
      onLongActivate: onLongPress,
      onMenu: onMenu,
      onPlay: onPlay,
      onFocusChange: onFocusChange,
      onKeyEvent: onKeyEvent,
      ensureVisibleOnFocus: ensureVisible,
      builder: (context, focused) {
        final fg = focused ? SbColors.ink : SbColors.text;
        final row = Row(
          mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            if (icon != null) ...[
              Icon(icon, size: compact ? 24 : 28, color: fg),
              const SizedBox(width: 14),
            ],
            Flexible(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.button.copyWith(
                  color: fg,
                  fontSize: compact ? 23 : 25,
                  fontWeight: primary ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
            ),
            if (sub != null) ...[
              const SizedBox(width: 12),
              Flexible(
                child: Text(
                  sub!,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.sub.copyWith(
                    color: focused ? SbColors.ink2 : SbColors.text2,
                  ),
                ),
              ),
            ],
          ],
        );
        return SbFocusScale(
          focused: focused,
          scale: expand ? sbWideFocusScale(context) : 1.07,
          child: Glass(
            height: height,
            radius: height / 2,
            lit: focused,
            dark: dark,
            over: over,
            fill: primary ? .26 : null,
            padding: EdgeInsets.symmetric(horizontal: compact ? 28 : 36),
            child: Center(widthFactor: expand ? null : 1, child: row),
          ),
        );
      },
    );
  }
}

/// 圆形玻璃按钮（`.round`）：72（或 sm 56）直径，只有图标。
class SbRoundButton extends StatelessWidget {
  const SbRoundButton({
    super.key,
    required this.icon,
    this.onPressed,
    this.onMenu,
    this.onPlay,
    this.size = SbSize.round,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
    this.tooltip,
    this.active = false,
    this.over = GlassOver.backdrop,
    this.dark = false,
    this.onFocusChange,
    this.onKeyEvent,
    this.ensureVisible = true,
  });

  final IconData icon;
  final VoidCallback? onPressed;
  final VoidCallback? onMenu;

  /// 遥控器播放键
  final VoidCallback? onPlay;
  final double size;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;

  /// 无障碍名称
  final String? tooltip;

  /// 已激活（收藏过等）：图标保持高亮
  final bool active;
  final GlassOver over;
  final bool dark;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final bool ensureVisible;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: tooltip,
      child: TvFocusable(
        focusNode: focusNode,
        autofocus: autofocus,
        debugLabel: debugLabel,
        onActivate: onPressed,
        onMenu: onMenu,
        onPlay: onPlay,
        onFocusChange: onFocusChange,
        onKeyEvent: onKeyEvent,
        ensureVisibleOnFocus: ensureVisible,
        builder: (context, focused) => SbFocusScale(
          focused: focused,
          scale: 1.07,
          child: Glass(
            width: size,
            height: size,
            radius: size / 2,
            lit: focused,
            dark: dark,
            over: over,
            child: Center(
              child: Icon(
                icon,
                size: size * .39,
                color: focused
                    ? SbColors.ink
                    : active
                    ? SbColors.text
                    : SbColors.text,
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 玻璃胶囊（`.chip`）：56 高，[on] 为已选中（较亮的玻璃）。
class SbChip extends StatelessWidget {
  const SbChip({
    super.key,
    required this.label,
    this.icon,
    this.trailing,
    this.onPressed,
    this.onMenu,
    this.on = false,
    this.height = SbSize.chip,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
    this.over = GlassOver.backdrop,
    this.onFocusChange,
    this.onKeyEvent,
    this.fontSize,
  });

  final String label;
  final IconData? icon;
  final Widget? trailing;
  final VoidCallback? onPressed;
  final VoidCallback? onMenu;
  final bool on;
  final double height;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;
  final GlassOver over;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      debugLabel: debugLabel,
      onActivate: onPressed,
      onMenu: onMenu,
      onFocusChange: onFocusChange,
      onKeyEvent: onKeyEvent,
      builder: (context, focused) {
        final fg = focused ? SbColors.ink : SbColors.text;
        return SbFocusScale(
          focused: focused,
          scale: 1.07,
          child: Glass(
            height: height,
            radius: height / 2,
            lit: focused,
            over: over,
            fill: on ? .26 : null,
            padding: EdgeInsets.symmetric(horizontal: height * .46),
            // 玻璃高度固定，内容默认在左上角：竖直居中（宽度仍然贴合内容）
            child: Center(
              widthFactor: 1,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 24, color: fg),
                    const SizedBox(width: 10),
                  ],
                  Text(
                    label,
                    maxLines: 1,
                    style: SbText.label.copyWith(
                      color: fg,
                      fontWeight: FontWeight.w500,
                      fontSize: fontSize ?? (height < 50 ? 22 : 24),
                    ),
                  ),
                  if (trailing != null) ...[
                    const SizedBox(width: 12),
                    IconTheme.merge(
                      data: IconThemeData(color: fg),
                      child: DefaultTextStyle.merge(
                        style: TextStyle(color: fg),
                        child: trailing!,
                      ),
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
}

/// 列表行的通用外观：聚焦时变成亮白底深色字并轻微放大；[selected] 时保留
/// 一层暗底（焦点移走后仍能看出已选项）。
///
/// 用于浮层选项（`.opt-row`）、设置行（`.set-row`）、选集、频道、热搜等。
class SbFocusRow extends StatelessWidget {
  const SbFocusRow({
    super.key,
    required this.builder,
    this.onPressed,
    this.onLongPress,
    this.onMenu,
    this.onPlay,
    this.height,
    this.minHeight = SbSize.row,
    this.radius = SbSize.rowRadius,
    this.padding = const EdgeInsets.symmetric(horizontal: 26),
    this.scale = 1.03,
    this.background,
    this.selected = false,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
    this.disabled = false,
    this.onFocusChange,
    this.onKeyEvent,
    this.ensureVisible = true,
    this.ensureVisibleAlignment = 0.5,
  });

  /// 构建行内容；focused 时用 [SbColors.ink] 系列颜色
  final Widget Function(BuildContext context, bool focused) builder;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final VoidCallback? onMenu;
  final VoidCallback? onPlay;
  final double? height;
  final double minHeight;
  final double radius;
  final EdgeInsetsGeometry padding;
  final double scale;

  /// 未聚焦时的底色（默认透明）
  final Color? background;
  final bool selected;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;

  /// 不可用：仍可聚焦（遥控器能走过去看到原因），但文字变淡
  final bool disabled;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final bool ensureVisible;
  final double ensureVisibleAlignment;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      debugLabel: debugLabel,
      onActivate: onPressed,
      onLongActivate: onLongPress,
      onMenu: onMenu,
      onPlay: onPlay,
      onFocusChange: onFocusChange,
      onKeyEvent: onKeyEvent,
      ensureVisibleOnFocus: ensureVisible,
      ensureVisibleAlignment: ensureVisibleAlignment,
      builder: (context, focused) {
        final dur = context.sbDur(SbMotion.focus);
        final bg = focused
            ? const Color(0xF2FFFFFF)
            : selected
            ? SbColors.selFill
            : background ?? const Color(0x00FFFFFF);
        return SbFocusScale(
          focused: focused,
          scale: scale,
          child: AnimatedContainer(
            duration: dur,
            curve: SbMotion.ease,
            height: height,
            constraints: BoxConstraints(minHeight: height ?? minHeight),
            padding: padding,
            decoration: BoxDecoration(
              color: bg,
              borderRadius: BorderRadius.circular(radius),
              border: selected && !focused
                  ? Border.all(color: SbColors.selRing, width: 1.5)
                  : null,
              boxShadow: focused
                  ? const [
                      BoxShadow(
                        color: Color(0x66000000),
                        offset: Offset(0, 18),
                        blurRadius: 40,
                        spreadRadius: -14,
                      ),
                    ]
                  : null,
            ),
            child: Opacity(
              opacity: disabled && !focused ? .55 : 1,
              child: DefaultTextStyle.merge(
                style: TextStyle(
                  color: focused ? SbColors.ink : SbColors.text,
                  decoration: TextDecoration.none,
                ),
                child: IconTheme.merge(
                  data: IconThemeData(
                    color: focused ? SbColors.ink : SbColors.text,
                  ),
                  child: builder(context, focused),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 浮层 / 抽屉里的选项行（`.opt-row`）：图标、标题、副标题、右侧内容、勾选。
class SbOptionRow extends StatelessWidget {
  const SbOptionRow({
    super.key,
    required this.title,
    this.subtitle,
    this.icon,
    this.iconFilled = false,
    this.leading,
    this.trailing,
    this.selected = false,
    this.showCheck = true,
    this.onPressed,
    this.onMenu,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
    this.disabled = false,
    this.minHeight = SbSize.row,
    this.background,
    this.onKeyEvent,
    this.onFocusChange,
    this.ensureVisible = true,
    this.ensureVisibleAlignment = 0.5,
  });

  final String title;
  final String? subtitle;
  final IconData? icon;
  final bool iconFilled;
  final Widget? leading;
  final Widget? trailing;
  final bool selected;

  /// 已选中时右侧显示勾
  final bool showCheck;
  final VoidCallback? onPressed;
  final VoidCallback? onMenu;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;
  final bool disabled;
  final double minHeight;
  final Color? background;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final ValueChanged<bool>? onFocusChange;

  /// 聚焦时滚到可视区（默认滚到正中；放在 [SbRevealOnFocus] 里时关掉）
  final bool ensureVisible;
  final double ensureVisibleAlignment;

  @override
  Widget build(BuildContext context) {
    return SbFocusRow(
      onPressed: onPressed,
      onMenu: onMenu,
      focusNode: focusNode,
      autofocus: autofocus,
      debugLabel: debugLabel,
      disabled: disabled,
      minHeight: minHeight,
      scale: 1.025,
      background: background,
      onKeyEvent: onKeyEvent,
      onFocusChange: onFocusChange,
      ensureVisible: ensureVisible,
      ensureVisibleAlignment: ensureVisibleAlignment,
      builder: (context, focused) {
        final subColor = focused ? SbColors.ink2 : SbColors.text3;
        return Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 18)],
            if (icon != null) ...[
              SizedBox(width: 44, child: Icon(icon, size: 28)),
              const SizedBox(width: 18),
            ],
            Expanded(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.label.copyWith(
                        color: focused
                            ? (disabled ? SbColors.ink3 : SbColors.ink)
                            : (disabled ? SbColors.text3 : SbColors.text),
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        subtitle!,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: SbText.sub.copyWith(color: subColor),
                      ),
                    ],
                  ],
                ),
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 12),
              DefaultTextStyle.merge(
                style: SbText.sub.copyWith(
                  color: focused ? SbColors.ink2 : SbColors.text2,
                ),
                child: trailing!,
              ),
            ],
            if (showCheck) ...[
              const SizedBox(width: 12),
              AnimatedOpacity(
                opacity: selected ? 1 : 0,
                duration: context.sbDur(SbMotion.fast),
                child: const Icon(Icons.check_rounded, size: 30),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 设置行（`.set-row`）：主文字 + 说明 + 右侧控件（开关、当前值、箭头）。
class SbSettingRow extends StatelessWidget {
  const SbSettingRow({
    super.key,
    required this.title,
    this.subtitle,
    this.subtitleWidget,
    this.leading,
    this.trailing,
    this.onPressed,
    this.onMenu,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
    this.disabled = false,
    this.onKeyEvent,
    this.onFocusChange,
    this.ensureVisible = true,
    this.ensureVisibleAlignment = 0.5,
  });

  final String title;
  final String? subtitle;

  /// 副标题自定义（带状态圆点等）
  final Widget? subtitleWidget;
  final Widget? leading;

  /// 右侧：开关、当前值、箭头等。会被套上对应的文字颜色。
  final Widget? trailing;
  final VoidCallback? onPressed;
  final VoidCallback? onMenu;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;
  final bool disabled;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final ValueChanged<bool>? onFocusChange;

  /// 聚焦时滚到可视区（默认滚到正中；放在 [SbRevealOnFocus] 里时关掉）
  final bool ensureVisible;
  final double ensureVisibleAlignment;

  @override
  Widget build(BuildContext context) {
    return SbFocusRow(
      onPressed: onPressed,
      onMenu: onMenu,
      focusNode: focusNode,
      autofocus: autofocus,
      debugLabel: debugLabel,
      disabled: disabled,
      minHeight: 86,
      radius: 24,
      scale: 1.015,
      padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 12),
      onKeyEvent: onKeyEvent,
      onFocusChange: onFocusChange,
      ensureVisible: ensureVisible,
      ensureVisibleAlignment: ensureVisibleAlignment,
      builder: (context, focused) {
        return Row(
          children: [
            if (leading != null) ...[leading!, const SizedBox(width: 18)],
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: SbText.label.copyWith(
                      color: focused ? SbColors.ink : SbColors.text,
                    ),
                  ),
                  if (subtitleWidget != null || subtitle != null) ...[
                    const SizedBox(height: 6),
                    DefaultTextStyle.merge(
                      style: SbText.sub.copyWith(
                        color: focused ? SbColors.ink2 : SbColors.text3,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      child: subtitleWidget ?? Text(subtitle!),
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 14),
              DefaultTextStyle.merge(
                style: SbText.sub.copyWith(
                  color: focused ? SbColors.ink2 : SbColors.text2,
                ),
                child: IconTheme.merge(
                  data: IconThemeData(
                    color: focused ? SbColors.ink2 : SbColors.text2,
                    size: 28,
                  ),
                  child: SbSwitchFocusScope(focused: focused, child: trailing!),
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

/// 把「所在的行是否聚焦」告诉行里的开关 / 迷你分段控件
class SbSwitchFocusScope extends InheritedWidget {
  const SbSwitchFocusScope({
    super.key,
    required this.focused,
    required super.child,
  });

  final bool focused;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SbSwitchFocusScope>()
          ?.focused ??
      false;

  @override
  bool updateShouldNotify(SbSwitchFocusScope old) => old.focused != focused;
}

/// 液态开关（`.sw`）：滑块先被拉长，再滑过去，最后回弹。只负责显示，
/// 切换由所在的行处理。
class SbSwitch extends StatelessWidget {
  const SbSwitch({super.key, required this.value});

  final bool value;

  @override
  Widget build(BuildContext context) {
    final rowFocused = SbSwitchFocusScope.of(context);
    final dur = context.sbDur(const Duration(milliseconds: 320));
    return TweenAnimationBuilder<double>(
      tween: Tween(end: value ? 1 : 0),
      duration: dur,
      curve: SbMotion.spring,
      builder: (context, t, _) {
        // 移动过程中滑块被拉长（中途最长 +14）
        final stretch = (1 - (2 * t - 1).abs()) * 14;
        final track = Color.lerp(
          rowFocused ? const Color(0x290D1016) : const Color(0x33FFFFFF),
          SbColors.ok,
          t.clamp(0, 1),
        )!;
        return Container(
          width: 84,
          height: 46,
          decoration: BoxDecoration(
            color: track,
            borderRadius: BorderRadius.circular(23),
          ),
          child: Stack(
            children: [
              Positioned(
                left: 4 + 38 * t.clamp(0, 1) - (t > .5 ? stretch : 0),
                top: 4,
                child: Container(
                  width: 38 + stretch,
                  height: 38,
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(19),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x4D000000),
                        offset: Offset(0, 3),
                        blurRadius: 8,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 设置行里的当前值 + 箭头，例如「1.0×  ›」
class SbValueTrailing extends StatelessWidget {
  const SbValueTrailing(this.value, {super.key, this.chevron = true});
  final String value;
  final bool chevron;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text(value),
      if (chevron) ...[
        const SizedBox(width: 8),
        const Icon(Icons.chevron_right_rounded, size: 30),
      ],
    ],
  );
}

/// 状态圆点（`.dot`）：正常 / 检测中（脉冲）/ 不可用
enum SbDotTone { ok, warn, bad, live }

class SbDot extends StatefulWidget {
  const SbDot({super.key, this.tone = SbDotTone.ok, this.pulse = false});
  final SbDotTone tone;
  final bool pulse;

  @override
  State<SbDot> createState() => _SbDotState();
}

class _SbDotState extends State<SbDot> with SingleTickerProviderStateMixin {
  AnimationController? _c;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _sync();
  }

  @override
  void didUpdateWidget(SbDot old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    final want = widget.pulse && !context.sbReduceMotion;
    if (want && _c == null) {
      _c = AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 1400),
      )..repeat();
    } else if (!want && _c != null) {
      _c!.dispose();
      _c = null;
    }
  }

  @override
  void dispose() {
    _c?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final color = switch (widget.tone) {
      SbDotTone.ok => SbColors.ok,
      SbDotTone.warn => SbColors.warn,
      SbDotTone.bad => SbColors.bad,
      SbDotTone.live => SbColors.live,
    };
    final dot = Container(
      width: 10,
      height: 10,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        boxShadow: [BoxShadow(color: color, blurRadius: 12)],
      ),
    );
    final c = _c;
    if (c == null) return dot;
    return AnimatedBuilder(
      animation: c,
      builder: (_, child) {
        final v = 1 - (2 * c.value - 1).abs(); // 0 → 1 → 0
        return Opacity(
          opacity: 1 - .55 * v,
          child: Transform.scale(scale: 1 - .4 * v, child: child),
        );
      },
      child: dot,
    );
  }
}

/// 按键提示（`kbd`）：「OK 选择」里的「OK」
class SbKbd extends StatelessWidget {
  const SbKbd(this.label, {super.key, this.icon});
  final String label;
  final IconData? icon;

  @override
  Widget build(BuildContext context) => Container(
    height: 40,
    padding: const EdgeInsets.symmetric(horizontal: 14),
    decoration: BoxDecoration(
      color: const Color(0x24FFFFFF),
      borderRadius: BorderRadius.circular(20),
      border: Border.all(color: const Color(0x38FFFFFF)),
    ),
    alignment: Alignment.center,
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: 16, color: SbColors.text),
          const SizedBox(width: 2),
        ],
        Text(
          label,
          style: SbText.tiny.copyWith(
            fontSize: 20,
            fontWeight: FontWeight.w700,
            color: SbColors.text,
          ),
        ),
      ],
    ),
  );
}

/// 一组按键提示：`[OK] 查看详情  [播放键] 直接播放`
class SbKeyHints extends StatelessWidget {
  const SbKeyHints(this.items, {super.key, this.gap = 30});

  /// (按键, 说明)
  final List<(String, String)> items;
  final double gap;

  @override
  Widget build(BuildContext context) => Wrap(
    spacing: gap,
    runSpacing: 10,
    crossAxisAlignment: WrapCrossAlignment.center,
    children: [
      for (final (k, t) in items)
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            SbKbd(k),
            const SizedBox(width: 10),
            Text(t, style: SbText.sub.copyWith(color: SbColors.text2)),
          ],
        ),
    ],
  );
}

/// 分段控件（`.seg`）：一块玻璃里的一排选项，液态透镜滑到已选 / 聚焦的那一项。
///
/// 焦点停在某一项上 [dwell]（默认 400ms）就切换；按 OK 立即切换。焦点在控件
/// 里移动时，已选中的那一项保留暗底。从别处进入时先落在已选项上。
class SbSegmented<T> extends StatefulWidget {
  const SbSegmented({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelected,
    required this.labelOf,
    this.height = 68,
    this.dwell = const Duration(milliseconds: 400),
    this.debugLabelPrefix,
    this.onKeyEvent,
    this.over = GlassOver.backdrop,
    this.fontSize = 22,
    this.scrollable = false,
    this.focusNodeOf,
    this.iconOf,
    this.markOf,
  });

  final List<T> options;
  final T selected;
  final ValueChanged<T> onSelected;
  final String Function(T) labelOf;

  /// 选项文字前的小图标（可选）
  final IconData? Function(T option)? iconOf;

  /// 选项文字后的小圆点（比如「正在使用」），和选中无关
  final bool Function(T option)? markOf;
  final double height;

  /// 焦点停留多久自动切换；null 为只在 OK 时切换
  final Duration? dwell;
  final String? debugLabelPrefix;

  /// 选项上的额外按键处理（比如按下键进入页面）
  final KeyEventResult Function(T option, FocusNode node, KeyEvent event)?
  onKeyEvent;
  final GlassOver over;
  final double fontSize;

  /// 选项多时横向滚动
  final bool scrollable;

  /// 外部指定某个选项的 FocusNode（用于跨区跳转）
  final FocusNode? Function(T option)? focusNodeOf;

  @override
  State<SbSegmented<T>> createState() => _SbSegmentedState<T>();
}

class _SbSegmentedState<T> extends State<SbSegmented<T>>
    with SingleTickerProviderStateMixin {
  // 按选项值（不是下标）保存：选项列表变化时，已聚焦的选项不会被换掉
  final _keys = <T, GlobalKey>{};
  final _nodes = <T, FocusNode>{};
  final _stackKey = GlobalKey();
  T? _focused;
  bool _hasFocus = false;
  Rect? _lens;
  Timer? _dwell;

  /// 透镜移动时的拉伸压扁（和导航的透镜一样）
  late final AnimationController _wobble = AnimationController(
    vsync: this,
    duration: SbMotion.lensWobble,
  );
  double _stretch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  @override
  void didUpdateWidget(covariant SbSegmented<T> old) {
    super.didUpdateWidget(old);
    final live = widget.options.toSet();
    _keys.removeWhere((o, _) => !live.contains(o));
    final gone = [
      for (final e in _nodes.entries)
        if (!live.contains(e.key)) e.key,
    ];
    if (gone.isNotEmpty) {
      final nodes = [for (final o in gone) _nodes.remove(o)!];
      // 等旧选项从树上卸下来再释放
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final n in nodes) {
          n.dispose();
        }
      });
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  @override
  void dispose() {
    _dwell?.cancel();
    _wobble.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  FocusNode _nodeOf(T o) =>
      widget.focusNodeOf?.call(o) ??
      _nodes.putIfAbsent(
        o,
        () => FocusNode(
          debugLabel: widget.debugLabelPrefix == null
              ? null
              : '${widget.debugLabelPrefix}${widget.labelOf(o)}',
        ),
      );

  bool _isOption(FocusNode n) => widget.options.any((o) => _nodeOf(o) == n);

  void _measure() {
    if (!mounted) return;
    final o = _hasFocus ? _focused : widget.selected;
    final box = _keys[o]?.currentContext?.findRenderObject() as RenderBox?;
    final stack = _stackKey.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || stack == null || !box.attached || !stack.attached) {
      return;
    }
    final at = box.localToGlobal(Offset.zero, ancestor: stack);
    final r = at & box.size;
    if (r == _lens) return;
    final old = _lens;
    setState(() => _lens = r);
    if (old == null || context.sbReduceMotion) return;
    _stretch = SbMotion.lensStretch((r.left - old.left).abs());
    if (_stretch > 0) _wobble.forward(from: 0);
  }

  void _onFocus(T o, bool f) {
    _dwell?.cancel();
    if (f) {
      // 用方向键从别处进来：落在已选项上（原型的分组记忆），不在路过的选项上停留切换
      final from = SbFocusMotion.recentFrom;
      final sel = widget.selected;
      if (from != null &&
          !_isOption(from) &&
          o != sel &&
          widget.options.contains(sel)) {
        final target = _nodeOf(sel);
        if (sbNodeAlive(target) && target.canRequestFocus) {
          target.requestFocus();
          return;
        }
      }
    }
    setState(() {
      if (f) {
        _focused = o;
        _hasFocus = true;
      } else if (_focused == o) {
        _hasFocus = false;
      }
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    final d = widget.dwell;
    if (f && d != null && o != widget.selected) {
      _dwell = Timer(d, () {
        if (mounted && _hasFocus && _focused == o) widget.onSelected(o);
      });
    }
  }

  static Color _fg(bool focused, bool sel) => focused
      ? SbColors.ink
      : sel
      ? SbColors.text
      : SbColors.text2;

  Widget _label(T o, Color fg) {
    final text = Text(widget.labelOf(o), maxLines: 1);
    final icon = widget.iconOf?.call(o);
    final mark = widget.markOf?.call(o) ?? false;
    if (icon == null && !mark) return text;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (icon != null) ...[
          Icon(icon, size: widget.fontSize + 2, color: fg),
          const SizedBox(width: 10),
        ],
        text,
        if (mark) ...[
          const SizedBox(width: 10),
          Container(
            width: 8,
            height: 8,
            decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
          ),
        ],
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final focusedInside = _hasFocus;
    final dur = context.sbDur(const Duration(milliseconds: 220));
    final items = <Widget>[];
    for (var i = 0; i < widget.options.length; i++) {
      final o = widget.options[i];
      final key = _keys.putIfAbsent(o, GlobalKey.new);
      final sel = o == widget.selected;
      items.add(
        TvFocusable(
          key: key,
          focusNode: _nodeOf(o),
          onActivate: () => widget.onSelected(o),
          onFocusChange: (f) => _onFocus(o, f),
          onKeyEvent: widget.onKeyEvent == null
              ? null
              : (n, e) => widget.onKeyEvent!(o, n, e),
          ensureVisibleAlignment: .5,
          builder: (context, focused) => Container(
            height: widget.height - 8,
            padding: EdgeInsets.symmetric(
              horizontal: widget.height < 64 ? 22 : 30,
            ),
            alignment: Alignment.center,
            decoration: sel && focusedInside && !focused
                ? BoxDecoration(
                    color: SbColors.selFill,
                    borderRadius: BorderRadius.circular(widget.height),
                    border: Border.all(color: SbColors.selRing, width: 1.5),
                  )
                : null,
            child: AnimatedDefaultTextStyle(
              duration: SbMotion.fast,
              // 和外层默认样式合并（字体族等），否则会丢掉主题字体
              style: DefaultTextStyle.of(context).style
                  .merge(SbText.label)
                  .copyWith(
                    fontSize: widget.fontSize,
                    color: _fg(focused, sel),
                  ),
              child: _label(o, _fg(focused, sel)),
            ),
          ),
        ),
      );
    }
    final lens = _lens;
    Widget row = Stack(
      key: _stackKey,
      children: [
        if (lens != null)
          AnimatedPositioned(
            duration: dur,
            curve: SbMotion.expoOut,
            left: lens.left,
            top: lens.top,
            width: lens.width,
            height: lens.height,
            child: AnimatedBuilder(
              animation: _wobble,
              builder: (context, child) {
                final (sx, sy) = _wobble.isAnimating
                    ? SbMotion.lensScale(_wobble.value, _stretch)
                    : (1.0, 1.0);
                return Transform(
                  alignment: Alignment.center,
                  transform: Matrix4.diagonal3Values(sx, sy, 1),
                  child: child,
                );
              },
              child: AnimatedContainer(
                duration: SbMotion.fast,
                decoration: BoxDecoration(
                  color: focusedInside
                      ? const Color(0xF5FFFFFF)
                      : const Color(0x38FFFFFF),
                  borderRadius: BorderRadius.circular(lens.height / 2),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x33000000),
                      offset: Offset(0, 8),
                      blurRadius: 18,
                    ),
                  ],
                ),
              ),
            ),
          ),
        Row(mainAxisSize: MainAxisSize.min, children: items),
      ],
    );
    if (widget.scrollable) {
      row = SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        child: row,
      );
    }
    return Glass(
      height: widget.height,
      radius: widget.height / 2,
      over: widget.over,
      padding: const EdgeInsets.all(4),
      // 用 v3 的方向策略：到边回弹、最上面一行按上键进导航
      child: FocusTraversalGroup(policy: SbTraversalPolicy(), child: row),
    );
  }
}

/// 设置行里的迷你分段（`.mini-seg`），只做显示。当前值变了（在浮层里选了
/// 别的档）时，新的那一项从 .7 倍弹回原大（原型 `scale: .7 → 1, back.out(2)`）。
class SbMiniSeg extends StatefulWidget {
  const SbMiniSeg({super.key, required this.options, required this.current});
  final List<String> options;
  final String current;

  @override
  State<SbMiniSeg> createState() => _SbMiniSegState();
}

class _SbMiniSegState extends State<SbMiniSeg>
    with SingleTickerProviderStateMixin {
  late final AnimationController _pop = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 250),
    value: 1,
  );
  @override
  void didUpdateWidget(SbMiniSeg old) {
    super.didUpdateWidget(old);
    if (old.current != widget.current && !context.sbReduceMotion) {
      _pop.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _pop.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final f = SbSwitchFocusScope.of(context);
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: f ? const Color(0x140D1016) : const Color(0x1AFFFFFF),
        borderRadius: BorderRadius.circular(22),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final o in widget.options) _item(o, f, o == widget.current),
        ],
      ),
    );
  }

  Widget _item(String o, bool f, bool on) {
    final Widget box = Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      decoration: BoxDecoration(
        color: on ? (f ? SbColors.ink : const Color(0xE6FFFFFF)) : null,
        borderRadius: BorderRadius.circular(18),
      ),
      child: Text(
        o,
        style: SbText.sub.copyWith(
          fontWeight: FontWeight.w600,
          color: on
              ? (f ? Colors.white : SbColors.ink)
              : (f ? SbColors.ink2 : SbColors.text2),
        ),
      ),
    );
    if (!on) return box;
    return AnimatedBuilder(
      animation: _pop,
      builder: (context, child) => Transform.scale(
        scale: .7 + .3 * SbMotion.backOut.transform(_pop.value),
        child: child,
      ),
      child: box,
    );
  }
}
