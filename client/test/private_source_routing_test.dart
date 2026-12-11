import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/router/app_router.dart';
import 'package:streambox/core/router/locations.dart';
import 'package:streambox/data/local/search_history_storage.dart';
import 'package:streambox/data/local/source_storage.dart';
import 'package:streambox/data/models/official_source_catalog.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/source_health.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/data/sources/source_health_checker.dart';
import 'package:streambox/data/sources/source_parser.dart';
import 'package:streambox/features/detail/detail_screen.dart';
import 'package:streambox/features/home/home_screen.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/library/library_screen.dart';
import 'package:streambox/features/live/live_screen.dart';
import 'package:streambox/features/live/live_subscriptions_screen.dart';
import 'package:streambox/features/live/providers/live_provider.dart';
import 'package:streambox/features/mine/mine_screen.dart';
import 'package:streambox/features/private_media/private_library_screen.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/features/search/providers/search_provider.dart';
import 'package:streambox/features/search/search_screen.dart';
import 'package:streambox/features/settings/settings_screen.dart';
import 'package:streambox/features/source/providers/source_library_provider.dart';
import 'package:streambox/features/source/providers/source_provider.dart';
import 'package:streambox/features/source/source_manage_page.dart';
import 'package:streambox/features/update/app_update_controller.dart';
import 'package:streambox/main.dart';
import 'package:streambox/features/magnet/magnet_play_request.dart';
import 'package:streambox/features/magnet/magnet_player_screen.dart';
import 'package:streambox/ui/backdrop.dart';
import 'package:streambox/ui/root.dart';

import 'library_tv_test.dart' as public;
import 'support/fake_app_updates.dart';
import 'support/fake_live.dart';
import 'support/sb_harness.dart';

PrivateConnection _account(String id, {Uri? base}) => PrivateConnection(
  id: id,
  name: '家庭影院 $id',
  username: id,
  userId: 'user-$id',
  kind: PrivateKind.jellyfin,
  base: base ?? Uri.parse('https://nas.example/media/'),
);

PrivateItem _item(String title, {MediaKind kind = MediaKind.movie}) =>
    PrivateItem(id: 'shared-id', title: title, kind: kind);

// Two logins on the same origin. All three sources deliberately reuse item IDs.
class _Accounts extends PrivateStore {
  _Accounts({this.activeId, Uri? base})
    : _protectedBase = base,
      connections = [
        for (final id in ['A', 'B'])
          _account(id, base: base == null ? null : Uri.parse(base.origin)),
      ];
  final Uri? _protectedBase;
  @override
  String? activeId;
  @override
  final List<PrivateConnection> connections;
  Completer<void>? pendingSelection;
  @override
  Future<void> select(String? id) async {
    if (pendingSelection case final write?) await write.future;
    activeId = id;
  }

  /// 本机播放记录（不设时每个账号一条没有进度的记录）
  List<PrivateItem>? localHistory;
  @override
  List<PrivateItem> history(String id) => localHistory ?? [_item('$id 的播放记录')];
  @override
  List<PrivateItem> favorites(String id) => [_item('$id 的收藏')];
  final vaultReads = <String>[];
  Completer<String>? pendingSecret;
  @override
  Future<(PrivateConnection, String)> access(PrivateConnection snapshot) async {
    vaultReads.add(snapshot.id);
    final token =
        await (pendingSecret?.future ??
            Future.value('test-token-${snapshot.id}'));
    final full = _protectedBase == null
        ? snapshot
        : PrivateConnection.fromMap({
            ...snapshot.toMap(),
            'base': _protectedBase.toString(),
          });
    return (full, token);
  }
}

class _Media extends Fake implements PrivateAdapter {
  _Media(this.id);
  final String id;
  final searches = <String>[];
  final played = <String>[];
  bool offline = false;
  Completer<List<PrivateItem>>? pendingSearch;
  Completer<List<PrivateItem>>? pendingResume;
  final browsed = <String?>[];
  int resumes = 0;
  @override
  Future<List<PrivateItem>> browse(String? parent) async {
    browsed.add(parent);
    if (offline) throw const HttpException('offline');
    return [
      if (parent == null)
        _item('$id 的目录', kind: MediaKind.folder)
      else
        _item('$id 的影片'),
    ];
  }

  @override
  Future<List<PrivateItem>> resume() async {
    resumes++;
    if (offline) throw const HttpException('offline');
    return pendingResume?.future ?? [_item('$id 的服务器续看')];
  }

  @override
  Future<List<PrivateItem>> search(String query) async {
    searches.add(query);
    if (offline) throw const HttpException('offline');
    return pendingSearch?.future ?? Future.value([_item('$id 的搜索结果')]);
  }

