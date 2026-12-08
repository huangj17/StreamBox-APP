import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/image/image_cache_manager.dart';
import '../data/cover/providers.dart';
import 'appearance.dart';
import 'tokens.dart';

/// 舞台背景模式（对应原型 `.stage[data-bd]`）
///
/// - [crisp] 清晰：首页、详情、直播
/// - [soft] 柔化：片库、搜索、我的、设置（预先模糊好的位图，不做实时模糊）
/// - [dim] 压暗：轻微模糊 + 压暗
/// - [none] 无背景：播放器
enum BackdropMode { crisp, soft, dim, none }

/// 背景要显示的那部片子。[url] 为空时按片名查第三方封面；都没有时用片名
/// 生成的颜色渐变。
@immutable
class BackdropSpec {
  const BackdropSpec({
    this.url,
    required this.title,
    this.year,
    this.alignment = Alignment.center,
    this.headers,
    this.seed,
    this.lookup = true,
    this.image,
    this.imageKey,
  });

  final String? url;

  /// 自带的图片（私人服务器用连接自己的凭据取图，不落盘）。优先于 [url]，
  /// 不会按片名查封面。[imageKey] 用来判断是不是同一张。
  final ImageProvider? image;
  final String? imageKey;
  final String title;
  final String? year;

  /// 没有图片时颜色渐变的种子（默认用片名）
  final String? seed;

  /// [url] 为空时是否按片名查封面（频道这类没有剧照的内容传 false）
  final bool lookup;

  String get colorSeed => seed ?? title;

  /// 图片裁切位置（object-position）
  final Alignment alignment;
  final Map<String, String>? headers;

  String get key =>
      '${url ?? ''}|$title|${seed ?? ''}|${alignment.x},${alignment.y}'
      '|${image == null ? '' : imageKey ?? identityHashCode(image)}';

  @override
  bool operator ==(Object other) => other is BackdropSpec && other.key == key;

  @override
  int get hashCode => key.hashCode;
}

@immutable
class StageBackdropState {
  const StageBackdropState({
    this.spec,
    this.mode = BackdropMode.crisp,
    this.instant = false,
  });

  final BackdropSpec? spec;
  final BackdropMode mode;

  /// 这次切换不做 150ms 防抖和淡入（进入页面时）
  final bool instant;

  StageBackdropState copyWith({
    BackdropSpec? spec,
    BackdropMode? mode,
    bool? instant,
  }) => StageBackdropState(
    spec: spec ?? this.spec,
    mode: mode ?? this.mode,
    instant: instant ?? this.instant,
  );
}

/// 舞台背景。页面在焦点变化时调用 [show]，进入页面时调用 [setMode]。
class StageBackdropNotifier extends StateNotifier<StageBackdropState> {
  StageBackdropNotifier() : super(const StageBackdropState());

  Timer? _debounce;

  /// 背景跟着焦点走。快速移动焦点时 150ms 防抖，避免每一格都换背景。
  void show(BackdropSpec? spec, {bool instant = false, BackdropMode? mode}) {
    _debounce?.cancel();
    if (spec == null) {
      if (mode != null && mode != state.mode) {
        state = state.copyWith(mode: mode);
      }
      return;
    }
    if (instant) {
      state = StageBackdropState(
        spec: spec,
        mode: mode ?? state.mode,
        instant: true,
      );
      return;
    }
    if (mode != null && mode != state.mode) {
      state = state.copyWith(mode: mode, instant: false);
    }
    if (spec == state.spec) return;
    _debounce = Timer(const Duration(milliseconds: 150), () {
      if (!mounted) return;
      state = StageBackdropState(spec: spec, mode: state.mode);
    });
  }

  void setMode(BackdropMode mode) {
    if (mode == state.mode) return;
    state = state.copyWith(mode: mode, instant: false);
  }

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }
}

