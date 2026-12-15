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
  Future<void> touch(
    String infoHash, {
    int? downloaded,
    bool resetSize = false,
  }) async {
    try {
      final dir = await folderFor(infoHash);
      final f = File(_join(dir.path, _usedName));
      final bytes = downloaded ?? (resetSize ? null : await _recorded(f));
      // 后台淘汰可能同时读标记，不能让它读到截断中的文件并按稀疏文件全长淘汰。
      final pending = File('${f.path}.tmp');
      await pending.writeAsString(
        '${DateTime.now().toUtc().toIso8601String()}\n${bytes ?? ''}\n',
      );
      await pending.rename(f.path);
    } catch (_) {}
  }

  /// `.streambox-used` 第二行记的已下载字节数；旧标记或损坏的记录需要重新计量。
  static Future<int?> _recorded(File f) async {
    try {
      final lines = await f.readAsLines();
      final bytes = lines.length > 1 ? int.tryParse(lines[1].trim()) : null;
      return bytes != null && bytes >= 0 ? bytes : null;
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
      try {
        // 正常放手过的种子只读根标记，不遍历整季的文件（含稀疏文件）。
        final marker = File(_join(e.path, _usedName));
        final hasMarker =
            await FileSystemEntity.type(marker.path, followLinks: false) ==
            FileSystemEntityType.file;
        final recorded = hasMarker ? await _recorded(marker) : null;
        out.add((
          infoHash: name,
          bytes: recorded ?? await _fileBytes(e),
          used: hasMarker
              ? await marker.lastModified()
              : (await e.stat()).modified,
        ));
      } on FileSystemException {
        continue;
      }
    }
    return out;
  }

  static Future<int> _fileBytes(Directory dir) async {
    var bytes = 0;
    await for (final file in dir.list(recursive: true, followLinks: false)) {
      if (file is File) bytes += await file.length();
    }
    return bytes;
  }

  Future<int> size() async =>
      (await entries()).fold<int>(0, (sum, e) => sum + e.bytes);

  /// 只删指定视频，不能用合集的 infoHash 直接删掉整季。路径来自种子，
  /// 逐层确认是缓存目录下的真实目录和普通文件，不跟随符号链接。
  Future<bool> removeVideo(String infoHash, String relativePath) async {
    if (!_hash.hasMatch(infoHash)) return false;
    final parts = relativePath.split('/');
    if (parts.any(
      (part) =>
          part.isEmpty ||
          part == '.' ||
          part == '..' ||
          part.contains(RegExp(r'[\\:\x00]')) ||
          part.toLowerCase().startsWith('.streambox'),
    )) {
      return false;
    }
    try {
      var path = (await root()).path;
      for (final dir in [infoHash, ...parts.take(parts.length - 1)]) {
        path = _join(path, dir);
        if (await FileSystemEntity.type(path, followLinks: false) !=
            FileSystemEntityType.directory) {
          return false;
        }
      }
      final file = File(_join(path, parts.last));
      if (await FileSystemEntity.type(file.path, followLinks: false) !=
          FileSystemEntityType.file) {
        return false;
      }
      await file.delete();
      return true;
    } on FileSystemException {
      return false;
    }
  }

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
