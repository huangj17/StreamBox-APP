import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ui/appearance.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/tokens.dart';
import 'player_open_ring.dart' show playerClock;

/// 预览式快进松手后多久才真正跳转（期间再按继续累加）
const playerSeekCommitDelay = Duration(milliseconds: 650);

/// 遥控器按住左右键时第 [repeats] 步走多少秒：前 8 步 10 秒，到第 20 步
/// 30 秒，之后 60 秒
int playerSeekStep(int repeats) => repeats < 8
    ? 10
    : repeats < 20
    ? 30
    : 60;

/// 预览式跳转（私人、磁力播放器）：遥控器左右键 / 快进键、鼠标拖动只移动
/// 预览点，松手后才真正跳转一次，不让解码器边按边反复缓冲。
class PlayerSeekController extends ChangeNotifier {
  PlayerSeekController({
    required this.onCommit,
    this.commitDelay = playerSeekCommitDelay,
  });

  /// 真正跳转到这里
  final ValueChanged<Duration> onCommit;
  final Duration commitDelay;

  Duration? _preview;
  LogicalKeyboardKey? _key;
  bool _forward = true;
  int _repeats = 0;
  Timer? _commit;

  /// 预览点（没在预览时为 null）
  Duration? get preview => _preview;
  bool get active => _preview != null;

  /// [key] 是正在按住快进的那个键
  bool holds(LogicalKeyboardKey key) => _key == key;

  /// 按下 / 按住（[repeat]）[key]：预览点前进或后退一步，按住逐级加速。
  /// 时长未知时不能预览，返回 false。取消预览后，仍然按着的那个键的重复
  /// 事件不算，直到重新按下。
  bool step({
    required bool forward,
    required LogicalKeyboardKey key,
    required bool repeat,
    required Duration position,
    required Duration duration,
  }) {
    if (duration <= Duration.zero) return false;
    if (repeat && _key != key) return false;
    if (!repeat || forward != _forward) _repeats = 0;
    _key = key;
    _forward = forward;
    final step = playerSeekStep(_repeats++) * 1000;
    final from = (_preview ?? position).inMilliseconds;
    final last = math.max(0, duration.inMilliseconds - 1000);
    _commit?.cancel();
    _preview = Duration(
      milliseconds: (from + (forward ? step : -step)).clamp(0, last),
    );
    notifyListeners();
    return true;
  }

  /// [key] 松开：过 [commitDelay] 再跳转。不是按着的那个键返回 false。
  bool release(LogicalKeyboardKey key) {
    if (_key != key) return false;
    _key = null;
    _commit?.cancel();
    if (_preview != null) _commit = Timer(commitDelay, commit);
    return true;
  }

  /// 鼠标 / 触屏拖到 [target]（松手时 [commit]）
  void drag(Duration target) {
    _commit?.cancel();
    _key = null;
    _preview = target;
    notifyListeners();
  }

  /// 鼠标点哪跳哪
  void seekTo(Duration target) {
    _reset();
    notifyListeners();
    onCommit(target);
  }

  /// 立即跳到预览点
  void commit() {
    final target = _preview;
    _reset();
    notifyListeners();
    if (target != null) onCommit(target);
  }

  /// 放弃预览（返回键、离开进度条、换集……）
  void cancel() {
    if (_preview == null && _key == null) return;
    _reset();
    notifyListeners();
  }

  void _reset() {
    _commit?.cancel();
    _commit = null;
    _preview = null;
    _key = null;
    _repeats = 0;
  }

  @override
  void dispose() {
    _commit?.cancel();
    super.dispose();
  }
}

/// 私人、磁力播放器控件里的进度条。
///
/// - 鼠标：悬停时上方显示那一点的时间和前进 / 后退多少；点哪跳哪，拖动预览、
///   松手跳转。触屏同样可以点、拖。
/// - 遥控器：聚焦时左右预览（按住 10 → 30 → 60 秒加速），松手 0.65 秒后或按
///   OK 跳转，没有预览时 OK 播放 / 暂停；上下离开时取消预览。
class PlayerSeekBar extends StatefulWidget {
  const PlayerSeekBar({
    super.key,
    required this.controller,
    required this.position,
    required this.duration,
    this.buffered = 0,
    this.cachedRanges = const [],
    this.focusNode,
    this.onActivate,
    this.onInteract,
  });

  final PlayerSeekController controller;
  final Duration position;
  final Duration duration;