  @override
  Future<PrivateStream> resolve(PrivateItem item) async {
    played.add(item.title);
    // Keep the real player and its error/back actions, without a native decoder.
    throw UnsupportedError('无静态原文件');
  }
}

class _PublicStorage extends Fake implements SourceStorage {
  final catalog = OfficialSourceCatalog.fromJson([
    {
      'id': 'cms',
      'name': '公共站点',
      'url': 'https://cms.example/api.php/provide/vod',
    },
  ]);
  late OfficialSourceSnapshot snapshot = OfficialSourceSnapshot(
    catalog,
    DateTime.utc(2026),
  );
  int restores = 0;
  @override
  Future<void> initDefaultsIfEmpty() async => restores++;
  @override
  OfficialSourceSnapshot getOfficialSnapshot() => snapshot;
  @override
  Future<void> saveOfficialSnapshot(OfficialSourceSnapshot value) async =>
      snapshot = value;
  @override
  List<String> getAll() => [SourceStorage.officialUrl];
  final enabled = <String, bool>{};
  @override
  Map<String, bool> getSiteEnabled() => enabled;
  String? selectedHome;
  @override
  String getHomeSite() => selectedHome ?? catalog.config.sites.single.identity;
  @override
  Future<void> setHomeSite(String value) async => selectedHome = value;
}

class _Parser extends Fake implements SourceParser {
  _Parser(this.storage);
  final _PublicStorage storage;
  int syncs = 0;
  @override
  Future<OfficialSourceCatalog> parseOfficialCatalog() async {
    syncs++;
    return storage.catalog;
  }
}

class _Checker extends Fake implements SourceHealthChecker {
  final probes = <String>[];
  @override
  Future<SourceHealth> checkCms(String url, {CancelToken? cancelToken}) async {
    probes.add(url);
    return SourceHealth.available();
  }
}

class _Cms extends public.FakeCms {
  final searches = <String>[];
  @override
  Future<VideoListResult> search({
    required Site site,
    required String keyword,
    CancelToken? cancelToken,
  }) async {
    searches.add(keyword);
    return VideoListResult(
      items: [
        VideoItem(
          id: 'shared-id',
          title: '公共搜索结果',
          cover: '',
          siteKey: site.key,
        ),
      ],
      total: 1,
      pageCount: 1,
    );
  }
}

class _Keywords extends Fake implements SearchHistoryStorage {
  final words = <String>['公共旧搜索词'];
  final accounts = <String, List<String>>{};
  @override
  Future<void> add(String keyword) async => words.insert(0, keyword);
  @override
  List<String> getAll() => [...words];
  @override
  List<String> getAccount(String account) => [...?accounts[account]];
  @override
  Future<void> addAccount(String account, String keyword) async =>
      (accounts[account] ??= [])
        ..remove(keyword)
        ..insert(0, keyword);
  @override
  Future<void> clearAccount(String account) async => accounts.remove(account);
}

class _Fixture {
  _Fixture({String? active}) : accounts = _Accounts(activeId: active);
  final _Accounts accounts;
  final storage = _PublicStorage();
  late final parser = _Parser(storage);
  final checker = _Checker();
  final cms = _Cms();
  final keywords = _Keywords();
  final live = FakeLiveRepository()
    ..catalogResponse = (() async => liveTestCatalog());
  final media = {
    for (final id in ['A', 'B']) id: _Media(id),
  };
  late ProviderContainer container;
  late GoRouter router;