final stageBackdropProvider =
    StateNotifierProvider<StageBackdropNotifier, StageBackdropState>(
      (ref) => StageBackdropNotifier(),
    );

/// 流畅档用的预模糊背景位图（480×270，含遮罩渐变）。直接叠在背景上的玻璃
/// 在自己身后铺这张图里对应的一块。
class StageBlur extends ChangeNotifier {
  ui.Image? _image;
  ui.Image? get image => _image;

  void _set(ui.Image? img) {
    if (identical(img, _image)) return;
    final old = _image;
    _image = img;
    notifyListeners();
    // 先通知再释放：正在用旧图的玻璃下一帧就换成新图
    if (old != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => old.dispose());
    }
  }

  @override
  void dispose() {
    _image?.dispose();
    _image = null;
    super.dispose();
  }
}

class StageBlurScope extends InheritedNotifier<StageBlur> {
  const StageBlurScope({
    super.key,
    required StageBlur blur,
    required super.child,
  }) : super(notifier: blur);

  static ui.Image? imageOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<StageBlurScope>()
      ?.notifier
      ?.image;
}

/// 整屏背景图层：背景图 + 三条遮罩渐变。放在 Navigator 下面，页面背景透明。
///
/// 竖屏（手机）时清晰的背景图只画在顶部一块横幅里（[bannerHeight]），底边
/// 渐隐到底色：横版剧照铺满整个竖屏要放大近四倍。模糊的背景仍铺满整屏。
class StageBackdrop extends ConsumerStatefulWidget {
  const StageBackdrop({
    super.key,
    required this.blur,
    this.privateOnly = false,
  });

  /// 竖屏时顶部横幅的高度；横屏时为 null（铺满整屏）。页面可以按它把主推
  /// 内容放在横幅底部。
  static double? bannerHeight(Size size) {
    if (size.height <= size.width) return null;
    return math.min(size.width * 1.25, size.height * .62);
  }

  /// 正在使用私人服务器：只显示自带图片（[BackdropSpec.image]，用连接自己的
  /// 凭据取的图），图片地址和按片名查封面都不用，没有图时只画颜色渐变。
  final bool privateOnly;

  /// 输出：流畅档的预模糊位图
  final StageBlur blur;

  @override
  ConsumerState<StageBackdrop> createState() => _StageBackdropState();
}

class _Layer {
  _Layer(this.spec, this.controller);
  final BackdropSpec spec;
  final AnimationController controller;
  ui.Image? image;
  ui.Image? soft;
  ui.Image? dim;

  /// 竖版海报整屏铺底用的模糊压暗位图
  ui.Image? posterBg;
  ImageStream? stream;
  ImageStreamListener? listener;
  bool failed = false;

  bool get portrait => image != null && image!.width / image!.height < 1.25;

  /// 已释放：异步生成变体的途中旧层淡出被释放，回来后不能再画它的位图
  bool disposed = false;

  void dispose() {
    if (disposed) return;
    disposed = true;
    if (listener != null) stream?.removeListener(listener!);
    controller.dispose();
    image?.dispose();
    soft?.dispose();
    dim?.dispose();
    posterBg?.dispose();
  }
}

