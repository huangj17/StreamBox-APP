import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';

import '../widgets/resolvable_cover.dart';
import 'appearance.dart';
import 'backdrop.dart' show sbColorMatrix;
import 'controls.dart';
import 'design_canvas.dart';
import 'focus.dart' show SbFrameSafeNotifier;
import 'glass.dart';
import 'launch.dart';
import 'tokens.dart';

/// 浮层种类：从触发按钮「长」出来的面板，或从右侧滑入的抽屉
enum SbLayerKind { sheet, drawer }

/// 浮层路由。浮层是一个栈：从浮层里再打开的浮层叠在上面，上级淡出但保留
/// 焦点位置，返回键只退一层（焦点回到打开它的那一行）。
class SbLayerRoute<T> extends PopupRoute<T> {
  SbLayerRoute({
    required this.kind,
    required this.builder,
    this.width = 820,
    this.fromRect,
    this.sub = false,
    super.settings,
  });

  final SbLayerKind kind;
  final WidgetBuilder builder;
  final double width;

  /// 触发按钮的全局矩形；面板从这里放大出来，关闭时收回去
  final Rect? fromRect;

  /// 是否叠在另一个浮层上（不再画遮罩）
  final bool sub;

  @override
  Color? get barrierColor => null;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => '关闭';

  @override
  Duration get transitionDuration =>
      Duration(milliseconds: kind == SbLayerKind.sheet ? 380 : 360);

  @override
  Duration get reverseTransitionDuration =>
      Duration(milliseconds: kind == SbLayerKind.sheet ? 300 : 260);

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) {
    return _LayerFrame(
      route: this,
      child: Builder(builder: builder),
    );
  }

  @override
  Widget buildModalBarrier() {
    if (sub) return const SizedBox.shrink();
    return _LayerDim(animation: animation!, onTap: () => navigator?.maybePop());
  }

  @override
  Widget buildTransitions(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    // 被二级浮层盖住时淡出
    return AnimatedBuilder(
      animation: secondaryAnimation,
      builder: (context, child) {
        final v = secondaryAnimation.value;
        if (v == 0) return child!;
        return Opacity(opacity: (1 - v * 1.6).clamp(0, 1), child: child);
      },
      child: child,
    );
  }
}

class _LayerDim extends StatelessWidget {
  const _LayerDim({required this.animation, required this.onTap});
  final Animation<double> animation;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final full = context.sbFx == FxTier.full;
    final curved = CurvedAnimation(parent: animation, curve: Curves.easeOut);
    return GestureDetector(
      onTap: onTap,
      behavior: HitTestBehavior.opaque,
      child: FadeTransition(
        opacity: curved,
        child: full
            ? ClipRect(
                child: BackdropFilter(
                  filter: ui.ImageFilter.compose(
                    outer: ColorFilter.matrix(sbColorMatrix(saturate: 1.2)),
                    inner: ui.ImageFilter.blur(sigmaX: 7, sigmaY: 7),
                  ),
                  child: const ColoredBox(color: Color(0x59000000)),
                ),
              )
            : const ColoredBox(color: Color(0x9E04060A)),
      ),
    );
  }
}

class _LayerFrame extends StatelessWidget {
  const _LayerFrame({required this.route, required this.child});
  final SbLayerRoute route;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = context.sbReduceMotion;
    final anim = route.animation!;
    if (route.kind == SbLayerKind.drawer) {
      return Stack(
        children: [
          Positioned(
            top: 60,
            right: 96,
            bottom: 60,
            width: 560,
            child: AnimatedBuilder(
              animation: anim,
              builder: (context, child) {
                final forward = anim.status != AnimationStatus.reverse;
                final t = (forward ? SbMotion.expoOut : SbMotion.expoIn)
                    .transform(anim.value);
                return Transform.translate(
                  offset: Offset(reduce ? 0 : 640 * (1 - t), 0),
                  child: Opacity(
                    opacity: reduce ? anim.value : 1,
                    child: child,
                  ),
                );
              },
              child: Glass(
                radius: 44,
                dark: true,
                over: GlassOver.content,
                padding: const EdgeInsets.fromLTRB(30, 40, 30, 40),
                child: Material(type: MaterialType.transparency, child: child),
              ),
            ),
          ),
        ],
      );
    }

