import 'package:hive/hive.dart';

/// 应用级设置本地存储（Hive）
///
/// 与 PlayerSettingsStorage 分开：后者专注于播放器（硬解/倍速），
/// 这里放应用级配置（如 TMDB API key、未来的主题/语言切换等）。
class AppSettingsStorage {
  static const _boxName = 'app_settings';
  static const _keyTmdbApiKey = 'tmdb_api_key';
  static const _keyGlass = 'ui_glass';
  static const _keyFx = 'ui_fx';
  static const _keyReduceMotion = 'ui_reduce_motion';

  late Box _box;

  Future<void> init() async {
    _box = await Hive.openBox(_boxName);
  }

  String get tmdbApiKey => (_box.get(_keyTmdbApiKey) as String?)?.trim() ?? '';
  set tmdbApiKey(String value) => _box.put(_keyTmdbApiKey, value.trim());

  /// 外观 › 玻璃材质：clear / std / frost
  String get glass => (_box.get(_keyGlass) as String?) ?? 'std';
  set glass(String value) => _box.put(_keyGlass, value);

  /// 外观 › 界面效果：auto / full / mid / lite
  String get fx => (_box.get(_keyFx) as String?) ?? 'auto';
  set fx(String value) => _box.put(_keyFx, value);

  /// 外观 › 减少动态效果
  bool get reduceMotion =>
      (_box.get(_keyReduceMotion, defaultValue: false) as bool?) ?? false;
  set reduceMotion(bool value) => _box.put(_keyReduceMotion, value);
}
