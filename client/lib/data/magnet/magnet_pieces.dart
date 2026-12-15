import 'dart:typed_data';

/// 当前文件已校验的字节数和各段在文件内的位置（0–1，右端不含）。
typedef MagnetPieces = ({int bytes, List<(double, double)> ranges});

extension MagnetPieceGaps on MagnetPieces {
  /// 在文件内的 [start, end) 找第一个未校验字节。已连续缓存到窗口末尾则不用预读。
  int? firstMissing(int length, int start, int end) {
    var cursor = start;
    for (final (left, right) in ranges) {
      final after = (right * length).round();
      if (after <= cursor) continue;
      if ((left * length).round() > cursor) break;
      cursor = after;
      if (cursor >= end) return null;
    }
    return cursor < end ? cursor : null;
  }
}

/// rqbit 的位图覆盖整个种子。分片可能跨越文件边界，最后一片也可能不满。
class MagnetPieceLayout {
  const MagnetPieceLayout._(this._size, this._offset, this._length, this.count);

  final int _size, _offset, _length;
  final int count;

  static MagnetPieceLayout? fromTorrent(
    Uint8List torrent, {
    required int offset,
    required int length,
    required int total,
  }) {
    if (offset < 0 || length <= 0 || offset + length > total) return null;
    final reader = _TorrentReader(torrent);
    try {
      reader.enter('info');
      reader.enter('piece length');
      if (reader.next() != 0x69) return null; // i<number>e
      final size = reader.number(0x65);
      if (size <= 0) return null;
      return MagnetPieceLayout._(size, offset, length, 1 + (total - 1) ~/ size);
    } on FormatException {
      return null;
    }
  }

  MagnetPieces? map(Uint8List bits) {
    if (bits.length != (count + 7) ~/ 8) return null;
    final first = _offset ~/ _size;
    final last = (_offset + _length - 1) ~/ _size;
    final ranges = <(double, double)>[];
    var bytes = 0;
    int? start;
    // rqbit 的 BitSlice<u8, Msb0>：每字节最高位对应最前一个分片。
    for (var i = first; i <= last; i++) {
      final have = bits[i >> 3] & (0x80 >> (i & 7)) != 0;
      if (have) start ??= i == first ? 0 : i * _size - _offset;
      if (start != null && (!have || i == last)) {
        final end = have ? _length : i * _size - _offset;
        ranges.add((start / _length, end / _length));
        bytes += end - start;
        start = null;
      }
    }
    return (bytes: bytes, ranges: ranges);
  }
}

/// 只在 bencode 字典中查指定的键，按长度跳过文件名、二进制哈希等值。
/// 不能用全文搜索：文件名和注释里也可能出现「piece length」。
class _TorrentReader {
  _TorrentReader(this.data);
  final Uint8List data;
  int pos = 0;

  int next() {
    if (pos >= data.length) throw const FormatException();
    return data[pos++];
  }

  int number(int delimiter) {
    final start = pos;
    var value = 0;
    while (true) {
      final c = next();
      if (c == delimiter && pos > start + 1) return value;
      if (c < 48 || c > 57 || pos - start > 18) throw const FormatException();
      value = value * 10 + c - 48;
    }
  }

  void enter(String key) {
    if (next() != 0x64) throw const FormatException(); // d
    while (true) {
      final length = number(0x3a); // :
      final start = pos;
      pos += length;
      if (pos > data.length) throw const FormatException();
      if (length == key.length &&
          String.fromCharCodes(data, start, pos) == key) {
        return;
      }
      _skip(0);
    }
  }

  void _skip(int depth) {
    if (depth > 64) throw const FormatException();
    final c = next();
    if (c == 0x64 || c == 0x6c) {
      // dictionary / list
      while (next() != 0x65) {
        pos--;
        _skip(depth + 1);
      }
    } else if (c == 0x69) {
      // integer
      while (next() != 0x65) {}
    } else {
      pos--;
      final length = number(0x3a);
      pos += length;
    }
  }
}
