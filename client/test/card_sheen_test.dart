import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/ui/cards.dart';

const _a = ValueKey('card-a');
const _b = ValueKey('card-b');

/// 卡片里扫光那一层的亮度（光带中间那一档的 alpha），没有扫光时是 0
double _sheen(WidgetTester tester, Key card) {
  final boxes = tester.widgetList<DecoratedBox>(
    find.descendant(of: find.byKey(card), matching: find.byType(DecoratedBox)),
  );
  for (final box in boxes) {
    if (box.decoration case BoxDecoration(
      gradient: final LinearGradient g,
    ) when g.stops?.length == 3 && g.stops![1] == .48) {
      return g.colors[1].a;
    }
  }
  return 0;
}

void main() {
  late FocusNode a;
  late FocusNode b;

  Future<void> pumpCards(WidgetTester tester) async {
    a = FocusNode();
    b = FocusNode();
    addTearDown(a.dispose);
    addTearDown(b.dispose);
    Widget card(Key key, FocusNode node) => SbPosterCard(
      key: key,
      title: '测试影片',
      imageUrl: null,
      image: const ColoredBox(color: Colors.blueGrey),
      focusNode: node,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [card(_a, a), const SizedBox(width: 60), card(_b, b)],
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('扫光扫完是渐隐，不会停在半路突然消失', (tester) async {
    await pumpCards(tester);
    a.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final peak = _sheen(tester, _a);
    expect(peak, greaterThan(0));

    await tester.pump(const Duration(milliseconds: 500));
    final early = _sheen(tester, _a);
    await tester.pump(const Duration(milliseconds: 300));
    final late = _sheen(tester, _a);
    expect(early, lessThan(peak));
    expect(late, greaterThan(0));
    expect(late, lessThan(early));

    await tester.pump(const Duration(milliseconds: 300));
    expect(_sheen(tester, _a), 0);
  });

  testWidgets('扫到一半失去焦点时淡出，再聚焦重新扫', (tester) async {
    await pumpCards(tester);
    a.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    final before = _sheen(tester, _a);
    expect(before, greaterThan(0));

    b.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 60));
    final fading = _sheen(tester, _a);
    expect(fading, greaterThan(0), reason: '离开焦点不是一下子没了');
    expect(fading, lessThan(before));
    await tester.pump(const Duration(milliseconds: 200));
    expect(_sheen(tester, _a), 0);

    a.requestFocus();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pump(const Duration(milliseconds: 100));
    expect(_sheen(tester, _a), greaterThan(0));
    await tester.pump(const Duration(seconds: 2));
  });
}