    // 面板：居中，从触发按钮放大出来
    return CustomSingleChildLayout(
      delegate: _SheetLayout(width: route.width),
      child: AnimatedBuilder(
        animation: anim,
        builder: (context, child) {
          final v = anim.value;
          final forward = anim.status != AnimationStatus.reverse;
          if (reduce) return Opacity(opacity: v.clamp(0, 1), child: child);
          final from = route.sub ? null : route.fromRect;
          if (from != null && !from.isEmpty) {
            final t = (forward ? SbMotion.expoOut : SbMotion.expoInOut)
                .transform(v);
            return Opacity(
              opacity: forward ? 1 : (v * 2).clamp(0, 1),
              child: _GrowFrom(from: from, t: t, child: child),
            );
          }
          final t = SbMotion.expoOut.transform(v);
          return Opacity(
            opacity: v.clamp(0, 1),
            child: Transform.translate(
              offset: Offset(0, forward ? 60 * (1 - t) : 0),
              child: Transform.scale(
                scale: forward ? .94 + .06 * t : .95 + .05 * v,
                child: child,
              ),
            ),
          );
        },
        child: Glass(
          width: route.width,
          radius: 48,
          dark: true,
          over: GlassOver.content,
          padding: const EdgeInsets.fromLTRB(40, 44, 40, 36),
          child: _LayerContentFade(
            animation: anim,
            enabled: !reduce && !route.sub && route.fromRect != null,
            child: Material(type: MaterialType.transparency, child: child),
          ),
        ),
      ),
    );
  }
}

/// 面板内容：从按钮放大时稍晚淡入，收回时先淡出（避免文字被压扁）
class _LayerContentFade extends StatelessWidget {
  const _LayerContentFade({
    required this.animation,
    required this.enabled,
    required this.child,
  });
  final Animation<double> animation;
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!enabled) return child;
    return AnimatedBuilder(
      animation: animation,
      builder: (context, child) {
        final v = animation.value;
        final o = animation.status == AnimationStatus.reverse
            ? ((v - .6) / .4).clamp(0.0, 1.0)
            : ((v - .2) / .5).clamp(0.0, 1.0);
        return Opacity(opacity: o, child: child);
      },
      child: child,
    );
  }
}

/// 把子组件从全局矩形 [from] 变换到它自己的位置（t=0 在 from，t=1 在原位）
class _GrowFrom extends SingleChildRenderObjectWidget {
  const _GrowFrom({required this.from, required this.t, super.child});
  final Rect from;
  final double t;

  @override
  _RenderGrowFrom createRenderObject(BuildContext context) =>
      _RenderGrowFrom(from, t);

  @override
  void updateRenderObject(BuildContext context, _RenderGrowFrom r) {
    r
      ..from = from
      ..t = t;
  }
}

class _RenderGrowFrom extends RenderProxyBox {
  _RenderGrowFrom(this._from, this._t);

  Rect _from;
  set from(Rect v) {
    if (v == _from) return;
    _from = v;
    markNeedsPaint();
  }

  double _t;
  set t(double v) {
    if (v == _t) return;
    _t = v;
    markNeedsPaint();
  }

  Matrix4? _matrix() {
    if (_t >= 1 || !hasSize || size.isEmpty) return null;
    final toGlobal = getTransformTo(null);
    final inv = Matrix4.tryInvert(toGlobal);
    if (inv == null) return null;
    final a = MatrixUtils.transformPoint(inv, _from.topLeft);
    final b = MatrixUtils.transformPoint(inv, _from.bottomRight);
    final local = Rect.fromPoints(a, b);
    final r = Rect.lerp(local, Offset.zero & size, _t)!;
    return Matrix4.translationValues(r.left, r.top, 0)
      ..scaleByDouble(r.width / size.width, r.height / size.height, 1, 1);
  }

  @override
  void paint(PaintingContext context, Offset offset) {
    final m = _matrix();
    if (m == null) {
      super.paint(context, offset);
      return;
    }
    layer = context.pushTransform(
      needsCompositing,
      offset,
      m,
      super.paint,
      oldLayer: layer is TransformLayer ? layer as TransformLayer : null,
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    final m = _matrix();
    if (m != null) transform.multiply(m);
  }
}

class _SheetLayout extends SingleChildLayoutDelegate {
  _SheetLayout({required this.width});
  final double width;

  /// 手机画布只有 700 左右宽：面板收窄到左右各留 32
  double _w(BoxConstraints c) =>
      math.min(width, math.max(0.0, c.maxWidth - 64));

  @override
  BoxConstraints getConstraintsForChild(BoxConstraints c) => BoxConstraints(
    minWidth: _w(c),
    maxWidth: _w(c),
    maxHeight: c.maxHeight - 120,
  );

  @override
  Offset getPositionForChild(Size size, Size child) {
    final y = ((size.height - child.height) / 2).clamp(60.0, double.infinity);
    return Offset((size.width - child.width) / 2, y);
  }

