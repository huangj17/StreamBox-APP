import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../widgets/resolvable_cover.dart';
import '../widgets/tv_focus.dart';
import 'appearance.dart';
import 'focus.dart';
import 'glass.dart';
import 'launch.dart';
import 'tokens.dart';

/// 片子卡片（`.card`）：没有玻璃，内容本身。聚焦时上浮放大、4px 白描边 +
/// 一圈暗边（亮色海报上也能看清）、扫过一道光，片名出现在卡片下方。
///
/// - 竖版海报：[SbPosterCard.poster]（212×318）、片库网格 200×300、相似内容 150×225
/// - 横版继续观看：[SbPosterCard.wide]（420×236），底部玻璃标签显示进度
class SbPosterCard extends StatelessWidget {
  const SbPosterCard({
    super.key,
    required this.title,
    required this.imageUrl,
    this.image,
    this.subtitle,
    this.year,
    this.seed,
    this.width = SbSize.posterW,
    this.height = SbSize.posterH,
    this.wide = false,
    this.progress,
    this.progressLabel,
    this.badge,
    this.caption = false,
    this.showTitle = true,
    this.titleSize = 22,
    this.alignment = Alignment.center,
    this.onPressed,
    this.onLongPress,
    this.onMenu,
    this.onPlay,
    this.onFocusChange,
    this.onKeyEvent,
    this.focusNode,
    this.autofocus = false,
    this.debugLabel,
    this.ensureVisible = false,
    this.dimmed = false,
  });

  /// 竖版海报 212×318
  const SbPosterCard.poster({
    Key? key,
    required String title,
    required String? imageUrl,
    Widget? image,
    String? subtitle,
    String? year,
    String? badge,
    bool caption = false,
    VoidCallback? onPressed,
    VoidCallback? onMenu,
    VoidCallback? onPlay,
    ValueChanged<bool>? onFocusChange,
    KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent,
    FocusNode? focusNode,
    bool autofocus = false,
    String? debugLabel,
    double width = SbSize.posterW,
    double height = SbSize.posterH,
    double titleSize = 24,
    bool ensureVisible = false,
  }) : this(
         key: key,
         title: title,
         imageUrl: imageUrl,
         image: image,
         subtitle: subtitle,
         year: year,
         badge: badge,
         caption: caption,
         onPressed: onPressed,
         onMenu: onMenu,
         onPlay: onPlay,
         onFocusChange: onFocusChange,
         onKeyEvent: onKeyEvent,
         focusNode: focusNode,
         autofocus: autofocus,
         debugLabel: debugLabel,
         width: width,
         height: height,
         titleSize: titleSize,
         ensureVisible: ensureVisible,
       );

  /// 横版继续观看 420×236
  const SbPosterCard.wide({
    Key? key,
    required String title,
    required String? imageUrl,
    Widget? image,
    double? progress,
    String? progressLabel,
    String? year,
    VoidCallback? onPressed,
    VoidCallback? onMenu,
    VoidCallback? onPlay,
    ValueChanged<bool>? onFocusChange,
    KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent,
    FocusNode? focusNode,
    bool autofocus = false,
    String? debugLabel,
    bool caption = true,
    bool ensureVisible = false,
    bool dimmed = false,
  }) : this(
         key: key,
         title: title,
         imageUrl: imageUrl,
         image: image,
         year: year,
         wide: true,
         width: SbSize.wideW,
         height: SbSize.wideH,
         progress: progress,
         progressLabel: progressLabel,
         showTitle: false,
         caption: caption,
         onPressed: onPressed,
         onMenu: onMenu,
         onPlay: onPlay,
         onFocusChange: onFocusChange,
         onKeyEvent: onKeyEvent,
         focusNode: focusNode,
         autofocus: autofocus,
         debugLabel: debugLabel,
         ensureVisible: ensureVisible,
         dimmed: dimmed,
       );

  final String title;
  final String? imageUrl;

  /// 自带的图片（私人服务器的封面要用连接自己的凭据取图）。传了就不用
  /// [imageUrl]，也不会按片名去查第三方封面。
  final Widget? image;

  /// 海报片名下面的小字（「剧集  2026」）
  final String? subtitle;
  final String? year;

  /// 字母海报的颜色种子（默认用片名）
  final String? seed;
  final double width;
  final double height;
  final bool wide;