class _StageBackdropState extends ConsumerState<StageBackdrop>
    with TickerProviderStateMixin {
  final List<_Layer> _layers = [];
  late final AnimationController _pan = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 26),
  );
  int _resolveGen = 0;
  String _blurKey = '';
  bool _loadedInitial = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Returning from a private source can mount the stage with an existing
    // backdrop. Even the no-image path reads the inherited appearance.
    if (_loadedInitial) return;
    _loadedInitial = true;
    final s = ref.read(stageBackdropProvider);
    if (s.spec != null) _load(s.spec!, instant: true);
  }

  @override
  void dispose() {
    _pan.dispose();
    for (final l in _layers) {
      l.dispose();
    }
    super.dispose();
  }

  _Layer? get _top => _layers.isEmpty ? null : _layers.last;

  Future<void> _load(BackdropSpec spec, {required bool instant}) async {
    if (_top?.spec == spec) return;
    final gen = ++_resolveGen;
    final own = spec.image;
    final privateOnly = widget.privateOnly;
    var url = privateOnly ? '' : spec.url?.trim() ?? '';
    var headers = spec.headers;
    if (!privateOnly &&
        own == null &&
        url.isEmpty &&
        spec.lookup &&
        spec.title.trim().isNotEmpty) {
      try {
        final r = await ref
            .read(coverResolverProvider)
            .resolve(spec.title, spec.year);
        if (r != null) {
          url = r.url;
          headers = r.httpHeaders;
        }
      } catch (_) {
        // 查不到封面：用片名颜色渐变
      }
      if (!mounted || gen != _resolveGen) return;
    }
    final layer = _Layer(
      spec,
      AnimationController(
        vsync: this,
        duration: instant ? Duration.zero : const Duration(milliseconds: 600),
      ),
    );
    if (own == null && url.isEmpty) {
      layer.failed = true;
      _push(layer);
      return;
    }
    final provider = ResizeImage.resizeIfNeeded(
      1920,
      null,
      own ??
          CachedNetworkImageProvider(
            url,
            headers: headers,
            cacheManager: AppImageCacheManager(),
          ),
    );
    final stream = provider.resolve(ImageConfiguration.empty);
    late final ImageStreamListener listener;
    listener = ImageStreamListener(
      (info, _) {
        stream.removeListener(listener);
        layer.listener = null;
        if (!mounted || gen != _resolveGen) {
          info.dispose();
          layer.dispose();
          return;
        }
        layer.image = info.image.clone();
        info.dispose();
        _push(layer);
      },
      onError: (_, _) {
        stream.removeListener(listener);
        layer.listener = null;
        if (!mounted || gen != _resolveGen) {
          layer.dispose();
          return;
        }
        layer.failed = true;
        _push(layer);
      },
    );
    layer.stream = stream;
    layer.listener = listener;
    stream.addListener(listener);
  }

  void _push(_Layer layer) {
    setState(() => _layers.add(layer));
    layer.controller.forward().whenComplete(() {
      if (!mounted) return;
      // 新图完全淡入后移除下面的旧图
      final idx = _layers.indexOf(layer);
      if (idx <= 0) return;
      final old = _layers.sublist(0, idx);
      setState(() => _layers.removeRange(0, idx));
      for (final l in old) {
        l.dispose();
      }
    });
    _ensureVariants();
  }

  bool _variantsBusy = false;
  bool _variantsAgain = false;

  /// 按需生成柔化 / 压暗位图和流畅档的玻璃位图（同一时间只跑一个）
  Future<void> _ensureVariants() async {
    if (_variantsBusy) {
      _variantsAgain = true;
      return;
    }
    _variantsBusy = true;
    try {
      do {
        _variantsAgain = false;
        await _buildVariants();
      } while (_variantsAgain && mounted);
    } finally {
      _variantsBusy = false;
    }
  }

  Future<void> _buildVariants() async {
    final layer = _top;
    if (layer == null || !mounted) return;
    final mode = ref.read(stageBackdropProvider).mode;
    final look = SbAppearance.of(context);
    final img = layer.image;
    // 每次 await 回来先看这一层还在不在：新图淡入完成后旧层会被释放，
    // 释放后的位图不能再画（画了会断言失败 / 原生层报错）；生成出来的变体也要释放
    bool gone(ui.Image out) {
      if (!layer.disposed) return false;
      out.dispose();
      return true;
    }

    if (img != null) {
      if (layer.portrait && layer.posterBg == null) {
        final out = await _render(
          img,
          const Size(480, 270),
          sigma: 10,
          matrix: _colorMatrix(saturate: 1.3, brightness: .5),
          alignment: Alignment.center,
        );
        if (gone(out)) return;
        layer.posterBg = out;
        if (mounted) setState(() {});
      }
      if (mode == BackdropMode.soft && layer.soft == null) {
        final out = await _render(
          img,
          const Size(480, 270),
          sigma: 14,
          matrix: _colorMatrix(saturate: 1.5, brightness: .55),
          alignment: layer.spec.alignment,
        );
        if (gone(out)) return;
        layer.soft = out;
        if (mounted) setState(() {});
      } else if (mode == BackdropMode.dim && layer.dim == null) {
        final out = await _render(
          img,
          const Size(960, 540),
          sigma: 5,
          matrix: _colorMatrix(saturate: 1.2, brightness: .42),
          alignment: layer.spec.alignment,
        );
        if (gone(out)) return;
        layer.dim = out;
        if (mounted) setState(() {});
      }
    }
    if (!mounted || layer.disposed) return;
    final key =
        '${layer.spec.key}|${img == null ? 0 : img.width}|$mode|${look.glass}|${look.tier}';
    if (key == _blurKey) return;
    _blurKey = key;
    if (look.tier != FxTier.lite) {
      widget.blur._set(null);
      return;
    }
    final out = await _renderGlass(layer, mode, look.glass);
    if (!mounted || key != _blurKey) {
      out?.dispose();
      return;
    }
    widget.blur._set(out);
  }

  /// 玻璃位图：背景（按当前模式）+ 玻璃自身的模糊和饱和度 + 遮罩渐变
  Future<ui.Image?> _renderGlass(
    _Layer layer,
    BackdropMode mode,
    GlassMaterial glass,
  ) async {
    const size = Size(480, 270);
    final rec = ui.PictureRecorder();
    final canvas = Canvas(rec);
    canvas.drawRect(
      Offset.zero & size,
      Paint()..color = const Color(0xFF05070B),
    );
    final img = layer.image;
    if (mode != BackdropMode.none) {
      if (img != null) {
        final (modeSigma, sat, bright) = switch (mode) {
          BackdropMode.soft => (14.0, 1.5, .55),
          BackdropMode.dim => (2.5, 1.2, .42),
          _ => (0.0, 1.0, 1.0),
        };
        final g = glass.blur / 4;
        final sigma = math.sqrt(modeSigma * modeSigma + g * g);
        _paintCover(
          canvas,
          img,
          size,
          layer.spec.alignment,
          Paint()
            ..filterQuality = FilterQuality.low
            ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma)
            ..colorFilter = ColorFilter.matrix(
              _colorMatrix(
                saturate: sat * glass.sat,
                brightness: bright * 1.04,
              ),
            ),
        );
      } else {
        _paintSeed(canvas, size, layer.spec.colorSeed);
      }
      final a = mode == BackdropMode.soft ? .55 : 1.0;
      _paintScrims(canvas, size, a, a, 1);
    }
    final pic = rec.endRecording();
    final out = await pic.toImage(size.width.toInt(), size.height.toInt());
    pic.dispose();
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(stageBackdropProvider);
    ref.listen<StageBackdropState>(stageBackdropProvider, (prev, next) {
      if (next.spec != null && next.spec != prev?.spec) {
        _load(next.spec!, instant: next.instant || _layers.isEmpty);
      }
      if (next.mode != prev?.mode) _ensureVariants();
    });
    final look = SbAppearance.of(context);
    // 外观设置变了（材质 / 档位）也要重算玻璃位图
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _ensureVariants();
    });

    // 只有真的有背景图时才推拉（片名渐变色块不需要）
    final pan =
        look.tier == FxTier.full &&
        !look.reduceMotion &&
        _layers.any((l) => l.image != null);
    if (pan && !_pan.isAnimating) {
      _pan.repeat(reverse: true);
    } else if (!pan && _pan.isAnimating) {
      _pan.stop();
      _pan.value = 0;
    }

    final mode = state.mode;
    final scrimDur = context.sbDur(const Duration(milliseconds: 700));
    final softScrim = mode == BackdropMode.soft ? .55 : 1.0;
    return RepaintBoundary(
      child: ColoredBox(
        color: SbColors.stage,
        child: Stack(
          fit: StackFit.expand,
          children: [
            AnimatedOpacity(
              opacity: mode == BackdropMode.none ? 0 : 1,
              duration: context.sbDur(const Duration(milliseconds: 600)),
              curve: SbMotion.ease,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  for (final layer in _layers)
                    _LayerView(
                      key: ObjectKey(layer),
                      layer: layer,
                      mode: mode,
                      pan: _pan,
                      panning: pan,
                    ),
                ],
              ),
            ),
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: mode == BackdropMode.none ? 0 : softScrim,
                duration: scrimDur,
                curve: SbMotion.ease,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      colors: [
                        Color(0xC7030509),
                        Color(0x6B030509),
                        Color(0x00030509),
                      ],
                      stops: [0, .34, .62],
                    ),
                  ),
                ),
              ),
            ),
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: mode == BackdropMode.none ? 0 : softScrim,
                duration: scrimDur,
                curve: SbMotion.ease,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.bottomCenter,
                      end: Alignment.topCenter,
                      colors: [
                        Color(0xDB030509),
                        Color(0x66030509),
                        Color(0x00030509),
                      ],
                      stops: [0, .34, .58],
                    ),
                  ),
                ),
              ),
            ),
            IgnorePointer(
              child: AnimatedOpacity(
                opacity: mode == BackdropMode.none ? 0 : 1,
                duration: scrimDur,
                child: const DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x80030509), Color(0x00030509)],
                      stops: [0, .18],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LayerView extends StatelessWidget {
  const _LayerView({
    super.key,
    required this.layer,
    required this.mode,
    required this.pan,
    required this.panning,
  });

  final _Layer layer;
  final BackdropMode mode;
  final Animation<double> pan;
  final bool panning;

  @override
  Widget build(BuildContext context) {
    final fade = CurvedAnimation(
      parent: layer.controller,
      curve: Curves.easeOutQuad,
    );
    return AnimatedBuilder(
      animation: fade,
      builder: (_, child) => Opacity(
        opacity: fade.value,
        child: Transform.scale(scale: 1.07 - 0.07 * fade.value, child: child),
      ),
      // inset: -2%
      child: LayoutBuilder(
        builder: (context, c) => OverflowBox(
          minWidth: c.maxWidth * 1.04,
          maxWidth: c.maxWidth * 1.04,
          minHeight: c.maxHeight * 1.04,
          maxHeight: c.maxHeight * 1.04,
          child: _content(context, StageBackdrop.bannerHeight(c.biggest)),
        ),
      ),
    );
  }

  /// [banner]：竖屏时清晰图所在横幅的高度（不含 -2% 外扩）
  Widget _content(BuildContext context, double? banner) {
    Widget content;
    final img = layer.image;
    if (img == null) {
      content = CustomPaint(painter: _SeedPainter(layer.spec.colorSeed));
    } else {
      final blurred = switch (mode) {
        BackdropMode.soft => layer.soft,
        BackdropMode.dim => layer.dim,
        _ => null,
      };
      final wantBlur = mode == BackdropMode.soft || mode == BackdropMode.dim;
      Widget crisp = banner != null
          ? SbBanner(
              // 外扩的 2% 在顶部，横幅底边仍落在原来的位置
              height: banner * 1.02,
              child: RawImage(
                image: img,
                fit: BoxFit.cover,
                alignment: layer.portrait
                    ? Alignment.topCenter
                    : layer.spec.alignment,
                filterQuality: FilterQuality.medium,
              ),
            )
          : layer.portrait
          ? _PosterLayout(
              image: img,
              background: layer.posterBg,
              alignment: layer.spec.alignment,
            )
          : RawImage(
              image: img,
              fit: BoxFit.cover,
              alignment: layer.spec.alignment,
              filterQuality: FilterQuality.medium,
            );
      if (panning) {
        crisp = AnimatedBuilder(
          animation: pan,
          builder: (_, child) {
            final t = Curves.easeInOut.transform(pan.value);
            return FractionalTranslation(
              translation: Offset(-0.012 * t, 0),
              child: Transform.scale(scale: 1 + 0.05 * t, child: child),
            );
          },
          child: crisp,
        );
      }
      content = Stack(
        fit: StackFit.expand,
        children: [
          AnimatedOpacity(
            opacity: wantBlur && blurred != null ? 0 : 1,
            duration: context.sbDur(const Duration(milliseconds: 600)),
            child: crisp,
          ),
          if (blurred != null)
            AnimatedOpacity(
              opacity: wantBlur ? 1 : 0,
              duration: context.sbDur(const Duration(milliseconds: 600)),
              child: RawImage(
                image: blurred,
                fit: BoxFit.cover,
                filterQuality: FilterQuality.medium,
              ),
            ),
        ],
      );
    }
    return content;
  }
}