  /// 已经缓冲到哪里（0–1）
  final double buffered;

  /// 本机缓存的离散区间（按文件字节位置归一化），不参与时间预览和跳转。
  final List<(double, double)> cachedRanges;
  final FocusNode? focusNode;

  /// 聚焦时按 OK 且没有在预览：播放 / 暂停
  final VoidCallback? onActivate;

  /// 用户正在用进度条（悬停、拖动、按键）：推迟控件自动隐藏
  final VoidCallback? onInteract;

  /// 进度条的高度（轨道居中）
  static const height = 30.0;

  @override
  State<PlayerSeekBar> createState() => _PlayerSeekBarState();
}

class _PlayerSeekBarState extends State<PlayerSeekBar> {
  FocusNode? _own;
  FocusNode get _node =>
      widget.focusNode ?? (_own ??= FocusNode(debugLabel: 'playerSeekBar'));
  bool _focused = false;

  /// 鼠标悬停的位置（0–1）
  double? _hover;

  /// 正在用鼠标 / 手指拖
  bool _dragging = false;
  double _width = 0;
  final _link = LayerLink();
  final _portal = OverlayPortalController();

  PlayerSeekController get _c => widget.controller;
  bool get _known => widget.duration > Duration.zero;

  @override
  void initState() {
    super.initState();
    _c.addListener(_changed);
    _node.addListener(_onFocus);
    // 气泡画在浮层里（控件的玻璃会裁掉超出的部分），一直挂着，自己淡入淡出
    _portal.show();
  }

