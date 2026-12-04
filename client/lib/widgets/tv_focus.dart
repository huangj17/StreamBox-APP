import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../ui/appearance.dart';
import '../ui/focus.dart';

/// 统一的 TV 焦点容器：
/// - 监听 Focus + Enter/Select/GameButtonA → onActivate（松手时生效）
/// - 焦点变化时 [ensureVisible]：在祖先 Scrollable 中滚动到中间
/// - 支持「长按 OK」触发 [onLongActivate]（默认 500ms）
/// - 菜单键 → [onMenu]，播放键 → [onPlay]（电脑上 M / P 由根部转发过来）
/// - 鼠标悬停即移动焦点（焦点跟着鼠标走）；到达边界时轻推回弹；按下时轻压
///
/// 包住 GestureDetector，鼠标点击 / 触摸仍走 [onActivate]，与 TV 行为统一。
class TvFocusable extends StatefulWidget {
  final Widget Function(BuildContext context, bool focused) builder;
  final VoidCallback? onActivate;
  final VoidCallback? onLongActivate;

  /// 菜单键（遥控器 ContextMenu；电脑 M）。不传则交给外层。
  final VoidCallback? onMenu;

  /// 播放键（遥控器 MediaPlayPause；电脑 P）。不传则交给外层。
  final VoidCallback? onPlay;
  final FocusNode? focusNode;
  final bool autofocus;
  final bool ensureVisibleOnFocus;
  final double ensureVisibleAlignment;
  final Duration longPressThreshold;
  final ValueChanged<bool>? onFocusChange;
  final String? debugLabel;

  /// 是否拦截 Enter/Select/GameA。设为 false 时仅接管视觉 + ensureVisible，
  /// 按键处理交给子内容（例如 Switch / DropdownButton 自身）。
  final bool handleActivation;

  /// 鼠标悬停时把焦点移过来（默认开启）
  final bool hoverFocus;

  /// 到达边界时的回弹、按下时的轻压（默认开启）
  final bool feedback;

  /// 额外的按键处理，在激活键之前调用
  final KeyEventResult Function(FocusNode node, KeyEvent event)? onKeyEvent;

  const TvFocusable({
    super.key,
    required this.builder,
    this.onActivate,
    this.onLongActivate,
    this.onMenu,
    this.onPlay,
    this.focusNode,
    this.autofocus = false,
    this.ensureVisibleOnFocus = true,
    this.ensureVisibleAlignment = 0.5,
    this.longPressThreshold = const Duration(milliseconds: 450),
    this.onFocusChange,
    this.debugLabel,
    this.handleActivation = true,
    this.hoverFocus = true,
    this.feedback = true,
    this.onKeyEvent,
  });

  @override
  State<TvFocusable> createState() => _TvFocusableState();
}

