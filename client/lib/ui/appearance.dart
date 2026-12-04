import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform/platform_service.dart';
import '../data/cover/providers.dart';
import '../data/local/app_settings_storage.dart';

/// 玻璃材质（设置 › 外观 › 玻璃材质）
enum GlassMaterial {
  clear('清透', fill: .05, blur: 10, sat: 1.6, dark: .30),
  std('标准', fill: .10, blur: 24, sat: 1.75, dark: .42),
  frost('磨砂', fill: .16, blur: 44, sat: 1.9, dark: .50);

  const GlassMaterial(
    this.label, {
    required this.fill,
    required this.blur,
    required this.sat,
    required this.dark,
  });

  final String label;

  /// 玻璃背后画面的饱和度增强（--g-sat）
  final double sat;

  /// 白色填充的基础不透明度（--g-fill）
  final double fill;

  /// 实时模糊半径（--g-blur，设计像素）
  final double blur;

  /// 深色玻璃的底色不透明度（--g-dark）
  final double dark;

  static GlassMaterial parse(String? v) =>
      GlassMaterial.values.firstWhere((m) => m.name == v, orElse: () => std);
}

/// 界面效果实际生效的档位。越往后越省 GPU。
///
/// - [full] 完整：实时模糊；背景缓慢推拉；文字 / 画面用模糊过渡。
/// - [mid] 均衡：保留实时模糊；去掉背景推拉；浮层遮罩不模糊。
/// - [lite] 流畅：不做任何实时模糊。背景图换了才模糊一次存成位图，直接叠在
///   背景上的玻璃取位图里自己身后的那一块；叠在内容上的玻璃改用更实的深色填充。
enum FxTier {
  full('完整', '实时模糊，背景缓慢移动'),
  mid('均衡', '保留实时模糊，去掉背景移动'),
  lite('流畅', '不做实时模糊，换页和滚动最稳');

  const FxTier(this.label, this.desc);
  final String label;
  final String desc;
}

/// 设置里保存的档位（含「自动」）
enum FxSetting {
  auto('自动'),
  full('完整'),
  mid('均衡'),
  lite('流畅');

  const FxSetting(this.label);
  final String label;

  static FxSetting parse(String? v) =>
      FxSetting.values.firstWhere((m) => m.name == v, orElse: () => auto);
}

@immutable
class Appearance {
  final GlassMaterial glass;
  final FxSetting fx;

  /// 用户在设置里开启的「减少动态效果」
  final bool reduceMotion;

  const Appearance({
    this.glass = GlassMaterial.std,
    this.fx = FxSetting.auto,
    this.reduceMotion = false,
  });

  /// 自动档：电视和盒子用流畅，手机和平板用均衡，电脑用完整。
  static FxTier autoTier() => switch (PlatformService.current) {
    AppPlatform.androidTv => FxTier.lite,
    AppPlatform.mobile => FxTier.mid,
    AppPlatform.windows => FxTier.full,
  };

  FxTier get tier => switch (fx) {
    FxSetting.auto => autoTier(),
    FxSetting.full => FxTier.full,
    FxSetting.mid => FxTier.mid,
    FxSetting.lite => FxTier.lite,
  };

  /// 设置页「界面效果」的副标题
  String get fxSubtitle =>
      fx == FxSetting.auto ? '按设备自动选择，当前为“${autoTier().label}”' : tier.desc;

  Appearance copyWith({
    GlassMaterial? glass,
    FxSetting? fx,
    bool? reduceMotion,
  }) => Appearance(
    glass: glass ?? this.glass,
    fx: fx ?? this.fx,
    reduceMotion: reduceMotion ?? this.reduceMotion,
  );

  @override
  bool operator ==(Object other) =>
      other is Appearance &&
      other.glass == glass &&
      other.fx == fx &&
      other.reduceMotion == reduceMotion;

  @override
  int get hashCode => Object.hash(glass, fx, reduceMotion);
}

class AppearanceNotifier extends StateNotifier<Appearance> {
  AppearanceNotifier(this._storage)
    : super(
        _storage == null
            ? const Appearance()
            : Appearance(
                glass: GlassMaterial.parse(_storage.glass),
                fx: FxSetting.parse(_storage.fx),
                reduceMotion: _storage.reduceMotion,
              ),
      );

  final AppSettingsStorage? _storage;

  void setGlass(GlassMaterial v) {
    _storage?.glass = v.name;
    state = state.copyWith(glass: v);
  }

  void setFx(FxSetting v) {
    _storage?.fx = v.name;
    state = state.copyWith(fx: v);
  }

  void setReduceMotion(bool v) {
    _storage?.reduceMotion = v;
    state = state.copyWith(reduceMotion: v);
  }
}

/// 外观设置。未注入 [appSettingsStorageProvider] 时（部分测试）使用默认值。
final appearanceProvider =
    StateNotifierProvider<AppearanceNotifier, Appearance>((ref) {
      AppSettingsStorage? storage;
      try {
        storage = ref.watch(appSettingsStorageProvider);
      } catch (_) {
        storage = null;
      }
      return AppearanceNotifier(storage);
    });

/// 当前生效的外观，供不依赖 Riverpod 的组件（玻璃、卡片）读取。
///
/// 由 [SbScope] 在应用根部注入；缺省时（单独 pump 的组件测试）用标准材质 +
/// 均衡档 + 正常动效。
class SbAppearance extends InheritedWidget {
  const SbAppearance({
    super.key,
    required this.glass,
    required this.tier,
    required this.reduceMotion,
    required super.child,
  });

  final GlassMaterial glass;
  final FxTier tier;
  final bool reduceMotion;

  static const _fallback = SbAppearanceData(
    GlassMaterial.std,
    FxTier.mid,
    false,
  );

  static SbAppearanceData of(BuildContext context) {
    final scope = context.dependOnInheritedWidgetOfExactType<SbAppearance>();
    if (scope == null) {
      final disable = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
      return disable
          ? const SbAppearanceData(GlassMaterial.std, FxTier.mid, true)
          : _fallback;
    }
    return SbAppearanceData(scope.glass, scope.tier, scope.reduceMotion);
  }

  @override
  bool updateShouldNotify(SbAppearance old) =>
      old.glass != glass ||
      old.tier != tier ||
      old.reduceMotion != reduceMotion;
}

@immutable
/// 当前外观（[SbAppearance.of] 的返回值）
class SbAppearanceData {
  const SbAppearanceData(this.glass, this.tier, this.reduceMotion);
  final GlassMaterial glass;
  final FxTier tier;
  final bool reduceMotion;
}

extension SbAppearanceContext on BuildContext {
  GlassMaterial get sbGlass => SbAppearance.of(this).glass;
  FxTier get sbFx => SbAppearance.of(this).tier;

  /// 是否减少动态效果（设置开关或系统的「减少动态效果」）
  bool get sbReduceMotion => SbAppearance.of(this).reduceMotion;

  /// 按「减少动态效果」折算动画时长
  Duration sbDur(Duration d) => sbReduceMotion ? Duration.zero : d;
}