  Future<void> mount(
    WidgetTester tester, {
    String initial = '/',
    bool app = false,
  }) async {
    useTvScreen(tester);
    router = app ? appRouter : buildAppRouter(initialLocation: initial);
    if (!app) addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          privateStoreProvider.overrideWithValue(accounts),
          for (final c in accounts.connections)
            privateAdapterProvider(c).overrideWithValue(media[c.id]!),
          sourceStorageProvider.overrideWithValue(storage),
          sourceParserProvider.overrideWithValue(parser),
          sourceHealthCheckerProvider.overrideWithValue(checker),
          cmsApiProvider.overrideWithValue(cms),
          searchHistoryStorageProvider.overrideWithValue(keywords),
          historyStorageProvider.overrideWithValue(
            public.FakeHistory([
              public.hist('shared-id', '公共观看记录', site: 'official:cms'),
            ]),
          ),
          favoriteStorageProvider.overrideWithValue(
            public.FakeFavorites([
              public.fav('shared-id', '公共收藏', site: 'official:cms'),
            ]),
          ),
          liveStorageProvider.overrideWithValue(FakeLiveStorage()),
          liveRepositoryProvider.overrideWithValue(live),
          appUpdateRepositoryProvider.overrideWithValue(
            FakeAppUpdateRepository(),
          ),
        ],
        child: app
            ? const StreamBoxApp()
            : sbTestApp(router: router, rootRouter: true),
      ),
    );
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
    );
    await _frames(tester);
  }

  String get path =>
      router.routerDelegate.currentConfiguration.last.matchedLocation;

  Future<void> go(WidgetTester tester, String path, {Object? extra}) async {
    router.go(path, extra: extra);
    await _frames(tester);
  }

  // Select through the production sheet. A programmatic provider change alone
  // wouldn't catch a missing revision write or a broken dismiss/return path.
  Future<void> pick(WidgetTester tester, String? id) async {
    // 公共和私人首页同一套：片源行在内容行下面
    await _toPicker(tester);
    await _key(tester, LogicalKeyboardKey.select);
    await tester.tap(
      find.byKey(
        id == null ? const ValueKey('public') : ValueKey(('private', id)),
      ),
    );
    await _frames(tester);
    expect(container.read(activePrivateConnectionProvider)?.id, id);
    expect(find.byKey(const ValueKey('home-source-sheet')), findsNothing);
  }

  void expectPrivate(String id, String path) {
    final section = find.byType(PrivateSection);
    expect(section, findsOneWidget);
    final widget = section.evaluate().single.widget as PrivateSection;
    expect(widget.path, path);
    final connection = accounts.connections.singleWhere((c) => c.id == id);
    expect(widget.connection, same(connection));
    for (final type in [LibraryScreen, LiveScreen, MineScreen]) {
      expect(
        find.byType(type, skipOffstage: false),
        findsNothing,
        reason: '$type mounted on $path',
      );
    }
    // 搜索也借用公共的搜索页，但只搜这个账号
    final search = find.byType(SearchScreen, skipOffstage: false);
    if (path == '/search') {
      expect(search, findsOneWidget);
      expect(
        (search.evaluate().single.widget as SearchScreen).private,
        connection,
      );
    } else {
      expect(search, findsNothing, reason: 'SearchScreen mounted on $path');
    }
    // 首页、片库借用公共页面的样式，但只显示这个账号的内容
    final home = find.byType(HomeScreen, skipOffstage: false);
    if (path == '/') {
      expect(home, findsOneWidget);
      expect((home.evaluate().single.widget as HomeScreen).private, connection);
    } else {
      expect(home, findsNothing, reason: 'HomeScreen mounted on $path');
    }
    expect(
      find.byType(PrivateLibraryScreen, skipOffstage: false),
      path == '/library' ? findsOneWidget : findsNothing,
    );
    // 舞台背景只用连接自己的图片，不拿片名查第三方封面
    for (final e
        in find.byType(StageBackdrop, skipOffstage: false).evaluate()) {
      expect((e.widget as StageBackdrop).privateOnly, isTrue);
    }
    expect(find.textContaining('${id == 'A' ? 'B' : 'A'} 的'), findsNothing);
    expect(find.textContaining('公共观看记录'), findsNothing);
    expect(find.text('公共收藏'), findsNothing);
    expect(find.text('公共搜索结果'), findsNothing);
  }
}

// Finite pumps also work for pending requests and an animating home skeleton.
Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 7; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _key(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await _frames(tester);
}

String? get _focus => FocusManager.instance.primaryFocus?.debugLabel;

/// 首页往下走到片源行
Future<void> _toPicker(WidgetTester tester) async {
  for (var n = 0; _focus != 'home-source-picker' && n < 12; n++) {
    await _key(tester, LogicalKeyboardKey.arrowDown);
  }
  expect(_focus, 'home-source-picker');
}

Future<void> _openStandalonePicker(WidgetTester tester) async {
  for (var n = 0; _focus != 'source-home' && n < 3; n++) {
    await _key(tester, LogicalKeyboardKey.arrowUp);
  }
  expect(_focus, 'source-home');
  await _key(tester, LogicalKeyboardKey.select);
  expect(find.byKey(const ValueKey('home-source-sheet')), findsOneWidget);
}

