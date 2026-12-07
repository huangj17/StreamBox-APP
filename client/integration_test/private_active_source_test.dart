import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:streambox/core/platform/platform_service.dart';
import 'package:streambox/core/router/app_router.dart';
import 'package:streambox/core/router/locations.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/local/search_history_storage.dart';
import 'package:streambox/data/local/source_storage.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/data/sources/source_parser.dart';
import 'package:streambox/features/home/home_screen.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/live/live_screen.dart';
import 'package:streambox/features/live/providers/live_provider.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/features/source/providers/source_library_provider.dart';
import 'package:streambox/features/source/source_manage_page.dart';

import '../test/support/sb_harness.dart';

// Keep the real router, shell, source picker, private providers and storage.
// Only the public catalog bootstrap is offline. No user source list is opened.
class _EmptyPublicCatalog extends SourceLibraryNotifier {
  _EmptyPublicCatalog(Dio dio) : super(SourceStorage(), SourceParser(dio));
  @override
  Future<void> restore() async {}
}

const _prefix = '/reverse-proxy/dav/media/';
const _movie = 'Lighthouse-42.mp4', _other = 'Observatory-17.mkv';
const _watched = 'Previously watched on this device';
const _user = 'fixture-reader';

/// All HTTP is on the tested device's loopback interface. Reject rather than
/// serve the fixture for a wrong credential, URL prefix, method or depth.
class _Dav {
  _Dav(this.server, this.secret);
  final HttpServer server;
  final String secret;
  int accepted = 0, rejected = 0;
  Uri get base => Uri.parse('http://127.0.0.1:${server.port}$_prefix');

  static Future<_Dav> start() async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final dav = _Dav(server, PrivateStore.newId());
    server.listen(dav.serve);
    return dav;
  }

  Future<void> serve(HttpRequest req) async {
    final auth = 'Basic ${base64Encode(utf8.encode('$_user:$secret'))}';
    await req.drain<void>();
    final res = req.response;
    if (req.method != 'PROPFIND' ||
        req.uri.path != _prefix ||
        req.uri.hasQuery ||
        req.headers.value('depth') != '1' ||
        req.headers.value('authorization') != auth) {
      rejected++;
      res.statusCode = HttpStatus.unauthorized;
    } else {
      accepted++;
      res.statusCode = HttpStatus.multiStatus;
      res.headers.contentType = ContentType(
        'application',
        'xml',
        charset: 'utf-8',
      );
      res.write('''<?xml version="1.0"?>
<d:multistatus xmlns:d="DAV:">
${['', _movie, _other].map((name) => '''
  <d:response><d:href>$_prefix$name</d:href><d:propstat><d:prop>
    <d:displayname>$name</d:displayname>
    <d:resourcetype>${name.isEmpty ? '<d:collection/>' : ''}</d:resourcetype>
  </d:prop><d:status>HTTP/1.1 200 OK</d:status></d:propstat></d:response>''').join()}
</d:multistatus>''');
    }
    await res.close();
  }
}

String? get _focus => FocusManager.instance.primaryFocus?.debugLabel;

Future<void> _until(
  WidgetTester t,
  bool Function() ready,
  String description,
) async {
  final timeout = Stopwatch()..start();
  while (!ready() && timeout.elapsed < const Duration(seconds: 10)) {
    await t.pump(const Duration(milliseconds: 50));
  }
  expect(ready(), isTrue, reason: '$description; focus=$_focus');
}

