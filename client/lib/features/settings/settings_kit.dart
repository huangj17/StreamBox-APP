import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';

/// 设置页（以及片源管理）共用的 v3 小部件：分区标题、分组、选择浮层、输入框。
///
/// 对应原型 `styles.css` 的 `.win-main h2 / .lead / .group-t / .group`。

/// 分区标题 + 说明（`.win-main h2` 40/700 + `.lead` 24）
class SetHeader extends StatelessWidget {
  const SetHeader({super.key, required this.title, this.lead, this.trailing});

  final String title;
  final String? lead;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(bottom: 32),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Expanded(child: Text(title, style: SbText.h1)),
            ?trailing,
          ],
        ),
        if (lead != null) ...[
          const SizedBox(height: 8),
          Text(lead!, style: SbText.body.copyWith(height: 1.5)),
        ],
      ],
    ),
  );
}

/// 分组标题（`.group-t`）：22 / 600，三级文字色。紧跟在 [SetHeader] 后面时
/// 传 [first]（CSS 外边距会合并，不再多留一段空白）。
class SetGroupTitle extends StatelessWidget {
  const SetGroupTitle(this.text, {super.key, this.first = false});

  final String text;
  final bool first;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(22, first ? 2 : 34, 22, 12),
    child: Text(text, style: SbText.sub.copyWith(fontWeight: FontWeight.w600)),
  );
}

/// 分组（`.group`）：r30 的淡底卡片，行间距 2。
class SetGroup extends StatelessWidget {
  const SetGroup({super.key, required this.children, this.padding});

  final List<Widget> children;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final list = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) list.add(const SizedBox(height: 2));
      list.add(children[i]);
    }
    return Container(
      padding: padding ?? const EdgeInsets.all(6),
      decoration: BoxDecoration(
        color: SbColors.faint,
        borderRadius: BorderRadius.circular(30),
        border: Border.all(color: const Color(0x14FFFFFF)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: list,
      ),
    );
  }
}

/// 设置行左侧的彩色图标块（`.src-ic` 52×52 r15）
class SetIcon extends StatelessWidget {
  const SetIcon({
    super.key,
    this.icon,
    this.letter,
    this.color = const Color(0x29FFFFFF),
    this.gradient,
    this.size = 52,
  });

  final IconData? icon;
  final String? letter;
  final Color color;
  final Gradient? gradient;
  final double size;

  @override
  Widget build(BuildContext context) => Container(
    width: size,
    height: size,
    alignment: Alignment.center,
    decoration: BoxDecoration(
      color: gradient == null ? color : null,
      gradient: gradient,
      borderRadius: BorderRadius.circular(size * .29),
    ),
    child: letter != null
        ? Text(
            letter!,
            style: SbText.label.copyWith(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: Colors.white,
            ),
          )
        : Icon(icon, size: size * .5, color: Colors.white),
  );
}

/// 浮层宽度：不超过画布宽度（手机竖屏画布只有 700 多）
double setSheetWidth(BuildContext context, double width) =>
    math.min(width, context.design.size.width - 48);

/// 多档设置的选择浮层（原型 `setC`）：从这一行「长」出来，选中后立即生效并关闭，
/// 焦点回到打开它的那一行。左右键留给「回到侧栏」，所以不用左右改值。
Future<void> showSetChoice<T>(
  BuildContext context, {
  required String title,
  String? lead,
  required List<T> options,
  required T selected,
  required String Function(T) labelOf,
  String? Function(T)? descOf,
  required ValueChanged<T> onSelected,
  String? debugPrefix,
}) {
  return showSbSheet<void>(
    context,
    width: setSheetWidth(context, 640),
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(title: title, lead: lead),
        SbOptionList(
          scroll: true,
          children: [
            for (final o in options)
              SbOptionRow(
                title: labelOf(o),
                subtitle: descOf?.call(o),
                selected: o == selected,
                autofocus: o == selected,
                debugLabel: debugPrefix == null
                    ? null
                    : '$debugPrefix${labelOf(o)}',
                onPressed: () {
                  onSelected(o);
                  Navigator.of(ctx).pop();
                },
              ),
          ],
        ),
      ],
    ),
  );
}

