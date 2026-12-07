import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:streambox/core/platform/platform_service.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/settings/settings_screen.dart';

import '../test/support/sb_harness.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'TV directional controls select a native-backed connection in Settings',
    (tester) async {
      await PlatformService.init();
      if (Platform.isAndroid) expect(PlatformService.isTv, isTrue);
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
        // 「管理私人连接」打开的设置 › 配置源：焦点落在这个服务器的分页上
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...sbTestOverrides(),
              privateStoreProvider.overrideWithValue(store),
            ],
            child: sbTestApp(home: const SettingsScreen(privateSources: true)),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'source-tab-$id',
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await tester.pumpAndSettle();
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'source-private-use',
        );
        // Flutter has no macOS physical-key mapping for D-pad Center.
        await tester.sendKeyEvent(
          Platform.isMacOS
              ? LogicalKeyboardKey.enter
              : LogicalKeyboardKey.select,
        );
        // Real Hive/native I/O is not necessarily complete on the next frame.
        for (var i = 0; i < 50 && store.activeId != id; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        await tester.pumpAndSettle();
        expect(store.activeId, id);
        expect(find.text('正在使用这个配置源'), findsOneWidget);
        expect(
          FocusManager.instance.primaryFocus?.debugLabel,
          'source-private-use',
        );
        await tester.pumpWidget(const SizedBox());
      } finally {
        await store.remove(id);
        await Hive.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