Future<void> _key(
  WidgetTester t,
  LogicalKeyboardKey key, {
  String? focus,
}) async {
  await t.sendKeyEvent(key);
  await t.pumpAndSettle();
  if (focus != null) {
    await _until(t, () => _focus == focus, 'after ${key.keyLabel}: $focus');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'production router switches between the public catalog and a real authenticated WebDAV account',
    (t) async {
      await PlatformService.init();
      if (Platform.isAndroid) expect(PlatformService.isTv, isTrue);
      final dir = await Directory.systemTemp.createTemp(
        'private-active-source-',
      );
      Hive.init(dir.path);
      final store = PrivateStore();
      final publicFavorites = FavoriteStorage();
      final publicHistory = HistoryStorage();
      final searchHistory = SearchHistoryStorage();
      final dav = await _Dav.start();
      final id = PrivateStore.newId();
      final dio = Dio();
      final publicRequests = <String>[];
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (opts, handler) {
            publicRequests.add(opts.path);
            handler.reject(
              DioException(
                requestOptions: opts,
                error: 'Unexpected public I/O',
              ),
            );
          },
        ),
      );
      final router = buildAppRouter();
      final container = ProviderContainer(
        overrides: [
          ...sbTestOverrides(),
          privateStoreProvider.overrideWithValue(store),
          favoriteStorageProvider.overrideWithValue(publicFavorites),
          historyStorageProvider.overrideWithValue(publicHistory),
          searchHistoryStorageProvider.overrideWithValue(searchHistory),
          dioProvider.overrideWithValue(dio),
          sourceLibraryProvider.overrideWith((_) => _EmptyPublicCatalog(dio)),
        ],
      );
      // Flutter can terminate the widget test on a production framework
      // assertion. Clean native resources in teardown, independent of frames.
      addTearDown(() async {
        try {
          await store.init();
          await store.remove(id); // only this test's random credential
        } finally {
          await Hive.close();
          await dir.delete(recursive: true);
        }
      });
      addTearDown(() => dav.server.close(force: true));
      addTearDown(() => dio.close(force: true));
      addTearDown(container.dispose);
      addTearDown(router.dispose);
      try {
        final seed = PrivateStore();
        await seed.init();
        await seed.add(
          PrivateConnection(
            id: id,
            name: 'TV integration NAS',
            kind: PrivateKind.webdav,
            base: dav.base,
            username: _user,
          ),
          dav.secret,
        );
        await seed.checkpoint(
          id,
          const PrivateItem(
            id: 'old.mp4',
            title: _watched,
            kind: MediaKind.file,
            position: Duration(minutes: 2),
            duration: Duration(minutes: 8),
          ),
        );
        await Hive.close();
        // The adapter must reconstruct the account from disk and retrieve
        // its password from the OS vault, not reuse the object used to seed it.
        await Future.wait([
          store.init(),
          publicFavorites.init(),
          publicHistory.init(),
          searchHistory.init(),
        ]);
        // Register an IME only to supply text; all navigation and actions use keys.
        t.testTextInput.register();
        await t.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: sbTestApp(router: router, rootRouter: true),
          ),
        );
        await t.pumpAndSettle();
        const down = LogicalKeyboardKey.arrowDown,
            up = LogicalKeyboardKey.arrowUp,
            right = LogicalKeyboardKey.arrowRight,
            left = LogicalKeyboardKey.arrowLeft;
        final ok = Platform.isMacOS
            ? LogicalKeyboardKey.enter
            : LogicalKeyboardKey.select;
        final back = Platform.isMacOS
            ? LogicalKeyboardKey.escape
            : LogicalKeyboardKey.gameButtonB;
        Future<void> nav(
          LogicalKeyboardKey direction,
          String tab,
          String path,
        ) async {
          await _key(t, direction, focus: 'nav-$tab');
          await _key(t, ok);
          await _until(
            t,
            () =>
                router.routerDelegate.currentConfiguration.uri.path == path &&
                _focus == 'nav-$tab',
            'production route $path',
          );
          expect(find.byType(PrivateSection), findsOneWidget);
        }

        // 私人首页和公共首页同一套：片源行在内容行下面
        Future<void> toPicker() async {
          for (var n = 0; _focus != 'home-source-picker' && n < 8; n++) {
            await _key(t, down);
          }
          expect(_focus, 'home-source-picker');
        }

        await _until(
          t,
          () => _focus == 'home-add-source',
          'public home initial focus',
        );
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(dav.accepted, 0);
        await _key(t, down, focus: 'home-source-picker');
        await _key(t, ok, focus: 'home-source-public');
        await _key(t, down, focus: 'home-source-private-$id');
        await _key(t, ok);
        await _until(
          t,
          () => find.text(_movie).evaluate().isNotEmpty,
          'WebDAV listing on home',
        );
        // 和公共首页同一套页面：主推区是本机续看，根目录的视频是一行
        expect(find.text(_watched), findsWidgets);
        expect(find.text('根目录'), findsOneWidget);
        expect(find.text(_other), findsOneWidget);
        expect(store.activeId, id);
        expect(container.read(activePrivateConnectionProvider)?.id, id);
        expect(dav.accepted, greaterThan(0));
        expect(t.widget<HomeScreen>(find.byType(HomeScreen)).private?.id, id);
        debugPrint('Active source: authenticated WebDAV home');

        await _key(t, back, focus: 'nav-home');
        await nav(right, 'library', '/library');
        await _until(
          t,
          () => find.text(_movie).evaluate().isNotEmpty,
          'WebDAV listing in library',
        );
        // 片库同样是分段 + 海报网格；WebDAV 根目录里的视频在「根目录」
        expect(find.text('根目录'), findsOneWidget);
        expect(find.text(_other), findsOneWidget);
        // 直播源和点播片源分开：用着私人服务器照样是直播页
        await nav(right, 'live', '/live');
        expect(find.byType(LiveScreen), findsOneWidget);
        expect(find.byType(PrivateSection), findsNothing);
        expect(container.exists(liveProvider), isTrue);
        debugPrint('Active source: private library and independent live');
        await nav(right, 'mine', '/mine');
        expect(find.text(_watched), findsWidgets);
        expect(find.text(_movie), findsNothing);
        await nav(right, 'search', '/search');
        expect(find.textContaining('仅搜索根目录'), findsOneWidget);

        final beforeSearch = dav.accepted;
        // 和公共搜索页同一套键盘：从 A 往下走到「中文输入」
        await _key(t, down, focus: 'search-key-A');
        for (var i = 0; i < 6; i++) {
          await _key(t, down);
        }
        await _key(t, down, focus: 'search-key-ime');
        await _key(t, ok, focus: 'search-input');
        await t.enterText(find.byType(TextField), 'lighthouse');
        await _key(t, down, focus: 'search-submit');
        await _key(t, ok);
        await _until(
          t,
          () => find.text(_movie).evaluate().isNotEmpty,
          'filtered WebDAV search',
        );
        expect(find.text(_other), findsNothing);
        expect(dav.accepted, greaterThan(beforeSearch));
        debugPrint(
          'Active source: filtered WebDAV search, ${dav.accepted} listings',
        );
        expect(searchHistory.getAccount(id), ['lighthouse']);
        expect(searchHistory.getAll(), isEmpty);
        await _key(t, down, focus: 'search-video-private:$id-$_movie');
        // 打开详情页，播放右边是收藏
        await _key(t, ok, focus: 'private-detail-play');
        await _key(t, right, focus: 'private-detail-favorite');
        await _key(t, ok);
        await _until(
          t,
          () => store.favorites(id).any((it) => it.id == _movie),
          'saved search result',
        );
        await _key(t, back, focus: 'search-video-private:$id-$_movie');
        await _key(t, back, focus: 'nav-search');
        await nav(left, 'mine', '/mine');
        expect(find.text(_movie), findsOneWidget);
        expect(find.text(_watched), findsWidgets);
        expect(publicRequests, isEmpty);
        expect(dav.rejected, 0);
        debugPrint('Active source: private history and newly saved favorite');

        await _key(t, back, focus: 'nav-home');
        await _until(
          t,
          () => router.routerDelegate.currentConfiguration.uri.path == '/',
          'return home',
        );
        await toPicker();
        await _key(t, ok, focus: 'home-source-private-$id');
        await _key(t, up, focus: 'home-source-browse-public');
        await _key(t, up, focus: 'home-source-public');
        debugPrint('Active source: switching back to public');
        await _key(t, ok, focus: 'home-add-source');
        expect(find.byType(HomeScreen), findsOneWidget);
        expect(find.byType(PrivateSection), findsNothing);
        expect(find.text(_movie), findsNothing);
        expect(store.activeId, isNull);
        expect(container.read(activePrivateConnectionProvider), isNull);

        // Confirm on the public home pushes /source. Check the actual top
        // match: the base URI is still "/" throughout both pushed pages.
        await _key(t, ok, focus: 'add-source');
        expect(router.state.matchedLocation, '/source');
        expect(find.byType(SourceManagePage), findsOneWidget);
        await _key(t, up, focus: 'source-home');
        await _key(t, ok, focus: 'home-source-public');
        await _key(t, down, focus: 'home-source-private-$id');
        // The private server is managed in Settings › 配置源, on its tab.
        await _key(t, ok, focus: 'source-tab-$id');
        expect(router.state.matchedLocation, '/settings');
        expect(opensPrivateSources(router.state.uri), isTrue);
        expect(find.text('正在使用'), findsOneWidget);
        expect(
          find.byType(SourceManagePage, skipOffstage: false),
          findsNothing,
        );
        // Back: content → settings side panel → top nav → private home.
        await _key(t, back, focus: 'settings-nav-source');
        await _key(t, back);
        await _key(t, back);
        expect(router.state.matchedLocation, '/');
        expect(router.canPop(), isFalse);
        expect(
          t.widget<PrivateSection>(find.byType(PrivateSection)).connection.id,
          id,
        );
        await _until(
          t,
          () => find.text(_movie).evaluate().isNotEmpty,
          'private home after Back',
        );
        await _key(t, down, focus: 'home-play');
        await toPicker();
        // Prove the focus can activate its action, not just be seen.
        await _key(t, ok, focus: 'home-source-private-$id');
        await _key(t, back, focus: 'home-source-picker');
        debugPrint(
          'Active source: /source moved to Settings; Back reached the private home and its picker',
        );
        expect(publicRequests, isEmpty);
        expect(dav.rejected, 0);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await t.pumpAndSettle();
      } finally {
        t.testTextInput.unregister();
      }
    },
  );
}