  /// 0–1，横版卡片的观看进度
  final double? progress;

  /// 横版卡片标签文字（「第 6 集  剩 21 分钟」）
  final String? progressLabel;

  /// 右上角徽标（「3 个站点」）
  final String? badge;

  /// 聚焦时在卡片下方显示片名
  final bool caption;

  /// 海报底部叠片名（真实海报上通常已有片名，但 CMS 海报质量参差，统一叠一层）
  final bool showTitle;
  final double titleSize;
  final Alignment alignment;
  final VoidCallback? onPressed;
  final VoidCallback? onLongPress;
  final VoidCallback? onMenu;
  final VoidCallback? onPlay;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;
  final FocusNode? focusNode;
  final bool autofocus;
  final String? debugLabel;

  /// 聚焦时是否让祖先 Scrollable 居中滚动（内容行自己管滚动时传 false）
  final bool ensureVisible;

  /// 片源已下架等：图片变暗
  final bool dimmed;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      autofocus: autofocus,
      debugLabel: debugLabel,
      ensureVisibleOnFocus: ensureVisible,
      onActivate: onPressed == null
          ? null
          : () {
              SbLaunch.remember(
                context,
                imageUrl: imageUrl,
                title: title,
                year: year,
              );
              onPressed!();
            },
      onLongActivate: onLongPress,
      onMenu: onMenu == null
          ? null
          : () {
              SbLaunch.remember(
                context,
                imageUrl: imageUrl,
                title: title,
                year: year,
              );
              onMenu!();
            },
      onPlay: onPlay == null
          ? null
          : () {
              SbLaunch.remember(
                context,
                imageUrl: imageUrl,
                title: title,
                year: year,
              );
              onPlay!();
            },
      onFocusChange: onFocusChange,
      onKeyEvent: onKeyEvent,
      builder: (context, focused) => RepaintBoundary(
        child: _CardBody(card: this, focused: focused),
      ),
    );
  }
}

class _CardBody extends StatefulWidget {
  const _CardBody({required this.card, required this.focused});
  final SbPosterCard card;
  final bool focused;

  @override
  State<_CardBody> createState() => _CardBodyState();
}

