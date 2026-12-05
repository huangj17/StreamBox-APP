import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/router/app_router.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/episode.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/features/detail/providers/cross_site_provider.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/shared/title_actions.dart';
import 'package:streambox/ui/controls.dart';

import 'support/sb_harness.dart';

const site = Site(key: 's', name: '测试站', type: 3, api: 'https://s.example/api');

const video = VideoItem(
  id: 'v1',
  title: '北境来客',
  cover: '',
  siteKey: 's',
  year: '1998',
  doubanId: '123',
  mediaType: '国产剧',
);

Episode ep(String name, {bool playable = true}) => Episode(
  name: name,
  url: playable ? 'https://1.1.1.1/${name.hashCode}.m3u8' : '',
);

WatchHistory watched(String name, {int group = 0, int index = 0}) =>
    WatchHistory(
      videoId: 'v1',
      siteKey: 's',
      title: '北境来客',
      cover: '',
      episodeName: name,
      episodeIndex: index,
      groupIndex: group,
      positionMs: 600000,
      durationMs: 2700000,
      updatedAt: DateTime.utc(2026, 11, 1),
    );

/// 线路 1：第01–06集；线路 2：顺序乱、第05集没有播放地址
CmsVideoDetail detail({String id = 'v1', String? year}) => CmsVideoDetail(
  vodId: id,
  vodName: '北境来客',
  vodYear: year,
  vodDoubanId: '0',
  vodPic: '',
  vodContent: '',
  vodPlayFrom: r'line0$$$line1',
  vodPlayUrl: [
    List.generate(6, (i) => '第0${i + 1}集\$https://1.1.1.1/0/$i.m3u8').join('#'),
    ['第05集', r'第01集$https://1.1.1.1/1/0.m3u8'].join('#'),
  ].join(r'$$$'),
);

class _Api extends CmsApi {
  _Api() : super(Dio());
  final pending = <Completer<CmsVideoDetail?>>[];
  @override
  Future<CmsVideoDetail?> fetchVideoDetail({
    required Site site,
    required String videoId,
    CancelToken? cancelToken,
  }) {
    final c = Completer<CmsVideoDetail?>();
    pending.add(c);
    return c.future;
  }
}

class _History extends HistoryStorage {
  _History(this.items);
  final List<WatchHistory> items;
  @override
  List<WatchHistory> getAllUnfiltered() => List.of(items);
}

class _Favorites extends FavoriteStorage {
  @override
  bool isFavorited(String videoId, String siteKey) => false;
}

