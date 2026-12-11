import 'dart:io';
import 'dart:typed_data';

/// 边下边播的缓存：`<根目录>/<infohash>/`，每个种子一个目录（rqbit 的
/// output_folder）。目录里另放两个小文件：
/// - `.streambox-used`：修改时间 = 最近一次播放（按它淘汰）；第二行是放手时
///   rqbit 报的已下载字节数；
/// - `.streambox.torrent`：种子文件（下次不用再等元数据）。
///
/// 大小优先用记下的已下载字节数：rqbit 把文件建成完整长度（稀疏文件），按
/// 文件长度算会把没下载的部分也算进去。没记过时才按文件长度算（偏大，淘汰
/// 偏早，不会偏晚）。
class MagnetCache {
  MagnetCache(this._root);

  final Future<Directory> Function() _root;

  static const _usedName = '.streambox-used';
  static const _torrentName = '.streambox.torrent';
  static final _hash = RegExp(r'^[0-9a-f]{40}$');

  Future<Directory> root() async {
    final dir = await _root();
    await dir.create(recursive: true);
    return dir;
  }

  static String _join(String a, String b) => '$a${Platform.pathSeparator}$b';

  /// 这个种子的下载目录（不存在时创建）
  Future<Directory> folderFor(String infoHash) async {
    assert(_hash.hasMatch(infoHash));
    final dir = Directory(_join((await root()).path, infoHash));
    await dir.create(recursive: true);
    return dir;
  }

  /// 记一下刚用过；[downloaded]：rqbit 报的已下载字节数（不给时留着上次记的）
  Future<void> touch(String infoHash, {int? downloaded}) async {
    try {
      final dir = await folderFor(infoHash);
      final f = File(_join(dir.path, _usedName));
      final bytes = downloaded ?? await _recorded(f);
      await f.writeAsString(
        '${DateTime.now().toUtc().toIso8601String()}\n${bytes ?? ''}\n',
      );
    } catch (_) {}
  }

  /// `.streambox-used` 第二行记的已下载字节数
  static Future<int?> _recorded(File f) async {
    try {
      if (!await f.exists()) return null;
      final lines = await f.readAsLines();
      return lines.length > 1 ? int.tryParse(lines[1].trim()) : null;
    } catch (_) {
      return null;
    }
  }

  Future<Uint8List?> torrentFile(String infoHash) async {
    try {
      final dir = _join((await root()).path, infoHash);
      final f = File(_join(dir, _torrentName));
      return await f.exists() ? await f.readAsBytes() : null;
    } catch (_) {
      return null;
    }
  }

  Future<void> saveTorrentFile(String infoHash, Uint8List bytes) async {
    try {
      final dir = await folderFor(infoHash);
      await File(
        _join(dir.path, _torrentName),
      ).writeAsBytes(bytes, flush: true);
    } catch (_) {}
  }

  /// 缓存里的种子：info hash、大小、最近使用时间
  Future<List<({String infoHash, int bytes, DateTime used})>> entries() async {
    final dir = await root();
    final out = <({String infoHash, int bytes, DateTime used})>[];
    await for (final e in dir.list(followLinks: false)) {
      if (e is! Directory) continue;
      final name = e.path.split(Platform.pathSeparator).last;
      if (!_hash.hasMatch(name)) continue;
      var bytes = 0;
      int? recorded;
      DateTime? used;
      try {
        await for (final f in e.list(recursive: true, followLinks: false)) {
          if (f is! File) continue;
          final stat = await f.stat();
          if (f.path.endsWith(_usedName)) {
            used = stat.modified;
            recorded = await _recorded(f);
          }
          bytes += stat.size;
        }
        used ??= (await e.stat()).modified;
      } catch (_) {
        continue;
      }
      out.add((
        infoHash: name,
        bytes: recorded == null ? bytes : (recorded < bytes ? recorded : bytes),
        used: used,
      ));
    }
    return out;
  }

  Future<int> size() async =>
      (await entries()).fold<int>(0, (sum, e) => sum + e.bytes);

  /// 超过 [limitBytes] 时挑出要删的种子（最久没用的先删），[keep] 里的不动。
  /// 只挑不删：调用方先让 rqbit 放手再 [remove]。
  Future<List<String>> overflow({
    required int limitBytes,
    Set<String> keep = const {},
  }) async {
    final all = await entries();
    var total = all.fold<int>(0, (sum, e) => sum + e.bytes);
    if (total <= limitBytes) return const [];
    all.sort((a, b) => a.used.compareTo(b.used));
    final out = <String>[];
    for (final e in all) {
      if (total <= limitBytes) break;
      if (keep.contains(e.infoHash)) continue;
      out.add(e.infoHash);
      total -= e.bytes;
    }
    return out;
  }

  Future<void> remove(String infoHash) async {
    if (!_hash.hasMatch(infoHash)) return;
    try {
      final dir = Directory(_join((await root()).path, infoHash));
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }
}