  @override
  void didUpdateWidget(PlayerSeekBar old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_changed);
      widget.controller.addListener(_changed);
    }
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _own)?.removeListener(_onFocus);
      _node.addListener(_onFocus);
    }
    if (!_known) _hover = null;
  }

  @override
  void dispose() {
    _c.removeListener(_changed);
    _node.removeListener(_onFocus);
    _own?.dispose();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _onFocus() {
    if (_focused == _node.hasFocus) return;
    setState(() => _focused = _node.hasFocus);
  }

  double _ratio(Duration d) => _known
      ? (d.inMilliseconds / widget.duration.inMilliseconds).clamp(0.0, 1.0)
      : 0.0;

  double _fractionAt(double dx) =>
      _width <= 0 ? 0.0 : (dx / _width).clamp(0.0, 1.0);

  Duration _timeAt(double fraction) => Duration(
    milliseconds: (fraction * widget.duration.inMilliseconds).round(),
  );

  Duration _at(double dx) => _timeAt(_fractionAt(dx));

  void _drag(double dx) {
    _dragging = true;
    _c.drag(_at(dx));
  }

  void _endDrag({required bool commit}) {
    _dragging = false;
    commit ? _c.commit() : _c.cancel();
    // 取消时控制器可能没有变化，也要重画（气泡不再紧跟指针）
    setState(() {});
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      return _c.release(key) ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    final repeat = event is KeyRepeatEvent;
    final dir = SbKeys.direction(key);
    if (dir == TraversalDirection.left || dir == TraversalDirection.right) {
      widget.onInteract?.call();
      _c.step(
        forward: dir == TraversalDirection.right,
        key: key,
        repeat: repeat,
        position: widget.position,
        duration: widget.duration,
      );
      return KeyEventResult.handled;
    }
    if (SbKeys.isOk(key)) {
      if (!repeat) {
        widget.onInteract?.call();
        _c.active ? _c.commit() : widget.onActivate?.call();
      }
      return KeyEventResult.handled;
    }
    // 上下离开进度条：取消预览，免得随后松开方向键时误跳
    if (dir != null) _c.cancel();
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final preview = _c.preview;
    final played = _ratio(widget.position);
    final shown = _ratio(preview ?? widget.position);
    final hover = preview == null ? _hover : null;
    final target = preview ?? _timeAt(hover ?? 0);
    final known = _known;
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (_) => _BubbleFollower(
        link: _link,
        width: _width,
        // 遥控器预览时气泡跟着预览点滑过去；鼠标悬停、拖动时紧跟指针
        animate: preview != null && !_dragging,
        fraction: hover ?? shown,
        visible: preview != null || hover != null,
        time: playerClock(target),
        delta: _delta(target - widget.position),
      ),
      child: Focus(
        focusNode: _node,
        onKeyEvent: _onKey,
        child: Semantics(
          slider: true,
          label: '播放进度',
          value: playerClock(preview ?? widget.position),
          child: MouseRegion(
            cursor: known ? SystemMouseCursors.click : MouseCursor.defer,
            onHover: known
                ? (e) {
                    widget.onInteract?.call();
                    setState(() => _hover = _fractionAt(e.localPosition.dx));
                  }
                : null,
            onExit: (_) {
              if (_hover != null) setState(() => _hover = null);
            },
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onTapUp: known
                  ? (d) {
                      widget.onInteract?.call();
                      _c.seekTo(_at(d.localPosition.dx));
                    }
                  : null,
              onHorizontalDragStart: known
                  ? (d) {
                      widget.onInteract?.call();
                      _drag(d.localPosition.dx);
                    }
                  : null,
              onHorizontalDragUpdate: known
                  ? (d) => _drag(d.localPosition.dx)
                  : null,
              onHorizontalDragEnd: known ? (_) => _endDrag(commit: true) : null,
              onHorizontalDragCancel: known
                  ? () => _endDrag(commit: false)
                  : null,
              child: LayoutBuilder(
                builder: (context, box) {
                  _width = box.maxWidth;
                  return CompositedTransformTarget(
                    link: _link,
                    child: PlayerSeekRail(
                      played: played,
                      buffered: widget.buffered.clamp(played, 1.0),
                      cachedRanges: widget.cachedRanges,
                      shown: shown,
                      focused: _focused || _hover != null,
                      previewing: preview != null,
                      hover: hover,
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }

  static String _delta(Duration d) =>
      d.isNegative ? '后退 ${playerClock(-d)}' : '前进 ${playerClock(d)}';
}

/// 浮层里跟着进度条的气泡：底边在进度条上方 [gap]，水平中心在 [fraction] 处
class _BubbleFollower extends StatefulWidget {
  const _BubbleFollower({
    required this.link,
    required this.width,
    required this.animate,
    required this.fraction,
    required this.visible,
    required this.time,
    required this.delta,
  });

  final LayerLink link;
  final double width;
  final bool animate;
  final double fraction;
  final bool visible;
  final String time;
  final String delta;

  static const gap = 14.0;

  @override
  State<_BubbleFollower> createState() => _BubbleFollowerState();
}

class _BubbleFollowerState extends State<_BubbleFollower> {
  /// 淡出结束后不再画（也不让测试找到旧的时间）
  late bool _gone = !widget.visible;

  /// 刚出现：直接出现在那里，不从上一次的位置滑过来
  bool _jump = true;

  @override
  void didUpdateWidget(_BubbleFollower old) {
    super.didUpdateWidget(old);
    _jump = !old.visible && widget.visible;
    if (widget.visible) _gone = false;
  }

  @override
  Widget build(BuildContext context) {
    final x = widget.width * widget.fraction;
    return Align(
      alignment: Alignment.topLeft,
      child: Offstage(
        offstage: _gone,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: x),
          duration: widget.animate && !_jump
              ? context.sbDur(const Duration(milliseconds: 300))
              : Duration.zero,
          curve: SbMotion.expoOut,
          builder: (context, dx, child) => CompositedTransformFollower(
            link: widget.link,
            showWhenUnlinked: false,
            targetAnchor: Alignment.topLeft,
            followerAnchor: Alignment.bottomCenter,
            offset: Offset(dx, -_BubbleFollower.gap),
            child: child,
          ),
          child: IgnorePointer(
            child: PlayerSeekBubble(
              visible: widget.visible,
              time: widget.time,
              delta: widget.delta,
              // 动画关掉时淡出在构建当中就结束了：等这一帧画完再收起
              onEnd: () => WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted && !widget.visible) setState(() => _gone = true);
              }),
            ),
          ),
        ),
      ),
    );
  }
}

/// 进度轨道：底 .18 白、已缓冲 .26 白、已播放纯白（带光晕）、预览段 .5 白、
/// 圆点；鼠标悬停处一道竖线
class PlayerSeekRail extends StatelessWidget {
  const PlayerSeekRail({
    super.key,
    required this.played,
    required this.buffered,
    required this.shown,
    required this.focused,
    required this.previewing,
    this.cachedRanges = const [],
    this.hover,
  });

  final double played;
  final double buffered;
  final double shown;
  final bool focused;
  final bool previewing;
  final List<(double, double)> cachedRanges;

  /// 鼠标悬停的位置（0–1）
  final double? hover;

  @override
  Widget build(BuildContext context) {
    final dur = context.sbDur(SbMotion.focus);
    final h = focused ? 12.0 : 8.0;
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final lo = math.min(played, shown);
        final hi = math.max(played, shown);
        return SizedBox(
          height: PlayerSeekBar.height,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.centerLeft,
            children: [
              AnimatedContainer(
                duration: dur,
                curve: SbMotion.spring,
                height: h,
                decoration: BoxDecoration(
                  color: const Color(0x2EFFFFFF),
                  borderRadius: BorderRadius.circular(h / 2),
                ),
                child: cachedRanges.isEmpty
                    ? null
                    : CustomPaint(
                        size: Size(w, h),
                        painter: _CachedSegments(cachedRanges),
                      ),
              ),
              AnimatedContainer(
                duration: dur,
                curve: SbMotion.spring,
                height: h,
                width: w * buffered,
                decoration: BoxDecoration(
                  color: const Color(0x42FFFFFF),
                  borderRadius: BorderRadius.circular(h / 2),
                ),
              ),
              AnimatedContainer(
                duration: dur,
                curve: SbMotion.spring,
                height: h,
                width: w * played,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(h / 2),
                  boxShadow: const [
                    BoxShadow(color: Color(0x66FFFFFF), blurRadius: 16),
                  ],
                ),
              ),
              if (previewing)
                Positioned(
                  left: w * lo,
                  width: w * (hi - lo),
                  child: AnimatedContainer(
                    duration: dur,
                    curve: SbMotion.spring,
                    height: h,
                    decoration: BoxDecoration(
                      color: const Color(0x80FFFFFF),
                      borderRadius: BorderRadius.circular(h / 2),
                    ),
                  ),
                ),
              if (hover case final at?)
                Positioned(
                  left: w * at - 1.5,
                  child: Container(
                    width: 3,
                    height: h + 12,
                    decoration: BoxDecoration(
                      color: const Color(0xE6FFFFFF),
                      borderRadius: BorderRadius.circular(1.5),
                    ),
                  ),
                ),
              Positioned(
                left: w * shown - 11,
                child: AnimatedScale(
                  scale: previewing
                      ? 1.3
                      : focused
                      ? 1
                      : 0,
                  duration: dur,
                  curve: SbMotion.spring,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Color(0x66000000),
                          offset: Offset(0, 2),
                          blurRadius: 10,
                        ),
                      ],
                    ),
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

/// 合并后的区间一次绘制，不为每个离散分片创建控件或动画。
class _CachedSegments extends CustomPainter {
  const _CachedSegments(this.ranges);
  final List<(double, double)> ranges;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0x88FFFFFF);
    canvas.save();
    canvas.clipRRect(
      RRect.fromRectAndRadius(
        Offset.zero & size,
        Radius.circular(size.height / 2),
      ),
    );
    for (final (start, end) in ranges) {
      canvas.drawRect(
        Rect.fromLTRB(start * size.width, 0, end * size.width, size.height),
        paint,
      );
    }
    canvas.restore();
  }

  @override
  bool shouldRepaint(_CachedSegments old) => old.ranges != ranges;
}

/// 预览气泡（`.bubble`）：目标时间和前进 / 后退多少。片源没有缩略图。
class PlayerSeekBubble extends StatelessWidget {
  const PlayerSeekBubble({
    super.key,
    required this.visible,
    required this.time,
    required this.delta,
    this.onEnd,
  });

  static const width = 240.0;

  final bool visible;
  final String time;
  final String delta;

  /// 淡入 / 淡出结束
  final VoidCallback? onEnd;

  @override
  Widget build(BuildContext context) {
    final dur = context.sbDur(const Duration(milliseconds: 320));
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: dur,
      onEnd: onEnd,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : const Offset(0, .15),
        duration: dur,
        curve: SbMotion.expoOut,
        child: AnimatedScale(
          scale: visible ? 1 : .8,
          alignment: Alignment.bottomCenter,
          duration: dur,
          curve: visible ? SbMotion.backOut : Curves.easeIn,
          child: Glass(
            width: width,
            radius: 28,
            over: GlassOver.video,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
            child: Center(
              heightFactor: 1,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    time,
                    maxLines: 1,
                    style: SbText.h3.copyWith(fontSize: 34),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    delta,
                    maxLines: 1,
                    style: SbText.sub.copyWith(
                      color: SbColors.text2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
