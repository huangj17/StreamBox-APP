import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'native_subtitles.dart';

/// 把原生播放器解出的字幕画在画面上。
///
/// 放在和视频画面一样大的区域里（`AspectRatio` 里面），位置按 Media3 `SubtitleView`
/// 的规则换算：没写位置的文字在底部居中，ASS 等写了位置的照位置放，PGS 等图片字幕
/// 按比例放到原来的地方。白字黑边，字号默认是画面高度的 [defaultTextSize]。
class SubtitleCueView extends StatelessWidget {
  const SubtitleCueView({super.key, required this.cues});

  final ValueListenable<List<SubtitleCue>> cues;

  /// 和 Media3 `SubtitleView` 默认一致：画面高度的 5.33%
  static const defaultTextSize = 0.0533;

  /// 默认位置的字幕离底边的距离（画面高度的比例）
  static const bottomPadding = 0.08;

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ValueListenableBuilder<List<SubtitleCue>>(
        valueListenable: cues,
        builder: (context, list, _) {
          if (list.isEmpty) return const SizedBox.shrink();
          return LayoutBuilder(
            builder: (context, constraints) =>
                _layout(list, constraints.biggest),
          );
        },
      ),
    );
  }

  Widget _layout(List<SubtitleCue> list, Size area) {
    if (area.isEmpty || !area.isFinite) return const SizedBox.shrink();
    final children = <Widget>[];
    // 没写行位置的文字（SRT、WebVTT 默认）叠成一块放在底部，不互相盖住
    final bottom = <SubtitleCue>[];
    for (final cue in list) {
      if (cue.bitmap != null) {
        final placed = _bitmap(cue, area);
        if (placed != null) children.add(placed);
      } else if (cue.text != null) {
        if (cue.line == null) {
          bottom.add(cue);
        } else {
          children.add(_placed(cue, [cue], area));
        }
      }
    }
    if (bottom.isNotEmpty) children.add(_placed(bottom.first, bottom, area));
    return Stack(clipBehavior: Clip.none, children: children);
  }

  Widget _placed(SubtitleCue cue, List<SubtitleCue> block, Size area) {
    final fontSize = math.max(
      12.0,
      (cue.textSize ?? defaultTextSize) * area.height,
    );
    final lineHeight = fontSize * _lineHeight;
    final parentBottom = area.height * (1 - bottomPadding);

    final double y;
    final CueAnchor vAnchor;
    final line = cue.line;
    if (line == null) {
      y = parentBottom;
      vAnchor = CueAnchor.end;
    } else if (cue.lineType == CueLineType.number) {
      // 行号：0 是第一行，负数从底下数（-1 是最后一行）
      y = line >= 0 ? line * lineHeight : area.height + (line + 1) * lineHeight;
      vAnchor = line >= 0 ? CueAnchor.start : CueAnchor.end;
    } else {
      y = line * area.height;
      vAnchor = cue.lineAnchor ?? CueAnchor.start;
    }
    final x = (cue.position ?? 0.5) * area.width;
    // 和 Media3 一样：写了位置却没写锚点时按起点对齐；没写位置时水平居中
    final hAnchor =
        cue.positionAnchor ??
        (cue.position == null ? CueAnchor.middle : CueAnchor.start);
    final width = cue.size == null ? null : cue.size! * area.width;

    Widget text = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: switch (cue.align) {
        TextAlign.start || TextAlign.left => CrossAxisAlignment.start,
        TextAlign.end || TextAlign.right => CrossAxisAlignment.end,
        _ => CrossAxisAlignment.center,
      },
      children: [
        for (final c in block) _OutlinedCueText(cue: c, fontSize: fontSize),
      ],
    );
    if (width != null) text = SizedBox(width: width, child: text);

    return Positioned.fill(
      child: CustomSingleChildLayout(
        delegate: _AnchoredLayout(
          anchor: Offset(x, y),
          horizontal: hAnchor,
          vertical: vAnchor,
          maxWidth: width ?? area.width * 0.9,
        ),
        child: text,
      ),
    );
  }

  Widget? _bitmap(SubtitleCue cue, Size area) {
    final bytes = cue.bitmap!;
    if (cue.bitmapWidth <= 0 || cue.bitmapHeight <= 0) return null;
    // PGS 都写了宽度；没写时按 1080p 画面的像素估
    final width = (cue.size ?? cue.bitmapWidth / 1920) * area.width;
    final height = cue.height != null
        ? cue.height! * area.height
        : width * cue.bitmapHeight / cue.bitmapWidth;
    final anchorX = (cue.position ?? 0.5) * area.width;
    final anchorY = (cue.line ?? (1 - bottomPadding)) * area.height;
    final hAnchor =
        cue.positionAnchor ??
        (cue.position == null ? CueAnchor.middle : CueAnchor.start);
    final vAnchor =
        cue.lineAnchor ?? (cue.line == null ? CueAnchor.end : CueAnchor.start);
    final left = anchorX - width * _factor(hAnchor);
    final top = anchorY - height * _factor(vAnchor);
    return Positioned(
      key: const ValueKey('subtitle-bitmap'),
      left: left,
      top: top,
      width: width,
      height: height,
      child: Image.memory(
        bytes,
        fit: BoxFit.fill,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      ),
    );
  }
}

