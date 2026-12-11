import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive/hive.dart';

/// 磁力片子看到哪了（本机），按 索引作品 id + 季 + 集 记。
class MagnetProgress {
  const MagnetProgress({
    required this.positionMs,
    required this.durationMs,
    required this.updatedAt,
    this.infoHash,
    this.fileIndex,
  });

  static MagnetProgress? fromMap(Object? v) {
    if (v is! Map) return null;
    final pos = v['p'];
    final dur = v['d'];
    final at = v['t'];
    if (pos is! int || dur is! int || at is! int) return null;
    return MagnetProgress(
      positionMs: pos,
      durationMs: dur,
      updatedAt: DateTime.fromMillisecondsSinceEpoch(at),
      infoHash: v['h'] is String ? v['h'] as String : null,
      fileIndex: v['f'] is int ? v['f'] as int : null,
    );
  }

  final int positionMs;
  final int durationMs;
  final DateTime updatedAt;

  /// 上次播的那条资源（下次先试它）
  final String? infoHash;
  final int? fileIndex;

  /// 看完了（≥ 95%）：再播从头开始
  bool get finished => durationMs > 0 && positionMs >= durationMs * 0.95;

  double get fraction =>
      durationMs <= 0 ? 0 : (positionMs / durationMs).clamp(0.0, 1.0);

  Map<String, Object?> toMap() => {
    'p': positionMs,
    'd': durationMs,
    't': updatedAt.millisecondsSinceEpoch,
    'h': ?infoHash,
    'f': ?fileIndex,
  };
}

/// 磁力播放进度。这一版不进「继续观看」（那里按 CMS 片源记），只给详情页的
/// 磁力分区和磁力播放器续播用。最多留 200 条。
class MagnetProgressStore extends ChangeNotifier {
  MagnetProgressStore.memory() : _box = null;
  MagnetProgressStore._(this._box);

  static const boxName = 'magnet_progress';
  static const limit = 200;

  static Future<MagnetProgressStore> open() async =>
      MagnetProgressStore._(await Hive.openBox(boxName));

  final Box? _box;
  final _memory = <String, Object?>{};

  static String keyOf(String mediaId, int? season, int? episode) =>
      '$mediaId:${season ?? 0}:${episode ?? 0}';

  Iterable<String> get _keys => _box?.keys.whereType<String>() ?? _memory.keys;
  Object? _read(String key) => _box != null ? _box.get(key) : _memory[key];

  MagnetProgress? get(String mediaId, int? season, int? episode) =>
      MagnetProgress.fromMap(_read(keyOf(mediaId, season, episode)));

  Future<void> save(
    String mediaId,
    int? season,
    int? episode,
    MagnetProgress progress,
  ) async {
    final key = keyOf(mediaId, season, episode);
    if (_box != null) {
      await _box.put(key, progress.toMap());
    } else {
      _memory[key] = progress.toMap();
    }
    await _trim();
    notifyListeners();
  }

  /// 这部片子最近看的一集（季、集）
  ({int season, int episode})? lastFor(String mediaId) {
    ({int season, int episode})? best;
    DateTime? bestAt;
    for (final key in _keys) {
      if (!key.startsWith('$mediaId:')) continue;
      final p = MagnetProgress.fromMap(_read(key));
      final parts = key.split(':');
      if (p == null || parts.length != 3) continue;
      if (bestAt == null || p.updatedAt.isAfter(bestAt)) {
        bestAt = p.updatedAt;
        best = (season: int.parse(parts[1]), episode: int.parse(parts[2]));
      }
    }
    return best;
  }

  Future<void> _trim() async {
    final keys = _keys.toList();
    if (keys.length <= limit) return;
    final dated = [
      for (final k in keys)
        (k, MagnetProgress.fromMap(_read(k))?.updatedAt ?? DateTime(0)),
    ]..sort((a, b) => a.$2.compareTo(b.$2));
    for (final (k, _) in dated.take(keys.length - limit)) {
      if (_box != null) {
        await _box.delete(k);
      } else {
        _memory.remove(k);
      }
    }
  }
}

final magnetProgressStoreProvider = ChangeNotifierProvider<MagnetProgressStore>(
  (ref) => MagnetProgressStore.memory(),
);
