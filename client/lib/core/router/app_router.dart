import 'package:go_router/go_router.dart';

import '../../data/models/category.dart';
import '../../data/models/episode.dart';
import '../../data/models/site.dart';
import '../../data/models/video_item.dart';
import '../../features/detail/aggregate_detail_screen.dart';
import '../../features/detail/detail_screen.dart';
import '../../features/detail/providers/cross_site_provider.dart';
import '../../features/home/category_detail_screen.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/live/live_screen.dart';
import '../../features/live/live_subscriptions_screen.dart';
import '../../features/mine/mine_screen.dart';
import '../../features/player/player_screen.dart';
import '../../features/search/search_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/source/source_manage_page.dart';
import '../../ui/launch.dart';
import '../../ui/root.dart';
import '../../ui/shell.dart';

/// StreamBox 路由。
///
/// 六个一级页面（首页、片库、直播、我的、搜索、设置）在 [SbShell] 里，共用
/// 顶部水滴导航，用 `context.go` 互相切换；详情页、播放器等用
/// `context.push` 盖在外壳上面（没有导航）。
GoRouter buildAppRouter({String initialLocation = '/'}) => GoRouter(
  initialLocation: initialLocation,
  observers: [SbLaunchObserver()],
  routes: [
    ShellRoute(
      observers: [SbLaunchObserver()],
      pageBuilder: (context, state, child) => sbPage(
        state,
        SbShell(location: state.uri.path, child: child),
        name: 'shell',
      ),
      routes: [
        GoRoute(
          path: '/',
          pageBuilder: (_, state) => sbSectionPage(state, const HomeScreen()),
        ),
        GoRoute(
          path: '/library',
          pageBuilder: (_, state) =>
              sbSectionPage(state, _library(state.extra)),
        ),
        GoRoute(
          path: '/live',
          pageBuilder: (_, state) => sbSectionPage(state, const LiveScreen()),
        ),
        GoRoute(
          path: '/mine',
          pageBuilder: (_, state) => sbSectionPage(state, const MineScreen()),
        ),
        GoRoute(
          path: '/search',
          pageBuilder: (_, state) {
            final extra = state.extra as Map<String, dynamic>?;
            return sbSectionPage(
              state,
              SearchScreen(
                initialKeyword: extra?['keyword'] as String?,
                voiceRequest: extra?['voice'] as int?,
              ),
            );
          },
        ),
        GoRoute(
          path: '/settings',
          pageBuilder: (_, state) =>
              sbSectionPage(state, const SettingsScreen()),
        ),
      ],
    ),
    GoRoute(
      path: '/live/subscriptions',
      pageBuilder: (_, state) => sbPage(state, const LiveSubscriptionsScreen()),
    ),
    GoRoute(
      path: '/detail',
      pageBuilder: (context, state) {
        final extra = state.extra as Map<String, dynamic>;
        return sbPage(
          state,
          DetailScreen(
            site: extra['site'] as Site,
            videoId: extra['videoId'] as String,
            listing: extra['listing'] as VideoItem?,
            initialGroupIndex: extra['initialGroupIndex'] as int?,
            initialEpisodeIndex: extra['initialEpisodeIndex'] as int?,
            initialPositionMs: extra['initialPositionMs'] as int?,
          ),
        );
      },
    ),
    GoRoute(
      path: '/aggregate-detail',
      pageBuilder: (context, state) =>
          sbPage(state, AggregateDetailScreen(video: state.extra as VideoItem)),
    ),
    GoRoute(
      path: '/player',
      pageBuilder: (context, state) {
        final extra = state.extra as Map<String, dynamic>;
        return sbPage(
          state,
          PlayerScreen(
            videoId: extra['videoId'] as String,
            site: extra['site'] as Site,
            videoTitle: extra['videoTitle'] as String,
            cover: extra['cover'] as String? ?? '',
            episodeGroups: extra['episodeGroups'] as List<List<Episode>>,
            sourceNames: (extra['sourceNames'] as List).cast<String>(),
            initialGroupIndex: extra['initialGroupIndex'] as int? ?? 0,
            initialEpisodeIndex: extra['initialEpisodeIndex'] as int? ?? 0,
            initialPositionMs: extra['initialPositionMs'] as int? ?? 0,
            category: extra['category'] as String?,
            crossSite: extra['crossSite'] as CrossSiteQuery?,
          ),
        );
      },
    ),
    GoRoute(
      path: '/category',
      pageBuilder: (context, state) {
        final extra = state.extra as Map<String, dynamic>;
        return sbPage(
          state,
          CategoryDetailScreen(
            category: extra['category'] as Category,
            site: extra['site'] as Site,
          ),
        );
      },
    ),
    GoRoute(
      path: '/source',
      pageBuilder: (context, state) => sbPage(state, const SourceManagePage()),
    ),
    // 旧入口：收藏和播放记录合并进「我的」
    GoRoute(path: '/favorites', redirect: (_, _) => '/mine'),
    GoRoute(path: '/history', redirect: (_, _) => '/mine'),
  ],
);

final appRouter = buildAppRouter();

/// 首页「查看全部」带着分类和站点进片库：`extra: {'category': Category, 'site': Site}`
LibraryScreen _library(Object? extra) {
  final e = extra is Map ? extra : null;
  final category = e?['category'];
  final site = e?['site'];
  return LibraryScreen(
    initialCategory: category is Category ? category : null,
    site: site is Site ? site : null,
  );
}
