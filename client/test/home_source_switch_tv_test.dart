import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/router/locations.dart';
import 'package:streambox/data/local/source_storage.dart';
import 'package:streambox/data/models/category.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/data/sources/source_parser.dart';
import 'package:streambox/features/home/home_screen.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/features/source/providers/source_library_provider.dart';
import 'package:streambox/features/source/providers/source_provider.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'home_tv_test.dart' as home;
import 'support/sb_harness.dart';

final _accounts = [
  for (final user in ['alice', 'bob'])
    PrivateConnection(
      id: user,
      name: '家庭影院',
      kind: PrivateKind.jellyfin,
      base: Uri.parse('https://media.example'),
      username: user,
    ),
];

class _Accounts extends PrivateStore {
  @override
  String? activeId;
  @override
  List<PrivateConnection> get connections => _accounts;
  bool fail = false;
  @override
  Future<void> select(String? id) async {
    if (fail) throw StateError('写入失败');
    activeId = id;
  }
}

class _Catalog extends Fake implements PrivateAdapter {
  @override
  Future<List<PrivateItem>> browse(String? parent) async => switch (parent) {
    null => [const PrivateItem(id: 'lib', title: '电影', kind: MediaKind.folder)],
    'lib' => [const PrivateItem(id: 'm', title: '星际旅行', kind: MediaKind.movie)],
    _ => [],
  };
  @override
  Future<List<PrivateItem>> resume() async => [];
}

class _Library extends SourceLibraryNotifier {
  _Library() : super(SourceStorage(), SourceParser(Dio()));
  @override
  Future<void> restore() async {}
  @override
  Future<void> selectHome(Site site) async {
    state = state.copyWith(homeIdentity: site.identity);
  }
}

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required _Accounts store,
  List<Site> sites = const [],
  FutureOr<List<Category>> Function()? categories,
}) async {
  useTvScreen(tester);
  final router = GoRouter(
    routes: [
      ShellRoute(
        pageBuilder: (_, s, child) =>
            sbPage(s, SbShell(location: s.uri.path, child: child)),
        routes: [
          GoRoute(
            path: '/',
            pageBuilder: (_, s) => sbSectionPage(
              s,
              Consumer(
                builder: (_, ref, _) {
                  final c = ref.watch(activePrivateConnectionProvider);
                  return c == null
                      ? const HomeScreen()
                      : PrivateSection(connection: c, path: '/');
                },
              ),
            ),
          ),
          GoRoute(
            path: '/settings',
            pageBuilder: (_, s) => sbSectionPage(
              s,
              Center(
                child: Text(
                  opensPrivateSources(s.uri) ? '设置 › 配置源 › 私人服务器' : '设置',
                ),
              ),
            ),
          ),
        ],
      ),
    ],
  );
  // 容器跟着界面一起释放：私人首页的数据切走后保留几分钟（定时器），测试结束
  // 拆掉界面时要一起取消
  final scope = ProviderScope(
    overrides: [
      ...sbTestOverrides(),
      privateStoreProvider.overrideWithValue(store),
      for (final c in _accounts)
        privateAdapterProvider(c).overrideWith((_) => _Catalog()),
      sourceLibraryProvider.overrideWith((_) => _Library()),
      sitesProvider.overrideWith((_) => sites),
      categoriesProvider.overrideWith(
        (_) async => categories == null
            ? [home.homeCategories.first]
            : await categories(),
      ),
      categoryItemsProvider.overrideWith(
        (_, _) async => VideoListResult(
          items: [home.homeVideo('1', 0)],
          total: 1,
          pageCount: 1,
        ),
      ),
      bannerItemsProvider.overrideWith((_) async => [home.homeVideo('1', 0)]),
      historyStorageProvider.overrideWithValue(home.FakeHistory([])),
      favoriteStorageProvider.overrideWithValue(home.FakeFavorites()),
    ],
    child: sbTestApp(router: router, rootRouter: true),
  );
  await tester.pumpWidget(scope);
  final container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp)),
  );
  await home.pumpFrames(tester);
  return container;
}

const _ok = LogicalKeyboardKey.select;
const _down = LogicalKeyboardKey.arrowDown;
const _up = LogicalKeyboardKey.arrowUp;
const _back = LogicalKeyboardKey.gameButtonB;
const _sheet = ValueKey('home-source-sheet');

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  // 骨架屏不等网络；用固定帧数也能检查浮层退场后的实际焦点。
  await home.pumpFrames(tester);
}

/// 私人首页和公共首页同一套：片源行在内容行下面
Future<void> _openPicker(WidgetTester tester) async {
  for (var n = 0; home.focusLabel != 'home-source-picker' && n < 8; n++) {
    await _press(tester, _down);
  }
  expect(home.focusLabel, 'home-source-picker');
  await _press(tester, _ok);
}

