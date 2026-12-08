import 'dart:math' as math;

import 'package:flutter/widgets.dart';

import '../core/platform/platform_service.dart';
import 'tokens.dart';

/// 把整个界面画在「设计像素」画布上，再等比缩放到真实屏幕。
///
/// - 电视 / 电脑：`scale = min(宽/1920, 高/1080)`。1080p 电视（逻辑 960×540）
///   正好是 1920×1080 的画布；电脑窗口不是 16:9 时，画布在一个方向上比
///   1920×1080 更大，页面用弹性布局吃掉多出来的部分。
/// - 手机 / 平板：按可读字号算缩放（24 设计像素正文约等于 13–16pt），画布宽度
///   通常只有 700–1200，页面在 [DesignMetrics.compact] 时改用单列布局。
///
/// 画布内的 [MediaQuery] 改写为画布尺寸，设备像素比相应放大，图片解码尺寸
/// 不会因此变糊。
class DesignCanvas extends StatelessWidget {
  const DesignCanvas({super.key, required this.child, this.mobile});

  final Widget child;

  /// 测试或预览时强制指定是否按手机缩放；默认看 [PlatformService.isMobile]。
  final bool? mobile;

  static double scaleFor(Size screen, {required bool mobile}) {
    if (screen.isEmpty) return 1;
    final fit = math.min(
      screen.width / SbSize.canvas.width,
      screen.height / SbSize.canvas.height,
    );
    if (!mobile) return fit;
    final readable = (screen.shortestSide / 720).clamp(0.5, 0.68);
    return math.max(fit, readable);
  }

  @override
  Widget build(BuildContext context) {
    final mq = MediaQuery.of(context);
    final isMobile = mobile ?? PlatformService.isMobile;
    final s = scaleFor(mq.size, mobile: isMobile);
    final canvas = Size(mq.size.width / s, mq.size.height / s);
    final data = mq.copyWith(
      size: canvas,
      devicePixelRatio: mq.devicePixelRatio * s,
      padding: mq.padding / s,
      viewPadding: mq.viewPadding / s,
      viewInsets: mq.viewInsets / s,
      systemGestureInsets: mq.systemGestureInsets / s,
      // 十英尺界面的字号已经按远距离设计，系统字体放大只允许一点点
      textScaler: mq.textScaler.clamp(maxScaleFactor: 1.15),
    );
    return MediaQuery(
      data: data,
      child: DesignMetrics(
        scale: s,
        size: canvas,
        mobile: isMobile,
        child: SizedBox.expand(
          child: FittedBox(
            fit: BoxFit.fill,
            alignment: Alignment.topLeft,
            child: SizedBox(
              width: canvas.width,
              height: canvas.height,
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// 画布信息：缩放比例、画布尺寸、是否紧凑布局。
class DesignMetrics extends InheritedWidget {
  const DesignMetrics({
    super.key,
    required this.scale,
    required this.size,
    required this.mobile,
    required super.child,
  });

  /// 设计像素 → 逻辑像素
  final double scale;

  /// 画布尺寸（设计像素）
  final Size size;

  /// 是否按手机缩放
  final bool mobile;

  /// 画布宽度不足以放下 TV 版式（< 1280），页面改用单列 / 紧凑布局。
  bool get compact => size.width < 1280;

  /// 竖屏
  bool get portrait => size.height > size.width;

  /// 不在 [DesignCanvas] 里时（单独 pump 的组件测试），按 1:1 和当前屏幕尺寸算
  static DesignMetrics of(BuildContext context) {
    final m = context.dependOnInheritedWidgetOfExactType<DesignMetrics>();
    if (m != null) return m;
    return DesignMetrics(
      scale: 1,
      size: MediaQuery.maybeSizeOf(context) ?? SbSize.canvas,
      mobile: false,
      child: const SizedBox.shrink(),
    );
  }

  @override
  bool updateShouldNotify(DesignMetrics old) =>
      old.scale != scale || old.size != size || old.mobile != mobile;
}

extension DesignMetricsContext on BuildContext {
  DesignMetrics get design => DesignMetrics.of(this);

  /// 手机状态栏（含挖孔）占掉的顶部高度，设计像素；电视、电脑上是 0。
  double get sbStatusBar => MediaQuery.paddingOf(this).top;

  /// 一级页面的导航水滴、Toast 和内容整体下移多少：手机上导航水滴贴在状态栏
  /// 下面 14 处，不压住状态栏和挖孔；电视、电脑上是 0。
  double get sbTopShift => math.max(0, sbStatusBar + 14 - SbSize.navTop);

  /// 一级页面内容的起点（导航水滴下面），即 [SbSize.pageTop] 加上 [sbTopShift]。
  double get sbPageTop => SbSize.pageTop + sbTopShift;
}