/// 竖屏的清晰背景图：顶部一块横幅，底边渐隐到底色。高度见
/// [StageBackdrop.bannerHeight]；舞台背景和私人服务器详情页的背景图共用。
class SbBanner extends StatelessWidget {
  const SbBanner({super.key, required this.height, required this.child});
  final double height;
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: SizedBox(
      width: double.infinity,
      height: height,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF000000), Color(0x00000000)],
          stops: [.62, 1],
        ).createShader(r),
        child: child,
      ),
    ),
  );
}

/// 竖版海报：整屏铺模糊压暗的海报，清晰海报见 [SbPortraitPoster]。
class _PosterLayout extends StatelessWidget {
  const _PosterLayout({
    required this.image,
    required this.background,
    required this.alignment,
  });
  final ui.Image image;

  /// 预先模糊好的铺底位图（生成前先用底色）
  final ui.Image? background;
  final Alignment alignment;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        if (background != null)
          RawImage(
            image: background,
            fit: BoxFit.cover,
            filterQuality: FilterQuality.medium,
          ),
        SbPortraitPoster(
          alignment: alignment,
          image: (fit, alignment) => RawImage(
            image: image,
            fit: fit,
            alignment: alignment,
            filterQuality: FilterQuality.medium,
          ),
        ),
      ],
    );
  }
}

