import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';

import 'appearance.dart';
import 'backdrop.dart';
import 'tokens.dart';

/// 玻璃身后是什么，决定各档位下怎么画。
enum GlassOver {
  /// 直接叠在舞台背景上（导航、页面面板、键盘、首页按钮）。流畅档从预模糊
  /// 位图里取自己身后那一块。
  backdrop,

  /// 叠在卡片、浮层、其他玻璃或页面内容上。流畅档改用更实的深色填充。
  content,

  /// 叠在视频上（播放控件）。任何档位都不模糊视频，用深色半透明填充。
  video,

  /// 嵌在另一块玻璃里面（频道栏里的分组分段等）。外框已经取过样、压过暗，
  /// 任何档位都不再取样、不加深色底，只画半透明渐变（原型 `bdbEligible`
  /// 排除嵌套玻璃）；否则流畅档会再铺一层预模糊图，比外框亮一截。
  glass,
}

/// 液态玻璃。
///
/// 玻璃感主要来自渐变填充、高光描边和镜面反光（几乎不花性能，三档都保留）；
/// 实时背景模糊只在完整 / 均衡档、且身后不是视频时使用。
///
/// [lit] 为亮色玻璃（聚焦）：亮白填充配深色字，这是十英尺下最清楚的焦点表达；
/// 切换时在 160ms 内过渡。
class Glass extends StatelessWidget {
  const Glass({
    super.key,
    this.child,
    this.radius = 36,
    this.dark = false,
    this.lit = false,
    this.fill,
    this.over = GlassOver.backdrop,
    this.padding,
    this.width,
    this.height,
    this.shadow = true,
    this.alignment,
  });

  final Widget? child;

  /// 圆角半径。胶囊传高度的一半；圆形传宽度的一半。
  final double radius;

  /// 深色玻璃（`.glass.dark`）：大面积面板在亮画面上也能读清文字。
  final bool dark;

  /// 亮色（聚焦）玻璃
  final bool lit;

  /// 覆盖材质的基础白色填充（主按钮用 .26）
  final double? fill;
  final GlassOver over;
  final EdgeInsetsGeometry? padding;
  final double? width;
  final double? height;
  final bool shadow;
  final AlignmentGeometry? alignment;

  @override
  Widget build(BuildContext context) {
    final look = SbAppearance.of(context);
    final tier = look.tier;
    final material = look.glass;
    final dur = look.reduceMotion ? Duration.zero : SbMotion.fast;
    final r = BorderRadius.circular(radius);

    Widget body = TweenAnimationBuilder<double>(
      tween: Tween(end: lit ? 1 : 0),
      duration: dur,
      curve: SbMotion.ease,
      builder: (context, t, inner) {
        final layers = <Widget>[];
        if (t < 1) {
          final sample = _sample(context, tier, material);
          if (sample != null) {
            layers.add(Positioned.fill(child: sample));
          }
        }
        layers.add(
          Positioned.fill(
            child: CustomPaint(
              painter: _GlassPainter(
                t: t,
                radius: radius,
                dark: dark,
                fill: fill ?? material.fill,
                darkAlpha: _darkAlpha(tier, material),
                tier: tier,
                over: over,
              ),
            ),
          ),
        );
        if (inner != null) layers.add(inner);
        return ClipRRect(
          borderRadius: r,
          child: Stack(children: layers),
        );
      },
      child: _content(),
    );

    if (shadow) {
      body = _GlassShadow(
        lit: lit,
        lite: tier == FxTier.lite,
        radius: r,
        duration: dur,
        child: body,
      );
    }
    if (width != null || height != null) {
      body = SizedBox(width: width, height: height, child: body);
    }
    return body;
  }

  Widget? _content() {
    if (child == null) return null;
    Widget c = child!;
    if (padding != null) c = Padding(padding: padding!, child: c);
    if (alignment != null) c = Align(alignment: alignment!, child: c);
    return c;
  }

  double _darkAlpha(FxTier tier, GlassMaterial m) {
    if (over == GlassOver.video && tier != FxTier.full) return .74;
    if (tier == FxTier.lite && over == GlassOver.content) return .8;
    return m.dark;
  }