class _TvFocusableState extends State<TvFocusable>
    with TickerProviderStateMixin
    implements SbFocusTarget {
  late FocusNode _node;
  bool _ownsNode = false;
  bool _focused = false;
  Timer? _longPressTimer;
  bool _longTriggered = false;
  LogicalKeyboardKey? _activationKey;
  bool _pointerFocus = false;

  AnimationController? _fx;
  Animation<Offset>? _nudgeAnim;
  Animation<double>? _pressAnim;

  @override
  void initState() {
    super.initState();
    _node = widget.focusNode ?? FocusNode(debugLabel: widget.debugLabel);
    _ownsNode = widget.focusNode == null;
    // 上层结构变化时子树会重建：节点仍有焦点就保持点亮
    _focused = _node.hasFocus;
    _node.addListener(_handleNodeFocus);
    SbFocusRegistry.attach(_node, this);
  }

  @override
  void didUpdateWidget(covariant TvFocusable oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.handleActivation || widget.focusNode != oldWidget.focusNode) {
      _cancelActivation();
    }
    if (widget.focusNode != oldWidget.focusNode) {
      SbFocusRegistry.detach(_node, this);
      _node.removeListener(_handleNodeFocus);
      if (_ownsNode) _node.dispose();
      _node = widget.focusNode ?? FocusNode(debugLabel: widget.debugLabel);
      _ownsNode = widget.focusNode == null;
      _node.addListener(_handleNodeFocus);
      SbFocusRegistry.attach(_node, this);
    }
  }

  @override
  void dispose() {
    _longPressTimer?.cancel();
    _fx?.dispose();
    SbFocusRegistry.detach(_node, this);
    _node.removeListener(_handleNodeFocus);
    if (_ownsNode) _node.dispose();
    super.dispose();
  }

  void _handleNodeFocus() {
    if (_node.hasFocus == _focused) return;
    if (!_node.hasFocus) _cancelActivation();
    final pointer = _pointerFocus;
    _pointerFocus = false;
    setState(() => _focused = _node.hasFocus);
    widget.onFocusChange?.call(_node.hasFocus);
    // 鼠标带来的焦点不滚动列表：滚动交给滚轮
    if (_node.hasFocus && widget.ensureVisibleOnFocus && !pointer) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final box = context.findRenderObject();
        if (box == null || !box.attached) return;
        Scrollable.maybeOf(context)?.position.ensureVisible(
          box,
          alignment: widget.ensureVisibleAlignment,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        );
      });
    }
  }

  /// OK 键；播放器外空格也算（只认焦点就在自己身上的空格，输入框里的空格不算）
  bool _isActivationKey(LogicalKeyboardKey k) =>
      SbKeys.isOk(k) ||
      (k == LogicalKeyboardKey.space &&
          SbSpaceKey.isOk &&
          (_node.hasPrimaryFocus || _activationKey == k));

  void _cancelActivation() {
    _activationKey = null;
    _longPressTimer?.cancel();
    _longPressTimer = null;
    _longTriggered = false;
  }

  bool get _reduce => context.sbReduceMotion;

  AnimationController _ensureFx(Duration d) {
    final c = _fx ??= AnimationController(vsync: this);
    c.duration = d;
    return c;
  }

  @override
  void nudge(TraversalDirection direction) {
    if (!mounted || !widget.feedback || _reduce) return;
    final d = switch (direction) {
      TraversalDirection.left => const Offset(-14, 0),
      TraversalDirection.right => const Offset(14, 0),
      TraversalDirection.up => const Offset(0, -10),
      TraversalDirection.down => const Offset(0, 10),
    };
    final c = _ensureFx(const Duration(milliseconds: 260));
    setState(() {
      _pressAnim = null;
      _nudgeAnim = TweenSequence<Offset>([
        TweenSequenceItem(
          tween: Tween(
            begin: Offset.zero,
            end: d,
          ).chain(CurveTween(curve: Curves.easeOut)),
          weight: 30,
        ),
        TweenSequenceItem(
          tween: Tween(
            begin: d,
            end: Offset.zero,
          ).chain(CurveTween(curve: const Cubic(.3, 1.5, .5, 1))),
          weight: 70,
        ),
      ]).animate(c);
    });
    c.forward(from: 0);
  }

  void _press() {
    if (!mounted || !widget.feedback || _reduce) return;
    final c = _ensureFx(const Duration(milliseconds: 180));
    setState(() {
      _nudgeAnim = null;
      _pressAnim = TweenSequence<double>([
        TweenSequenceItem(
          tween: Tween(
            begin: 1.0,
            end: .93,
          ).chain(CurveTween(curve: Curves.easeOut)),
          weight: 35,
        ),
        TweenSequenceItem(
          tween: Tween(
            begin: .93,
            end: 1.0,
          ).chain(CurveTween(curve: const Cubic(.3, 1.4, .5, 1))),
          weight: 65,
        ),
      ]).animate(c);
    });
    c.forward(from: 0);
  }

  @override
  bool menu() {
    final cb = widget.onMenu;
    if (cb == null) return false;
    cb();
    return true;
  }

  @override
  bool play() {
    final cb = widget.onPlay;
    if (cb == null) return false;
    _press();
    cb();
    return true;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final extra = widget.onKeyEvent?.call(node, event);
    if (extra != null && extra != KeyEventResult.ignored) return extra;
    final key = event.logicalKey;
    if (event is KeyDownEvent) {
      if (SbKeys.isMenu(key) && widget.onMenu != null) {
        widget.onMenu!();
        return KeyEventResult.handled;
      }
      if (SbKeys.isPlayPause(key) && widget.onPlay != null) {
        play();
        return KeyEventResult.handled;
      }
    }
    if (!widget.handleActivation) return KeyEventResult.ignored;
    if (!_isActivationKey(key)) return KeyEventResult.ignored;
    if (event.synthesized) {
      _cancelActivation();
      return KeyEventResult.handled;
    }

    if (event is KeyDownEvent) {
      _cancelActivation();
      _activationKey = key;
      // 长按 OK：有专门的长按动作就执行它，否则打开快捷菜单
      final long = widget.onLongActivate ?? widget.onMenu;
      if (long != null) {
        _longPressTimer = Timer(widget.longPressThreshold, () {
          _longTriggered = true;
          long();
        });
      }
      return KeyEventResult.handled;
    }
    if (event is KeyUpEvent) {
      // 返回页面时可能只收到别处按下的确认键松开事件，不能据此激活。
      final activate = _activationKey == key && !_longTriggered;
      _cancelActivation();
      if (activate) {
        _press();
        widget.onActivate?.call();
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.handled;
  }

  void _handleTap() {
    _cancelActivation();
    _press();
    widget.onActivate?.call();
  }

  void _handleLongPress() {
    if (widget.onLongActivate != null) {
      widget.onLongActivate!();
    }
  }

  void _onHover(PointerEnterEvent e) {
    if (!widget.hoverFocus || e.kind != PointerDeviceKind.mouse) return;
    SbPointerFocus.enter(() {
      if (!mounted || _node.hasFocus || !_node.canRequestFocus) return;
      _focusByPointer();
    });
  }

  void _focusByPointer() {
    _pointerFocus = true;
    SbPointerFocus.mark();
    _node.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    Widget child = widget.builder(context, _focused);
    final fx = _fx;
    if (fx != null && (_nudgeAnim != null || _pressAnim != null)) {
      final nudge = _nudgeAnim;
      final press = _pressAnim;
      child = AnimatedBuilder(
        animation: fx,
        builder: (_, c) => nudge != null
            ? Transform.translate(offset: nudge.value, child: c)
            : Transform.scale(scale: press!.value, child: c),
        child: child,
      );
    }
    return Focus(
      focusNode: _node,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      child: MouseRegion(
        onEnter: _onHover,
        cursor: widget.onActivate != null
            ? SystemMouseCursors.click
            : MouseCursor.defer,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            if (!_node.hasFocus) _focusByPointer();
            _handleTap();
          },
          onLongPress: widget.onLongActivate != null || widget.onMenu != null
              ? () {
                  if (widget.onLongActivate != null) {
                    _handleLongPress();
                  } else {
                    widget.onMenu!();
                  }
                }
              : null,
          onSecondaryTap: widget.onMenu,
          child: child,
        ),
      ),
    );
  }
}