  @override
  bool shouldRelayout(_SheetLayout old) => old.width != width;
}

/// 打开面板。[from] 是触发它的控件的 context（面板从它放大出来）。
Future<T?> showSbSheet<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  BuildContext? from,
  double width = 820,
}) {
  final nav = Navigator.of(context, rootNavigator: true);
  SbLaunch.instance.clear();
  return nav.push<T>(
    SbLayerRoute<T>(
      kind: SbLayerKind.sheet,
      builder: builder,
      width: width,
      fromRect: _rectOf(from ?? _focusedContext()),
      sub: _topIsLayer(nav),
    ),
  );
}

/// 打开右侧抽屉（播放器里的选集、清晰度、倍速等）
Future<T?> showSbDrawer<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  final nav = Navigator.of(context, rootNavigator: true);
  SbLaunch.instance.clear();
  return nav.push<T>(
    SbLayerRoute<T>(
      kind: SbLayerKind.drawer,
      builder: builder,
      sub: _topIsLayer(nav),
    ),
  );
}

/// 关闭整个浮层栈（选中某一项后）
void closeSbLayers(BuildContext context) {
  Navigator.of(
    context,
    rootNavigator: true,
  ).popUntil((r) => r is! SbLayerRoute);
}

/// [context] 是否在浮层里（焦点在浮层上时菜单键、播放键都不处理，原型
/// `remoteOf` 里 `M.open` 时直接吞掉）
bool sbInLayer(BuildContext context) => ModalRoute.of(context) is SbLayerRoute;

bool _topIsLayer(NavigatorState nav) {
  var top = false;
  nav.popUntil((r) {
    top = r is SbLayerRoute;
    return true;
  });
  return top;
}

BuildContext? _focusedContext() => FocusManager.instance.primaryFocus?.context;

Rect? _rectOf(BuildContext? context) {
  if (context == null || !context.mounted) return null;
  final box = context.findRenderObject();
  if (box is! RenderBox || !box.attached || !box.hasSize) return null;
  return Rect.fromPoints(
    box.localToGlobal(Offset.zero),
    box.localToGlobal(box.size.bottomRight(Offset.zero)),
  );
}

/// 面板标题 + 说明
class SbSheetHeader extends StatelessWidget {
  const SbSheetHeader({
    super.key,
    required this.title,
    this.lead,
    this.trailing,
  });
  final String title;
  final String? lead;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: lead == null ? 22 : 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(child: Text(title, style: SbText.h2)),
              ?trailing,
            ],
          ),
          if (lead != null)
            Padding(
              padding: const EdgeInsets.only(top: 10, bottom: 26),
              child: Text(lead!, style: SbText.body.copyWith(height: 1.5)),
            ),
        ],
      ),
    );
  }
}

/// 抽屉标题（「选集  共 36 集」）
class SbDrawerHeader extends StatelessWidget {
  const SbDrawerHeader({super.key, required this.title, this.note});
  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 0, 8, 22),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Flexible(
          child: Text(
            title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.h2.copyWith(fontSize: 32),
          ),
        ),
        if (note != null) ...[
          const SizedBox(width: 14),
          Text(
            note!,
            maxLines: 1,
            style: SbText.sub.copyWith(fontWeight: FontWeight.w500),
          ),
        ],
      ],
    ),
  );
}

/// 选项列表（`.opt-list`，行间距 8）
class SbOptionList extends StatelessWidget {
  const SbOptionList({super.key, required this.children, this.scroll = false});
  final List<Widget> children;
  final bool scroll;

  @override
  Widget build(BuildContext context) {
    final list = <Widget>[];
    for (var i = 0; i < children.length; i++) {
      if (i > 0) list.add(const SizedBox(height: 8));
      list.add(children[i]);
    }
    final col = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: list,
    );
    if (!scroll) return col;
    // 原型 `.drawer .opt-list { overflow: hidden }`：滚出去的行不能画到标题上；
    // 只裁上下，聚焦行左右放大 1.025 不被切掉
    return Flexible(
      child: ClipRect(
        clipper: const _VerticalClip(),
        child: SingleChildScrollView(
          clipBehavior: Clip.none,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: col,
        ),
      ),
    );
  }
}

class _VerticalClip extends CustomClipper<Rect> {
  const _VerticalClip();

  @override
  Rect getClip(Size size) =>
      Rect.fromLTRB(-40, 0, size.width + 40, size.height);

  @override
  bool shouldReclip(_VerticalClip oldClipper) => false;
}

