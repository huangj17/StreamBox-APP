import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/platform/voice_input.dart';
import 'package:streambox/data/cover/cover_resolver.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/local/search_history_storage.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/playback_sync.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'support/sb_harness.dart';

final _account = PrivateConnection(
  id: 'alice',
  name: '家里的媒体库',
  kind: PrivateKind.jellyfin,
  base: Uri.parse('https://media.example'),
);
const _library = PrivateItem(id: 'lib', title: '剧集库', kind: MediaKind.folder);
const _series = PrivateItem(id: 's', title: '星际旅行', kind: MediaKind.series);
const _season = PrivateItem(id: 's1', title: '第一季', kind: MediaKind.season);
const _season2 = PrivateItem(id: 's2', title: '第二季', kind: MediaKind.season);
const _episode = PrivateItem(id: 'e1', title: '启航', kind: MediaKind.episode);

/// 第一季：第 1 集服务器标记看过（进度已清零），第 2 集看到一半
const _pilot = PrivateItem(
  id: 'e1',
  title: '启航',
  kind: MediaKind.episode,
  season: 1,
  episode: 1,
  played: true,
);
const _second = PrivateItem(
  id: 'e2',
  title: '远航',
  kind: MediaKind.episode,
  season: 1,
  episode: 2,
  position: Duration(minutes: 20),
  duration: Duration(minutes: 50),
);

/// 第二季第 1 集
const _third = PrivateItem(
  id: 'e3',
  title: '归航',
  kind: MediaKind.episode,
  season: 2,
  episode: 1,
);
const _box = PrivateItem(id: 'box', title: '周末合集', kind: MediaKind.folder);

/// 两部电影的文件夹
const _shelf = PrivateItem(id: 'shelf', title: '周末片单', kind: MediaKind.folder);
const _far = PrivateItem(id: 'm2', title: '远方', kind: MediaKind.movie);
const _movie = PrivateItem(id: 'm1', title: '归途', kind: MediaKind.movie);

/// 最近一次打开播放器的参数
PrivatePlayback? _played;

class _Catalog extends Fake implements PrivateAdapter {
  final searches = <String>[];
  bool failRoot = false;
  List<PrivateItem> matches = [_episode];
  Completer<List<PrivateItem>>? pending;

  /// 剧集「星际旅行」的季列表（给了就等它完成）
  Completer<List<PrivateItem>>? seasons;

  /// 第二季的分集（给了就等它完成；没给时第二季没有分集）
  Completer<List<PrivateItem>>? secondSeason;
  Future<List<PrivateItem>> Function() loadResume = () async => [];
  int resumeCalls = 0;