void main() {
  testWidgets('无公共站点：从原有添加入口切到私人账号，再切回公共模式', (tester) async {
    final store = _Accounts();
    final container = await _pump(tester, store: store);
    expect(home.focusLabel, 'home-add-source');
    await _press(tester, _down);
    expect(home.focusLabel, 'home-source-picker');
    await _press(tester, _ok);
    expect(home.focusLabel, 'home-source-public');
    expect(find.textContaining('alice'), findsOneWidget);
    expect(find.textContaining('bob'), findsOneWidget);
    await _press(tester, _down);
    await _press(tester, _ok);
    expect(store.activeId, 'alice');
    expect(container.read(privateSourceRevisionProvider), 1);
    expect(find.byKey(_sheet), findsNothing);
    // 和公共首页一样落在主推区
    expect(home.focusLabel, 'home-play');
    expect(find.text('星际旅行'), findsWidgets);
    await _openPicker(tester);
    expect(home.focusLabel, 'home-source-private-alice');
    await _press(tester, _up);
    await _press(tester, _up);
    expect(home.focusLabel, 'home-source-public');
    await _press(tester, _ok);
    expect(container.read(activePrivateConnectionProvider), isNull);
    expect(container.read(privateSourceRevisionProvider), 2);
    expect(home.focusLabel, 'home-add-source');
  });

  testWidgets('私人切私人不读取公共源；保存失败保留选中项和焦点；管理入口跳到设置 › 配置源', (tester) async {
    final store = _Accounts()..activeId = 'alice';
    final container = await _pump(tester, store: store);
    await _openPicker(tester);
    await _press(tester, _down);
    expect(home.focusLabel, 'home-source-private-bob');
    store.fail = true;
    await _press(tester, _ok);
    expect(home.focusLabel, 'home-source-private-bob');
    expect(store.activeId, 'alice');
    expect(container.read(privateSourceRevisionProvider), 0);
    store.fail = false;
    await _press(tester, _ok);
    expect(store.activeId, 'bob');
    expect(home.focusLabel, 'home-play');
    await _openPicker(tester);
    await _press(tester, _down);
    expect(home.focusLabel, 'home-source-manage-private');
    await _press(tester, _ok);
    expect(find.byKey(_sheet), findsNothing);
    expect(find.text('设置 › 配置源 › 私人服务器'), findsOneWidget);
    expect(container.exists(sitesProvider), isFalse);
    expect(container.exists(sourceHealthProvider), isFalse);
  });

  testWidgets('私人模式可直接指定公共站点，首页采用所选 CMS，搜索仍包含两个 CMS', (tester) async {
    final store = _Accounts()..activeId = 'alice';
    final container = await _pump(
      tester,
      store: store,
      sites: [home.homeSite, home.homeSite2],
    );
    await _openPicker(tester);
    await _press(tester, _up);
    expect(home.focusLabel, 'home-source-browse-public');
    await _press(tester, _ok);
    expect(home.focusLabel, 'home-source-browse-public');
    await _press(tester, _down);
    await _press(tester, _down);
    expect(home.focusLabel, 'home-source-b');
    await _press(tester, _ok);
    expect(store.activeId, isNull);
    expect(container.read(homeSitesProvider).single.key, home.homeSite2.key);
    expect(
      container.read(searchSitesProvider),
      unorderedEquals([home.homeSite, home.homeSite2]),
    );
    expect(home.focusLabel, 'home-play');
  });

  testWidgets('从私人账号返回公共模式，公共首页仍在加载时焦点落在可用入口', (tester) async {
    final pending = Completer<List<Category>>();
    await _pump(
      tester,
      store: _Accounts()..activeId = 'alice',
      sites: [home.homeSite],
      categories: () => pending.future,
    );
    await _openPicker(tester);
    await _press(tester, _up);
    await _press(tester, _up);
    await _press(tester, _ok);
    expect(home.focusLabel, 'home-source-picker');
    await _press(tester, _ok);
    expect(home.focusLabel, 'home-source-site');
    pending.complete([home.homeCategories.first]);
    await home.pumpFrames(tester);
    await _press(tester, _back);
    expect(home.focusLabel, 'home-source-picker');
    expect(find.text('首页片源：量子资源').hitTestable(), findsOneWidget);
  });

  testWidgets('单个公共站点：加载、失败、重试和内容页均可打开选择器并用返回键归焦', (tester) async {
    final ready = Completer<List<Category>>();
    var attempts = 0;
    await _pump(
      tester,
      store: _Accounts(),
      sites: [home.homeSite],
      categories: () =>
          attempts++ == 0 ? ready.future : [home.homeCategories.first],
    );
    await _press(tester, _down);
    expect(home.focusLabel, 'home-source-picker');
    await _press(tester, _ok);
    expect(home.focusLabel, 'home-source-site');
    ready.completeError(StateError('分类不可用'));
    await home.pumpFrames(tester);
    await _press(tester, _back);
    expect(home.focusLabel, 'home-source-picker');
    expect(find.text('首页没有加载出来'), findsOneWidget);
    await _press(tester, _up);
    expect(home.focusLabel, 'home-manage-source');
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(home.focusLabel, 'home-recheck');
    await _press(tester, _ok);
    expect(find.text('首页没有加载出来'), findsNothing);
    // 正常内容布局中只有一个站点也不隐藏选择器。
    await _press(tester, _back);
    await _press(tester, _down);
    expect(home.focusLabel, 'home-play');
    await _press(tester, _down);
    await _press(tester, _down);
    expect(home.focusLabel, 'home-source-picker');
    await _press(tester, _ok);
    await _press(tester, _back);
    expect(home.focusLabel, 'home-source-picker');
    expect(tester.takeException(), isNull);
  });
}
