part of 'store.dart';

class _Checkpoint {
  _Checkpoint(this.id, this.item);
  final String id;
  PrivateItem item;
  late final Future<void> done;
}

const _historyPrefix = 'history:';

String _historyKey(String id, String itemId) =>
    '$_historyPrefix${storageKeyFor([id, itemId])}';

Map<String, dynamic> _historyRow(
  String id,
  int order,
  Map<String, dynamic> item,
) => {'account': id, 'order': order, ...item};

Iterable<String> _historyKeys(Box<Map> box) =>
    box.keys.whereType<String>().where((k) => k.startsWith(_historyPrefix));

Future<int> _restoreHistory(
  Box<Map> box,
  Map<String, _Account> accounts,
) async {
  // Copy before dropping inline histories from state2. If interrupted, replay
  // only missing rows: a newer checkpoint must win over the recovery copy.
  final missing = <String, Map>{};
  for (final entry in accounts.entries) {
    final history = entry.value.history;
    for (final (index, item) in history.indexed) {
      final key = _historyKey(entry.key, item.id);
      if (box.get(key) == null) {
        missing[key] ??= _historyRow(entry.key, -index, item.toMap());
      }
    }
  }
  if (missing.isNotEmpty) {
    await box.putAll(missing);
    await box.flush();
  }

  // Hive sorts keys, not writes. Logical order survives rapid updates, clock
  // changes and compaction; migrated items retain their original list order.
  var latest = 0;
  final rows = <String, List<Map>>{};
  for (final key in _historyKeys(box)) {
    final row = box.get(key)!;
    final id = row['account'] as String;
    if (!accounts.containsKey(id)) continue;
    (rows[id] ??= []).add(row);
    latest = max(latest, row['order'] as int);
  }
  for (final entry in rows.entries) {
    entry.value.sort(
      (a, b) => (b['order'] as int).compareTo(a['order'] as int),
    );
    accounts[entry.key]!.history
      ..clear()
      ..addAll(entry.value.map(PrivateItem.fromMap));
  }
  return latest;
}

Future<void> _deleteRetiredHistory(Box<Map> box, Set<String> retired) async {
  final keys = _historyKeys(
    box,
  ).where((key) => retired.contains(box.get(key)?['account'])).toList();
  if (keys.isNotEmpty) await box.deleteAll(keys);
}
