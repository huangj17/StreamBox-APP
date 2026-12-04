import 'package:flutter/animation.dart';
import 'package:flutter/painting.dart';

/// StreamBox v3（液态玻璃）设计令牌。
///
/// 所有尺寸都是「设计像素」：整个界面画在 1920×1080 的画布上，再由
/// [DesignCanvas] 等比缩放到真实屏幕（电视、电脑）。手机按可读字号另算缩放，
/// 画布会变窄，页面在 [DesignMetrics.compact] 时改用单列布局。
///
/// 对应原型：design/streambox-v3/styles.css 的 `:root` 变量。
abstract final class SbColors {
  /// 主文字
  static const text = Color(0xFFF6F8FB);

  /// 次要文字（rgba(240,244,250,.76)）
  static const text2 = Color(0xC2F0F4FA);

  /// 三级文字（rgba(240,244,250,.58)）
  static const text3 = Color(0x94F0F4FA);

  /// 亮色（聚焦）玻璃上的深色字
  static const ink = Color(0xFF0D1016);

  /// 亮色玻璃上的次要深色字（rgba(13,16,22,.55)）
  static const ink2 = Color(0x8C0D1016);

  /// 亮色玻璃上的三级深色字（rgba(13,16,22,.45)）
  static const ink3 = Color(0x730D1016);

  /// 状态色：只用于健康状态和直播标识，没有品牌强调色。
  static const ok = Color(0xFF7BE3A6);
  static const warn = Color(0xFFFFD479);
  static const bad = Color(0xFFFF8F85);
  static const live = Color(0xFFFF5B52);

  /// 舞台底色
  static const stage = Color(0xFF05070A);

  /// 遮罩渐变的基色 rgb(3,5,9)
  static const scrim = Color(0xFF030509);

  /// 深色玻璃基色 rgb(12,16,24)
  static const darkGlass = Color(0xFF0C1018);

  /// 静止状态卡片描边 rgba(255,255,255,.14)
  static const hairline = Color(0x24FFFFFF);

  /// 列表里未聚焦项的淡底 rgba(255,255,255,.06)
  static const faint = Color(0x0FFFFFFF);

  /// 选中但未聚焦（暗底标记）rgba(255,255,255,.12)
  static const selFill = Color(0x1FFFFFFF);

  /// 选中但未聚焦的内描边 rgba(255,255,255,.28)
  static const selRing = Color(0x47FFFFFF);
}

/// 字体。系统字体栈，等宽数字（tnum）。
abstract final class SbText {
  static const _features = [FontFeature.tabularFigures()];

  static TextStyle _s(
    double size,
    FontWeight weight, {
    Color color = SbColors.text,
    double? height,
    double? letter,
  }) => TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: color,
    height: height,
    letterSpacing: letter,
    fontFeatures: _features,
    decoration: TextDecoration.none,
  );

  /// 首页主推大标题 112 / 800
  static final display = _s(112, FontWeight.w800, height: 1.02, letter: -3.9);

  /// 详情页大标题 120 / 800
  static final detailTitle = _s(
    120,
    FontWeight.w800,
    height: 1.0,
    letter: -4.8,
  );

  /// 直播当前节目 84 / 800
  static final liveTitle = _s(84, FontWeight.w800, height: 1.05, letter: -2.5);

  /// 页面标题（片库）64 / 700
  static final pageTitle = _s(64, FontWeight.w700, letter: -0.6);

  /// 窗口 / 抽屉标题 40 / 700
  static final h1 = _s(40, FontWeight.w700);

  /// 浮层标题 36 / 700
  static final h2 = _s(36, FontWeight.w700);

  /// 空状态 / 失败标题 34 / 700
  static final h3 = _s(34, FontWeight.w700);

  /// 内容行标题 27 / 700
  static final rowTitle = _s(27, FontWeight.w700);

  /// 正文、简介 24
  static final body = _s(
    24,
    FontWeight.w400,
    color: SbColors.text2,
    height: 1.6,
  );

  /// 列表行主文字 24 / 600
  static final label = _s(24, FontWeight.w600);

  /// 按钮文字 25 / 600
  static final button = _s(25, FontWeight.w600, letter: 0.25);

  /// 次要信息 22
  static final sub = _s(22, FontWeight.w500, color: SbColors.text3);

  /// 元数据 23
  static final meta = _s(23, FontWeight.w500, color: SbColors.text2);

  /// 最小字号 19（徽标、标签）
  static final tiny = _s(19, FontWeight.w600, color: SbColors.text2);
}

/// 动效。焦点类动画不超过 200ms，页面转场约 400ms。
abstract final class SbMotion {
  static const focus = Duration(milliseconds: 200);
  static const fast = Duration(milliseconds: 160);
  static const page = Duration(milliseconds: 400);
  static const layer = Duration(milliseconds: 380);

  /// cubic-bezier(.22, 1, .36, 1)
  static const ease = Cubic(0.22, 1, 0.36, 1);

  /// cubic-bezier(.34, 1.56, .64, 1)：轻微回弹
  static const spring = Cubic(0.34, 1.56, 0.64, 1);

  /// GSAP expo.out 的近似
  static const expoOut = Cubic(0.16, 1, 0.3, 1);

  /// GSAP expo.in 的近似
  static const expoIn = Cubic(0.7, 0, 0.84, 0);

  /// expo.inOut：共享元素放大、浮层收回
  static const expoInOut = Cubic(0.87, 0, 0.13, 1);

  /// 导航 / 透镜的挤压回弹（back.out(2)）
  static const backOut = Cubic(0.34, 1.8, 0.64, 1);

  /// 液态透镜滑动时的拉伸压扁（原型 `slideLens`）总时长
  static const lensWobble = Duration(milliseconds: 290);

  /// 透镜移动了 [distance]：横向拉伸多少（超过 4 才拉，最多 .3）
  static double lensStretch(double distance) =>
      distance > 4 ? (distance / 500).clamp(0.0, .3) : 0;

  /// 透镜拉伸压扁动画在 [t]（0–1，对应 [lensWobble]）时的 (scaleX, scaleY)：
  /// 70ms 压扁、横向拉长 → 220ms back.out 弹回
  static (double, double) lensScale(double t, double stretch) {
    final ms = t * lensWobble.inMilliseconds;
    if (ms < 70) {
      final k = Curves.easeOut.transform(ms / 70);
      return (1 + stretch * k, 1 - .22 * k);
    }
    final k = backOut.transform(((ms - 70) / 220).clamp(0.0, 1.0));
    return (1 + stretch - stretch * k, .78 + .22 * k);
  }
}

/// 尺寸。十英尺观看距离，过扫描安全区 5%（左右 96，上下 54）。
abstract final class SbSize {
  static const canvas = Size(1920, 1080);

  /// 过扫描安全区
  static const safeX = 96.0;
  static const safeY = 54.0;

  /// 内容左边距（标题、内容行起点）
  static const gutter = 120.0;

  /// 页面内容起点（导航水滴下面）
  static const pageTop = 150.0;

  /// 导航水滴
  static const navTop = 54.0;
  static const navHeight = 76.0;

  /// 按钮
  static const button = 72.0;
  static const round = 72.0;
  static const chip = 56.0;

  /// 卡片
  static const posterW = 212.0;
  static const posterH = 318.0;
  static const gridPosterW = 200.0;
  static const gridPosterH = 300.0;
  static const wideW = 420.0;
  static const wideH = 236.0;
  static const cardRadius = 22.0;
  static const cardGap = 30.0;

  /// 列表行
  static const row = 84.0;
  static const rowRadius = 26.0;
}