  /// 玻璃身后的画面：实时模糊 / 预模糊位图 / 无
  Widget? _sample(BuildContext context, FxTier tier, GlassMaterial m) {
    if (over == GlassOver.video || over == GlassOver.glass) return null;
    if (tier == FxTier.lite) {
      if (over != GlassOver.backdrop) return null;
      final img = StageBlurScope.imageOf(context);
      if (img == null) return null;
      final view = View.of(context);
      return _BackdropCrop(
        image: img,
        screen: view.physicalSize / view.devicePixelRatio,
      );
    }
    final filter = ui.ImageFilter.compose(
      outer: ColorFilter.matrix(
        sbColorMatrix(saturate: m.sat, brightness: 1.04),
      ),
      inner: ui.ImageFilter.blur(
        sigmaX: m.blur,
        sigmaY: m.blur,
        tileMode: TileMode.clamp,
      ),
    );
    return BackdropFilter(filter: filter, child: const SizedBox.expand());
  }
}

class _GlassShadow extends StatelessWidget {
  const _GlassShadow({
    required this.lit,
    required this.lite,
    required this.radius,
    required this.duration,
    required this.child,
  });

  final bool lit;
  final bool lite;
  final BorderRadius radius;
  final Duration duration;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final shadows = lit
        ? const [
            BoxShadow(
              color: Color(0x99000000),
              offset: Offset(0, 22),
              blurRadius: 50,
              spreadRadius: -14,
            ),
            BoxShadow(color: Color(0x29FFFFFF), blurRadius: 46),
          ]
        : lite
        ? const [
            BoxShadow(
              color: Color(0x80000000),
              offset: Offset(0, 12),
              blurRadius: 26,
              spreadRadius: -12,
            ),
          ]
        : const [
            BoxShadow(
              color: Color(0x8C000000),
              offset: Offset(0, 24),
              blurRadius: 60,
              spreadRadius: -18,
            ),
            BoxShadow(
              color: Color(0x2E000000),
              offset: Offset(0, 2),
              blurRadius: 6,
            ),
          ];
    // 流畅档阴影不做动画。各档必须是同一种组件：换档时组件类型一变，
    // 玻璃里的整棵子树会被重建（焦点、滚动位置都会丢）
    return AnimatedContainer(
      duration: lite ? Duration.zero : duration,
      decoration: BoxDecoration(borderRadius: radius, boxShadow: shadows),
      child: child,
    );
  }
}

class _GlassPainter extends CustomPainter {
  _GlassPainter({
    required this.t,
    required this.radius,
    required this.dark,
    required this.fill,
    required this.darkAlpha,
    required this.tier,
    required this.over,
  });

  /// 0 = 普通玻璃，1 = 亮色（聚焦）玻璃
  final double t;
  final double radius;
  final bool dark;
  final double fill;
  final double darkAlpha;
  final FxTier tier;
  final GlassOver over;

  static Color _w(double a) => Color.fromRGBO(255, 255, 255, a.clamp(0.0, 1.0));

  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final rrect = RRect.fromRectAndRadius(rect, Radius.circular(radius));
    final lite = tier == FxTier.lite;
    final noBlur =
        over == GlassOver.video && tier != FxTier.full ||
        lite && over == GlassOver.content;

    // 1. 底色（深色玻璃 / 视频上 / 流畅档叠在内容上）
    final Color? base = dark
        ? Color.fromRGBO(12, 16, 24, darkAlpha)
        : over == GlassOver.video && tier != FxTier.full
        ? const Color.fromRGBO(14, 18, 26, .6)
        : lite && over == GlassOver.content
        ? const Color.fromRGBO(10, 13, 19, .66)
        : null;
    if (base != null && t < 1) {
      canvas.drawRRect(
        rrect,
        Paint()..color = base.withValues(alpha: base.a * (1 - t)),
      );
    }

