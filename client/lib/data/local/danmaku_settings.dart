import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';

import '../danmaku/danmaku_api.dart';

/// 弹幕设置：服务器（设置 › 播放 › 弹幕）和显示方式（播放器里的弹幕抽屉）。
///
/// 默认是内存实现（测试和没初始化 Hive 时用，服务器为空 = 不找弹幕），
/// main.dart 用 [DanmakuSettings.open] 换成 Hive 持久化的。
class DanmakuSettings extends ChangeNotifier {
  DanmakuSettings.memory() : _box = null;
  DanmakuSettings._(this._box);

  static const boxName = 'danmaku_settings';

  static Future<DanmakuSettings> open() async =>
      DanmakuSettings._(await Hive.openBox(boxName));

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

  /// 服务器地址：自建 danmu_api（`http://IP:9321/TOKEN`）或
  /// `https://api.dandanplay.net`。空 = 不找弹幕，播放器里不出弹幕入口。
  String get serverUrl => _get('server', '');
  set serverUrl(String v) => _put('server', v.trim());

  /// 弹弹play 官方要的 AppId / AppSecret（自建服务器不用填）
  String get appId => _get('app_id', '');
  set appId(String v) => _put('app_id', v.trim());
  String get appSecret => _get('app_secret', '');
  set appSecret(String v) => _put('app_secret', v.trim());

  DanmakuServer? get server =>
      DanmakuServer.parse(serverUrl, appId: appId, appSecret: appSecret);

  /// 显示弹幕（默认开）
  bool get enabled => _get('enabled', true);
  set enabled(bool v) => _put('enabled', v);

  /// 显示区域：画面从上往下的比例
  static const areas = [0.25, 0.5, 0.75, 1.0];
  double get area => _pick(areas, _get<num>('area', 0.5).toDouble(), 0.5);
  set area(double v) => _put('area', v);

  /// 不透明度
  static const opacities = [0.3, 0.5, 0.7, 0.85, 1.0];
  double get opacity =>
      _pick(opacities, _get<num>('opacity', 0.85).toDouble(), 0.85);
  set opacity(double v) => _put('opacity', v);

  /// 字号（相对标准）
  static const sizes = [0.8, 1.0, 1.25];
  double get size => _pick(sizes, _get<num>('size', 1.0).toDouble(), 1.0);
  set size(double v) => _put('size', v);

  /// 速度（一条弹幕从右到左走完一屏的秒数）
  static const speeds = [10.0, 8.0, 6.0];
  double get duration =>
      _pick(speeds, _get<num>('duration', 8.0).toDouble(), 8.0);
  set duration(double v) => _put('duration', v);

  static double _pick(List<double> options, double v, double fallback) =>
      options.contains(v) ? v : fallback;

  static String areaLabel(double v) => switch (v) {
    0.25 => '1/4 屏',
    0.5 => '半屏',
    0.75 => '3/4 屏',
    _ => '全屏',
  };
  static String sizeLabel(double v) => switch (v) {
    0.8 => '小',
    1.25 => '大',
    _ => '标准',
  };
  static String speedLabel(double v) => switch (v) {
    10.0 => '慢',
    6.0 => '快',
    _ => '标准',
  };
  static String opacityLabel(double v) => '${(v * 100).round()}%';
}

final danmakuSettingsProvider = ChangeNotifierProvider<DanmakuSettings>(
  (ref) => DanmakuSettings.memory(),
);

/// 找弹幕的客户端；没填服务器时为 null。测试里可以换成假的。
final danmakuApiProvider = Provider<DanmakuApi?>((ref) {
  // 只在服务器地址、AppId、AppSecret 变了时换客户端（显示设置变了不用）
  ref.watch(
    danmakuSettingsProvider.select(
      (s) => '${s.serverUrl}|${s.appId}|${s.appSecret}',
    ),
  );
  final server = ref.read(danmakuSettingsProvider).server;
  return server == null ? null : DanmakuApi(server);
});
