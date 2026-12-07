import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/private_media/private_connections_screen.dart';

import '../test/support/sb_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'TV directional controls select a native-backed connection and return home',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp('remote-vault-test-');
      Hive.init(dir.path);
      final store = PrivateStore();
      await store.init();
      final id = PrivateStore.newId();
      try {
        await store.add(
          PrivateConnection(
            id: id,
            name: '电视片库',
            kind: PrivateKind.webdav,
            base: Uri.parse('https://nas.example/dav/'),
          ),
          'test-key',
        );
        final router = GoRouter(
          initialLocation: '/private/connections',
          routes: [
            GoRoute(path: '/', builder: (_, _) => const Text('测试首页')),
            GoRoute(
              path: '/private/connections',
              builder: (_, _) => const PrivateConnectionsScreen(),
            ),
          ],
        );
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...sbTestOverrides(),
              privateStoreProvider.overrideWithValue(store),
            ],
            child: sbTestApp(router: router),
          ),
        );
        await tester.pumpAndSettle();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'private:add');
        for (final (key, focus) in [
          (LogicalKeyboardKey.arrowDown, 'private:public'),
          (LogicalKeyboardKey.arrowDown, 'private:use:$id'),
        ]) {
          await tester.sendKeyEvent(key);
          await tester.pumpAndSettle();
          expect(FocusManager.instance.primaryFocus?.debugLabel, focus);
        }
        // Flutter has no macOS physical-key mapping for D-pad Center.
        await tester.sendKeyEvent(
          Platform.isMacOS
              ? LogicalKeyboardKey.enter
              : LogicalKeyboardKey.select,
        );
        // Real Hive/native I/O is not necessarily complete on the next frame.
        for (var i = 0; i < 50 && find.text('测试首页').evaluate().isEmpty; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('测试首页'), findsOneWidget);
        expect(store.activeId, id);
        await tester.pumpWidget(const SizedBox());
        router.dispose();
      } finally {
        await store.remove(id);
        await Hive.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