/// 横屏时竖版海报的清晰层：放在右半边、左边缘羽化（竖屏见 [SbBanner]）。
/// [image] 按给定的 fit / alignment 画出图片。
class SbPortraitPoster extends StatelessWidget {
  const SbPortraitPoster({
    super.key,
    required this.image,
    this.alignment = Alignment.center,
  });

  final Widget Function(BoxFit fit, Alignment alignment) image;

  /// 海报的裁切位置
  final Alignment alignment;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.centerRight,
    child: FractionallySizedBox(
      widthFactor: .5,
      heightFactor: 1,
      child: ShaderMask(
        blendMode: BlendMode.dstIn,
        shaderCallback: (r) => const LinearGradient(
          colors: [Color(0x00000000), Color(0xFF000000)],
          stops: [0, .45],
        ).createShader(r),
        child: image(BoxFit.cover, alignment),
      ),
    ),
  );
}

/// 没有图片时：用片名算出的颜色画一张柔和的渐变
class _SeedPainter extends CustomPainter {
  _SeedPainter(this.seed);
  final String seed;

  @override
  void paint(Canvas canvas, Size size) => _paintSeed(canvas, size, seed);

  @override
  bool shouldRepaint(_SeedPainter old) => old.seed != seed;
}

void _paintSeed(Canvas canvas, Size size, String seed) {
  final hue =
      (seed.codeUnits.fold<int>(7, (a, c) => (a * 31 + c) & 0xffff) % 360)
          .toDouble();
  final a = HSLColor.fromAHSL(1, hue, .45, .28).toColor();
  final b = HSLColor.fromAHSL(1, (hue + 40) % 360, .5, .14).toColor();
  final rect = Offset.zero & size;
  canvas.drawRect(rect, Paint()..color = SbColors.stage);
  canvas.drawRect(
    rect,
    Paint()
      ..shader = RadialGradient(
        center: const Alignment(.45, -.35),
        radius: 1.1,
        colors: [a, b, SbColors.stage],
        stops: const [0, .5, 1],
      ).createShader(rect),
  );
}