const _lineHeight = 1.25;

double _factor(CueAnchor anchor) => switch (anchor) {
  CueAnchor.start => 0,
  CueAnchor.middle => 0.5,
  CueAnchor.end => 1,
};

/// 让字幕块的锚点（起点 / 中间 / 终点）落在 [anchor] 上，超出画面时推回来。
class _AnchoredLayout extends SingleChildLayoutDelegate {
  _AnchoredLayout({
    required this.anchor,
    required this.horizontal,
    required this.vertical,
    required this.maxWidth,
  });

  final Offset anchor;
  final CueAnchor horizontal;
  final CueAnchor vertical;
  final double maxWidth;

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints constraints) =>
      BoxConstraints(
        maxWidth: math.min(maxWidth, constraints.maxWidth),
        maxHeight: constraints.maxHeight,
      );

  @override
  Offset getPositionForChild(Size size, Size childSize) {
    final dx = anchor.dx - childSize.width * _factor(horizontal);
    final dy = anchor.dy - childSize.height * _factor(vertical);
    return Offset(
      dx.clamp(0, math.max(0, size.width - childSize.width)).toDouble(),
      dy.clamp(0, math.max(0, size.height - childSize.height)).toDouble(),
    );
  }

  @override
  bool shouldRelayout(_AnchoredLayout old) =>
      old.anchor != anchor ||
      old.horizontal != horizontal ||
      old.vertical != vertical ||
      old.maxWidth != maxWidth;
}

/// 白字黑边：底下一层描边，上面一层填色。
class _OutlinedCueText extends StatelessWidget {
  const _OutlinedCueText({required this.cue, required this.fontSize});

  final SubtitleCue cue;
  final double fontSize;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(
      fontSize: fontSize,
      height: _lineHeight,
      fontWeight: FontWeight.w500,
      letterSpacing: 0,
    );
    final stroke = base.copyWith(
      foreground: Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = fontSize * 0.12
        ..strokeJoin = StrokeJoin.round
        ..color = const Color(0xFF000000),
      shadows: [
        Shadow(blurRadius: fontSize * 0.12, color: const Color(0x99000000)),
      ],
    );
    final fill = base.copyWith(color: const Color(0xFFFFFFFF));
    return Stack(
      children: [
        Text.rich(
          _spans(stroke, outline: true),
          textAlign: cue.align,
          softWrap: true,
        ),
        Text.rich(_spans(fill, outline: false), textAlign: cue.align),
      ],
    );
  }

  /// 按样式段把文字切开：段边界之间的每一截叠上覆盖它的全部样式。
  TextSpan _spans(TextStyle base, {required bool outline}) {
    final text = cue.text ?? '';
    if (cue.spans.isEmpty) return TextSpan(text: text, style: base);
    final cuts = <int>{
      0,
      text.length,
      for (final s in cue.spans) ...[
        s.start.clamp(0, text.length),
        s.end.clamp(0, text.length),
      ],
    }.toList()..sort();
    final children = <TextSpan>[];
    for (var i = 0; i + 1 < cuts.length; i++) {
      final a = cuts[i];
      final b = cuts[i + 1];
      if (a >= b) continue;
      var bold = false;
      var italic = false;
      final decorations = <TextDecoration>[];
      Color? color;
      for (final s in cue.spans) {
        if (s.start > a || s.end < b) continue;
        bold |= s.bold;
        italic |= s.italic;
        if (s.underline) decorations.add(TextDecoration.underline);
        if (s.strike) decorations.add(TextDecoration.lineThrough);
        color = s.color ?? color;
      }
      children.add(
        TextSpan(
          text: text.substring(a, b),
          style: TextStyle(
            fontWeight: bold ? FontWeight.w700 : null,
            fontStyle: italic ? FontStyle.italic : null,
            decoration: outline || decorations.isEmpty
                ? null
                : TextDecoration.combine(decorations),
            // 描边层只能用 foreground，不能再给颜色
            color: outline ? null : color,
          ),
        ),
      );
    }
    return TextSpan(style: base, children: children);
  }
}
