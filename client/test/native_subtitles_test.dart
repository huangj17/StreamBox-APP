import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/features/player/engine/native_subtitles.dart';
import 'package:streambox/features/player/engine/video_engine.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const method = MethodChannel(NativeSubtitles.channelName);

  group('nativeSubtitleChoices', () {
    test('名称取轨道标题，其次语言；强制轨标出来', () {
      final choices = nativeSubtitleChoices([
        {'id': '2#0', 'label': '简体 特效', 'language': 'zh'},
        {'id': '3#0', 'language': 'en', 'forced': true},
        {'id': '4#0'},
      ]);
      expect(
        [for (final c in choices) (c.id, c.label)],
        [('2#0', '简体 特效'), ('3#0', '英文（强制）'), ('4#0', '字幕 3')],
      );
    });

    test('同名轨道补格式，格式也一样时补序号', () {
      final choices = nativeSubtitleChoices([
        {'id': 'a', 'language': 'zh', 'codec': 'text/x-ssa'},
        {'id': 'b', 'language': 'zh', 'codec': 'application/pgs'},
        {'id': 'c', 'language': 'en', 'codec': 'application/x-subrip'},
        {'id': 'd', 'language': 'en', 'codec': 'application/x-subrip'},
      ]);
      expect(
        [for (final c in choices) c.label],
        ['中文 · ASS', '中文 · PGS', '英文 · SRT 1', '英文 · SRT 2'],
      );
    });
  });

  test('SubtitleCue 解析位置、样式和 Android 有符号颜色', () {
    final cue = SubtitleCue.fromMap({
      'text': '你好 world',
      'spans': [
        {
          'start': 3,
          'end': 8,
          'italic': true,
          'color': 0xFFFFFF00 - 0x100000000,
        },
      ],
      'align': 'start',
      'textSize': 0.07,
      'textSizeType': 0,
      'line': 0.9,
      'lineType': 0,
      'lineAnchor': 2,
      'position': 0.1,
      'positionAnchor': 0,
      'size': 0.8,
    });
    expect(cue.align, TextAlign.start);
    expect(cue.textSize, 0.07);
    expect(cue.line, 0.9);
    expect(cue.lineAnchor, CueAnchor.end);
    expect(cue.positionAnchor, CueAnchor.start);
    expect(cue.spans.single.italic, isTrue);
    expect(cue.spans.single.color, const Color(0xFFFFFF00));
    // 原生像素字号换算不了，用默认字号
    expect(
      SubtitleCue.fromMap({
        'text': 'x',
        'textSize': 40,
        'textSizeType': 2,
      }).textSize,
      isNull,
    );
  });

  group('NativeSubtitles', () {
    late List<MethodCall> calls;
    late bool supported;
    late Map<int, MockStreamHandlerEventSink> sinks;
    late List<int> cancelled;

    void mockPlayer(int id) {
      messenger.setMockStreamHandler(
        EventChannel('${NativeSubtitles.channelName}/$id'),
        MockStreamHandler.inline(
          onListen: (_, events) => sinks[id] = events,
          onCancel: (_) => cancelled.add(id),
        ),
      );
    }

    setUp(() {
      calls = [];
      supported = true;
      sinks = {};
      cancelled = [];
      messenger.setMockMethodCallHandler(method, (call) async {
        calls.add(call);
        return switch (call.method) {
          'attach' => supported,
          'select' => call.arguments['track'] != 'gone',
          _ => null,
        };
      });
      mockPlayer(7);
      mockPlayer(8);
    });

    tearDown(() {
      messenger.setMockMethodCallHandler(method, null);
    });

    test('并发挂接时等待拆除的旧任务不能借用新代次', () async {
      final subs = NativeSubtitles();
      addTearDown(subs.dispose);
      final first = subs.attach(7);
      final second = subs.attach(8);
      expect(await first, isFalse);
      expect(await second, isTrue);
      expect(calls.single.arguments['playerId'], 8);
      expect(sinks.keys, [8]);
    });

    test('换片使尚未完成的原生挂接失效，迟到的会话被释放', () async {
      final subs = NativeSubtitles();
      addTearDown(subs.dispose);
      final pending = Completer<bool>();
      messenger.setMockMethodCallHandler(method, (call) async {
        calls.add(call);
        if (call.method == 'attach') return pending.future;
        return null;
      });
      final first = subs.attach(7);
      await pumpEventQueue();
      expect(calls.single.method, 'attach');
      subs.reset();
      pending.complete(true);
      expect(await first, isFalse);
      expect(calls.last.method, 'detach');
      expect(sinks, isEmpty);
    });

    test('旧会话恢复选轨失败不能覆盖新字幕选择', () async {
      final subs = NativeSubtitles();
      addTearDown(subs.dispose);
      final pending = Completer<bool>();
      messenger.setMockMethodCallHandler(method, (call) async {
        calls.add(call);
        if (call.method == 'select' && call.arguments['track'] == 'old') {
          return pending.future;
        }
        return true;
      });
      await subs.select(const SubtitleChoice(id: 'old', label: '旧'));
      final first = subs.attach(7);
      await pumpEventQueue();
      expect(calls.last.method, 'select');
      subs.reset();
      expect(await subs.attach(8), isTrue);
      await subs.select(const SubtitleChoice(id: 'new', label: '新'));
      pending.complete(false);
      expect(await first, isFalse);
      calls.clear();
      expect(await subs.attach(7), isTrue);
      expect(calls.last.method, 'select');
      expect(calls.last.arguments['track'], 'new');
    });

    test('列出轨道和当前选择，选轨发给原生', () async {
      final subs = NativeSubtitles();
      final lists = <List<SubtitleChoice>>[];
      final current = <SubtitleChoice?>[];
      subs.tracks.listen(lists.add);
      subs.current.listen(current.add);

      expect(await subs.attach(7), isTrue);
      sinks[7]!.success({
        'type': 'tracks',
        'mode': 'auto',
        'tracks': [
          {'id': '1#0', 'language': 'zh', 'selected': true},
          {'id': '2#0', 'language': 'en'},
        ],
      });
      await pumpEventQueue();
      expect([for (final c in lists.last) c.label], ['中文', '英文']);
      expect(current.last, const SubtitleChoice.auto());

      await subs.select(lists.last[1]);
      await subs.select(null);
      await subs.select(const SubtitleChoice.auto());
      expect(
        [
          for (final c in calls.where((c) => c.method == 'select'))
            c.arguments['track'],
        ],
        ['2#0', null, 'auto'],
      );

      sinks[7]!.success({'type': 'tracks', 'mode': 'off', 'tracks': []});
      await pumpEventQueue();
      expect(current.last, isNull);
      await subs.dispose();
    });

    test('原生上报的字幕交给画面', () async {
      final subs = NativeSubtitles();
      await subs.attach(7);
      sinks[7]!.success({
        'type': 'cues',
        'cues': [
          {'text': '第一行'},
          {
            'bitmap': Uint8List.fromList([1, 2, 3]),
            'bitmapWidth': 10,
            'bitmapHeight': 2,
          },
        ],
      });
      await pumpEventQueue();
      expect(subs.cues.value.first.text, '第一行');
      expect(subs.cues.value.last.bitmap, isNotNull);

      await subs.detach();
      expect(subs.cues.value, isEmpty);
      // 先停事件流再拆原生会话
      expect(cancelled, [7]);
      expect(calls.last.method, 'detach');
      await subs.dispose();
    });

    test('重开同一片子后选回用户选的字幕；换片子后恢复自动', () async {
      final subs = NativeSubtitles();
      await subs.attach(7);
      await subs.select(const SubtitleChoice(id: '2#0', label: '英文'));
      calls.clear();

      await subs.attach(8);
      expect(
        [for (final c in calls) (c.method, c.arguments['playerId'])],
        [('detach', 7), ('attach', 8), ('select', 8)],
      );
      expect(calls.last.arguments['track'], '2#0');

      subs.reset();
      calls.clear();
      await subs.attach(7);
      expect(calls.where((c) => c.method == 'select'), isEmpty);
      await subs.dispose();
    });

    test('选的轨道没了时报错，重开时交还自动', () async {
      final subs = NativeSubtitles();
      await subs.attach(7);
      await expectLater(
        subs.select(const SubtitleChoice(id: 'gone', label: 'x')),
        throwsStateError,
      );
      calls.clear();
      await subs.attach(8);
      calls.clear();
      await subs.attach(7);
      expect(calls.where((c) => c.method == 'select'), isEmpty);
      await subs.dispose();
    });

    test('平台不支持时没有字幕入口', () async {
      supported = false;
      final subs = NativeSubtitles();
      final lists = <List<SubtitleChoice>>[];
      subs.tracks.listen(lists.add);
      expect(await subs.attach(7), isFalse);
      expect(sinks, isEmpty);
      // 选择只记下来，不发给原生
      await subs.select(null);
      expect(calls.where((c) => c.method == 'select'), isEmpty);
      await subs.dispose();

      messenger.setMockMethodCallHandler(method, null);
      final missing = NativeSubtitles();
      expect(await missing.attach(7), isFalse);
      await missing.dispose();
    });
  });
}
