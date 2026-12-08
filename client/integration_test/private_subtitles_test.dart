// Run with private_subtitles_runner.py; it generates the media and owns the fixture.
// Android TV plays an MKV through ExoPlayer, iOS an MP4 with timed text through libmpv.
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/player/engine/subtitle_cue_view.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';

import '../test/support/fake_live.dart' show FakeLiveSettings;
import '../test/support/sb_harness.dart';

const _auth = {'Authorization': 'Bearer streambox-fixture-only'};
const _fixture = String.fromEnvironment('PRIVATE_SUBTITLE_FIXTURE');

Uri get _base => Uri.parse(_fixture);

/// 只把服务器换成本机文件：播放页、私人 relay、ExoPlayer 和字幕通道都是真的。
class _FixtureAdapter extends Fake implements PrivateAdapter {
  @override
  Uri get requestRoot => _base;
  @override
  Map<String, String> get headers => _auth;
  @override
  Future<PrivateStream> resolve(PrivateItem item) async => PrivateStream(
    _base.resolve(Platform.isAndroid ? 'movie.mkv' : 'movie.mp4'),
  );
  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async {}
}

class _FixtureStore extends PrivateStore {
  @override
  Future<void> checkpoint(String id, PrivateItem item) async {}
}

Future<void> _until(
  WidgetTester tester,
  bool Function() condition,
  String reason, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final timer = Stopwatch()..start();
  while (!condition() && timer.elapsed < timeout) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(condition(), isTrue, reason: reason);
}

/// 画面上字幕层里现在的文字（描边、填色两层只取一份）。Android 是
/// ExoPlayer 的 [SubtitleCueView]，iOS 私人播放走 libmpv，是 media_kit 的
/// [SubtitleView]（没有字幕时也画一个空文本）。
Set<String> _shown(WidgetTester tester) => {
  for (final layer in [
    find.byType(SubtitleCueView),
    find.byType(SubtitleView),
  ])
    for (final e
        in find
            .descendant(of: layer, matching: find.byType(RichText))
            .evaluate())
      if ((e.widget as RichText).text.toPlainText() case final text
          when text.trim().isNotEmpty)
        text,
};

Future<void> _wait(WidgetTester tester, Duration d) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < d) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// 让 runner 截一张图：打出标记后保持画面几秒。
Future<void> _screenshot(WidgetTester tester, String name) async {
  debugPrint('SUBTITLE_SCREENSHOT $name');
  await _wait(tester, const Duration(seconds: 3));
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _wait(tester, const Duration(milliseconds: 600));
}

/// 等目标出现、抽屉动画走完再点
Future<void> _tap(WidgetTester tester, Finder finder) async {
  await _until(
    tester,
    () => finder.evaluate().isNotEmpty,
    'waiting for $finder',
    timeout: const Duration(seconds: 5),
  );
  await _wait(tester, const Duration(milliseconds: 500));
  await tester.tap(finder);
  await _wait(tester, const Duration(milliseconds: 800));
}

/// 打开播放设置 › 字幕，按名称选一项
Future<void> _pick(WidgetTester tester, String label) async {
  await _press(tester, LogicalKeyboardKey.contextMenu);
  await _tap(tester, find.byKey(const ValueKey('private-setting-subtitles')));
  await _tap(tester, find.text(label).last);
}

