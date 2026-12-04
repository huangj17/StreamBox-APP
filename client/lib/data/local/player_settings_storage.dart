import 'package:hive/hive.dart';

/// 播放器设置本地存储（Hive）
class PlayerSettingsStorage {
  static const _boxName = 'player_settings';

  // 存储 key
  static const _keyHardwareDecode = 'hardware_decode';
  static const _keyDefaultSpeed = 'default_speed';
  static const _keyAutoNext = 'auto_next';
  static const _keySkipIntro = 'skip_intro';
  static const _keyLiveUpNext = 'live_up_next';

  late Box _box;

  Future<void> init() async {
    _box = await Hive.openBox(_boxName);
  }

  /// 是否使用硬件解码（默认开启）
  bool get hardwareDecode =>
      _box.get(_keyHardwareDecode, defaultValue: true) as bool;
  set hardwareDecode(bool value) => _box.put(_keyHardwareDecode, value);

  /// 默认播放倍速（1.0 = 正常）
  double get defaultSpeed =>
      (_box.get(_keyDefaultSpeed, defaultValue: 1.0) as num).toDouble();
  set defaultSpeed(double value) => _box.put(_keyDefaultSpeed, value);

  /// 片尾自动播放下一集（默认开启）：关掉后不出倒计时卡片，播完显示播完面板
  bool get autoNext => _box.get(_keyAutoNext, defaultValue: true) as bool;
  set autoNext(bool value) => _box.put(_keyAutoNext, value);

  /// 开头出现「跳过片头」按钮（默认开启）
  bool get skipIntro => _box.get(_keySkipIntro, defaultValue: true) as bool;
  set skipIntro(bool value) => _box.put(_keySkipIntro, value);

  /// 直播里上键 / 频道 + 换到下一台（台号变大）。默认 false：换到上一台
  bool get liveUpNext => _box.get(_keyLiveUpNext, defaultValue: false) as bool;
  set liveUpNext(bool value) => _box.put(_keyLiveUpNext, value);
}
