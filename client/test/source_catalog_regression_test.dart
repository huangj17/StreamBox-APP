import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/local/source_storage.dart';
import 'package:streambox/data/models/favorite_item.dart';
import 'package:streambox/data/models/source_config.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/data/sources/source_health_checker.dart';
import 'package:streambox/data/sources/source_parser.dart';
import 'package:streambox/features/source/providers/source_library_provider.dart';
import 'package:streambox/features/source/providers/source_provider.dart';
import 'package:streambox/features/source/source_manage_page.dart';

const root = SourceStorage.officialUrl;
const remote = 'https://remote.example/config.json';
const apiA = 'https://a.example/api.php';
const apiB = 'https://b.example/api.php';
const apiC = 'https://c.example/api.php';
Map<String, dynamic> inline(String title, String api) => {
  'title': title,
  'data': [
    {'id': 'main', 'name': title, 'url': api},
  ],
};
const external = {'title': 'B', 'data': remote};
const earlier = 'https://early.example/box.json';
Map<String, dynamic> box(String api) => {
  'sites': [
    {'key': 'main', 'name': api, 'api': api, 'type': 3},
  ],
};

void main() {
  late Directory temp;
  late SourceStorage storage;
  late _Adapter adapter;
  late Dio dio;
  late SourceLibraryNotifier library;
  setUp(() async {
    temp = await Directory.systemTemp.createTemp('streambox-review-');
    Hive.init(temp.path);
    storage = SourceStorage();
    await storage.init();
    adapter = _Adapter()
      ..documents.addAll({
        root: jsonEncode([inline('A', apiA), external]),
        remote: jsonEncode([
          {'id': 'b', 'name': 'B', 'url': apiB},
        ]),
      });
    dio = Dio()..httpClientAdapter = adapter;
    library = SourceLibraryNotifier(storage, SourceParser(dio));
  });
  tearDown(() async {
    if (library.mounted) library.dispose();
    dio.close(force: true);
    await Hive.close();
    await temp.delete(recursive: true);
  });
  Future<void> start() async {
    await library.restore();
    await library.refreshAll();
  }

  Future<void> restart() async {
    library.dispose();
    await Hive.close();
    await storage.init();
    library = SourceLibraryNotifier(storage, SourceParser(dio));
    await library.restore();
  }

  Map<String, String> keys() => {
    for (final site in library.state.allSites) site.identity: site.key,
  };

  test('新增排序靠前的同 key 订阅、删除和重启均不转让收藏与历史', () async {
    adapter.documents.addAll({
      root: '[]',
      remote: jsonEncode(box(apiA)),
      earlier: jsonEncode(box(apiB)),
    });
    await start();
    await library.add(remote);
    final original = library.state.activeSites.single.key;
    expect(original, 'main');
    final favorites = FavoriteStorage();
    final history = HistoryStorage();
    await favorites.init();
    await history.init();
    await favorites.add(
      FavoriteItem(
        videoId: '7',
        siteKey: original,
        title: '片名',
        cover: '',
        createdAt: DateTime.utc(2026),
      ),
    );
    await history.save(
      WatchHistory(
        videoId: '7',
        siteKey: original,
        title: '片名',
        cover: '',
        episodeName: '1',
        episodeIndex: 0,
        positionMs: 1000,
        durationMs: 2000,
        updatedAt: DateTime.utc(2026),
      ),
    );
    await library.add(earlier);
    final other = keys()[apiB]!;
    expect(other, isNot(original));
    expect(keys()[apiA], original);
    await library.remove(remote);
    await restart();
    await library.refreshAll();
    await favorites.init();
    await history.init();
    expect(keys(), {apiB: other});
    expect(favorites.isFavorited('7', other), isFalse);
    expect(history.getAllUnfiltered().single.siteKey, original);
    await library.remove(earlier);
    await restart();
    await library.refreshAll();
    await library.add(earlier);
    await library.add(remote);
    expect(keys(), {apiB: other, apiA: original});
    await favorites.init();
    expect(favorites.isFavorited('7', keys()[apiA]!), isTrue);
    adapter.documents[remote] = jsonEncode(box(apiC));
    await library.refresh(remote);
    expect(keys()[apiC], isNot(anyOf(original, other)));
    expect(keys().values, isNot(contains(original)));
  });

  test('升级按完整缓存恢复裸键和旧作用域键，慢订阅不影响已恢复的归属', () async {
    adapter.documents.addAll({
      root: '[]',
      remote: jsonEncode(box(apiA)),
      earlier: jsonEncode(box(apiB)),
    });
    for (final entry in {remote: apiA, earlier: apiB}.entries) {
      await storage.add(entry.key);
      await storage.cacheConfig(
        entry.key,
        SourceConfig.fromJson(box(entry.value)),
      );
    }
    await start();
    const old = {apiA: 'main@$remote', apiB: 'main'};
    expect(keys(), old);
    await storage.clearCachedConfig(earlier);
    final delayed = adapter.blocked[earlier] = Completer<String>();
    await restart();
    try {
      expect(keys(), {apiA: old[apiA]});
      await library.refresh(remote);
      expect(keys(), {apiA: old[apiA]});
    } finally {
      delayed.complete(adapter.documents[earlier]);
      await library.refreshAll();
    }
    expect(keys(), old);
  });

  test('同一目录快照复用站点、分组与来源索引，偏好变化不修改旧快照', () async {
    adapter.documents[remote] = jsonEncode({
      'sites': [
        ...box(apiA)['sites'],
        ...box('$apiA/')['sites'],
        ...box(apiB)['sites'],
      ],
    });
    await start();
    final cached = library.state;
    expect(cached.allSites, same(cached.allSites));
    expect(cached.activeSites, same(cached.activeSites));
    expect(cached.sitesForGroup(remote), same(cached.sitesForGroup(remote)));
    expect(cached.sitesForGroup(remote), cached.allSites);
    expect(cached.originsFor(apiA), same(cached.originsFor(apiA)));
    expect(cached.originsFor(apiA).map((group) => group.title), ['A', 'B']);
    expect(cached.sitesForGroup(remote).first, same(cached.siteFor(apiA)));
    await library.setEnabled(cached.siteFor(apiA)!, false);
    expect(cached.activeSites, hasLength(2));
    expect(library.state.activeSites.single.identity, apiB);
  });

  test('全量刷新合并手动和目录订阅，去重且共享两个后台下载槽', () async {
    const second = 'https://second.example/box.json';
    const third = 'https://third.example/box.json';
    const manual = 'https://manual.example/box.json';
    await storage.add(manual);
    await storage.add(earlier);
    adapter.documents[root] = jsonEncode([
      external,
      {'title': 'C', 'data': second},
      {'title': 'D', 'data': third},
    ]);
    const urls = [manual, earlier, remote, second, third];
    final release = Completer<String>();
    for (final url in urls) {
      adapter.blocked[url] = release;
    }
    await library.restore();
    final full = library.refreshAll();
    try {
      await library.refresh(root).timeout(const Duration(seconds: 2));
      await adapter.pairStarted.future.timeout(const Duration(seconds: 2));
      expect(adapter.requests, hasLength(3));
      expect(library.refreshAll(), same(full));
    } finally {
      release.complete(jsonEncode(box(apiB)));
      await full;
    }
    expect(adapter.requests, unorderedEquals([root, ...urls]));
    expect(adapter.peak, 2);
    expect(library.state.originsFor(apiB), hasLength(urls.length));
  });

  test(
    'reordering independent inline groups preserves home and enablement',
    () async {
      final a = inline('A', apiA);
      final b = inline('B', apiB);
      adapter.documents[root] = jsonEncode([a, b]);
      await start();
      final originalKeys = {
        for (final s in library.state.allSites) s.identity: s.key,
      };
      await library.selectHome(library.state.allSites.first);
      await library.setEnabled(library.state.allSites.first, false);
      adapter.documents[root] = jsonEncode([b, a]);
      await library.refresh(root);
      expect(library.state.homeIdentity, apiA);
      expect(
        library.state.allSites.singleWhere((s) => s.identity == apiB).isEnabled,
        isTrue,
      );
      expect({
        for (final s in library.state.allSites) s.identity: s.key,
      }, originalKeys);
      adapter.documents[root] = jsonEncode([b, inline('A', apiC)]);
      await library.refresh(root);
      expect(library.state.homeIdentity, apiC);
      expect(
        library.state.allSites.singleWhere((s) => s.identity == apiB).isEnabled,
        isTrue,
      );
      expect(
        library.state.allSites.singleWhere((s) => s.identity == apiC).isEnabled,
        isFalse,
      );
    },
  );

  test(
    'remote-only catalog failure preserves exactly the configured groups',
    () async {
      adapter.documents[root] = jsonEncode([external]);
      await start();
      expect(library.state.groups.keys, [remote]);
      adapter.failures.add(root);
      await library.refresh(root);
      expect(library.state.groups.keys, [remote]);
      expect(library.state.catalogStatus!.error, isNotNull);
      library.dispose();
      library = SourceLibraryNotifier(storage, SourceParser(dio));
      await start();
      expect(library.state.groups.keys, [remote]);
      expect(library.state.catalogStatus!.error, isNotNull);
    },
  );

  test('slow remote does not stop a subsequent catalog refresh', () async {
    final blocked = Completer<String>();
    adapter.blocked[remote] = blocked;
    await library.restore();
    final startup = library.refresh(root);
    await adapter.remoteStarted.future.timeout(const Duration(seconds: 2));
    try {
      await startup.timeout(const Duration(seconds: 1));
      adapter.documents[root] = jsonEncode([inline('A', apiC), external]);
      await library.refresh(root).timeout(const Duration(seconds: 1));
      expect(adapter.requests.where((u) => u == root), hasLength(2));
      expect(
        library.state.groups.values
            .singleWhere((g) => g.name == 'A')
            .config!
            .sites
            .single
            .api,
        apiC,
      );
      expect(adapter.requests.where((u) => u == remote), hasLength(1));
    } finally {
      blocked.complete(adapter.documents[remote]!);
      await library.refreshAll();
    }
  });

  testWidgets('reordering group tabs preserves focused group', (tester) async {
    final a = SourceGroup(
      url: root,
      title: 'A',
      config: const SourceConfig(sites: []),
    );
    final b = SourceGroup(
      url: remote,
      title: 'B',
      config: const SourceConfig(sites: []),
    );
    library.dispose();
    final view = _View(
      storage,
      SourceParser(dio),
      SourceLibrary(groups: {root: a, remote: b}),
    );
    library = view;
    final health = _Health();
    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sourceLibraryProvider.overrideWith((ref) => view),
          sourceHealthProvider.overrideWith((ref) => health),
        ],
        child: MaterialApp(
          theme: AppTheme.dark,
          home: const SourceManagePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(Focus.of(tester.element(find.text('A'))).hasPrimaryFocus, isTrue);
    view.replace(SourceLibrary(groups: {remote: b, root: a}));
    await tester.pumpAndSettle();
    final retainedFocus = Focus.of(
      tester.element(find.text('A')),
    ).hasPrimaryFocus;
    await tester.pumpWidget(const SizedBox());
    expect(retainedFocus, isTrue);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}

class _Adapter implements HttpClientAdapter {
  final documents = <String, String>{};
  final failures = <String>{};
  final blocked = <String, Completer<String>>{};
  final requests = <String>[];
  final remoteStarted = Completer<void>();
  final pairStarted = Completer<void>();
  int active = 0;
  int peak = 0;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) async {
    final url = options.uri.toString();
    requests.add(url);
    if (url == remote && !remoteStarted.isCompleted) remoteStarted.complete();
    active++;
    if (active > peak) peak = active;
    if (active == 2 && !pairStarted.isCompleted) pairStarted.complete();
    final text = blocked.containsKey(url)
        ? await blocked[url]!.future
        : documents[url] ?? '';
    active--;
    return ResponseBody.fromString(
      text,
      failures.contains(url) ? 503 : 200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _View extends SourceLibraryNotifier {
  _View(super.storage, super.parser, SourceLibrary initial) {
    state = initial;
  }
  void replace(SourceLibrary value) => state = value;
  @override
  Future<void> restore() async {}
}

class _Health extends SourceHealthNotifier {
  _Health() : super(SourceHealthChecker(Dio()));
}
