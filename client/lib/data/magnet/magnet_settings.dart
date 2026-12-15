import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';

/// 磁力播放只在电脑上提供（macOS / Windows 内置 rqbit 边下边播）。手机、电视、
/// iOS 上完全隐藏：不能新增磁力索引片源，也不显示磁力设置。和 `Site.supportsAndroidJar`
/// 一样看 [defaultTargetPlatform]，测试里可以用 `debugDefaultTargetPlatformOverride`。
abstract final class MagnetSupport {
  static bool get platformSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows);
}

/// 磁力设置（设置 › 播放 › 磁力）：缓存上限和看完自动清理。索引站是配置源里的「磁力索引」
/// 片源，不在这里填。
///
/// 默认是内存实现（测试和没初始化 Hive 时用），main.dart 用
/// [MagnetSettings.open] 换成 Hive 持久化的。
class MagnetSettings extends ChangeNotifier {
  MagnetSettings.memory() : _box = null;
  MagnetSettings._(this._box);

  static const boxName = 'magnet_settings';

  static Future<MagnetSettings> open() async =>
      MagnetSettings._(await Hive.openBox(boxName));

  final Box? _box;
  final _memory = <String, Object?>{};

  T _get<T>(String key, T fallback) {
    final v = _box != null ? _box.get(key) : _memory[key];
    return v is T ? v : fallback;
  }

  void _put(String key, Object? value) {
    if (_box != null) {
      _box.put(key, value);
    } else {
      _memory[key] = value;
    }
    notifyListeners();
  }

  /// 缓存上限（GiB）。超过时按最近使用淘汰下载过的片子。
  static const cacheLimits = [5, 10, 20, 50];
  int get cacheLimitGiB {
    final v = _get<num>('cache_gib', 10).toInt();
    return cacheLimits.contains(v) ? v : 10;
  }

  set cacheLimitGiB(int v) => _put('cache_gib', v);
  int get cacheLimitBytes => cacheLimitGiB << 30;

  /// 新安装和升级后没有保存过此项的用户都默认开启。
  bool get deleteAfterPlayback => _get<bool>('delete_after_playback', true);
  set deleteAfterPlayback(bool value) => _put('delete_after_playback', value);

  static String cacheLimitLabel(int gib) => '$gib GB';
}

final magnetSettingsProvider = ChangeNotifierProvider<MagnetSettings>(
  (ref) => MagnetSettings.memory(),
);

/// 这个平台能不能用磁力（测试里可以换成 true）
final magnetSupportedProvider = Provider<bool>(
  (ref) => MagnetSupport.platformSupported,
);