void main() {
  group('playTarget：直接播放和详情页一样按集名续播', () {
    final groups = detail().episodeGroups;

    test('记录的线路里那一集放不了时，换到有这一集的线路，进度保留', () {
      final t = playTarget(site, groups, watched('第05集', group: 1, index: 0));
      expect(t, (groupIndex: 0, episodeIndex: 4, positionMs: 600000));
    });

    test('集数索引变了也按集名找到', () {
      final t = playTarget(site, groups, watched('第01集', group: 1, index: 7));
      expect(t, (groupIndex: 1, episodeIndex: 1, positionMs: 600000));
    });

    test('没有记录或找不到这一集时从第一集开始', () {
      expect(playTarget(site, groups, null), (
        groupIndex: 0,
        episodeIndex: 0,
        positionMs: 0,
      ));
      expect(playTarget(site, groups, watched('第99集')), (
        groupIndex: 0,
        episodeIndex: 0,
        positionMs: 0,
      ));
      expect(
        playTarget(site, [
          [ep('第01集', playable: false)],
        ], null),
        isNull,
      );
    });
  });

  testWidgets('直接播放：取详情期间连按只提示「正在打开」，只推一个播放页，按集名续播', (tester) async {
    useTvScreen(tester);
    final api = _Api();
    final pushes = <Map<String, dynamic>>[];
    final router = GoRouter(
      routes: [
        GoRoute(
          path: '/',
          builder: (_, _) => Consumer(
            builder: (context, ref, _) => Center(
              child: SbButton(
                label: '海报',
                autofocus: true,
                debugLabel: 'poster',
                onPressed: () => playTitle(context, ref, video),
              ),
            ),
          ),
          routes: [
            GoRoute(
              path: 'player',
              builder: (_, state) {
                pushes.add(state.extra as Map<String, dynamic>);
                return const Scaffold(body: Text('播放页'));
              },
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...sbTestOverrides(),
          cmsApiProvider.overrideWithValue(api),
          sitesProvider.overrideWith((ref) => [site]),
          historyStorageProvider.overrideWithValue(
            _History([watched('第05集', group: 1, index: 0)]),
          ),
        ],
        child: sbTestApp(router: router),
      ),
    );
    await tester.pump();

    Future<void> press() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 16));
    }

    await press();
    expect(api.pending, hasLength(1));
    await tester.pump(const Duration(milliseconds: 320));
    expect(find.text('正在打开「北境来客」'), findsOneWidget, reason: '慢的时候先提示');

    await press();
    expect(api.pending, hasLength(1), reason: '取详情期间不再发第二次');
    expect(find.text('正在打开，请稍等'), findsOneWidget);

    api.pending.single.complete(detail());
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('播放页'), findsOneWidget);
    expect(pushes, hasLength(1));
    final extra = pushes.single;
    expect(extra['initialGroupIndex'], 0);
    expect(extra['initialEpisodeIndex'], 4);
    expect(extra['initialPositionMs'], 600000);
    final work = (extra['crossSite'] as CrossSiteQuery).originWork;
    expect((work.year, work.doubanId, work.kind), ('1998', '123', 'series'));

    // 推上去之后放开：返回后可以再次直接播放
    router.pop();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.text('播放页'), findsNothing);
    await tester.pump(const Duration(seconds: 4));
    await press();
    for (final c in api.pending.where((c) => !c.isCompleted)) {
      c.complete(detail());
    }
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(pushes, hasLength(2));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 4));
  });

  for (final legacy in [false, true]) {
    testWidgets(
      '无换源入口的单站详情：${legacy ? '旧 site/id 参数仍可播放' : 'openTitle 经真实详情路由保留列表元数据'}',
      (tester) async {
        useTvScreen(tester);
        final api = _Api();
        CrossSiteQuery? query;
        final production = buildAppRouter();
        addTearDown(production.dispose);
        final router = GoRouter(
          routes: [
            GoRoute(
              path: '/',
              builder: (_, _) => Consumer(
                builder: (context, ref, _) => SbButton(
                  label: '海报',
                  autofocus: true,
                  onPressed: () {
                    if (legacy) {
                      context.push(
                        '/detail',
                        extra: {'site': site, 'videoId': video.id},
                      );
                    } else {
                      openTitle(context, ref, video);
                    }
                  },
                ),
              ),
            ),
            production.configuration.routes.whereType<GoRoute>().singleWhere(
              (r) => r.path == '/detail',
            ),
            GoRoute(
              path: '/player',
              builder: (_, state) {
                query = (state.extra as Map)['crossSite'] as CrossSiteQuery;
                return const Text('播放页');
              },
            ),
          ],
        );
        addTearDown(router.dispose);
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              ...sbTestOverrides(),
              cmsApiProvider.overrideWithValue(api),
              sitesProvider.overrideWith((_) => [site]),
              crossSiteSearchSitesProvider.overrideWith((_) => const []),
              historyStorageProvider.overrideWithValue(_History([])),
              favoriteStorageProvider.overrideWithValue(_Favorites()),
            ],
            child: sbTestApp(router: router),
          ),
        );
        await tester.pump();
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        api.pending.single.complete(detail());
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
        expect(FocusManager.instance.primaryFocus?.debugLabel, 'detail-play');
        await tester.sendKeyEvent(LogicalKeyboardKey.select);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final origin = query!;
        expect(origin.originWork.doubanId, legacy ? null : '123');
        // 备用源列表没有年份，只有取到详情才知道它是 2024 年的同名作品。
        const other = Site(
          key: 'b',
          name: 'B',
          type: 1,
          api: 'https://b.example/api',
        );
        final notifier = CrossSiteNotifier(
          api: api,
          sites: {'s': site, 'b': other},
          scoreSource: (_) => 0,
          searchSites: [],
          query: origin,
        );
        final attempt = notifier.resolve(
          const VideoItem(id: 'alt', title: '北境来客', siteKey: 'b', cover: ''),
        );
        api.pending.last.complete(detail(id: 'alt', year: '2024'));
        expect(await attempt, legacy ? isNotNull : isNull);
        notifier.dispose();
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox());
        await tester.pump(const Duration(seconds: 3));
      },
    );
  }
}
