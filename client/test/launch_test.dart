import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/ui/launch.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/widgets/resolvable_cover.dart';

import 'support/sb_harness.dart';

void main() {
  // GoRouter 在 Navigator 重建时才推入页面，SbLaunchObserver.didPush 落在构建
  // 阶段；放大层和 Navigator 是兄弟节点，不能在这时 setState。
  testWidgets('卡片推入详情页时放大动画不在构建阶段 setState', (tester) async {
    useTvScreen(tester);
    final router = GoRouter(
      observers: [SbLaunchObserver()],
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (_, state) => sbSectionPage(
            state,
            Align(
              alignment: Alignment.topLeft,
              child: Builder(
                builder: (context) => GestureDetector(
                  key: const ValueKey('card'),
                  behavior: HitTestBehavior.opaque,
                  onTap: () {
                    SbLaunch.remember(context, imageUrl: null, title: '片子');
                    context.push('/detail');
                  },
                  child: const SizedBox(width: 200, height: 300),
                ),
              ),
            ),
          ),
        ),
        GoRoute(
          path: '/detail',
          pageBuilder: (_, state) => sbPage(state, const SizedBox.expand()),
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: sbTestOverrides(),
        child: sbTestApp(router: router),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('card')));
    await tester.pump();
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.byType(ResolvableCover), findsOneWidget);

    await tester.pumpAndSettle();
    expect(find.byType(ResolvableCover), findsNothing);
  });
}
