import 'package:hive/hive.dart';

import 'storage_key.dart';

/// 只处理可识别的旧键。先写后删，若上次在两步之间中断，保留已写入的新值。
Future<void> migrateStorageKeys<T extends Object>(
  Box<T> box,
  String? Function(String key) replacement,
) async {
  final writes = <String, T>{};
  final obsolete = <String>[];
  for (final key in box.keys.whereType<String>()) {
    final target = replacement(key);
    if (target == null || target == key) continue;
    if (!box.containsKey(target)) writes[target] = box.get(key)!;
    obsolete.add(key);
  }
  if (writes.isNotEmpty) await box.putAll(writes);
  if (obsolete.isNotEmpty) await box.deleteAll(obsolete);
}

Future<void> migrateVideoKeys(Box<Map> box) => migrateStorageKeys(box, (key) {
  if (!key.contains('_')) return null;
  // 旧键不能按下划线拆分，真实的两个字段以记录本身为准。
  final record = box.get(key)!;
  final id = record['videoId'];
  final site = record['siteKey'];
  if (id is! String || site is! String || key != '${id}_$site') return null;
  return videoStorageKey(id, site);
});
