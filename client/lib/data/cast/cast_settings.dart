import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';

import 'dlna_xml.dart';

/// 投屏设置：
/// - 电视（接收端）：允许投屏到这台电视、设备编号（UDN，第一次生成后不变）；
/// - 电脑 / 手机（发送端）：上次投过的设备（描述地址和名称），打开选设备时
///   先直接问它。
///
/// 默认是内存实现（测试和没初始化 Hive 时用），main.dart 用
/// [CastSettings.open] 换成 Hive 持久化的。
class CastSettings extends ChangeNotifier {
  CastSettings.memory() : _box = null;
  CastSettings._(this._box);

  static const boxName = 'cast_settings';

  static Future<CastSettings> open() async =>
      CastSettings._(await Hive.openBox(boxName));

  final Box? _box;
  final _memory = <String, Object?>{};

  T _get<T>(String key, T fallback) {
    final v = _box != null ? _box.get(key) : _memory[key];
    return v is T ? v : fallback;
  }

  void _put(String key, Object? value, {bool notify = true}) {
    if (_box != null) {
      _box.put(key, value);
    } else {
      _memory[key] = value;
    }
    if (notify) notifyListeners();
  }

  /// 电视上允许别的设备投屏过来（默认开）
  bool get receiverEnabled => _get<bool>('receiver_enabled', true);
  set receiverEnabled(bool v) => _put('receiver_enabled', v);

  /// 接收端的设备编号（`uuid:…`）。控制端按它记住这台电视。
  String get receiverUdn {
    final saved = _get<String>('receiver_udn', '');
    if (saved.startsWith('uuid:')) return saved;
    final udn = 'uuid:${randomUuid()}';
    _put('receiver_udn', udn, notify: false);
    return udn;
  }

  /// 上次投过的设备描述地址
  Uri? get lastDevice {
    final raw = _get<String>('last_device', '');
    return raw.isEmpty ? null : Uri.tryParse(raw);
  }

  String get lastDeviceName => _get<String>('last_device_name', '');

  void rememberDevice(Uri location, String name) {
    _put('last_device', location.toString(), notify: false);
    _put('last_device_name', name);
  }
}

final castSettingsProvider = ChangeNotifierProvider<CastSettings>(
  (ref) => CastSettings.memory(),
);
