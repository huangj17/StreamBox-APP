import 'dart:async';
import 'dart:typed_data';

/// mpv 0.36 会把单独的 Cues 留到 seek 时读取；如果 SeekHead 还引用了片尾
/// Tags，则会在首帧前跳到片尾读两者。只在磁力从头播放的中转副本里，把
/// 这个可选标签的目录项换成等长的 EBML Void。保留 Cues、轨道、字体、
/// 章节和所有文件偏移；不修改 rqbit 校验过的文件。
Stream<List<int>> matroskaFastStart(Stream<List<int>> source, int fileLength) {
  const limit = 4096;
  final prefix = BytesBuilder();
  var passed = false;
  return source.transform(
    StreamTransformer.fromHandlers(
      handleData: (chunk, sink) {
        if (passed) {
          sink.add(chunk);
          return;
        }
        final take = chunk.length.clamp(0, limit - prefix.length);
        if (take > 0) {
          prefix.add(chunk.length == take ? chunk : chunk.sublist(0, take));
        }
        if (prefix.length < limit) return;
        passed = true;
        final bytes = prefix.takeBytes();
        _skipTailTags(bytes, fileLength);
        sink.add(bytes);
        if (take < chunk.length) sink.add(chunk.sublist(take));
      },
      handleDone: (sink) {
        if (prefix.isNotEmpty) sink.add(prefix.takeBytes());
        sink.close();
      },
    ),
  );
}

typedef _Element = ({int id, int start, int payload, int end});

void _skipTailTags(Uint8List data, int fileLength) {
  final reader = _Ebml(data);
  try {
    final header = reader.element(0);
    if (header.id != 0x1a45dfa3) return;
    final segment = reader.element(header.end);
    if (segment.id != 0x18538067 || segment.end > fileLength) return;
    final directory = reader.element(segment.payload);
    if (directory.id != 0x114d9b74 ||
        directory.end > data.length ||
        directory.end > segment.end) {
      return;
    }
    _Element? tags;
    _Element? checksum;
    for (final entry in reader.children(directory)) {
      if (entry.id == 0xbf) {
        if (entry.start != directory.payload ||
            entry.end - entry.payload != 4) {
          return;
        }
        checksum = entry;
      }
      if (entry.id != 0x4dbb) continue; // Seek
      int? id, position;
      for (final field in reader.children(entry)) {
        if (field.id == 0x53ab) {
          if (id != null || field.end - field.payload > 4) return;
          id = reader.uint(field.payload, field.end);
        }
        if (field.id == 0x53ac) {
          if (position != null) return;
          position = reader.uint(field.payload, field.end);
        }
      }
      if (id != 0x1254c367 || position == null) continue; // Tags
      final offset = segment.payload + position;
      if (offset >= fileLength ~/ 2 && offset < segment.end) tags = entry;
    }
    if (tags == null) return;
    // 2 字节 Seek ID + 至少 1 字节长度 → 1 字节 Void ID + 2 字节长度。
    final size = tags.end - tags.start - 3;
    data[tags.start] = 0xec;
    data[tags.start + 1] = 0x40 | (size >> 8);
    data[tags.start + 2] = size & 0xff;
    if (checksum != null) {
      var crc = 0xffffffff;
      for (var i = checksum.end; i < directory.end; i++) {
        crc ^= data[i];
        for (var j = 0; j < 8; j++) {
          crc = (crc >> 1) ^ (crc.isOdd ? 0xedb88320 : 0);
        }
      }
      ByteData.sublistView(
        data,
      ).setUint32(checksum.payload, crc ^ 0xffffffff, Endian.little);
    }
  } on FormatException {
    // 未知长度、目录不完整或结构不符：仍由播放器按原样处理。
  }
}

/// 只读固定层级的目录，不扫描媒体载荷。每个子元素必须完全落在父元素内。
class _Ebml {
  const _Ebml(this.data);
  final Uint8List data;

  int uint(int start, int end) {
    if (end <= start || end > data.length || end - start > 8) {
      throw const FormatException();
    }
    var value = 0;
    for (var i = start; i < end; i++) {
      value = (value << 8) | data[i];
    }
    return value;
  }

  int _width(int start) {
    if (start >= data.length || data[start] == 0) throw const FormatException();
    return 9 - data[start].bitLength;
  }

  _Element element(int start) {
    final idSize = _width(start);
    if (idSize > 4) throw const FormatException();
    final lengthStart = start + idSize;
    final width = _width(lengthStart);
    final payload = lengthStart + width;
    final mask = (1 << (7 * width)) - 1;
    final length = uint(lengthStart, payload) & mask;
    if (length == mask) throw const FormatException();
    return (
      id: uint(start, lengthStart),
      start: start,
      payload: payload,
      end: payload + length,
    );
  }

  Iterable<_Element> children(_Element parent) sync* {
    var pos = parent.payload;
    while (pos < parent.end) {
      final child = element(pos);
      if (child.end > parent.end) throw const FormatException();
      yield child;
      pos = child.end;
    }
  }
}