    // 2. 白色渐变填充
    final List<Color> grad;
    final List<double> stops;
    if (dark) {
      grad = [_w(.12), _w(.04), _w(.02)];
      stops = const [0, .4, 1];
    } else if (noBlur && !(lite && over == GlassOver.content)) {
      grad = [_w(.16), _w(.06)];
      stops = const [0, 1];
    } else if (lite && over == GlassOver.content) {
      grad = [_w(.06), _w(.02)];
      stops = const [0, 1];
    } else {
      grad = [_w(fill + .06), _w(fill), _w(fill * .7)];
      stops = const [0, .46, 1];
    }
    final litGrad = [
      const Color.fromRGBO(255, 255, 255, .97),
      const Color.fromRGBO(244, 246, 250, .94),
      const Color.fromRGBO(236, 240, 246, .9),
    ];
    final colors = [
      for (var i = 0; i < grad.length; i++)
        Color.lerp(
          grad[i],
          litGrad[(i * 2) ~/ (grad.length - 1).clamp(1, 9)],
          t,
        )!,
    ];
    canvas.drawRRect(
      rrect,
      Paint()
        ..shader = LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: colors,
          stops: stops,
        ).createShader(rect),
    );

    // 3. 镜面反光（左上方的柔光）
    if (t < 1) {
      canvas.drawRRect(
        rrect,
        Paint()
          ..shader = RadialGradient(
            center: const Alignment(-.44, -1.2),
            radius: 1.1,
            colors: [_w(.18 * (1 - t)), _w(0)],
            stops: const [0, .52],
          ).createShader(rect),
      );
    }

    // 4. 高光描边：上亮下暗的折射环
    final rim = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5
      ..shader = LinearGradient(
        begin: const Alignment(-.34, -1),
        end: const Alignment(.34, 1),
        colors: [
          Color.lerp(_w(.75), _w(1), t)!,
          Color.lerp(_w(.16), _w(.7), t)!,
          Color.lerp(_w(.03), _w(.6), t)!,
          Color.lerp(_w(.14), _w(.6), t)!,
          Color.lerp(_w(.5), _w(.7), t)!,
        ],
        stops: const [0, .22, .5, .78, 1],
      ).createShader(rect);
    canvas.drawRRect(rrect.deflate(.75), rim);

    // 5. 顶部内高光（inset 0 1px 0 rgba(255,255,255,.42)）
    if (size.height > 20) {
      canvas.save();
      canvas.clipRRect(rrect);
      canvas.drawRRect(
        rrect.shift(const Offset(0, 1)),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1
          ..color = _w(.42 + .5 * t),
      );
      canvas.restore();
    }
  }

  @override
  bool shouldRepaint(_GlassPainter old) =>
      old.t != t ||
      old.radius != radius ||
      old.dark != dark ||
      old.fill != fill ||
      old.darkAlpha != darkAlpha ||
      old.tier != tier ||
      old.over != over;
}

/// 流畅档：在玻璃身后铺预模糊背景位图里对应的一块。绘制时按自己在屏幕上的
/// 位置取图，不需要每帧对齐。
class _BackdropCrop extends LeafRenderObjectWidget {
  const _BackdropCrop({required this.image, required this.screen});

  final ui.Image image;
  final Size screen;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBackdropCrop(image, screen);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBackdropCrop renderObject,
  ) {
    renderObject
      ..image = image
      ..screen = screen;
  }
}

class _RenderBackdropCrop extends RenderBox {
  _RenderBackdropCrop(this._image, this._screen);

  ui.Image _image;
  set image(ui.Image v) {
    if (identical(v, _image)) return;
    _image = v;
    markNeedsPaint();
  }

  Size _screen;
  set screen(Size v) {
    if (v == _screen) return;
    _screen = v;
    markNeedsPaint();
  }

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void paint(PaintingContext context, Offset offset) {
    if (_screen.isEmpty || size.isEmpty) return;
    final global = MatrixUtils.transformRect(
      getTransformTo(null),
      Offset.zero & size,
    );
    final sx = _image.width / _screen.width;
    final sy = _image.height / _screen.height;
    final src = Rect.fromLTRB(
      global.left * sx,
      global.top * sy,
      global.right * sx,
      global.bottom * sy,
    );
    context.canvas.drawImageRect(
      _image,
      src,
      offset & size,
      Paint()..filterQuality = FilterQuality.medium,
    );
  }
}