/// 一项菜单
class SbMenuItem {
  const SbMenuItem({
    required this.icon,
    required this.title,
    this.subtitle,
    required this.onSelected,
    this.filled = false,
    this.debugLabel,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final bool filled;
  final String? debugLabel;

  /// 选中后调用（浮层已关闭）
  final VoidCallback onSelected;
}

/// 快捷菜单：长按 OK 或菜单键打开。顶部是片子的小海报和信息。
Future<void> showSbQuickMenu(
  BuildContext context, {
  required String title,
  String? meta,
  String? imageUrl,
  String? year,
  required List<SbMenuItem> items,
  BuildContext? from,

  /// 自带的小海报（私人服务器）：传了就不用 [imageUrl]，也不按片名查封面
  Widget? image,
}) {
  return showSbSheet<void>(
    context,
    from: from,
    width: 640,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 26),
          child: Row(
            children: [
              Container(
                width: 96,
                height: 144,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: const [
                    BoxShadow(
                      color: Color(0x99000000),
                      offset: Offset(0, 14),
                      blurRadius: 30,
                      spreadRadius: -10,
                    ),
                  ],
                ),
                clipBehavior: Clip.antiAlias,
                child:
                    image ??
                    ResolvableCover(
                      directUrl: imageUrl,
                      title: title,
                      year: year,
                      seed: title,
                      memCacheWidth: 160,
                    ),
              ),
              const SizedBox(width: 24),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.h2,
                    ),
                    if (meta != null && meta.isNotEmpty)
                      Padding(
                        padding: const EdgeInsets.only(top: 10),
                        child: Text(
                          meta,
                          style: SbText.body.copyWith(height: 1.5),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
        SbOptionList(
          children: [
            for (var i = 0; i < items.length; i++)
              SbOptionRow(
                autofocus: i == 0,
                icon: items[i].icon,
                iconFilled: items[i].filled,
                title: items[i].title,
                subtitle: items[i].subtitle,
                debugLabel: items[i].debugLabel,
                onPressed: () {
                  closeSbLayers(ctx);
                  items[i].onSelected();
                },
              ),
          ],
        ),
      ],
    ),
  );
}

/// 确认面板（删除、退出等）。返回 true 表示确认。
Future<bool> showSbConfirm(
  BuildContext context, {
  required String title,
  String? lead,
  String confirmLabel = '确定',
  String cancelLabel = '取消',
  bool destructive = false,
  BuildContext? from,
}) async {
  final ok = await showSbSheet<bool>(
    context,
    from: from,
    width: 760,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(title: title, lead: lead),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            Flexible(
              child: SbButton(
                label: cancelLabel,
                autofocus: true,
                debugLabel: 'confirm-cancel',
                onPressed: () => Navigator.of(ctx).pop(false),
              ),
            ),
            const SizedBox(width: 20),
            Flexible(
              child: SbButton(
                label: confirmLabel,
                primary: true,
                debugLabel: 'confirm-ok',
                icon: destructive ? Icons.delete_outline_rounded : null,
                onPressed: () => Navigator.of(ctx).pop(true),
              ),
            ),
          ],
        ),
      ],
    ),
  );
  return ok ?? false;
}

// ─────────────────────────── Toast ───────────────────────────

/// Toast 的语气：决定左侧圆形图标的底色
enum SbTone { neutral, ok, warn, bad }

/// Toast：小水滴从顶部落下、展开成胶囊，2.2 秒后收回。
///
/// 有导航的页面放在右上角（不和导航抢位置），详情页和播放器放在顶部正中。
class SbToast {
  SbToast._();

  static final ValueNotifier<SbToastData?> current = ValueNotifier(null);

  /// 当前页面是否显示导航（由外壳维护）
  static final ValueNotifier<bool> navShown = SbFrameSafeNotifier(false);

  static int _serial = 0;

  static void show(
    String message, {
    IconData icon = Icons.check_rounded,
    SbTone tone = SbTone.ok,
  }) {
    current.value = SbToastData(message, icon, tone, ++_serial);
  }
}

@immutable
class SbToastData {
  const SbToastData(this.message, this.icon, this.tone, this.serial);
  final String message;
  final IconData icon;
  final SbTone tone;
  final int serial;
}

class SbToastHost extends StatefulWidget {
  const SbToastHost({super.key});

  @override
  State<SbToastHost> createState() => _SbToastHostState();
}