void _paintCover(
  Canvas canvas,
  ui.Image img,
  Size size,
  Alignment alignment,
  Paint paint,
) {
  // 和背景层一样：铺满 inset:-2% 的框，cover + object-position
  final box = Rect.fromLTWH(
    -.02 * size.width,
    -.02 * size.height,
    1.04 * size.width,
    1.04 * size.height,
  );
  final src = Size(img.width.toDouble(), img.height.toDouble());
  final fitted = applyBoxFit(BoxFit.cover, src, box.size);
  final srcRect = alignment.inscribe(fitted.source, Offset.zero & src);
  canvas.drawImageRect(img, srcRect, box, paint);
}

void _paintScrims(Canvas canvas, Size size, double l, double b, double t) {
  final rect = Offset.zero & size;
  void scrim(
    Alignment begin,
    Alignment end,
    List<double> alphas,
    List<double> stops,
    double opacity,
  ) {
    canvas.drawRect(
      rect,
      Paint()
        ..shader = LinearGradient(
          begin: begin,
          end: end,
          colors: [
            for (final a in alphas)
              SbColors.scrim.withValues(alpha: a * opacity),
          ],
          stops: stops,
        ).createShader(rect),
    );
  }

  scrim(
    Alignment.centerLeft,
    Alignment.centerRight,
    const [.78, .42, 0],
    const [0, .34, .62],
    l,
  );
  scrim(
    Alignment.bottomCenter,
    Alignment.topCenter,
    const [.86, .4, 0],
    const [0, .34, .58],
    b,
  );
  scrim(
    Alignment.topCenter,
    Alignment.bottomCenter,
    const [.5, 0],
    const [0, .18],
    t,
  );
}

