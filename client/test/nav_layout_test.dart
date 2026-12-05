import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/ui/glass.dart';
import 'package:streambox/ui/nav.dart';

import 'support/sb_harness.dart';

void main() {
  testWidgets('nav content is vertically centered in the glass drop', (
    t,
  ) async {
    useTvScreen(t);
    final nav = SbNavController();
    addTearDown(nav.dispose);
    await t.pumpWidget(
      ProviderScope(
        overrides: sbTestOverrides(),
        child: sbTestApp(
          home: Scaffold(
            body: Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.only(top: 54),
                child: SbNav(
                  controller: nav,
                  current: SbSection.home,
                  onSelect: (_) {},
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump(const Duration(seconds: 1));

    final glass = find.descendant(
      of: find.byType(SbNav),
      matching: find.byType(Glass),
    );
    double glassY() => t.getRect(glass).center.dy;
    void expectCentered(Finder f) {
      expect(f, findsOneWidget);
      expect(t.getRect(f).center.dy, moreOrLessEquals(glassY(), epsilon: .5));
    }

    // 收起：小水滴 + 当前分区名
    expectCentered(find.byType(SbDrop));
    expectCentered(find.text('首页'));

    // 展开：水滴、文字标签、选中透镜、搜索 / 设置图标都在中线上
    nav.focus(SbSection.home);
    await t.pump();
    await t.pump(const Duration(seconds: 1));
    expectCentered(find.byType(SbDrop));
    expectCentered(find.text('首页'));
    expectCentered(find.text('片库'));
    expectCentered(find.byIcon(SbSection.search.icon));
    expectCentered(find.byIcon(SbSection.settings.icon));
  });
}