/// 确认浮层。画布够宽时直接用 [showSbConfirm]；手机竖屏画布比它窄，改用同样
/// 布局、宽度收窄的面板。
Future<bool> showSetConfirm(
  BuildContext context, {
  required String title,
  String? lead,
  required String confirmLabel,
  required String cancelLabel,
  bool destructive = false,
}) async {
  if (context.design.size.width >= 760 + 48) {
    return showSbConfirm(
      context,
      title: title,
      lead: lead,
      confirmLabel: confirmLabel,
      cancelLabel: cancelLabel,
      destructive: destructive,
    );
  }
  final ok = await showSbSheet<bool>(
    context,
    width: setSheetWidth(context, 760),
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(title: title, lead: lead),
        SbButton(
          label: cancelLabel,
          autofocus: true,
          expand: true,
          over: GlassOver.content,
          onPressed: () => Navigator.of(ctx).pop(false),
        ),
        const SizedBox(height: 16),
        SbButton(
          label: confirmLabel,
          primary: true,
          expand: true,
          over: GlassOver.content,
          icon: destructive ? Icons.delete_outline_rounded : null,
          onPressed: () => Navigator.of(ctx).pop(true),
        ),
      ],
    ),
  );
  return ok ?? false;
}

/// v3 输入框：深色玻璃底、r24、聚焦时 3px 白描边（和焦点白色一致）。
///
/// 退格键在这里直接删字：根部把退格当返回键处理，输入框里不能让它冒泡上去。
class SetTextField extends StatelessWidget {
  const SetTextField({
    super.key,
    required this.controller,
    required this.focusNode,
    this.hint,
    this.error,
    this.obscure = false,
    this.autofocus = false,
    this.keyboardType,
    this.textInputAction,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String? hint;
  final String? error;
  final bool obscure;
  final bool autofocus;
  final TextInputType? keyboardType;
  final TextInputAction? textInputAction;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  static KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.backspace) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent || event is KeyRepeatEvent) {
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx != null) {
        Actions.maybeInvoke(ctx, const DeleteCharacterIntent(forward: false));
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _keys,
          child: ListenableBuilder(
            listenable: focusNode,
            builder: (context, child) => AnimatedContainer(
              duration: SbMotion.fast,
              decoration: BoxDecoration(
                color: focusNode.hasFocus
                    ? const Color(0x24FFFFFF)
                    : const Color(0x14FFFFFF),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: focusNode.hasFocus
                      ? Colors.white
                      : error != null
                      ? SbColors.bad
                      : const Color(0x24FFFFFF),
                  width: focusNode.hasFocus ? 3 : 1.5,
                ),
              ),
              child: child,
            ),
            child: TextField(
              controller: controller,
              focusNode: focusNode,
              autofocus: autofocus,
              obscureText: obscure,
              keyboardType: keyboardType,
              textInputAction: textInputAction,
              autocorrect: false,
              enableSuggestions: false,
              cursorColor: Colors.white,
              style: SbText.label.copyWith(fontWeight: FontWeight.w500),
              decoration: InputDecoration(
                hintText: hint,
                hintStyle: SbText.label.copyWith(
                  fontWeight: FontWeight.w400,
                  color: SbColors.text3,
                ),
                filled: false,
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 26,
                  vertical: 22,
                ),
              ),
              onChanged: onChanged,
              onSubmitted: onSubmitted,
            ),
          ),
        ),
        if (error != null) ...[
          const SizedBox(height: 12),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Text(
              error!,
              style: SbText.sub.copyWith(color: SbColors.bad),
            ),
          ),
        ],
      ],
    );
  }
}

/// 按键帽（`.keycap`）：关于页的遥控器说明
class SetKeycap extends StatelessWidget {
  const SetKeycap(this.keyLabel, this.text, {super.key});

  final String keyLabel;
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    height: 52,
    padding: const EdgeInsets.symmetric(horizontal: 20),
    decoration: BoxDecoration(
      color: const Color(0x14FFFFFF),
      borderRadius: BorderRadius.circular(16),
      border: Border.all(color: const Color(0x1FFFFFFF)),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color: const Color(0x29FFFFFF),
            borderRadius: BorderRadius.circular(9),
          ),
          child: Text(
            keyLabel,
            style: SbText.sub.copyWith(
              color: SbColors.text,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(text, style: SbText.sub.copyWith(color: SbColors.text2)),
      ],
    ),
  );
}
