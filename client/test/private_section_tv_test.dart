import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/platform/voice_input.dart';
import 'package:streambox/data/cover/cover_resolver.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/playback_sync.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'support/sb_harness.dart';

final _account = PrivateConnection(
  id: 'alice',
  name: '家里的媒体库',
  kind: PrivateKind.jellyfin,
  base: Uri.parse('https://media.example'),
);
const _series = PrivateItem(id: 's', title: '星际旅行', kind: MediaKind.series);
const _season = PrivateItem(id: 's1', title: '第一季', kind: MediaKind.season);
const _episode = PrivateItem(id: 'e1', title: '启航', kind: MediaKind.episode);

class _Catalog extends Fake implements PrivateAdapter {
  final searches = <String>[];
  bool failRoot = false;
  List<PrivateItem> matches = [_episode];
  Completer<List<PrivateItem>>? pending;
  Future<List<PrivateItem>> Function() loadResume = () async => [];
  int resumeCalls = 0;

  @override
  Future<List<PrivateItem>> browse(String? parent) async {
    if (parent == null && failRoot) {
      failRoot = false;
      throw StateError('offline');
    }
    return switch (parent) {
      null => [_series],
      's' => [_season],
      's1' => [_episode],
      _ => [],
    };
  }

  @override
  Future<List<PrivateItem>> search(String query) async {
    searches.add(query);
    return pending?.future ?? matches;
  }

  @override
  Future<List<PrivateItem>> resume() {
    resumeCalls++;
    return loadResume();
  }
}

class _Store extends Fake implements PrivateStore {
  final watched = <String, List<PrivateItem>>{};
  final liked = <String, List<PrivateItem>>{};
  late PrivateConnection Function() current;
  @override
  String get activeId => current().id;
  @override
  List<PrivateConnection> get connections => [current()];
  @override
  List<PrivateItem> history(String id) => watched[id] ?? [];
  @override
  List<PrivateItem> favorites(String id) => liked[id] ?? [];
  @override
  Future<void> toggleFavorite(String id, PrivateItem item) async {
    final list = liked.putIfAbsent(id, () => []);
    if (list.any((e) => e.id == item.id)) {
      list.removeWhere((e) => e.id == item.id);
    } else {
      list.add(item);
    }
  }
}

class _Voice extends VoiceInput {
  @override
  Future<bool> available() async => true;
  @override
  Future<String?> listen() async => '启航';
}

class _CoverSpy extends SbNoCover {
  final titles = <String>[];
  @override
  Future<ResolvedCover?> resolve(String title, String? year) async {
    titles.add(title);
    return null;
  }
}

