import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/models/source_health.dart';

import 'package:streambox/features/source/source_manage_page.dart';

void main() {
  testWidgets('排队与实际检测使用不同标签', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              SourceHealthBadge(SourceHealth.queued()),
              SourceHealthBadge(SourceHealth.checking()),
            ],
          ),
        ),
      ),
    );
    expect(find.text('等待检测'), findsOneWidget);
    expect(find.text('检测中'), findsOneWidget);
  });

  testWidgets('片源列表展示不可用标记', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SourceHealthBadge(
              SourceHealth(
                status: SourceHealthStatus.unavailable,
                message: '播放域名已失效',
              ),
            ),
          ),
        ),
      ),
    );

    expect(find.text('不可用'), findsOneWidget);
  });

  group('测速', () {
    final fast = SourceHealth.available(
      apiTime: const Duration(milliseconds: 320),
      startTime: const Duration(milliseconds: 820),
    );

    Future<void> pump(WidgetTester tester, Size size, Widget child) =>
        tester.pumpWidget(
          MaterialApp(
            home: MediaQuery(
              data: MediaQueryData(size: size),
              child: Scaffold(body: Center(child: child)),
            ),
          ),
        );

    testWidgets('电视上接口和起播耗时都接在状态后面', (tester) async {
      await pump(
        tester,
        const Size(1920, 1080),
        SourceHealthBadge(fast, speed: true),
      );
      expect(find.text('可用 · 接口 0.3 秒 · 起播 0.8 秒'), findsOneWidget);
    });

    testWidgets('手机上只显示起播耗时', (tester) async {
      await pump(
        tester,
        const Size(720, 1400),
        SourceHealthBadge(fast, speed: true),
      );
      expect(find.text('可用 · 起播 0.8 秒'), findsOneWidget);
    });

    testWidgets('不要测速时只显示状态', (tester) async {
      await pump(tester, const Size(1920, 1080), SourceHealthBadge(fast));
      expect(find.text('可用'), findsOneWidget);
    });

    test('只有接口耗时、不可用和极快极慢的写法', () {
      expect(
        sourceSpeedText(
          SourceHealth.unverified(
            message: '列表正常',
            apiTime: const Duration(milliseconds: 40),
          ),
          short: true,
        ),
        '接口 0.1 秒',
      );
      expect(
        sourceSpeedText(
          SourceHealth.available(
            startTime: const Duration(milliseconds: 11600),
          ),
        ),
        '起播 12 秒',
      );
      expect(sourceSpeedText(SourceHealth.available()), isNull);
      expect(
        sourceSpeedText(SourceHealth.unavailable(message: '列表接口不可用')),
        isNull,
      );
      expect(sourceSpeedText(const SourceHealth.checking()), isNull);
    });
  });
}