Future<ui.Image> _render(
  ui.Image img,
  Size size, {
  required double sigma,
  required List<double> matrix,
  required Alignment alignment,
}) async {
  final rec = ui.PictureRecorder();
  final canvas = Canvas(rec);
  canvas.drawRect(Offset.zero & size, Paint()..color = const Color(0xFF05070B));
  _paintCover(
    canvas,
    img,
    size,
    alignment,
    Paint()
      ..filterQuality = FilterQuality.low
      ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma)
      ..colorFilter = ColorFilter.matrix(matrix),
  );
  final pic = rec.endRecording();
  final out = await pic.toImage(size.width.toInt(), size.height.toInt());
  pic.dispose();
  return out;
}

/// CSS saturate() + brightness() 的颜色矩阵
List<double> _colorMatrix({double saturate = 1, double brightness = 1}) {
  const lr = 0.2126, lg = 0.7152, lb = 0.0722;
  final s = saturate, b = brightness;
  return [
    (lr + (1 - lr) * s) * b,
    (lg - lg * s) * b,
    (lb - lb * s) * b,
    0,
    0,
    (lr - lr * s) * b,
    (lg + (1 - lg) * s) * b,
    (lb - lb * s) * b,
    0,
    0,
    (lr - lr * s) * b,
    (lg - lg * s) * b,
    (lb + (1 - lb) * s) * b,
    0,
    0,
    0,
    0,
    0,
    1,
    0,
  ];
}

/// 供玻璃组件复用：CSS saturate() + brightness()
List<double> sbColorMatrix({double saturate = 1, double brightness = 1}) =>
    _colorMatrix(saturate: saturate, brightness: brightness);