  @override
  Future<List<PrivateItem>> browse(String? parent) async {
    if (parent == null && failRoot) {
      failRoot = false;
      throw StateError('offline');
    }
    if (parent == 's' && seasons != null) return seasons!.future;
    if (parent == 's2' && secondSeason != null) return secondSeason!.future;
    return switch (parent) {
      null => [_library],
      'lib' => [_series],
      's' => [_season, _season2],
      'solo' => [_season],
      's1' => [_pilot, _second],
      'box' => [_movie],
      'shelf' => [_movie, _far],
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

/// 有详情接口的服务器（Emby / Jellyfin）：电影「归途」的完整信息和相似内容
class _DetailCatalog extends _Catalog implements PrivateDetailSource {
  final detailCalls = <String>[];

  @override
  Future<PrivateDetail?> fullDetails(String id) async {
    detailCalls.add(id);
    if (id != _movie.id) return null;
    Uri image(String path) => Uri.parse('https://media.example/$path');
    return PrivateDetail(
      item: const PrivateItem(
        id: 'm1',
        title: '归途',
        kind: MediaKind.movie,
        rating: 8.6,
        genres: ['剧情', '冒险'],
        duration: Duration(minutes: 118),
        position: Duration(minutes: 40),
        overview: '一段回家的路。',
      ),
      premiere: DateTime(2025, 7, 18),
      officialRating: 'PG-13',
      criticRating: 84,
      tagline: '路的尽头是家',
      people: [
        PrivatePerson(
          name: '主角甲',
          role: '阿远',
          type: PrivatePersonType.actor,
          image: image('people/a'),
        ),
        const PrivatePerson(name: '导演乙', type: PrivatePersonType.director),
        const PrivatePerson(
          name: '配角丙',
          role: '阿近',
          type: PrivatePersonType.actor,
        ),
      ],
      stills: [image('stills/0'), image('stills/1')],
      sources: const [
        PrivateMediaSource(
          id: 'src',
          fileName: '归途.2025.2160p.mkv',
          container: 'mkv',
          size: 18006650000,
          bitrate: 18800000,
          streams: [
            PrivateMediaStream(
              kind: PrivateStreamKind.video,
              codec: 'hevc',
              profile: 'Main 10',
              range: 'HDR10',
              width: 3840,
              height: 1600,
              bitDepth: 10,
              frameRate: 23.976,
            ),
            PrivateMediaStream(
              kind: PrivateStreamKind.audio,
              title: '国语 - EAC3 - 5.1 - 默认',
              channels: 6,
              isDefault: true,
            ),
            PrivateMediaStream(
              kind: PrivateStreamKind.subtitle,
              title: '简体中文 - SRT',
              external: true,
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<List<PrivateItem>> similar(String id, {int limit = 20}) async =>
      id == _movie.id ? [_series] : [];
}

/// 单集「远航」也有完整信息：所属的剧集和季
class _EpisodeCatalog extends _DetailCatalog {
  @override
  Future<PrivateDetail?> fullDetails(String id) async {
    if (id != _second.id) return super.fullDetails(id);
    detailCalls.add(id);
    return const PrivateDetail(
      item: PrivateItem(
        id: 'e2',
        title: '远航',
        kind: MediaKind.episode,
        seriesName: '星际旅行',
        season: 1,
        episode: 2,
        position: Duration(minutes: 20),
        duration: Duration(minutes: 50),
      ),
      seriesId: 's',
      seasonId: 's1',
    );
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
  _Keywords? keywords,
  bool settle = true,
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
          final args = privatePlaybackOf(state.extra)!;
          _played = args;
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
        searchHistoryStorageProvider.overrideWithValue(keywords ?? _Keywords()),
        ...extra,
      ],
      child: sbTestApp(router: router, rootRouter: true),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // 搜索还没回来时骨架和状态点一直在动，等不到动画结束
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
  return router;
}

/// 搜索记录（内存里，按账号分开）
class _Keywords extends SearchHistoryStorage {
  final public = <String>[];
  final accounts = <String, List<String>>{};
  @override
  List<String> getAll() => [...public];
  @override
  Future<void> add(String keyword) async => public
    ..remove(keyword)
    ..insert(0, keyword);
  @override
  List<String> getAccount(String account) => [...?accounts[account]];
  @override
  Future<void> addAccount(String account, String keyword) async =>
      (accounts[account] ??= [])
        ..remove(keyword)
        ..insert(0, keyword);
  @override
  Future<void> removeAccount(String account, String keyword) async =>
      accounts[account]?.remove(keyword);
  @override
  Future<void> clearAccount(String account) async => accounts.remove(account);
}

Future<void> _press(WidgetTester tester, LogicalKeyboardKey key) async {
  await tester.sendKeyEvent(key);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('片库用公共片库的分段和海报网格；剧集打开详情页，返回恢复原卡片', (tester) async {
    await _pump(tester);
    // 媒体库是分段控件，焦点先落在选中的媒体库上
    expect(find.text('剧集库'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'lib-cat:lib');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final seriesFocus = FocusManager.instance.primaryFocus;
    expect(seriesFocus?.debugLabel, startsWith('lib-card-'));
    await _press(tester, LogicalKeyboardKey.select);

    // 详情页：主推区（片名、播放、收藏），下面是季和选集
    expect(find.text('星际旅行'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    // 第 1 集服务器标记看过，第 2 集看到一半：继续第 2 集
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('第 2 集  剩 30 分钟'), findsOneWidget);
    expect(find.text('第一季'), findsOneWidget); // 季的分段
    expect(find.text('共 2 季'), findsWidgets);
    expect(find.text('启航'), findsOneWidget);
    expect(find.text('远航'), findsOneWidget);
    expect(find.text('已看完'), findsOneWidget);
    expect(find.text('剩 30 分钟'), findsOneWidget);

    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在播放 alice / 远航'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('星际旅行'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );

    // 这一季按集号排好的分集一起交给播放器（选集、上下集、自动下一集）
    expect([for (final e in _played!.episodes) e.id], ['e1', 'e2']);

    // 主推区：播放 → 右键收藏；下键进季，再下进选集，落在正在看的那一集
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-favorite',
    );
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-season-s1');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-episode-1');
    await _press(tester, LogicalKeyboardKey.arrowLeft);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-episode-0');
    // 每一行记住上次停留的位置
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-season-s1');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-episode-0');
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-favorite',
    );

    // 换到第二季
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-season-s2');
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('这一季还没有可以播放的单集。'), findsOneWidget);
    expect(find.text('启航'), findsNothing);
    // 播放按钮还是正在看的那一集，换季不动它
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('第 2 集  剩 30 分钟'), findsOneWidget);
    // 第二季没有分集：下键没有地方去，焦点留在季上
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-season-s2');

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('第二季'), findsNothing);
    expect(FocusManager.instance.primaryFocus, seriesFocus);
    // 已经回到本分区根目录：此时把返回键交还给六栏外壳。
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-library');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus, seriesFocus);
  });

  testWidgets('季还在加载时只显示正在加载，加载完出现季和选集', (tester) async {
    final catalog = _Catalog()..seasons = Completer();
    await _pump(tester, catalog: catalog);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在加载剧集'), findsOneWidget);
    expect(find.text('正在加载剧集…'), findsOneWidget);
    // 下面还没有能去的地方
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    catalog.seasons!.complete([_season, _season2]);
    await tester.pumpAndSettle();
    expect(find.text('继续观看'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-season-s1');
  });

  testWidgets('换到还在加载的季：先留着上一季的分集，加载好再换，播放按钮不变', (tester) async {
    final catalog = _Catalog()..secondSeason = Completer();
    await _pump(tester, catalog: catalog);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-season-s2');
    await _press(tester, LogicalKeyboardKey.select);

    // 第二季还没加载好：第一季的分集还在（不能选），没有闪成「正在加载」
    expect(find.text('启航'), findsOneWidget);
    expect(find.text('正在加载剧集…'), findsNothing);
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('第 2 集  剩 30 分钟'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-season-s2');

    catalog.secondSeason!.complete([_third]);
    await tester.pumpAndSettle();
    expect(find.text('归航'), findsOneWidget);
    expect(find.text('启航'), findsNothing);
    expect(find.text('继续观看'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-episode-0');

    // 第二季里点的那一集，交给播放器的是第二季的分集
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在播放 alice / 归航'), findsOneWidget);
    expect([for (final e in _played!.episodes) e.id], ['e3']);
  });

  testWidgets('只有一季的剧集直接列出单集，返回一次回到原卡片', (tester) async {
    const solo = PrivateItem(id: 'solo', title: '单季剧', kind: MediaKind.series);
    await _pump(
      tester,
      path: '/search',
      keyword: '单季',
      catalog: _Catalog()..matches = [solo],
    );
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final origin = FocusManager.instance.primaryFocus;
    expect(origin?.debugLabel, 'search-video-private:alice-solo');
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('单季剧'), findsOneWidget); // 详情页片名
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    // 只有一季：不显示季，直接是选集
    expect(find.text('第一季'), findsNothing);
    expect(find.text('剧集   家里的媒体库'), findsOneWidget);
    expect(find.text('启航'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'private-episode-1');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsNothing);
    expect(FocusManager.instance.primaryFocus, origin);
  });

  testWidgets('文件夹用片库的海报网格，打开影片进详情页，返回回到原卡片', (tester) async {
    await _pump(
      tester,
      path: '/search',
      keyword: '片单',
      catalog: _Catalog()..matches = [_shelf],
    );
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final origin = FocusManager.instance.primaryFocus;
    expect(origin?.debugLabel, 'search-video-private:alice-shelf');
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('周末片单'), findsOneWidget); // 页面标题
    expect(find.text('2 部'), findsOneWidget);
    expect(find.text('归途'), findsOneWidget);
    expect(find.text('远方'), findsOneWidget);
    final card = FocusManager.instance.primaryFocus;
    expect(card?.debugLabel, startsWith('lib-card-'));
    await _press(tester, LogicalKeyboardKey.select);
    // 电影的详情页：服务器没有详情接口时只有主推区
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    expect(find.text('电影   家里的媒体库'), findsOneWidget);
    expect(find.text('播放'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在播放 alice / 归途'), findsOneWidget);
    expect(_played!.episodes, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    // 返回一层回到文件夹里原来的卡片
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('周末片单'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus, card);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('归途'), findsNothing);
    expect(FocusManager.instance.primaryFocus, origin);
  });

  testWidgets('文件夹里只有一部片子：直接是它的详情页，返回回到文件夹卡片', (tester) async {
    await _pump(
      tester,
      path: '/search',
      keyword: '合集',
      catalog: _Catalog()..matches = [_box],
    );
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final origin = FocusManager.instance.primaryFocus;
    expect(origin?.debugLabel, 'search-video-private:alice-box');
    await _press(tester, LogicalKeyboardKey.select);
    // 没有只有一张卡片的网格
    expect(find.text('1 部'), findsNothing);
    expect(find.text('电影   家里的媒体库'), findsOneWidget);
    expect(find.text('归途'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在播放 alice / 归途'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    // 一次返回就回到搜索结果里的文件夹卡片
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('归途'), findsNothing);
    expect(FocusManager.instance.primaryFocus, origin);
  });

  testWidgets('电影详情：评分、日期、规格、演职人员、剧照、相似内容和媒体信息，上下键逐行走', (tester) async {
    final catalog = _DetailCatalog()..matches = [_movie];
    await _pump(tester, path: '/search', keyword: '归途', catalog: catalog);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    final origin = FocusManager.instance.primaryFocus;
    expect(origin?.debugLabel, 'search-video-private:alice-m1');
    await _press(tester, LogicalKeyboardKey.select);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    expect(catalog.detailCalls, ['m1']);

    // 主推区
    expect(find.text('路的尽头是家'), findsOneWidget);
    expect(find.text('8.6'), findsOneWidget);
    expect(find.text('84%'), findsOneWidget);
    expect(find.text('PG-13'), findsOneWidget);
    expect(find.text('2025年7月18日  ·  剧情 / 冒险  ·  118 分钟'), findsOneWidget);
    expect(find.text('4K'), findsOneWidget);
    expect(find.text('5.1'), findsOneWidget);
    // 大小、动态范围、容器在下面的媒体信息里还有一份
    for (final tag in ['16.77 GB', 'HDR10', 'MKV']) {
      expect(find.text(tag), findsNWidgets(2), reason: tag);
    }
    expect(find.text('一段回家的路。'), findsOneWidget);
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.text('剩 78 分钟'), findsOneWidget);

    // 下面各行
    expect(find.text('演职人员'), findsOneWidget);
    expect(find.text('阿远'), findsOneWidget);
    expect(find.text('导演'), findsOneWidget);
    expect(find.text('剧照'), findsOneWidget);
    expect(find.text('相似内容'), findsOneWidget);
    expect(find.text('星际旅行'), findsOneWidget);
    expect(find.text('媒体信息'), findsOneWidget);
    expect(find.text('归途.2025.2160p.mkv'), findsOneWidget);
    expect(find.text('3840×1600（4K）'), findsOneWidget);
    expect(find.text('HEVC · Main 10'), findsOneWidget);
    expect(find.text('23.976 fps'), findsOneWidget);
    expect(find.text('国语 - EAC3 - 5.1 - 默认'), findsOneWidget);
    expect(find.text('简体中文 - SRT（外挂）'), findsOneWidget);

    final page = find.ancestor(
      of: find.text('继续播放'),
      matching: find.byWidgetPredicate(
        (w) => w is Scrollable && w.axisDirection == AxisDirection.down,
      ),
    );
    double offset() => tester.state<ScrollableState>(page).position.pixels;
    String? focus() => FocusManager.instance.primaryFocus?.debugLabel;

    // 演员在前；下键逐行往下，页面跟着滚
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'private-person-0');
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'private-person-1');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'private-still-0');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'private-similar-s');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'private-media-file');
    expect(offset(), greaterThan(0));
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'private-media-video');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'private-media-video');
    // 往上回到演职人员：落在上次停留的那一个
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'private-person-1');
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'private-detail-play');
    expect(offset(), 0);

    // 相似内容打开下一层详情页，返回回到那张卡片
    for (var i = 0; i < 3; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(focus(), 'private-similar-s');
    final similar = FocusManager.instance.primaryFocus;
    await _press(tester, LogicalKeyboardKey.select);
    expect(focus(), 'private-detail-play');
    expect(find.text('第一季'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, similar);
    expect(find.text('路的尽头是家'), findsOneWidget);

    // 播放：电影不带分集
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    await _press(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'private-detail-play');
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在播放 alice / 归途'), findsOneWidget);
    expect(_played!.episodes, isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focus(), 'private-detail-play');
    // 播放回来刷新进度（中间的 s、e2 是相似内容那部剧和它要播的那一集）
    expect(catalog.detailCalls, ['m1', 's', 'e2', 'm1']);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus, origin);
  });

  testWidgets('单集详情页：剧名、第几集、查看剧集；播放带上这一季的分集', (tester) async {
    final catalog = _EpisodeCatalog()..matches = [_second];
    await _pump(tester, path: '/search', keyword: '远航', catalog: catalog);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'search-video-private:alice-e2',
    );
    await _press(tester, LogicalKeyboardKey.select);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    expect(find.text('星际旅行'), findsOneWidget);
    expect(find.text('第 2 集 · 远航'), findsOneWidget);
    expect(find.text('继续播放'), findsOneWidget);
    expect(find.text('剩 30 分钟'), findsOneWidget);
    expect(find.text('查看剧集'), findsOneWidget);
    // 没有选集，也没有相似内容
    expect(find.text('选集'), findsNothing);
    expect(find.text('相似内容'), findsNothing);

    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('正在播放 alice / 远航'), findsOneWidget);
    expect([for (final e in _played!.episodes) e.id], ['e1', 'e2']);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );

