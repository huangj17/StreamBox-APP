import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';

import '../../core/network/url_policy.dart';

/// 磁力播放只在电脑上提供（macOS / Windows 内置 rqbit 边下边播）。手机、电视、
/// iOS 上完全隐藏：不显示设置、不请求索引。和 `Site.supportsAndroidJar`
/// 一样看 [defaultTargetPlatform]，测试里可以用 `debugDefaultTargetPlatformOverride`。
abstract final class MagnetSupport {
  static bool get platformSupported =>
      !kIsWeb &&
      (defaultTargetPlatform == TargetPlatform.macOS ||
          defaultTargetPlatform == TargetPlatform.windows);
}

/// 磁力设置（设置 › 播放 › 磁力）：索引服务器、开关、缓存上限。
///
/// 默认是内存实现（测试和没初始化 Hive 时用，地址为空 = 不启用），
/// main.dart 用 [MagnetSettings.open] 换成 Hive 持久化的。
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

  /// 用户填的索引服务器地址（原样保存，边输入边存）。空 = 不启用磁力。
  String get indexUrl => _get('index_url', '');
  set indexUrl(String v) => _put('index_url', v.trim());

  /// 索引服务器根地址；没填或格式不对时为 null。
  Uri? get indexBase {
    final raw = indexUrl;
    if (raw.isEmpty) return null;
    try {
      return UrlPolicy.requireMagnetIndexUrl(raw);
    } on FormatException {
      return null;
    }
  }

  /// 磁力播放开关（默认开：填好地址就生效，关掉时保留地址）
  bool get enabled => _get('enabled', true);
  set enabled(bool v) => _put('enabled', v);

  /// 缓存上限（GiB）。超过时按最近使用淘汰下载过的片子。
  static const cacheLimits = [5, 10, 20, 50];
  int get cacheLimitGiB {
    final v = _get<num>('cache_gib', 10).toInt();
    return cacheLimits.contains(v) ? v : 10;
  }

  set cacheLimitGiB(int v) => _put('cache_gib', v);
  int get cacheLimitBytes => cacheLimitGiB << 30;

  static String cacheLimitLabel(int gib) => '$gib GB';
}

final magnetSettingsProvider = ChangeNotifierProvider<MagnetSettings>(
  (ref) => MagnetSettings.memory(),
);

/// 这个平台能不能用磁力（测试里可以换成 true）
final magnetSupportedProvider = Provider<bool>(
  (ref) => MagnetSupport.platformSupported,
);

/// 磁力索引服务器根地址：平台支持、开关打开、地址有效时才有，否则为 null。
final magnetIndexBaseProvider = Provider<Uri?>((ref) {
  if (!ref.watch(magnetSupportedProvider)) return null;
  final on = ref.watch(magnetSettingsProvider.select((s) => s.enabled));
  final url = ref.watch(magnetSettingsProvider.select((s) => s.indexUrl));
  if (!on || url.isEmpty) return null;
  return ref.read(magnetSettingsProvider).indexBase;
});

/// 详情页要不要显示磁力分区
final magnetEnabledProvider = Provider<bool>(
  (ref) => ref.watch(magnetIndexBaseProvider) != null,
);
