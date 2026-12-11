import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../ui/appearance.dart';
import '../../ui/cards.dart';

/// 播放速度（私人播放器、磁力播放器共用）
const playerSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

/// 1.0×、1.25×
String playerSpeedLabel(double s) =>
    s == s.truncateToDouble() ? '${s.toStringAsFixed(1)}×' : '$s×';

/// 12:05、1:02:03
String playerClock(Duration d) {
  final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
  if (d.inHours == 0) return '${d.inMinutes}:$seconds';
  return '${d.inHours}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:$seconds';
}

/// 打开影片时代替图标圆的百分比进度环。每一步给一个上限（[ceiling]）和走到
/// 上限大概要多久（[duration]）：环在这一段的顶上等，进了下一步再接着走，
/// 只进不退。有真实进度（比如缓冲了多少）时把它折算成上限、给一个短时长。
/// 换集、重试时换一个 key，从 0 开始。
class PlayerOpenRing extends StatefulWidget {
  const PlayerOpenRing({
    super.key,
    required this.ceiling,
    required this.duration,
  });

  final double ceiling;
  final Duration duration;

  @override
  State<PlayerOpenRing> createState() => _PlayerOpenRingState();
}

class _PlayerOpenRingState extends State<PlayerOpenRing>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _walk();
  }

  @override
  void didUpdateWidget(PlayerOpenRing old) {
    super.didUpdateWidget(old);
    if (old.ceiling != widget.ceiling || old.duration != widget.duration) {
      _walk();
    }
  }

  void _walk() {
    final ceiling = widget.ceiling.clamp(0.0, 1.0);
    if (_c.value >= ceiling) return;
    unawaited(
      _c.animateTo(
        ceiling,
        duration: context.sbDur(widget.duration),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) => SbProgressRing(value: _c.value),
  );
}
