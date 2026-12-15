import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/magnet/magnet_fast_start.dart';

const _length = (8 << 20) + 13;
const _directory = 18;
const _tags = _directory + 6 + 17;

Uint8List _header() {
  List<int> entry(int id, int position) => [
    0x4d,
    0xbb,
    0x8e,
    0x53,
    0xab,
    0x84,
    ...(ByteData(4)..setUint32(0, id)).buffer.asUint8List(),
    0x53,
    0xac,
    0x84,
    ...(ByteData(4)..setUint32(0, position)).buffer.asUint8List(),
  ];
  return Uint8List.fromList([
    0x1a, 0x45, 0xdf, 0xa3, 0x80, // EBML
    0x18, 0x53, 0x80, 0x67, 0x10, 0x80, 0, 0, // Segment
    0x11, 0x4d, 0x9b, 0x74, 0xb9, // SeekHead
    0xbf, 0x84, 0, 0, 0, 0, // CRC
    ...entry(0x1c53bb6b, 0x7f0000), // Cues
    ...entry(0x1254c367, 0x7ff000), // Tags
    ...entry(0x1654ae6b, 0x1000), // Tracks
    ...List.generate(8192, (i) => i & 255),
  ]);
}

Future<List<int>> _read(Iterable<List<int>> chunks) => matroskaFastStart(
  Stream.fromIterable(chunks),
  _length,
).expand((bytes) => bytes).toList();

void main() {
  test('只移除尾部 Tags 引用，Cues、轨道和后续数据不移动；原始缓存不变', () async {
    final input = _header();
    final expected = _header()
      ..setAll(_tags, [0xec, 0x40, 0x0e])
      ..setAll(_directory + 2, [0xee, 0xeb, 0x28, 0x9c]);
    expect(await _read([input]), expected);
    expect(
      await _read([
        input.sublist(0, 1),
        input.sublist(1, _tags + 1),
        input.sublist(_tags + 1, 4096),
        input.sublist(4096),
      ]),
      expected,
    );
    expect(input, _header());
  });

  test('目录不完整、未知长度、标签在片头或不是 MKV 时原样透传', () async {
    for (final bytes in [
      _header().sublist(0, 50),
      _header()..[0] = 0,
      _header()..[9] = 0xff,
      _header()..[_directory - 1] = 0xfe,
      _header()..[_tags + 2] = 0xfe,
      _header()..[_tags + 13] = 0x80,
      _header()..[_tags + 14] = 0x00,
      _header()..[_tags + 6] = 0x19, // Attachments，不能丢字体
    ]) {
      expect(await _read([bytes]), bytes);
    }
  });

  test('文件尾和 EOF 都没到时就把可播放的前缀交给播放器', () async {
    final source = StreamController<List<int>>();
    final body = matroskaFastStart(source.stream, _length);
    final first = body.first;
    source.add(_header().sublist(0, 4096));
    final prefix = await first.timeout(const Duration(seconds: 1));
    expect(prefix, hasLength(4096));
    expect(prefix[_tags], 0xec);
    expect(source.hasListener, isFalse);
    await source.close();
  });
}
