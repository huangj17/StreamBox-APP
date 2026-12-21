import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/features/player/engine/mpv_error_watch.dart';

void main() {
  MpvErrorKind kind(String prefix, String text, {String level = 'error'}) =>
      classifyMpvError(prefix: prefix, level: level, text: text);

  test('libmpv 能自己恢复的错误和放不下去的错误分开', () {
    for (final (prefix, text) in [
      // 显卡不支持这个片子的硬解，接着会改用软解
      ('vd', 'Failed to allocate hw frames.'),
      ('vd', 'Could not copy back hardware decoded frame.'),
      ('ad', 'Error decoding audio.'),
      ('cplayer', 'Could not open/initialize audio device -> no sound.'),
      ('cplayer', 'Cannot seek in this stream.'),
      ('stream', 'Cannot seek backward in linear streams!'),
    ]) {
      expect(kind(prefix, text), MpvErrorKind.recoverable, reason: text);
    }
    for (final (prefix, text) in [
      ('vd', "Failed to initialize a decoder for codec 'vvc'."),
      ('stream', 'Failed to open http://127.0.0.1:1/private-media/x.'),
      ('cplayer', 'Failed to recognize file format.'),
      ('ffmpeg', 'tcp: Connection to tcp://127.0.0.1:1 failed'),
      ('file', 'Cannot open file'),
    ]) {
      expect(kind(prefix, text), MpvErrorKind.fatal, reason: text);
    }
    expect(
      kind('ad', "Failed to initialize a decoder for codec 'truehd'."),
      MpvErrorKind.silentAudio,
    );
    expect(kind('ffmpeg/video', 'hevc: error'), MpvErrorKind.ignored);
    expect(kind('ffmpeg', 'https: HTTP error 404'), MpvErrorKind.ignored);
    expect(
      kind('vd', 'Error while decoding frame!', level: 'warn'),
      MpvErrorKind.ignored,
    );
  });

  test('写进日志的错误不带地址', () {
    expect(
      MpvErrorWatch.withoutUrls('Failed to open http://127.0.0.1:1/p/token.'),
      'Failed to open <地址>',
    );
  });

  group('等待恢复', () {
    late List<String> failures;
    late int silent;
    late bool playing;
    late MpvErrorWatch watch;
    setUp(() {
      failures = [];
      silent = 0;
      playing = true;
      watch = MpvErrorWatch(
        patience: const Duration(seconds: 15),
        isPlaying: () => playing,
        onFailed: failures.add,
        onSilentAudio: () => silent++,
      );
    });

    void hwdecFailed() => watch.log(
      prefix: 'vd',
      level: 'error',
      text: 'Failed to allocate hw frames.',
    );
    Future<void> advance(WidgetTester t, int fromMs) async {
      for (var i = 0; i < 4; i++) {
        watch.observe(Duration(milliseconds: fromMs + i * 250));
        await t.pump(const Duration(milliseconds: 250));
      }
    }

    testWidgets('改用软解后接着放，不算失败；之后再出错重新计时', (t) async {
      hwdecFailed();
      await advance(t, 60000);
      await t.pump(const Duration(minutes: 1));
      expect(failures, isEmpty);
      hwdecFailed();
      await t.pump(const Duration(seconds: 16));
      expect(failures, hasLength(1));
    });

    testWidgets('报错后画面不动，15 秒后只报一次失败', (t) async {
      hwdecFailed();
      watch.observe(const Duration(seconds: 60));
      await t.pump(const Duration(seconds: 10));
      hwdecFailed();
      watch.observe(const Duration(seconds: 60));
      expect(failures, isEmpty);
      await t.pump(const Duration(seconds: 6));
      expect(failures, hasLength(1));
      await t.pump(const Duration(minutes: 1));
      expect(failures, hasLength(1));
    });

    testWidgets('只跳转、不往前走不算恢复', (t) async {
      hwdecFailed();
      for (final s in [60, 600, 30]) {
        watch.observe(Duration(seconds: s));
      }
      await t.pump(const Duration(seconds: 16));
      expect(failures, hasLength(1));
    });

    testWidgets('暂停期间不报失败，继续播放后再等', (t) async {
      hwdecFailed();
      playing = false;
      await t.pump(const Duration(minutes: 5));
      expect(failures, isEmpty);
      playing = true;
      await t.pump(const Duration(seconds: 16));
      expect(failures, hasLength(1));
    });

    testWidgets('致命错误马上报；没有音频解码器只提示没声音', (t) async {
      watch.log(
        prefix: 'ad',
        level: 'error',
        text: "Failed to initialize a decoder for codec 'truehd'.",
      );
      await t.pump(const Duration(minutes: 1));
      expect(silent, 1);
      expect(failures, isEmpty);
      hwdecFailed();
      watch.log(
        prefix: 'cplayer',
        level: 'error',
        text: 'Failed to recognize file format.',
      );
      expect(failures, ['Failed to recognize file format.']);
      await t.pump(const Duration(minutes: 1));
      expect(failures, hasLength(1));
    });

    testWidgets('关闭播放器后不再报', (t) async {
      hwdecFailed();
      watch.cancel();
      await t.pump(const Duration(minutes: 1));
      expect(failures, isEmpty);
    });
  });
}
