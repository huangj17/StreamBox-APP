import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../data/danmaku/danmaku_api.dart';
import '../../../data/local/danmaku_settings.dart';
import 'danmaku_controller.dart';

/// 画在画面上的弹幕。位置按片子时间算：暂停时停住，倍速时一起变快，拖动
/// 进度后从新位置重新开始。滚动弹幕匀速从右往左，按行避让；放不下的丢掉。
/// 顶部 / 底部弹幕居中停 4 秒。只在有弹幕、开着、正在播放时跑帧。
class DanmakuLayer extends StatefulWidget {
  const DanmakuLayer({
    super.key,
    required this.controller,
    required this.clock,
    this.hidden = false,
  });

  final DanmakuController controller;
  final DanmakuClock clock;

  /// 出错、播完等时候不画
  final bool hidden;

  @override
  State<DanmakuLayer> createState() => _DanmakuLayerState();
}

class _DanmakuLayerState extends State<DanmakuLayer>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker((_) => _frame());
  final _repaint = ValueNotifier(0);
  final _field = DanmakuField();
  Size _size = Size.zero;

  DanmakuSettings get _settings => widget.controller.settings;

  @override
  void initState() {
    super.initState();
    widget.controller.addListener(_sync);
    widget.clock.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(DanmakuLayer old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller.removeListener(_sync);
      widget.controller.addListener(_sync);
    }
    if (old.clock != widget.clock) {
      old.clock.removeListener(_sync);
      widget.clock.addListener(_sync);
    }
    _sync();
  }

  bool get _active => widget.controller.showing && !widget.hidden;

  void _sync() {
    if (!mounted) return;
    final run = _active && widget.clock.playing;
    if (run && !_ticker.isActive) {
      _ticker.start();
    } else if (!run && _ticker.isActive) {
      _ticker.stop();
    }
    // 暂停、拖动、改设置后也画一帧
    _frame();
  }

  void _frame() {
    if (!_active) {
      if (_field.isNotEmpty) {
        _field.clear();
        _repaint.value++;
      }
      return;
    }
    final s = _settings;
    _field.configure(
      comments: widget.controller.comments,
      // 1080 高的电视画布上 40；手机横屏画布矮，最小 24
      fontSize: (_size.height / 27).clamp(24.0, 40.0) * s.size,
      opacity: s.opacity,
      area: s.area,
      duration: s.duration,
    );
    _field.advance(widget.clock.seconds, _size);
    _repaint.value++;
  }

  @override
  void dispose() {
    widget.controller.removeListener(_sync);
    widget.clock.removeListener(_sync);
    _ticker.dispose();
    _field.clear();
    _repaint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: RepaintBoundary(
        child: LayoutBuilder(
          builder: (context, box) {
            if (box.biggest != _size) {
              _size = box.biggest;
              // 第一次排版、转屏：暂停时也要按新尺寸画一帧
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted) _frame();
              });
            }
            return CustomPaint(
              size: box.biggest,
              painter: _DanmakuPainter(_field, _repaint),
            );
          },
        ),
      ),
    );
  }
}

class _DanmakuPainter extends CustomPainter {
  _DanmakuPainter(this.field, Listenable repaint) : super(repaint: repaint);
  final DanmakuField field;

  @override
  void paint(Canvas canvas, Size size) => field.paint(canvas);

  @override
  bool shouldRepaint(_DanmakuPainter old) => old.field != field;
}

class _Item {
  _Item(this.comment, this.fill, this.stroke, this.lane, this.start);
  final DanmakuComment comment;
  final TextPainter fill, stroke;
  final int lane;

  /// 出现时的片子时间
  final double start;
  Offset offset = Offset.zero;

  /// 已经移走（行尾记录据此判断这一行空了）
  bool gone = false;

  double get width => fill.width;

  void dispose() {
    gone = true;
    fill.dispose();
    stroke.dispose();
  }
}

/// 弹幕的排布和绘制（和 widget 分开，方便单测）
@visibleForTesting
class DanmakuField {
  static const _fixedSeconds = 4.0;
  static const _gap = 24.0;

  List<DanmakuComment> _comments = const [];
  double _fontSize = 40, _opacity = 0.85, _area = 0.5, _duration = 8;
  int _cursor = 0;
  double? _last;
  final _items = <_Item>[];

  /// 每种位置每一行最后放进去的那条：滚动弹幕速度一样，只看它就知道这一行
  /// 能不能再放
  final _tails = <DanmakuMode, List<_Item?>>{};

  bool get isNotEmpty => _items.isNotEmpty;

  /// 当前画着的弹幕（测试用）
  List<String> get visibleTexts => [for (final i in _items) i.comment.text];

