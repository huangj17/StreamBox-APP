import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ui/appearance.dart';
import '../../ui/backdrop.dart';
import '../../ui/controls.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/tokens.dart';

/// 这一帧结束后执行，并确保会有下一帧。
///
/// 下一帧再做（见 [sbAfterFrame]）
void liveAfterFrame(void Function(Duration) callback) => sbAfterFrame(callback);

/// 返回键（遥控器返回、Esc、手柄 B）
bool isLiveBackKey(LogicalKeyboardKey key) => SbKeys.isBack(key);

/// 台号位数：两位起，频道超过 99 个时按位数补零（001）
int liveNumberWidth(int stations) => math.max(2, '$stations'.length);

/// 台号文字（[station] 从 0 开始）
String liveNumber(int station, int width) =>
    '${station + 1}'.padLeft(width, '0');

/// 频道没有剧照：背景用颜色渐变，不去查封面；每个台一种颜色，换台时背景跟着变。
BackdropSpec liveBackdropFor(int station) =>
    BackdropSpec(title: '', seed: 'live-$station', lookup: false);

/// 直播标识胶囊（`.live-tag` / `.lv-now .tag`）：红点 + 文字
class LiveTag extends StatelessWidget {
  const LiveTag({
    super.key,
    required this.label,
    this.pulse = false,
    this.over = GlassOver.backdrop,
  });

  final String label;
  final bool pulse;
  final GlassOver over;

  @override
  Widget build(BuildContext context) => Glass(
    radius: 20,
    over: over,
    padding: const EdgeInsets.symmetric(horizontal: 16),
    // 高度给 Row：玻璃里的内容默认靠上
    child: SizedBox(
      height: 40,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          SbDot(tone: SbDotTone.live, pulse: pulse),
          const SizedBox(width: 10),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SbText.sub.copyWith(
                color: SbColors.text,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

/// 缓冲转圈（`.spin`）
class LiveSpinner extends StatelessWidget {
  const LiveSpinner({super.key, this.size = 36});
  final double size;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: size,
    height: size,
    child: const CircularProgressIndicator(
      strokeWidth: 4,
      color: Colors.white,
      backgroundColor: Color(0x38FFFFFF),
    ),
  );
}

/// 淡入淡出（可带一点位移）。隐藏后不再构建子树：子树里的焦点节点不会和
/// 别处重复挂载，隐藏期间也不能被方向键选中。
class LiveFade extends StatefulWidget {
  const LiveFade({
    super.key,
    required this.visible,
    required this.child,
    this.offset = Offset.zero,
    this.duration = const Duration(milliseconds: 260),
  });

  final bool visible;
  final Widget child;

  /// 隐藏时的位移（设计像素）
  final Offset offset;
  final Duration duration;

  @override
  State<LiveFade> createState() => _LiveFadeState();
}

class _LiveFadeState extends State<LiveFade>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: widget.duration,
    value: widget.visible ? 1 : 0,
  );

  @override
  void didUpdateWidget(LiveFade oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.visible == widget.visible) return;
    if (context.sbReduceMotion) {
      _c.value = widget.visible ? 1 : 0;
    } else if (widget.visible) {
      _c.forward();
    } else {
      _c.reverse();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) {
      final v = _c.value;
      if (v == 0 && !widget.visible) return const SizedBox.shrink();
      final t = SbMotion.expoOut.transform(v);
      return IgnorePointer(
        ignoring: !widget.visible,
        child: ExcludeFocus(
          excluding: !widget.visible,
          child: Opacity(
            opacity: v.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: widget.offset * (1 - t),
              child: child,
            ),
          ),
        ),
      );
    },
    child: widget.child,
  );
}

/// 数字键选台（原型 `chNum`）：按下的数字显示在右上角，1.5 秒内可以再按一位；
/// 按满位数稍停后、或按 OK，立即换台；返回键取消输入。
class LiveNumberInput extends ChangeNotifier {
  LiveNumberInput({required this.onCommit});

  /// 输入完成：台号（从 1 开始）
  final void Function(int number) onCommit;

  /// 台号位数（[liveNumberWidth]）
  int width = 2;
  String _buffer = '';
  Timer? _timer;

  String get buffer => _buffer;
  bool get active => _buffer.isNotEmpty;

  void type(int digit) {
    _buffer = '$_buffer$digit';
    if (_buffer.length > width) {
      _buffer = _buffer.substring(_buffer.length - width);
    }
    _timer?.cancel();
    _timer = Timer(
      Duration(milliseconds: _buffer.length >= width ? 450 : 1500),
      commit,
    );
    notifyListeners();
  }

  void commit() {
    if (_buffer.isEmpty) return;
    final number = int.parse(_buffer);
    _reset();
    onCommit(number);
  }

  void cancel() {
    if (_buffer.isEmpty) return;
    _reset();
  }

  void _reset() {
    _timer?.cancel();
    _timer = null;
    _buffer = '';
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// 右上角的台号输入（`.ch-num`）
class LiveNumberBadge extends StatelessWidget {
  const LiveNumberBadge({
    super.key,
    required this.input,
    required this.nameOf,
    this.over = GlassOver.backdrop,
  });

  final LiveNumberInput input;

  /// 台号（从 1 开始）对应的台名；没有这个台返回 null
  final String? Function(int number) nameOf;
  final GlassOver over;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: input,
    builder: (context, _) {
      final buffer = input.buffer;
      final name = buffer.isEmpty ? null : nameOf(int.parse(buffer));
      return LiveFade(
        visible: buffer.isNotEmpty,
        offset: const Offset(0, -12),
        duration: const Duration(milliseconds: 180),
        child: Glass(
          dark: true,
          radius: 34,
          over: over,
          padding: const EdgeInsets.fromLTRB(32, 20, 32, 22),
          child: ConstrainedBox(
            // 加上左右内边距最窄 240（`.ch-num`）
            constraints: const BoxConstraints(minWidth: 176),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  buffer.padRight(input.width, '–'),
                  style: const TextStyle(
                    fontSize: 92,
                    fontWeight: FontWeight.w800,
                    height: 1,
                    letterSpacing: 5.5,
                    color: SbColors.text,
                    fontFeatures: [FontFeature.tabularFigures()],
                  ),
                ),
                const SizedBox(height: 10),
                Text(
                  name ??
                      (buffer.length < input.width ? '再按一位，或按 OK' : '没有这个台'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.label.copyWith(color: SbColors.text2),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