class _SbToastHostState extends State<SbToastHost>
    with SingleTickerProviderStateMixin {
  // 0–280 落下；280–560 展开；560–2760 停留；2760–3200 收回
  static const _total = 3200;
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: _total),
  );
  SbToastData? _data;

  @override
  void initState() {
    super.initState();
    SbToast.current.addListener(_onToast);
  }

  @override
  void dispose() {
    SbToast.current.removeListener(_onToast);
    _c.dispose();
    super.dispose();
  }

  void _onToast() {
    final d = SbToast.current.value;
    if (d == null) return;
    setState(() => _data = d);
    _c.forward(from: 0).whenComplete(() {
      if (mounted && _data?.serial == d.serial) setState(() => _data = null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final d = _data;
    if (d == null) return const SizedBox.shrink();
    return ValueListenableBuilder<bool>(
      valueListenable: SbToast.navShown,
      builder: (context, nav, _) => Positioned(
        top: SbSize.navTop + context.sbTopShift,
        left: nav ? null : 0,
        right: nav ? 96 : 0,
        child: IgnorePointer(
          child: Align(
            alignment: Alignment.topCenter,
            child: AnimatedBuilder(
              animation: _c,
              builder: (context, _) =>
                  _ToastView(data: d, ms: _c.value * _total),
            ),
          ),
        ),
      ),
    );
  }
}

class _ToastView extends StatelessWidget {
  const _ToastView({required this.data, required this.ms});
  final SbToastData data;
  final double ms;

  @override
  Widget build(BuildContext context) {
    double seg(double a, double b) => ((ms - a) / (b - a)).clamp(0.0, 1.0);
    final drop = SbMotion.backOut.transform(seg(0, 280));
    final open = SbMotion.expoOut.transform(seg(180, 480));
    final close = Curves.easeIn.transform(seg(2760, 2980));
    final leave = Curves.easeIn.transform(seg(2980, 3200));
    final textIn = seg(230, 430);
    final textOut = seg(2560, 2760);
    final w = (open - close).clamp(0.0, 1.0);
    final scale = ms < 280 ? .4 + .6 * drop : 1 - .6 * leave;
    final y = ms < 280 ? -30 * (1 - drop) : -20 * leave;
    final opacity = ms < 280 ? seg(0, 140) : 1 - leave;

    final (bg, fg) = switch (data.tone) {
      SbTone.ok => (SbColors.ok, SbColors.ink),
      SbTone.warn => (SbColors.warn, SbColors.ink),
      SbTone.bad => (SbColors.bad, SbColors.ink),
      SbTone.neutral => (const Color(0x2EFFFFFF), SbColors.text),
    };
    return Opacity(
      opacity: opacity.clamp(0, 1),
      child: Transform.translate(
        offset: Offset(0, y),
        child: Transform.scale(
          scale: scale,
          child: Glass(
            height: 76,
            radius: 38,
            over: GlassOver.content,
            padding: const EdgeInsets.only(left: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
                  child: Icon(data.icon, size: 26, color: fg),
                ),
                ClipRect(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    widthFactor: w,
                    child: Opacity(
                      opacity: (textIn - textOut).clamp(0, 1),
                      child: Transform.translate(
                        offset: Offset(-10 * (1 - textIn), 0),
                        child: Padding(
                          padding: const EdgeInsets.only(left: 16, right: 30),
                          child: Text(
                            data.message,
                            maxLines: 1,
                            style: SbText.label.copyWith(fontSize: 22),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ─────────────────────────── 提示 ───────────────────────────

/// 右下角按键提示（启动后 0.6 秒出现，6 秒后消失）
class SbStartHint extends StatefulWidget {
  const SbStartHint({super.key});

  @override
  State<SbStartHint> createState() => _SbStartHintState();
}

class _SbStartHintState extends State<SbStartHint> {
  bool _on = false;
  Timer? _in;
  Timer? _out;

  @override
  void initState() {
    super.initState();
    _in = Timer(const Duration(milliseconds: 600), () {
      if (mounted) setState(() => _on = true);
    });
    _out = Timer(const Duration(milliseconds: 6600), () {
      if (mounted) setState(() => _on = false);
    });
  }

  @override
  void dispose() {
    _in?.cancel();
    _out?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      right: 96,
      bottom: 60,
      child: IgnorePointer(
        child: AnimatedOpacity(
          opacity: _on ? 1 : 0,
          duration: context.sbDur(const Duration(milliseconds: 500)),
          child: AnimatedSlide(
            offset: _on ? Offset.zero : const Offset(0, .35),
            duration: context.sbDur(const Duration(milliseconds: 600)),
            curve: SbMotion.expoOut,
            child: const Glass(
              height: 56,
              radius: 28,
              over: GlassOver.content,
              padding: EdgeInsets.symmetric(horizontal: 24),
              child: Center(
                widthFactor: 1,
                child: SbKeyHints(gap: 22, [
                  ('OK', '选择'),
                  ('长按 OK', '更多操作'),
                  ('返回', '上一级'),
                ]),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