void main() {
  testWidgets('独立 /source：从公共首页推入，在浮层确认私源后转到设置 › 配置源，返回可操作的私人首页', (
    tester,
  ) async {
    final f = _Fixture();
    f.storage.enabled[f.storage.getHomeSite()] = false;
    await f.mount(tester);
    expect(_focus, 'home-add-source');
    await _key(tester, LogicalKeyboardKey.select);
    expect(f.path, '/source');
    expect(find.byType(SourceManagePage), findsOneWidget);
    await _openStandalonePicker(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_focus, 'home-source-private-A');
    await _key(tester, LogicalKeyboardKey.select);
    expect(f.accounts.activeId, 'A');
    // 私人服务器在设置 › 配置源里管理：焦点直接落在 A 的分页上
    expect(f.path, '/settings');
    expect(opensPrivateSources(f.router.state.uri), isTrue);
    expect(find.byType(SourceManagePage, skipOffstage: false), findsNothing);
    expect(_focus, 'source-tab-A');
    expect(find.text('正在使用'), findsOneWidget);
    // 返回：内容 → 左栏 → 导航 → 首页
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    expect(_focus, 'settings-nav-source');
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    expect(f.path, '/');
    expect(f.router.canPop(), isFalse);
    f.expectPrivate('A', '/');
    await _toPicker(tester);
    await _key(tester, LogicalKeyboardKey.select);
    expect(_focus, 'home-source-private-A');
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    expect(_focus, 'home-source-picker');
    // 首页片源选择里的「管理私人连接」同样跳到设置 › 配置源
    await _key(tester, LogicalKeyboardKey.select);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_focus, 'home-source-private-B');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_focus, 'home-source-manage-private');
    await _key(tester, LogicalKeyboardKey.select);
    expect(f.path, '/settings');
    expect(opensPrivateSources(f.router.state.uri), isTrue);
    expect(_focus, 'source-tab-A');
    expect(find.text('正在使用'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('独立 /source 深链被其他页面和浮层覆盖时不抢路由，重新可见才转到设置', (tester) async {
    final f = _Fixture();
    await f.mount(tester, initial: '/source');
    await _openStandalonePicker(tester);
    final site = f.storage.catalog.config.sites.single;
    expect(_focus, 'home-source-${site.key}');
    await _key(tester, LogicalKeyboardKey.select);
    expect(f.storage.selectedHome, site.identity);
    expect(_focus, 'source-home');
    expect(f.path, '/source'); // A public site selection stays on the page.
    await _openStandalonePicker(tester);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_focus, 'home-source-private-A');
    final writing = f.accounts.pendingSelection = Completer<void>();
    await _key(tester, LogicalKeyboardKey.select);
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    for (var n = 0; _focus != 'source-row-${site.key}' && n < 8; n++) {
      await _key(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(_focus, 'source-row-${site.key}');
    await _key(tester, LogicalKeyboardKey.contextMenu);
    expect(_focus, 'source-action-启停');
    // Both layers belong to later navigation, not to the pending write.
    final cover = MaterialPageRoute<void>(
      builder: (_) => const Scaffold(
        body: Center(
          child: Focus(
            debugLabel: 'cover',
            autofocus: true,
            child: Text('覆盖页'),
          ),
        ),
      ),
    );
    unawaited(f.router.routerDelegate.navigatorKey.currentState!.push(cover));
    await _frames(tester);
    writing.complete();
    await _frames(tester);
    expect(f.accounts.activeId, 'A');
    expect(cover.isCurrent, isTrue);
    expect(f.path, '/source');
    expect(find.byType(SourceManagePage, skipOffstage: false), findsNothing);
    expect(_focus, 'cover');
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    expect(find.byKey(const ValueKey('source-site-sheet')), findsOneWidget);
    expect(_focus, 'source-action-返回');
    expect(find.text(site.name), findsNothing);
    expect(find.text('停用此片源'), findsNothing);
    expect(f.path, '/source');
    await _key(tester, LogicalKeyboardKey.select);
    // Visible again: leave for Settings › 配置源 on the active server's tab.
    expect(f.path, '/settings');
    expect(opensPrivateSources(f.router.state.uri), isTrue);
    expect(f.router.canPop(), isFalse); // Deep link: no synthetic home entry.
    expect(_focus, 'source-tab-A');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('生产路由：公共 → A → B → 公共；同名 ID 不混合目录、搜索、收藏、记录和续看', (tester) async {
    final f = _Fixture();
    await f.mount(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text('动作片 1-0'), findsWidgets);
    await f.go(tester, '/search', extra: {'keyword': '公共查询'});
    expect(find.text('公共搜索结果'), findsOneWidget);
    await f.go(tester, '/');

    for (final id in ['A', 'B']) {
      await f.pick(tester, id);
      f.expectPrivate(id, '/');
      // 主推区和继续观看行都是服务器续看；每个媒体库一行
      expect(find.text('$id 的服务器续看'), findsWidgets);
      expect(find.text('$id 的目录'), findsWidgets);
      await f.go(tester, '/library');
      f.expectPrivate(id, '/library');
      // 媒体库是分段控件，下面是这个媒体库的海报网格
      expect(find.text('$id 的目录'), findsOneWidget);
      expect(find.text('$id 的影片'), findsOneWidget);
      for (var n = 0; !(_focus ?? '').startsWith('lib-card-') && n < 3; n++) {
        await _key(tester, LogicalKeyboardKey.arrowDown);
      }
      final origin = FocusManager.instance.primaryFocus;
      expect(origin?.debugLabel, startsWith('lib-card-'));
      await _key(tester, LogicalKeyboardKey.select);
      // 电影的详情页；收藏按账号分开
      expect(_focus, 'private-detail-play');
      expect(find.text('已收藏'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await _frames(tester);
      expect(f.path, '/library');
      expect(FocusManager.instance.primaryFocus, same(origin));
      await _key(tester, LogicalKeyboardKey.gameButtonB);
      expect(_focus, 'nav-library');
      await _key(tester, LogicalKeyboardKey.gameButtonB);
      expect(f.path, '/');
      f.expectPrivate(id, '/');

      // 直播源和点播片源分开：用着私人服务器照样是直播页，频道照常加载
      await f.go(tester, '/live');
      expect(find.byType(LiveScreen), findsOneWidget);
      expect(find.byType(PrivateSection), findsNothing);
      expect(find.textContaining('暂不支持直播'), findsNothing);
      expect(find.text('测试频道 1'), findsWidgets);
      expect(f.live.requests, contains(liveTestSubscriptions.first.url));
      await f.go(tester, '/search', extra: {'keyword': '私有查询 $id'});
      f.expectPrivate(id, '/search');
      expect(find.text('$id 的搜索结果'), findsOneWidget);
      expect(f.media[id]!.searches, ['私有查询 $id']);
      expect(f.cms.searches, ['公共查询']);
      // 私人关键词只记在这个账号下，不进公共搜索记录
      expect(f.keywords.getAll(), ['公共查询', '公共旧搜索词']);
      expect(f.keywords.getAccount(id), ['私有查询 $id']);
      await f.go(tester, '/mine');
      f.expectPrivate(id, '/mine');
      for (final title in ['服务器续看', '收藏', '播放记录']) {
        expect(find.text('$id 的$title'), findsOneWidget);
      }
      await f.go(tester, '/');
    }
    await f.pick(tester, null);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(find.text('首页片源：公共站点'), findsOneWidget);
    expect(find.text('动作片 1-0'), findsWidgets);
    await f.go(tester, '/mine');
    expect(find.byType(MineScreen), findsOneWidget);
    expect(find.text('公共观看记录'), findsWidgets);
    expect(find.text('公共收藏'), findsOneWidget);
    expect(find.textContaining('的服务器续看'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('私源冷启动与前后台恢复不启动公共点播服务、直播照常同步；设置和管理可返回，切回公共后恢复同步与健康检查', (
    tester,
  ) async {
    final f = _Fixture(active: 'A');
    await f.mount(tester, app: true);
    void expectDormant() {
      final exists = f.container.exists;
      expect(exists(sourceLibraryProvider), isFalse);
      expect(exists(sourceHealthProvider), isFalse);
      expect(exists(searchProvider), isFalse);
      expect(exists(hotSearchProvider), isFalse);
      expect(exists(cmsApiProvider), isFalse);
      expect(f.storage.restores, 0);
      expect(f.parser.syncs, 0);
      expect(f.checker.probes, isEmpty);
    }

    expectDormant();
    // 直播源和点播片源分开：冷启动直接进私人服务器，直播配置照常同步
    expect(f.container.exists(liveProvider), isTrue);
    expect(f.live.catalogTokens, hasLength(1));
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(hours: 1));
    await _key(tester, LogicalKeyboardKey.arrowUp);
    for (final section in ['home', 'library', 'live', 'mine', 'search']) {
      if (section != 'home') {
        await _key(tester, LogicalKeyboardKey.arrowRight);
        await _frames(tester); // 400ms 导航停留后，等两个分区交叉淡入淡出结束。
      }
      if (section == 'live') {
        // 直播不归私人服务器管：同一个直播页，频道来自直播源
        expect(find.byType(LiveScreen), findsOneWidget);
        expect(find.byType(PrivateSection), findsNothing);
      } else {
        f.expectPrivate('A', section == 'home' ? '/' : '/$section');
      }
      expect(_focus, 'nav-$section');
      await _key(tester, LogicalKeyboardKey.arrowDown);
      expect(_focus, switch (section) {
        'home' => 'home-play',
        'library' => 'lib-cat:shared-id',
        'live' => startsWith('live:channel:'),
        // 和公共搜索页一样落在键盘上
        'search' => 'search-key-A',
        _ => 'private-page-action',
      });
      await _key(tester, LogicalKeyboardKey.gameButtonB);
      expect(_focus, 'nav-$section');
      expectDormant();
    }
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_focus, 'nav-settings');
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.byType(SourceManagePage), findsNothing);
    // 配置源分页：落在正在使用的 A 分页上
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_focus, 'source-tab-A');
    expect(find.text('正在使用'), findsOneWidget);
    // 公共片源分页休眠：只提供切回，不加载公共目录
    await _key(tester, LogicalKeyboardKey.arrowLeft);
    expect(_focus, 'source-tab-public');
    expect(find.text('切回公共片源'), findsOneWidget);
    expect(find.byType(SourceManagePage), findsNothing);
    expectDormant();
    // 停留切到 B 分页，在分页里改用 B
    await _key(tester, LogicalKeyboardKey.arrowRight);
    await _key(tester, LogicalKeyboardKey.arrowRight);
    expect(_focus, 'source-tab-B');
    expect(find.text('使用这个服务器'), findsOneWidget);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_focus, 'source-private-use');
    await _key(tester, LogicalKeyboardKey.select);
    expect(f.accounts.activeId, 'B');
    expect(find.text('正在使用'), findsOneWidget);
    expect(_focus, 'source-private-use');
    expect(f.path, '/settings');
    expectDormant();
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    expect(_focus, 'settings-nav-source');
    await f.go(tester, '/');
    f.expectPrivate('B', '/');
    expectDormant();
    final liveSyncs = f.live.catalogTokens.length;
    await f.pick(tester, null);
    await tester.pump(const Duration(seconds: 3));
    await _frames(tester);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(f.storage.restores, 1);
    expect(f.parser.syncs, 1);
    // 换点播片源不牵动直播
    expect(f.live.catalogTokens, hasLength(liveSyncs));
    expect(f.checker.probes, [f.storage.catalog.config.sites.single.api]);
    await f.pick(tester, 'A');
    await tester.pump(const Duration(hours: 1));
    await _frames(tester);
    expect(f.parser.syncs, 1);
    expect(f.checker.probes, hasLength(1));
    // 用着私人服务器，直播配置照常定时刷新
    expect(f.live.catalogTokens.length, greaterThan(liveSyncs));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('A 的迟到搜索不回填 B；私服出错不回退 CMS，重试仍请求原账号', (tester) async {
    final f = _Fixture(active: 'A');
    final pending = f.media['A']!.pendingSearch =
        Completer<List<PrivateItem>>();
    await f.mount(tester);
    // The source write finishes after the user dismissed the picker and went
    // to Search. A and B therefore use the *same mounted route* and keyword.
    final writing = f.accounts.pendingSelection = Completer<void>();
    await _toPicker(tester);
    await _key(tester, LogicalKeyboardKey.select);
    await _key(tester, LogicalKeyboardKey.arrowDown);
    expect(_focus, 'home-source-private-B');
    await _key(tester, LogicalKeyboardKey.select);
    await _key(tester, LogicalKeyboardKey.gameButtonB);
    await f.go(tester, '/search', extra: {'keyword': '同一个检索词'});
    expect(f.media['A']!.searches, ['同一个检索词']);
    writing.complete();
    await _frames(tester);
    expect(f.path, '/search');
    expect(find.text('B 的搜索结果'), findsOneWidget);
    pending.complete([_item('A 的迟到结果')]);
    await _frames(tester);
    f.expectPrivate('B', '/search');
    expect(find.text('B 的搜索结果'), findsOneWidget);
    f.media['B']!.offline = true;
    await f.go(tester, '/');
    f.expectPrivate('B', '/');
    expect(find.text('私人服务器没有连上'), findsOneWidget);
    expect(find.textContaining('无法加载'), findsOneWidget);
    expect(f.cms.calls, isEmpty);
    expect(f.cms.searches, isEmpty);
    expect(f.storage.restores, 0);
    f.media['B']!.offline = false;
    await tester.tap(find.text('重新检测'));
    await _frames(tester);
    expect(find.text('B 的目录'), findsWidgets);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('服务器续看清单晚到时主推背景换上图；切走再回来不重新加载', (tester) async {
    final f = _Fixture(active: 'A');
    const progress = Duration(minutes: 4), length = Duration(minutes: 24);
    // 本机记录只有片名和进度，服务器的清单才有剧名和背景图
    f.accounts.localHistory = [
      PrivateItem(
        id: 'ep16',
        title: '第 16 集',
        kind: MediaKind.episode,
        position: progress,
        duration: length,
      ),
    ];
    final backdrop = Uri.parse('https://nas.example/media/Items/s1/Backdrop');
    final server = f.media['A']!.pendingResume = Completer();
    await f.mount(tester);
    f.expectPrivate('A', '/');
    final stage = f.container.read(stageBackdropProvider).spec!;
    expect(stage.image, isNull);
    server.complete([
      PrivateItem(
        id: 'ep16',
        title: '第 16 集',
        kind: MediaKind.episode,
        seriesName: '老友记',
        backdrop: backdrop,
        position: progress,
        duration: length,
      ),
    ]);
    await _frames(tester);
    expect(find.text('老友记'), findsWidgets);
    // 同一集，背景从颜色渐变换成服务器的背景图
    expect(
      f.container.read(stageBackdropProvider).spec?.imageKey,
      contains('$backdrop'),
    );

    final browsed = f.media['A']!.browsed.length;
    await f.go(tester, '/library');
    f.expectPrivate('A', '/library');
    await f.go(tester, '/');
    f.expectPrivate('A', '/');
    // 媒体库、最近添加和续看清单都是刚才的，不再请求，也不先退回本机记录
    expect(f.media['A']!.resumes, 1);
    expect(f.media['A']!.browsed.where((p) => p == null), hasLength(1));
    expect(f.media['A']!.browsed.length, greaterThanOrEqualTo(browsed));
    expect(find.text('老友记'), findsWidgets);
    expect(
      f.container.read(stageBackdropProvider).spec?.imageKey,
      contains('$backdrop'),
    );
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('公共首页请求尚未返回时切到私源，迟到片单不覆盖私源内容或舞台', (tester) async {
    final f = _Fixture();
    final gate = f.cms.gate = Completer<void>();
    await f.mount(tester);
    expect(f.cms.calls, isNotEmpty);
    await f.pick(tester, 'A');
    final count = f.cms.calls.length;
    gate.complete();
    await _frames(tester);
    f.expectPrivate('A', '/');
    expect(find.text('A 的目录'), findsWidgets);
    expect(find.text('动作片 1-0'), findsNothing);
    expect(f.cms.calls.length, count);
    expect(f.container.read(stageBackdropProvider).spec?.lookup, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('深链、旧入口和播放器鉴权走真实 redirect；仅当前连接可进入私有播放器', (tester) async {
    final f = _Fixture(active: 'A');
    await f.mount(tester, initial: '/detail');
    f.expectPrivate('A', '/');
    for (final path in [
      '/aggregate-detail',
      '/player',
      '/magnet-player',
      '/category',
      '/detail',
    ]) {
      await f.go(tester, path);
      expect(f.path, '/', reason: path);
      f.expectPrivate('A', '/');
    }
    // 磁力播放器只给磁力索引片源：Jellyfin 账号拿着自己的连接也进不去
    await f.go(
      tester,
      '/magnet-player',
      extra: MagnetPlayRequest(
        connection: f.accounts.connections.first,
        media: 'm',
        title: '某剧',
      ),
    );
    expect(f.path, '/');
    f.expectPrivate('A', '/');
    // 直播源设置不跟着点播片源走：用着私人服务器也能打开
    await f.go(tester, '/live/subscriptions');
    expect(f.path, '/live/subscriptions');
    expect(find.byType(LiveSubscriptionsScreen), findsOneWidget);
    await f.go(tester, '/');
    f.expectPrivate('A', '/');
    // /source 和旧的私人服务器页地址都转到设置 › 配置源
    for (final path in ['/source', '/private-media']) {
      await f.go(tester, path);
      expect(f.path, '/settings', reason: path);
      expect(opensPrivateSources(f.router.state.uri), isTrue, reason: path);
      expect(find.byType(SourceManagePage, skipOffstage: false), findsNothing);
      expect(find.text('正在使用'), findsOneWidget, reason: path);
    }
    for (final path in ['/favorites', '/history']) {
      await f.go(tester, path);
      f.expectPrivate('A', '/mine');
      expect(find.text('A 的收藏'), findsOneWidget);
      expect(find.text('A 的播放记录'), findsOneWidget);
    }
    final a = f.accounts.connections.first;
    final movie = _item('A 的影片');
    for (final extra in <Object?>[
      null,
      (connection: f.accounts.connections.last, item: movie),
      (connection: PrivateConnection.fromMap(a.toMap()), item: movie),
      (connection: a, item: _item('目录', kind: MediaKind.folder)),
    ]) {
      await f.go(tester, '/private-player', extra: extra);
      expect(f.path, '/');
      expect(find.byType(PrivatePlayerScreen), findsNothing);
    }
    expect(f.media['A']!.played, isEmpty);
    expect(f.media['B']!.played, isEmpty);
    unawaited(
      f.router.push('/private-player', extra: (connection: a, item: movie)),
    );
    await _frames(tester);
    expect(find.byType(PrivatePlayerScreen), findsOneWidget);
    expect(f.media['A']!.played, ['A 的影片']);
    await tester.binding.handlePopRoute();
    await _frames(tester);
    expect(f.path, '/');
    expect(f.container.exists(cmsApiProvider), isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('公共模式仍可进入原有详情，不能用遗留私源播放参数进入私人播放器', (tester) async {
    final f = _Fixture();
    await f.mount(tester);
    await f.go(
      tester,
      '/detail',
      extra: {
        'site': f.storage.catalog.config.sites.single,
        'videoId': 'shared-id',
      },
    );
    expect(find.byType(DetailScreen), findsOneWidget);
    await f.go(
      tester,
      '/private-player',
      extra: (connection: f.accounts.connections.first, item: _item('A 的影片')),
    );
    expect(f.path, '/');
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(f.media['A']!.played, isEmpty);
    // 磁力播放器只给正在用的磁力索引片源：公共片源下（参数不对、不是电脑）
    // 都回首页
    for (final extra in <Object?>[
      null,
      MagnetPlayRequest(
        connection: PrivateConnection(
          id: 'idx',
          name: '索引',
          kind: PrivateKind.magnet,
          base: Uri.parse('http://192.168.1.10:4000'),
        ),
        media: 'm',
        title: '某剧',
      ),
    ]) {
      await f.go(tester, '/magnet-player', extra: extra);
      expect(f.path, '/');
      expect(find.byType(MagnetPlayerScreen), findsNothing);
    }
    expect(SbRoot.modeFor('/magnet-player'), BackdropMode.none);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('播放期间切换账号会撤下旧播放器，返回新账号首页', (tester) async {
    final f = _Fixture(active: 'A');
    await f.mount(tester);
    unawaited(
      f.router.push(
        '/private-player',
        extra: (connection: f.accounts.connections.first, item: _item('A 的影片')),
      ),
    );
    await _frames(tester);
    expect(find.byType(PrivatePlayerScreen), findsOneWidget);
    await f.accounts.select('B');
    f.container.read(privateSourceRevisionProvider.notifier).state++;
    await _frames(tester);
    expect(find.byType(PrivatePlayerScreen, skipOffstage: false), findsNothing);
    f.expectPrivate('B', '/');
    expect(f.media['B']!.played, isEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  test('真实 runtime 在同服切换时轮换 HTTP 鉴权，未解锁的旧凭证不能发出请求', () async {
    // Widget tests install an HTTP-400 stub. Use actual loopback sockets in
    // this non-widget test so assertions see the headers that reach the NAS.
    await HttpOverrides.runWithHttpOverrides(() async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final paths = <String>[];
      final authorizations = <String?>[];
      server.listen((request) async {
        paths.add(request.uri.path);
        authorizations.add(request.headers.value('Authorization'));
        request.response.write(jsonEncode({'Items': []}));
        await request.response.close();
      });
      final accounts = _Accounts(
        activeId: 'A',
        base: Uri.parse('http://127.0.0.1:${server.port}/nas'),
      );
      final c = ProviderContainer(
        overrides: [privateStoreProvider.overrideWithValue(accounts)],
      );
      addTearDown(c.dispose);
      final a = accounts.connections.first, b = accounts.connections.last;
      // Same ownership watch as StreamBoxApp; no override of either adapter.
      final owner = c.listen(currentPrivateAdapterProvider, (_, _) {});
      addTearDown(owner.close);
      final aSession = c.read(privateAdapterProvider(a));
      await aSession.browse(null);
      expect(a.base.path, isEmpty);
      expect(aSession.requestRoot.path, '/nas/');
      expect(paths.single, '/nas/Users/user-A/Views');
      expect(authorizations.single, contains('Token="test-token-A"'));
      Future<void> select(String? id) async {
        await accounts.select(id);
        c.read(privateSourceRevisionProvider.notifier).state++;
        await c.pump();
      }

      await select('B');
      final vault = accounts.pendingSecret = Completer<String>();
      final blocked = c.read(privateAdapterProvider(b)).search('不应发出');
      expect(accounts.vaultReads.last, 'B');
      await select(null);
      final rejects = expectLater(blocked, throwsStateError);
      vault.complete('retired-B');
      await rejects;
      expect(paths, hasLength(1));
      accounts.pendingSecret = null;
      await select('B');
      await c.read(privateAdapterProvider(b)).search('正常请求');
      expect(paths, hasLength(2));
      expect(paths.last, '/nas/Users/user-B/Items');
      expect(authorizations.last, contains('Token="test-token-B"'));
      expect(authorizations.last, isNot(contains('test-token-A')));
      expect(() => c.read(privateAdapterProvider(a)), throwsStateError);
      // Artwork must use the decrypted account root too, not the wider
      // display origin (shared by both accounts and other proxy mounts).
      final outside = privateImageProvider((
        connection: b,
        url: b.base.resolve('/other/poster'),
      ));
      final observing = c.listen(outside, (_, _) {});
      addTearDown(observing.close);
      await expectLater(c.read(outside.future), throwsA(isA<HttpException>()));
      expect(paths, isNot(contains('/other/poster')));
      final inside = privateImageProvider((
        connection: b,
        url: b.base.resolve('/nas/poster'),
      ));
      final art = c.listen(inside, (_, _) {});
      addTearDown(art.close);
      expect(await c.read(inside.future), isNotEmpty);
      expect(paths.last, '/nas/poster');
      expect(authorizations.last, contains('Token="test-token-B"'));
    }, _LoopbackHttp());
  });
}

class _LoopbackHttp extends HttpOverrides {}
