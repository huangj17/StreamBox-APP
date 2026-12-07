import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/features/player/engine/native_subtitles.dart';
import 'package:streambox/features/player/engine/subtitle_cue_view.dart';

/// 1×1 透明 PNG
final _png = Uint8List.fromList(const [
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00,
  0x0A, 0x49, 0x44, 0x41, 0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00, 0x00, 0x00, 0x00, 0x49,
  0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
]);

void main() {
  const area = Size(1600, 900);

  Future<ValueNotifier<List<SubtitleCue>>> pump(
    WidgetTester tester,
    List<SubtitleCue> cues,
  ) async {
    tester.view
      ..physicalSize = area
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final notifier = ValueNotifier(cues);
    addTearDown(notifier.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox.fromSize(
            size: area,
            child: SubtitleCueView(cues: notifier),
          ),
        ),
      ),
    );
    return notifier;
  }

  Rect textRect(WidgetTester tester, String text) =>
      tester.getRect(find.text(text, findRichText: true).last);

  testWidgets('没写位置的字幕在底部居中，多条叠在一起不互相盖住', (tester) async {
    await pump(tester, const [
      SubtitleCue(text: '第一句'),
      SubtitleCue(text: '第二句'),
    ]);
    // 描边一层 + 填色一层
    expect(find.text('第一句', findRichText: true), findsNWidgets(2));
    final first = textRect(tester, '第一句');
    final second = textRect(tester, '第二句');
    expect(second.top, greaterThanOrEqualTo(first.bottom - 0.5));
    expect(
      second.bottom,
      moreOrLessEquals(
        area.height * (1 - SubtitleCueView.bottomPadding),
        epsilon: 1,
      ),
    );
    expect(first.center.dx, moreOrLessEquals(area.width / 2, epsilon: 1));
    // 默认字号随画面高度
    final root =
        tester.widget<RichText>(find.text('第一句', findRichText: true).last).text
            as TextSpan;
    final style = root.children!.single.style!;
    expect(
      style.fontSize,
      moreOrLessEquals(area.height * SubtitleCueView.defaultTextSize),
    );
  });

  testWidgets('写了位置的字幕（ASS 左上角）照位置放', (tester) async {
    await pump(tester, const [
      SubtitleCue(
        text: '左上',
        align: TextAlign.start,
        line: 0.05,
        lineAnchor: CueAnchor.start,
        position: 0.05,
        positionAnchor: CueAnchor.start,
      ),
    ]);
    final rect = textRect(tester, '左上');
    expect(rect.left, moreOrLessEquals(area.width * 0.05, epsilon: 1));
    expect(rect.top, moreOrLessEquals(area.height * 0.05, epsilon: 1));
  });

  testWidgets('图片字幕（PGS）按比例放到原来的位置', (tester) async {
    await pump(tester, [
      SubtitleCue(
        bitmap: _png,
        bitmapWidth: 800,
        bitmapHeight: 100,
        position: 0.25,
        positionAnchor: CueAnchor.start,
        line: 0.8,
        lineAnchor: CueAnchor.start,
        size: 0.5,
        height: 0.1,
      ),
    ]);
    final rect = tester.getRect(find.byKey(const ValueKey('subtitle-bitmap')));
    expect(rect, const Rect.fromLTWH(400, 720, 800, 90));
  });

  testWidgets('字幕清空时什么都不画', (tester) async {
    final cues = await pump(tester, const [SubtitleCue(text: '一句')]);
    expect(find.text('一句', findRichText: true), findsNWidgets(2));
    cues.value = const [];
    await tester.pump();
    expect(find.text('一句', findRichText: true), findsNothing);
  });

  testWidgets('样式段：斜体和颜色只作用在对应的字上', (tester) async {
    await pump(tester, const [
      SubtitleCue(
        text: '普通斜体',
        spans: [
          SubtitleSpanStyle(
            start: 2,
            end: 4,
            italic: true,
            color: Color(0xFFFFFF00),
          ),
        ],
      ),
    ]);
    // Text.rich 外面还包了一层带默认样式的 TextSpan
    final root =
        tester.widget<RichText>(find.text('普通斜体', findRichText: true).last).text
            as TextSpan;
    final parts = (root.children!.single as TextSpan).children!
        .cast<TextSpan>();
    expect([for (final p in parts) p.text], ['普通', '斜体']);
    expect(parts.last.style!.fontStyle, FontStyle.italic);
    expect(parts.last.style!.color, const Color(0xFFFFFF00));
    expect(parts.first.style!.color, isNull);
  });
}