    // 查看剧集：打开整部剧，返回回到单集的这个按钮上
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-series',
    );
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('第一季'), findsOneWidget);
    expect(find.text('第 2 集 · 远航'), findsNothing);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('第 2 集 · 远航'), findsOneWidget);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-series',
    );
  });

  testWidgets('搜索结果可用遥控加入收藏，在我的里取消不影响另一账号', (tester) async {
    final store = _Store()..liked['bob'] = [_episode];
    final router = await _pump(
      tester,
      path: '/search',
      keyword: '启航',
      store: store,
    );
    // 单集打开详情页：播放右边是收藏
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('已收藏'), findsOneWidget);
    router.go('/mine');
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('已收藏'), findsOneWidget);
    await _press(tester, LogicalKeyboardKey.arrowRight);
    await _press(tester, LogicalKeyboardKey.select);
    expect(store.favorites('alice'), isEmpty);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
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
    final keywords = _Keywords();
    await _pump(
      tester,
      path: '/search',
      connection: dav,
      catalog: catalog,
      keywords: keywords,
    );
    expect(find.textContaining('仅搜索根目录'), findsOneWidget);
    // 和公共搜索页同一套键盘：焦点在 A，往下走到「中文输入」
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search-key-A');
    for (var i = 0; i < 7; i++) {
      await _press(tester, LogicalKeyboardKey.arrowDown);
    }
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search-key-ime');
    await _press(tester, LogicalKeyboardKey.select);
    expect(find.text('搜索这台服务器'), findsOneWidget);
    await tester.enterText(find.byType(TextField), '启航');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    await _press(tester, LogicalKeyboardKey.select);
    expect(catalog.searches, ['启航']);
    // 关键词只记在这个账号下
    expect(keywords.getAccount('dav'), ['启航']);
    expect(keywords.getAll(), isEmpty);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'search-kw');
    await _press(tester, LogicalKeyboardKey.arrowDown);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'search-video-private:dav-e1',
    );
    await _press(tester, LogicalKeyboardKey.select);
    // 详情页：没有详情接口，只有主推区
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'private-detail-play',
    );
    expect(find.text('媒体信息'), findsNothing);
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
    // 和公共首页同一套：继续观看（横版）、每个媒体库一行、片源行
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('看到 11:00  剩 49 分钟'), findsWidgets);
    expect(find.text('剧集库'), findsWidgets);
    expect(find.text('星际旅行'), findsWidgets);
    expect(find.text('片源'), findsOneWidget);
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
      expect(find.text('看到 58:00  剩 2 分钟'), findsWidgets);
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
    final router = await _pump(
      tester,
      path: '/',
      catalog: catalog,
      store: store,
    );
    expect(find.text('看到 11:00  剩 49 分钟'), findsWidgets);
    pending.completeError(StateError('离线'));
    await tester.pumpAndSettle();
    expect(find.text('看到 11:00  剩 49 分钟'), findsWidgets);
    router.go('/mine');
    await tester.pumpAndSettle();
    expect(find.text('单集 · 看到 11:00'), findsNWidgets(2)); // 续看和播放记录
    expect(find.text('重试同步'), findsOneWidget);
    catalog.loadResume = () async => [];
    await tester.tap(find.text('重试同步'));
    await tester.pumpAndSettle();
    expect(find.text('启航'), findsOneWidget); // 只剩播放记录
    expect(find.text('还没有看到一半的媒体。'), findsOneWidget);
    router.go('/');
    await tester.pumpAndSettle();
    expect(find.text('继续观看'), findsNothing);
    expect(find.text('启航'), findsNothing);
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
    expect(find.text('看到 3:00  剩 57 分钟'), findsWidgets);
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
    expect(find.text('看到 14:00  剩 46 分钟'), findsWidgets);
    stop.complete();
    await tester.pumpAndSettle();
    expect(catalog.resumeCalls, 2);
    expect(find.text('看到 15:00  剩 45 分钟'), findsWidgets);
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
    // 语音先回来：路由关键词还没发出去就换成了语音的片名，不白搜一次
    expect(catalog.searches, ['启航']);
    expect(find.text('启航'), findsWidgets);
    expect(find.text('初次搜索'), findsNothing);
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
      settle: false,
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