  void configure({
    required List<DanmakuComment> comments,
    required double fontSize,
    required double opacity,
    required double area,
    required double duration,
  }) {
    final changed =
        !identical(comments, _comments) ||
        fontSize != _fontSize ||
        opacity != _opacity ||
        area != _area ||
        duration != _duration;
    if (!changed) return;
    _comments = comments;
    _fontSize = fontSize;
    _opacity = opacity;
    _area = area;
    _duration = duration;
    // 字号、颜色都画在缓存的文字里：换了就从当前时间重新排
    clear();
  }

  void clear() {
    for (final i in _items) {
      i.dispose();
    }
    _items.clear();
    _tails.clear();
    _last = null;
  }

  double get _lineHeight => _fontSize * 1.4;

  /// 推进到片子时间 [t]：放出该出现的弹幕，移走走完的。
  void advance(double t, Size size) {
    if (size.isEmpty) return;
    final last = _last;
    // 拖动进度、换集：清掉重新开始，不把跳过的那段一下子全放出来
    if (last == null || t < last - 0.5 || t > last + 2) {
      clear();
      // 刚过去 1 秒内的也放出来（滚动的从它该在的位置开始）
      _cursor = _lowerBound(t - 1);
    }
    _last = t;
    final speed = size.width / _duration;
    _items.removeWhere((i) {
      final gone = switch (i.comment.mode) {
        DanmakuMode.scroll => t - i.start > (size.width + i.width) / speed,
        _ => t - i.start > _fixedSeconds,
      };
      if (gone) i.dispose();
      return gone;
    });

    final lanes = (size.height * _area / _lineHeight).floor().clamp(1, 60);
    var spawned = 0;
    while (_cursor < _comments.length && _comments[_cursor].time <= t) {
      final c = _comments[_cursor++];
      // 晚了 1 秒以上的不补；一帧最多放 30 条，其余丢掉
      if (t - c.time > 1 || spawned >= 30 || _items.length > 240) continue;
      if (_spawn(c, t, size, lanes, speed)) spawned++;
    }

    for (final i in _items) {
      final y = switch (i.comment.mode) {
        DanmakuMode.bottom => size.height - (i.lane + 1) * _lineHeight - 8,
        _ => i.lane * _lineHeight + 8,
      };
      final x = switch (i.comment.mode) {
        DanmakuMode.scroll => size.width - (t - i.start) * speed,
        _ => (size.width - i.width) / 2,
      };
      i.offset = Offset(x, y + (_lineHeight - i.fill.height) / 2);
    }
  }

  bool _spawn(DanmakuComment c, double t, Size size, int lanes, double speed) {
    final fill = _painter(c, stroke: false);
    // 滚动、顶部、底部各自排行，互不避让
    final tails = _tails.putIfAbsent(c.mode, () => <_Item?>[]);
    if (tails.length < lanes) tails.length = lanes;
    int? lane;
    for (var l = 0; l < lanes && lane == null; l++) {
      final tail = tails[l];
      final free =
          tail == null ||
          tail.gone ||
          // 滚动：这一行最后一条的尾巴已经完全进屏，留出间隔
          (c.mode == DanmakuMode.scroll &&
              (t - tail.start) * speed >= tail.width + _gap);
      if (free) lane = l;
    }
    // 底部弹幕不受显示区域限制，最多占下面三行
    if (lane == null || (c.mode == DanmakuMode.bottom && lane > 2)) {
      fill.dispose();
      return false;
    }
    final item = _Item(
      c,
      fill,
      _painter(c, stroke: true),
      lane,
      c.mode == DanmakuMode.scroll ? c.time : t,
    );
    _items.add(item);
    tails[lane] = item;
    return true;
  }

  TextPainter _painter(DanmakuComment c, {required bool stroke}) {
    final alpha = (_opacity * 255).round();
    final style = TextStyle(
      fontSize: _fontSize,
      fontWeight: FontWeight.w600,
      height: 1.15,
      foreground: stroke
          ? (Paint()
              ..style = PaintingStyle.stroke
              ..strokeWidth = _fontSize / 12
              ..strokeJoin = StrokeJoin.round
              ..color = Color.fromARGB((alpha * 0.8).round(), 0, 0, 0))
          : (Paint()..color = c.color.withAlpha(alpha)),
    );
    return TextPainter(
      text: TextSpan(text: c.text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
  }

  int _lowerBound(double t) {
    var lo = 0, hi = _comments.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (_comments[mid].time < t) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    return lo;
  }

  void paint(Canvas canvas) {
    for (final i in _items) {
      i.stroke.paint(canvas, i.offset);
      i.fill.paint(canvas, i.offset);
    }
  }
}