Future<GoRouter> _pump(
  WidgetTester tester, {
  String path = '/library',
  PrivateConnection? connection,
  String? keyword,
  int? voice,
  _Catalog? catalog,
  _Store? store,
  VoiceInput? voiceInput,
  List<Override> extra = const [],
  ValueNotifier<PrivateConnection>? selection,
}) async {
  useTvScreen(tester);
  final account = connection ?? _account;
  final accounts = (store ?? _Store())
    ..current = () => selection?.value ?? account;
  final router = GoRouter(
    initialLocation: path,
    routes: [
      ShellRoute(
        pageBuilder: (_, s, child) => sbPage(
          s,
          SbShell(location: s.uri.path, child: child),
          name: 'shell',
        ),
        routes: [
          for (final section in ['/', '/library', '/mine', '/search', '/live'])
            GoRoute(
              path: section,
              pageBuilder: (_, s) {
                Widget content(PrivateConnection c) => PrivateSection(
                  connection: c,
                  path: section,
                  initialKeyword: keyword,
                  voiceRequest: voice,
                );
                return sbSectionPage(
                  s,
                  selection == null
                      ? content(account)
                      : ValueListenableBuilder(
                          valueListenable: selection,
                          builder: (_, c, _) => content(c),
                        ),
                );
              },
            ),
        ],
      ),
      GoRoute(
        path: '/private-player',
        builder: (_, state) {
          final args =
              state.extra as ({PrivateConnection connection, PrivateItem item});
          return Center(
            child: Text('正在播放 ${args.connection.id} / ${args.item.title}'),
          );
        },
      ),
    ],
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...sbTestOverrides(voice: voiceInput),
        privateAdapterProvider(
          account,
        ).overrideWith((_) => catalog ?? _Catalog()),
        privateStoreProvider.overrideWithValue(accounts),
        ...extra,
      ],
      child: sbTestApp(router: router, rootRouter: true),
    ),
  );
  await tester.pumpAndSettle();
  return router;
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('方向键逐层进入剧集和季，系统返回与遥控返回恢复原入口', (tester) async {
    await _pump(tester);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final seriesFocus = FocusManager.instance.primaryFocus;
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('第一季'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final seasonFocus = FocusManager.instance.primaryFocus;
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('启航'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final episodeFocus = FocusManager.instance.primaryFocus;
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('加入收藏'), findsOneWidget);
    // 浮层的系统返回不能误退它下面的季目录。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('加入收藏'), findsNothing);
    expect(FocusManager.instance.primaryFocus, episodeFocus);
    await _press(tester, LogicalKeyboardKey.mediaPlayPause);
    expect(find.text('正在播放 alice / 启航'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, episodeFocus);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsNothing);
    expect(FocusManager.instance.primaryFocus, seasonFocus);
    await _press(tester, LogicalKeyboardKey.escape);
    expect(find.text('第一季'), findsNothing);
    expect(FocusManager.instance.primaryFocus, seriesFocus);
    // 已经回到本分区根目录：此时把返回键交还给六栏外壳。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-library');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus, seriesFocus);
  });

  testWidgets('搜索结果可用遥控加入收藏，在我的里取消不影响另一账号', (tester) async {
    final store = _Store()..liked['bob'] = [_episode];
    final router = await _pump(
      tester,
      path: '/search',
      keyword: '启航',
      store: store,
    );
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    router.go('/mine');
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('取消收藏'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('启航'), findsNothing);
    expect(store.favorites('bob'), [_episode]);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-page-action',
    );
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-mine');
  });

  testWidgets('WebDAV 搜索解释根目录范围，遥控确认输入并进入本账号播放器', (tester) async {
    final dav = PrivateConnection(
      id: 'dav',
      name: '家庭影碟',
      kind: PrivateKind.webdav,
      base: Uri.parse('https://nas.example/dav/'),
    );
    final catalog = _Catalog();
    await _pump(tester, path: '/search', connection: dav, catalog: catalog);
    expect(find.textContaining('仅搜索根目录'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.select);
    await tester.enterText(find.byType(TextField), '启航');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(catalog.searches, ['启航']);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('加入收藏'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在播放 dav / 启航'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsOneWidget);
  });

  testWidgets('WebDAV 首页与我的只读本账号记录，不请求服务器续看', (tester) async {
    final store = _Store()
      ..watched['alice'] = [
        _episode.at(const Duration(minutes: 11), const Duration(hours: 1)),
      ]
      ..watched['bob'] = [
        const PrivateItem(
          id: 'e1',
          title: '另一个账号的同名 ID',
          kind: MediaKind.movie,
        ),
      ]
      ..liked['alice'] = [_series]
      ..liked['bob'] = [_season];
    final catalog = _Catalog();
    final router = await _pump(
      tester,
      path: '/',
      store: store,
      catalog: catalog,
      connection: PrivateConnection(
        id: 'alice',
        name: '家庭影碟',
        kind: PrivateKind.webdav,
        base: _account.base,
      ),
    );
    expect(find.text('媒体库'), findsOneWidget);
    expect(find.text('切换片源'), findsOneWidget);
    expect(find.text('启航'), findsOneWidget);
    expect(find.textContaining('另一个账号'), findsNothing);
    router.go('/mine');
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsNWidgets(2));
    expect(find.text('星际旅行'), findsOneWidget);
    expect(find.text('第一季'), findsNothing);
    final ref = ProviderScope.containerOf(
      tester.element(find.byType(PrivateSection)),
    );
    store.watched['alice'] = [
      _episode.at(const Duration(hours: 1), const Duration(hours: 1)),
    ];
    ref.read(privateCatalogRevisionProvider(_account.id).notifier).state++;
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsOneWidget);
    expect(find.text('还没有看到一半的媒体。'), findsOneWidget);
    expect(find.textContaining('另一个账号'), findsNothing);
    expect(catalog.resumeCalls, 0);
  });

  for (final kind in [PrivateKind.jellyfin, PrivateKind.emby]) {
    testWidgets('${kind.name} 采用服务器续看清单和进度，本地播放记录仍保留', (tester) async {
      const duration = Duration(hours: 1);
      const localOnly = PrivateItem(
        id: 'm',
        title: '在另一设备看完',
        kind: MediaKind.movie,
      );
      final store = _Store()
        ..watched['alice'] = [
          localOnly.at(const Duration(minutes: 8), duration),
          _episode.at(duration, duration),
        ];
      // 本机已看完「启航」，但另一台设备重新开始了播放。
      // 58/60 已超过本地完播阈值，服务器仍将它列为续看。
      final catalog = _Catalog()
        ..loadResume = () async => [
          _episode.at(const Duration(minutes: 58), duration),
        ];
      final router = await _pump(
        tester,
        path: '/',
        catalog: catalog,
        store: store,
        connection: PrivateConnection(
          id: 'alice',
          name: '电影库',
          kind: kind,
          base: _account.base,
        ),
      );
      expect(find.text('在另一设备看完'), findsNothing);
      expect(find.text('单集 · 看到 58:00'), findsOneWidget);
      router.go('/mine');
      await tester.pumpAndSettle();
      expect(find.text('在另一设备看完'), findsOneWidget); // 只在本机播放记录
      expect(find.text('电影 · 看到 8:00'), findsOneWidget);
      expect(find.text('启航'), findsNWidgets(2)); // 续看与本机记录独立
      expect(find.text('单集 · 看到 58:00'), findsOneWidget);
      expect(find.text('单集 · 已看完'), findsOneWidget);
    });
  }

  testWidgets('加载及断网时回退本机进度，重试成功后的服务器空清单不再回退', (tester) async {
    const duration = Duration(hours: 1);
    final store = _Store()
      ..watched['alice'] = [_episode.at(const Duration(minutes: 11), duration)];
    final pending = Completer<List<PrivateItem>>();
    final catalog = _Catalog()..loadResume = () => pending.future;
    await _pump(tester, path: '/', catalog: catalog, store: store);
    expect(find.text('单集 · 看到 11:00'), findsOneWidget);
    pending.completeError(StateError('离线'));
    await tester.pumpAndSettle();
    expect(find.text('单集 · 看到 11:00'), findsOneWidget);
    expect(find.text('重试同步'), findsOneWidget);
    catalog.loadResume = () async => [];
    await tester.tap(find.text('重试同步'));
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsNothing);
    expect(find.text('还没有看到一半的媒体。'), findsOneWidget);
    expect(store.history('alice').single.position, const Duration(minutes: 11));
  });

  testWidgets('停止上报未完成时显示本地续看，不读取旧服务进度，也不等待其他账号', (tester) async {
    const duration = Duration(hours: 1);
    final sync = PrivatePlaybackSync();
    final otherAccount = Completer<void>();
    sync.finishing('bob', otherAccount.future);
    var serverMinutes = 3;
    final store = _Store();
    final catalog = _Catalog()
      ..loadResume = () async => [
        _episode.at(Duration(minutes: serverMinutes), duration),
      ];
    await _pump(
      tester,
      path: '/',
      store: store,
      catalog: catalog,
      extra: [privatePlaybackSyncProvider.overrideWithValue(sync)],
    );
    expect(find.text('单集 · 看到 3:00'), findsOneWidget);
    final stop = Completer<void>();
    sync.finishing(
      'alice',
      stop.future.then((_) {
        serverMinutes = 15;
      }),
    );
    final ref = ProviderScope.containerOf(
      tester.element(find.byType(PrivateSection)),
    );
    store.watched['alice'] = [
      _episode.at(const Duration(minutes: 14), duration),
    ];
    ref.read(privateCatalogRevisionProvider('alice').notifier).state++;
    await tester.pumpAndSettle();
    expect(catalog.resumeCalls, 1);
    expect(find.text('单集 · 看到 14:00'), findsOneWidget);
    stop.complete();
    await tester.pumpAndSettle();
    expect(catalog.resumeCalls, 2);
    expect(find.text('单集 · 看到 15:00'), findsOneWidget);
    otherAccount.complete();
  });

  testWidgets('搜索支持路由关键词和系统语音；私源直播不显示公共频道', (tester) async {
    final catalog = _Catalog();
    final router = await _pump(
      tester,
      path: '/search',
      keyword: '初次搜索',
      voice: 1,
      voiceInput: _Voice(),
      catalog: catalog,
    );
    expect(catalog.searches, ['初次搜索', '启航']);
    expect(find.text('“启航”的结果'), findsOneWidget);
    router.go('/live');
    await tester.pumpAndSettle();
    expect(find.textContaining('暂不支持直播'), findsOneWidget);
    expect(find.text('切换片源'), findsOneWidget);
  });

  testWidgets('切换同一服务器上的账号后，晚到的旧搜索结果不会写入新页面', (tester) async {
    final old = _Catalog()..pending = Completer<List<PrivateItem>>();
    final bob = PrivateConnection(
      id: 'bob',
      name: '访客片库',
      kind: _account.kind,
      base: _account.base,
    );
    final selection = ValueNotifier(_account);
    addTearDown(selection.dispose);
    final fresh = _Catalog()
      ..matches = [
        const PrivateItem(id: 'e1', title: '访客的电影', kind: MediaKind.movie),
      ];
    await _pump(
      tester,
      path: '/search',
      keyword: '电影',
      catalog: old,
      selection: selection,
      extra: [privateAdapterProvider(bob).overrideWithValue(fresh)],
    );
    selection.value = bob;
    await tester.pumpAndSettle();
    expect(find.text('访客的电影'), findsOneWidget);
    old.pending!.complete([_episode]);
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsNothing);
    expect(find.text('访客的电影'), findsOneWidget);
  });

  testWidgets('私源封面通过当前连接取图，失败或打开详情不触发外部封面查找', (tester) async {
    final image = _account.base.resolve('/cover/007');
    final catalog = _Catalog()
      ..matches = [
        PrivateItem(
          id: '007',
          title: '不公开的电影',
          kind: MediaKind.movie,
          image: image,
        ),
      ];
    final covers = _CoverSpy();
    var fetched = false;
    await _pump(
      tester,
      path: '/search',
      keyword: '电影',
      catalog: catalog,
      extra: [
        coverResolverProvider.overrideWithValue(covers),
        privateImageProvider((connection: _account, url: image)).overrideWith((
          _,
        ) async {
          fetched = true;
          throw StateError('图片暂时离线');
        }),
      ],
    );
    expect(fetched, isTrue);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('播放'), findsOneWidget);
    expect(covers.titles, isEmpty);
  });

  testWidgets('私源目录出错后遥控重试，焦点仍可进入内容', (tester) async {
    await _pump(tester, catalog: _Catalog()..failRoot = true);
    expect(find.text('重试'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('星际旅行'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('第一季'), findsOneWidget);
  });
}