Future<void> _expectShown(WidgetTester t, String prefix, String name) async {
  bool only() =>
      _shown(t).any((s) => s.startsWith(prefix)) &&
      _shown(t).every((s) => s.startsWith(prefix));
  final timer = Stopwatch()..start();
  while (!only() && timer.elapsed < const Duration(seconds: 20)) {
    await t.pump(const Duration(milliseconds: 100));
  }
  if (!only()) {
    final button = find.byKey(const ValueKey('private-player-subtitles'));
    debugPrint(
      'SUBTITLE_DEBUG drawer=${find.text('文件自带的字幕').evaluate().isNotEmpty} '
      'settings=${find.text('播放设置').evaluate().isNotEmpty} '
      'button=${button.evaluate().isEmpty ? '-' : [for (final e in find.descendant(of: button, matching: find.byType(Text)).evaluate()) (e.widget as Text).data]}',
    );
    await _screenshot(t, 'failure');
  }
  expect(
    only(),
    isTrue,
    reason: 'switching to $name shows only its cues; shown=${_shown(t)}',
  );
  debugPrint('SUBTITLE_SHOWN $name ${_shown(t)}');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  if (_fixture.isEmpty) {
    test(
      'Embedded subtitles require the generated media fixture',
      () {},
      skip:
          'Run integration_test/private_subtitles_runner.py with an Android TV serial or --ios.',
    );
    return;
  }

  testWidgets('内嵌字幕在播放设置里列出、切换并画在画面上', (t) async {
    final android = Platform.isAndroid;
    // The test entry point bypasses main(); iOS private playback uses libmpv.
    if (!android) MediaKit.ensureInitialized();
    final account = PrivateConnection(
      id: 'test',
      name: 'TV',
      kind: PrivateKind.webdav,
      base: _base,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          privateStoreProvider.overrideWithValue(_FixtureStore()),
          privateAdapterProvider(account).overrideWithValue(_FixtureAdapter()),
          playerSettingsStorageProvider.overrideWithValue(FakeLiveSettings()),
        ],
        child: sbTestApp(
          home: PrivatePlayerScreen(
            connection: account,
            item: const PrivateItem(
              id: 'movie',
              title: '多字幕测试',
              kind: MediaKind.movie,
            ),
          ),
        ),
      ),
    );

    if (android) {
      // 自动：中文 SRT 带默认标记，ExoPlayer 自己选上
      await _expectShown(t, '中文字幕', 'auto (default-flagged Chinese)');
      await _screenshot(t, 'auto_zh');
    } else {
      // libmpv 的自动选择看轨道的默认标记和语言，这里不假定它选哪条
      await _wait(t, const Duration(seconds: 4));
    }

    await _press(t, LogicalKeyboardKey.contextMenu);
    expect(find.text('播放设置'), findsOneWidget);
    final row = find.byKey(const ValueKey('private-setting-subtitles'));
    expect(row, findsOneWidget, reason: '字幕 row appears in 播放设置');
    await _tap(t, row);
    expect(find.text('文件自带的字幕'), findsOneWidget);
    final labels = android
        ? ['中文 · SRT', '中文 · ASS', 'English Styled', '日文']
        : ['中文', '英文', '日文'];
    for (final label in ['自动', '关闭', ...labels]) {
      expect(find.text(label), findsWidgets, reason: 'option $label');
    }
    await _screenshot(t, 'drawer');
    // 抽屉还开着：直接选第一条要换的
    if (android) {
      await _tap(t, find.text('中文 · ASS').last);
      await _expectShown(t, '简体特效', 'Chinese ASS');
      await _pick(t, 'English Styled');
      await _expectShown(t, 'English line', 'English ASS');
    } else {
      await _tap(t, find.text('中文').last);
      await _expectShown(t, '中文字幕', 'Chinese');
      await _pick(t, '英文');
      await _expectShown(t, 'English line', 'English');
    }
    await _wait(t, const Duration(seconds: 5)); // 等控件自动隐藏
    await _screenshot(t, 'english');

    await _pick(t, '日文');
    await _expectShown(t, '日本語字幕', 'Japanese');

    await _press(t, LogicalKeyboardKey.contextMenu);
    await _tap(t, find.byKey(const ValueKey('private-setting-subtitles')));
    await _tap(t, find.byKey(const ValueKey('private-subtitle-off')));
    await _until(t, () => _shown(t).isEmpty, 'off hides all cues');
    await _wait(t, const Duration(seconds: 4));
    expect(_shown(t), isEmpty, reason: 'no cue comes back while off');
    debugPrint('SUBTITLE_OFF shown=${_shown(t)}');

    await t.pumpWidget(const SizedBox());
    await _wait(t, const Duration(seconds: 1));
  });
}
