import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/features/update/app_update_controller.dart';
import 'package:streambox/features/update/app_update_widgets.dart';
import 'package:streambox/ui/root.dart';

import 'support/fake_app_updates.dart';
import 'support/sb_harness.dart';

void main() {
  late FakeAppUpdateRepository repository;
  setUp(() => repository = FakeAppUpdateRepository());

  String? focused() => FocusManager.instance.primaryFocus?.debugLabel;
  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  Future<void> open(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
    double textScale = 1,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appUpdateRepositoryProvider.overrideWithValue(repository),
          ...sbTestOverrides(),
        ],
        child: MaterialApp(
          theme: AppTheme.dark,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            // 手机宽度按手机画布缩放（更新面板改为上下排列的按钮）
            child: SbRoot(
              startHint: false,
              mobile: size.width < 900,
              child: child!,
            ),
          ),
          home: const Scaffold(
            body: SingleChildScrollView(
              child: Padding(
                padding: EdgeInsets.all(24),
                child: AppUpdateCard(),
              ),
            ),
          ),
        ),
      ),
    );
    FocusManager.instance.rootScope.descendants
        .singleWhere((node) => node.debugLabel == 'app-update-entry')
        .requestFocus();
    await tester.pumpAndSettle();
    await key(tester, LogicalKeyboardKey.enter);
  }

  testWidgets(
    'remote opens, reads long notes, moves between actions and restores entry focus',
    (tester) async {
      await open(tester);
      expect(focused(), 'app-update-primary');
      expect(find.text('下载更新'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focused(), 'app-update-notes');
      for (var i = 0; i < 5; i++) {
        await key(tester, LogicalKeyboardKey.arrowDown);
      }
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focused(), 'app-update-close');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focused(), 'app-update-primary');
      final notesScroll = tester.state<ScrollableState>(
        find.descendant(
          of: find.byType(AppUpdateDialog),
          matching: find.byType(Scrollable),
        ),
      );
      expect(notesScroll.position.pixels, greaterThan(0));
      await key(tester, LogicalKeyboardKey.escape);
      expect(find.byType(AppUpdateDialog), findsNothing);
      expect(focused(), 'app-update-entry');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'desktop dialog sends the release to the browser instead of downloading',
    (tester) async {
      repository.installsInApp = false;
      await open(tester);
      expect(focused(), 'app-update-primary');
      expect(find.text('前往下载'), findsOneWidget);
      expect(find.textContaining('MB'), findsNothing);
      expect(find.textContaining('解压后替换旧版本'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.enter);
      expect(repository.opened, hasLength(1));
      expect(repository.downloadCount, 0);
      expect(find.text('已在浏览器打开下载页面'), findsWidgets);
      expect(focused(), 'app-update-primary');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'download progress, cancellation and validation error keep a remote retry path',
    (tester) async {
      final pending = repository.pendingDownload = Completer<String>();
      await open(tester, size: const Size(960, 540));
      expect(
        tester
            .getRect(
              find.descendant(
                of: find.byType(AppUpdateDialog),
                matching: find.text('发现新版本 v0.4.1'),
              ),
            )
            .top,
        greaterThanOrEqualTo(24),
      );
      await key(tester, LogicalKeyboardKey.select);
      repository.progress!(512 * 1024);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(AppUpdateDialog),
          matching: find.textContaining('50%'),
        ),
        findsOneWidget,
      );
      // 设置里的入口行同步显示进度，关掉面板也能看到
      expect(
        find.descendant(
          of: find.byType(AppUpdateCard),
          matching: find.textContaining('50%'),
        ),
        findsOneWidget,
      );
      expect(focused(), 'app-update-primary');
      await key(tester, LogicalKeyboardKey.select);
      expect(repository.downloadToken!.isCancelled, isTrue);
      pending.complete('/updates/cancelled.apk');
      await tester.pumpAndSettle();
      repository.pendingDownload = null;
      repository.verifyError = PlatformException(
        code: 'UPDATE_INVALID_APK',
        message: '安装包签名不匹配',
      );
      await key(tester, LogicalKeyboardKey.enter);
      expect(
        find.descendant(
          of: find.byType(AppUpdateDialog),
          matching: find.text('安装包签名不匹配'),
        ),
        findsOneWidget,
      );
      expect(find.text('重新下载'), findsOneWidget);
      expect(focused(), 'app-update-primary');
      repository.verifyError = null;
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.text('安装更新'), findsOneWidget);
      expect(focused(), 'app-update-primary');
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(focused(), 'app-update-entry');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'system authorization resumes installation and restores dialog focus after cancellation',
    (tester) async {
      repository.permission = false;
      await open(tester);
      await key(tester, LogicalKeyboardKey.enter);
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.text('前往授权'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.enter);
      expect(repository.settingsCount, 1);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      repository.permission = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(repository.installCount, 2);
      expect(
        find.descendant(
          of: find.byType(AppUpdateDialog),
          matching: find.textContaining('已取消安装'),
        ),
        findsOneWidget,
      );
      expect(focused(), 'app-update-primary');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focused(), 'app-update-entry');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('a refused installation can be retried without system settings', (
    tester,
  ) async {
    repository.permission = false;
    await open(tester);
    await key(tester, LogicalKeyboardKey.enter);
    await key(tester, LogicalKeyboardKey.enter);
    expect(focused(), 'app-update-primary');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focused(), 'app-update-retry');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focused(), 'app-update-close');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focused(), 'app-update-retry');
    repository.permission = true;
    await key(tester, LogicalKeyboardKey.enter);
    expect(repository.installCount, 2);
    expect(repository.settingsCount, 0);
    expect(find.text('再次安装'), findsNothing);
    expect(find.text('安装更新'), findsOneWidget);
    expect(focused(), 'app-update-primary');
    await key(tester, LogicalKeyboardKey.escape);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [320.0, 390.0]) {
    testWidgets(
      'compact touch and remote actions remain visible at width $width with large text',
      (tester) async {
        await open(tester, size: Size(width, 844), textScale: 1.3);
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focused(), 'app-update-close');
        await key(tester, LogicalKeyboardKey.arrowUp);
        expect(focused(), 'app-update-primary');
        await tester.ensureVisible(find.text('下载更新'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('下载更新'));
        await tester.pumpAndSettle();
        expect(find.text('安装更新'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await key(tester, LogicalKeyboardKey.escape);
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}
