import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/features/player/engine/native_engine.dart';

void main() {
  const url = 'https://cdn.example.com/video/master.m3u8';
  const variants = '''
#EXTM3U
#EXT-X-STREAM-INF:BANDWIDTH=1500000,RESOLUTION=1280x720
720/index.m3u8
#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1920x1080
1080/index.m3u8
''';

  test('普通多码率 master 保留手选画质和相对地址解析', () {
    final parsed = NativeEngine.parseMasterPlaylist(variants, url);
    expect(parsed.qualities.map((q) => q.height), [1080, 720]);
    expect(
      parsed.urls[parsed.qualities.first.id],
      'https://cdn.example.com/video/1080/index.m3u8',
    );
  });

  for (final type in ['AUDIO', 'SUBTITLES']) {
    test('独立 $type 声明在变体之后也不暴露子列表', () {
      final parsed = NativeEngine.parseMasterPlaylist(
        '$variants#EXT-X-MEDIA:TYPE=$type,GROUP-ID="g",NAME="中文",URI="zh.m3u8"',
        url,
      );
      expect(parsed.qualities, isEmpty);
      expect(parsed.urls, isEmpty);
    });

    test('只有某一档引用 $type 媒体组也保留 master', () {
      final parsed = NativeEngine.parseMasterPlaylist(
        variants.replaceFirst('1280x720', '1280x720,$type="g"'),
        url,
      );
      expect(parsed.qualities, isEmpty);
      expect(parsed.urls, isEmpty);
    });
  }
}