/// 卡片惯性：沿进入方向倾斜后回弹（420ms），高光从进入的一侧照过来
class _CardBodyState extends State<_CardBody>
    with SingleTickerProviderStateMixin {
  AnimationController? _tilt;
  TraversalDirection? _dir;

  @override
  void didUpdateWidget(_CardBody old) {
    super.didUpdateWidget(old);
    if (widget.focused && !old.focused) _arrive();
  }

  @override
  void initState() {
    super.initState();
    if (widget.focused) _arrive();
  }

  void _arrive() {
    final d = SbFocusMotion.recent;
    if (d == null) return;
    _dir = d;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || context.sbReduceMotion) return;
      (_tilt ??= AnimationController(
        vsync: this,
        duration: const Duration(milliseconds: 420),
      )).forward(from: 0);
    });
  }

  @override
  void dispose() {
    _tilt?.dispose();
    super.dispose();
  }

  /// 关键帧：0 → a，45% → -0.35a，75% → 0.1a，100% → 0
  static double _tiltAt(double t) {
    final e = const Cubic(.2, .8, .2, 1).transform(t);
    if (e < .45) return 1 - 1.35 * (e / .45);
    if (e < .75) return -.35 + .45 * ((e - .45) / .3);
    return .1 - .1 * ((e - .75) / .25);
  }

  Widget _withTilt(Widget child) {
    final c = _tilt;
    final d = _dir;
    if (c == null || d == null) return child;
    return AnimatedBuilder(
      animation: c,
      builder: (context, child) {
        if (!c.isAnimating) return child!;
        final k = _tiltAt(c.value);
        const deg = 3.14159265 / 180;
        final m = Matrix4.identity()..setEntry(3, 2, 1 / 900);
        switch (d) {
          case TraversalDirection.right:
            m.rotateY(-10 * deg * k);
          case TraversalDirection.left:
            m.rotateY(10 * deg * k);
          case TraversalDirection.down:
            m.rotateX(8 * deg * k);
          case TraversalDirection.up:
            m.rotateX(-8 * deg * k);
        }
        return Transform(
          alignment: Alignment.center,
          transform: m,
          child: child,
        );
      },
      child: child,
    );
  }

  Alignment get _glareAt => switch (_dir) {
    TraversalDirection.right => const Alignment(-.7, -.8),
    TraversalDirection.left => const Alignment(.7, -.8),
    TraversalDirection.down => const Alignment(0, -1),
    TraversalDirection.up => const Alignment(0, 1),
    null => const Alignment(0, -1),
  };

  @override
  Widget build(BuildContext context) {
    final focused = widget.focused;
    final look = SbAppearance.of(context);
    final lite = look.tier == FxTier.lite;
    final dur = context.sbDur(SbMotion.focus);
    final r = BorderRadius.circular(SbSize.cardRadius);
    final c = widget.card;

    final media = ClipRRect(
      borderRadius: r,
      child: Stack(
        fit: StackFit.expand,
        children: [
          const ColoredBox(color: Color(0x0FFFFFFF)),
          Opacity(
            opacity: c.dimmed ? .45 : 1,
            child:
                c.image ??
                ResolvableCover(
                  directUrl: c.imageUrl,
                  title: c.title,
                  year: c.year,
                  seed: c.seed ?? c.title,
                  fit: BoxFit.cover,
                  memCacheWidth: (c.width * 1.25).round(),
                ),
          ),
          if (c.showTitle && !c.wide)
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: _PosterTitle(
                title: c.title,
                subtitle: c.subtitle,
                size: c.titleSize,
              ),
            ),
          if (c.wide && (c.progressLabel != null || c.progress != null))
            Positioned(
              left: 14,
              right: 14,
              bottom: 14,
              child: _ProgressLabel(
                label: c.progressLabel,
                progress: c.progress,
              ),
            ),
          if (c.badge != null)
            Positioned(
              top: 12,
              right: 12,
              child: Glass(
                height: 32,
                radius: 16,
                dark: true,
                over: GlassOver.content,
                shadow: false,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: Center(
                  widthFactor: 1,
                  child: Text(
                    c.badge!,
                    style: SbText.tiny.copyWith(
                      fontSize: 20,
                      color: SbColors.text,
                    ),
                  ),
                ),
              ),
            ),
          // 静止状态的玻璃描边
          IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                borderRadius: r,
                border: Border.all(color: SbColors.hairline, width: 1.5),
              ),
            ),
          ),
          // 高光（从进入方向照过来）
          IgnorePointer(
            child: AnimatedOpacity(
              opacity: focused ? 1 : 0,
              duration: dur,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: RadialGradient(
                    center: _glareAt,
                    radius: .75,
                    colors: [
                      Color.fromRGBO(255, 255, 255, lite ? .10 : .16),
                      const Color(0x00FFFFFF),
                    ],
                  ),
                ),
              ),
            ),
          ),
          _Sheen(active: focused && !look.reduceMotion, lite: lite),
        ],
      ),
    );

    final shadows = focused
        ? (lite
              ? const [
                  BoxShadow(
                    color: Color(0xD9000000),
                    offset: Offset(0, 26),
                    blurRadius: 34,
                    spreadRadius: -18,
                  ),
                  // Flutter 后画的在上面：暗边先画，白描边最后画
                  BoxShadow(color: Color(0x61000000), spreadRadius: 7),
                  BoxShadow(color: Colors.white, spreadRadius: 4),
                ]
              : const [
                  BoxShadow(
                    color: Color(0xD9000000),
                    offset: Offset(0, 46),
                    blurRadius: 70,
                    spreadRadius: -22,
                  ),
                  BoxShadow(color: Color(0x29FFFFFF), blurRadius: 60),
                  BoxShadow(color: Color(0x61000000), spreadRadius: 7),
                  BoxShadow(color: Colors.white, spreadRadius: 4),
                ])
        : const [
            BoxShadow(
              color: Color(0xB3000000),
              offset: Offset(0, 14),
              blurRadius: 34,
              spreadRadius: -14,
            ),
          ];

    return SizedBox(
      width: c.width,
      height: c.height,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            // 位移和缩放用回弹曲线；阴影用普通缓动（回弹会让阴影插值越界）
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: focused ? 1 : 0),
              duration: dur,
              curve: SbMotion.spring,
              builder: (context, v, child) => Transform(
                alignment: Alignment.center,
                transform: Matrix4.translationValues(0, -6 * v, 0)
                  ..scaleByDouble(1 + .1 * v, 1 + .1 * v, 1, 1),
                child: child,
              ),
              // 流畅档阴影不做插值（README「界面效果分档」：小半径、不做动画），
              // 每帧重算模糊阴影在低端电视上很贵
              child: AnimatedContainer(
                duration: lite ? Duration.zero : dur,
                curve: SbMotion.ease,
                decoration: BoxDecoration(borderRadius: r, boxShadow: shadows),
                child: _withTilt(media),
              ),
            ),
          ),
          if (c.caption)
            Positioned(
              left: -20,
              right: -20,
              top: c.height + 26,
              child: AnimatedOpacity(
                opacity: focused ? 1 : 0,
                duration: dur,
                child: AnimatedSlide(
                  offset: focused ? Offset.zero : const Offset(0, -.2),
                  duration: dur,
                  curve: SbMotion.ease,
                  child: Text(
                    c.title,
                    textAlign: TextAlign.center,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SbText.label,
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _PosterTitle extends StatelessWidget {
  const _PosterTitle({required this.title, this.subtitle, required this.size});
  final String title;
  final String? subtitle;
  final double size;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [Color(0xB8000000), Color(0x00000000)],
        ),
      ),
      child: Padding(
        padding: EdgeInsets.fromLTRB(16, size * 2.6, 16, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              title,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: SbText.label.copyWith(
                fontSize: size,
                fontWeight: FontWeight.w800,
                height: 1.15,
                letterSpacing: -.2,
                shadows: const [
                  Shadow(color: Color(0x66000000), blurRadius: 10),
                ],
              ),
            ),
            if (subtitle != null && subtitle!.isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(
                subtitle!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.tiny.copyWith(color: const Color(0xB8FFFFFF)),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _ProgressLabel extends StatelessWidget {
  const _ProgressLabel({this.label, this.progress});
  final String? label;
  final double? progress;

  @override
  Widget build(BuildContext context) {
    return Glass(
      height: 44,
      radius: 22,
      over: GlassOver.content,
      shadow: false,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Row(
        children: [
          if (label != null)
            Flexible(
              flex: 3,
              child: Text(
                label!,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.label.copyWith(fontSize: 22),
              ),
            ),
          if (progress != null) ...[
            const SizedBox(width: 12),
            Expanded(
              flex: 2,
              child: SbProgressBar(value: progress!, height: 5),
            ),
          ],
        ],
      ),
    );
  }
}

/// 细进度条
class SbProgressBar extends StatelessWidget {
  const SbProgressBar({
    super.key,
    required this.value,
    this.height = 4,
    this.color = Colors.white,
    this.track = const Color(0x40FFFFFF),
  });

  final double value;
  final double height;
  final Color color;
  final Color track;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: BorderRadius.circular(height),
    child: SizedBox(
      height: height,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(color: track),
          FractionallySizedBox(
            alignment: Alignment.centerLeft,
            widthFactor: value.clamp(0, 1),
            child: ColoredBox(color: color),
          ),
        ],
      ),
    ),
  );
}

/// 带百分比的进度环，和 [SbStateView] 的图标圆一样大，可以直接换掉它。
class SbProgressRing extends StatelessWidget {
  const SbProgressRing({super.key, required this.value, this.size = 96});

  /// 0…1
  final double value;
  final double size;

  @override
  Widget build(BuildContext context) {
    final v = value.clamp(0.0, 1.0);
    return SizedBox.square(
      dimension: size,
      child: CustomPaint(
        painter: _RingPainter(v),
        child: Center(
          child: Text(
            '${(v * 100).round()}%',
            style: SbText.label.copyWith(fontSize: size * .25),
          ),
        ),
      ),
    );
  }
}

class _RingPainter extends CustomPainter {
  const _RingPainter(this.value);
  final double value;

  static const _stroke = 5.0;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    canvas.drawCircle(center, radius, Paint()..color = const Color(0x14FFFFFF));
    final ring = Rect.fromCircle(center: center, radius: radius - _stroke / 2);
    final line = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = _stroke
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      ring,
      0,
      2 * math.pi,
      false,
      line..color = const Color(0x24FFFFFF),
    );
    if (value > 0) {
      canvas.drawArc(
        ring,
        -math.pi / 2,
        2 * math.pi * value,
        false,
        line..color = Colors.white,
      );
    }
  }

  @override
  bool shouldRepaint(_RingPainter old) => old.value != value;
}

/// 聚焦时扫过的一道光（1.1 秒，只扫一次）。光带滑向左边缘时渐隐；扫到一半
/// 失去焦点，跟高光一起在 [SbMotion.focus] 内淡出，都不会突然消失。
class _Sheen extends StatefulWidget {
  const _Sheen({required this.active, required this.lite});
  final bool active;
  final bool lite;

  @override
  State<_Sheen> createState() => _SheenState();
}

class _SheenState extends State<_Sheen> with TickerProviderStateMixin {
  // 第一次聚焦才创建：一屏卡片很多，没聚焦过的不占控制器
  AnimationController? _sweep;
  AnimationController? _fade;
  Timer? _delay;

  @override
  void initState() {
    super.initState();
    if (widget.active) _start();
  }

  @override
  void didUpdateWidget(_Sheen old) {
    super.didUpdateWidget(old);
    if (widget.active && !old.active) {
      _start();
    } else if (!widget.active && old.active) {
      _delay?.cancel();
      final sweep = _sweep;
      if (sweep == null) return;
      // 还在扫就边走边淡出；没开始或已扫完时本来就看不见
      if (sweep.isAnimating) {
        _fade?.reverse();
      } else {
        sweep.value = 0;
      }
    }
  }

  void _start() {
    final sweep = _sweep ??= AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1100),
    );
    var fade = _fade;
    if (fade == null) {
      fade = _fade = AnimationController(
        vsync: this,
        duration: SbMotion.focus,
        value: 1,
      );
      fade.addStatusListener(_onFade);
    }
    sweep.value = 0;
    fade.value = 1;
    _delay?.cancel();
    _delay = Timer(const Duration(milliseconds: 80), () {
      if (mounted && widget.active) sweep.forward(from: 0);
    });
  }

  void _onFade(AnimationStatus status) {
    if (status == AnimationStatus.dismissed) _sweep?.value = 0;
  }

  @override
  void dispose() {
    _delay?.cancel();
    _sweep?.dispose();
    _fade?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final sweep = _sweep;
    final fade = _fade;
    if (sweep == null || fade == null) return const SizedBox.shrink();
    final peak = widget.lite ? .16 : .32;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: Listenable.merge([sweep, fade]),
        builder: (_, _) {
          final v = sweep.value;
          if (v == 0 || sweep.isCompleted || fade.value == 0) {
            return const SizedBox.shrink();
          }
          final t = SbMotion.ease.transform(v);
          // 光带从右侧扫到左侧，最后滑到左边缘
          final x = 1.5 - 2.6 * t;
          // 开头 4% 渐显免得右边缘突然冒出来；后一半时间光带停在左边缘渐隐
          final head = (v / .04).clamp(0.0, 1.0);
          final tail = ((1 - v) / .5).clamp(0.0, 1.0);
          final alpha = peak * head * tail * fade.value;
          return DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment(x - 1.2, -.4),
                end: Alignment(x + 1.2, .4),
                colors: [
                  const Color(0x00FFFFFF),
                  Color.fromRGBO(255, 255, 255, alpha),
                  const Color(0x00FFFFFF),
                ],
                stops: const [.36, .48, .6],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 骨架卡片（加载中）
class SbSkeletonCard extends StatefulWidget {
  const SbSkeletonCard({
    super.key,
    this.width = SbSize.gridPosterW,
    this.height = SbSize.gridPosterH,
    this.radius = SbSize.cardRadius,
  });

  final double width;
  final double height;

  /// 圆角（文字占位条用小圆角）
  final double radius;

  @override
  State<SbSkeletonCard> createState() => _SbSkeletonCardState();
}

class _SbSkeletonCardState extends State<SbSkeletonCard>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (context.sbReduceMotion) {
      _c.stop();
    } else if (!_c.isAnimating) {
      _c.repeat();
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.width,
      height: widget.height,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(widget.radius),
        child: AnimatedBuilder(
          animation: _c,
          builder: (_, _) {
            final x = 2 - 3 * _c.value;
            return DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment(x - 1, 0),
                  end: Alignment(x + 1, 0),
                  colors: const [
                    Color(0x0DFFFFFF),
                    Color(0x21FFFFFF),
                    Color(0x0DFFFFFF),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}
