import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/local/source_storage.dart';
import 'package:streambox/data/private_media/adapters.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/data/sources/source_health_checker.dart';
import 'package:streambox/data/sources/source_parser.dart';
import 'package:streambox/features/private_media/private_connection_editor.dart';
import 'package:streambox/features/source/providers/source_library_provider.dart';
import 'package:streambox/features/source/providers/source_provider.dart';
import 'package:streambox/features/source/source_tabs_panel.dart';

import 'sb_harness.dart';

/// 空的公共片源库：不读存储、不联网（「公共片源」分页显示时用）
class _EmptyLibrary extends SourceLibraryNotifier {
  _EmptyLibrary() : super(SourceStorage(), SourceParser(Dio()));
  @override
  Future<void> restore() async {}
}

/// 单独挂起设置 › 配置源的分页面板（不含设置左栏），焦点从入口进来，
/// 落在当前分页上。返回面板用的 [ProviderContainer]。
///
/// [createAdapter] 换掉真实的服务器登录；公共片源分页用空的片源库。
Future<ProviderContainer> pumpSourceTabs(
  WidgetTester t, {
  required PrivateStore store,
  PrivateLoginAdapterFactory createAdapter = createPrivateAdapter,
  bool preferPrivate = false,
}) async {
  useTvScreen(t);
  final entry = FocusNode(debugLabel: 'entry');
  addTearDown(entry.dispose);
  final container = ProviderContainer(
    overrides: [
      ...sbTestOverrides(),
      privateStoreProvider.overrideWithValue(store),
      sourceLibraryProvider.overrideWith((_) => _EmptyLibrary()),
      sourceHealthProvider.overrideWith(
        (_) => SourceHealthNotifier(SourceHealthChecker(Dio())),
      ),
    ],
  );
  addTearDown(container.dispose);
  await t.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: sbTestApp(
        home: Scaffold(
          backgroundColor: Colors.transparent,
          body: SingleChildScrollView(
            padding: const EdgeInsets.all(56),
            child: SourceTabsPanel(
              entryFocusNode: entry,
              preferPrivate: preferPrivate,
              createAdapter: createAdapter,
            ),
          ),
        ),
      ),
    ),
  );
  await t.pumpAndSettle();
  entry.requestFocus();
  await t.pumpAndSettle();
  return container;
}
