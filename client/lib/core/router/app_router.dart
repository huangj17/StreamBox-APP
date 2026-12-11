import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/models/category.dart';
import '../../data/models/episode.dart';
import '../../data/models/site.dart';
import '../../data/models/video_item.dart';
import '../../data/magnet/magnet_settings.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';
import '../platform/platform_service.dart';
import '../../features/cast/cast_receiver_screen.dart';
import '../../features/detail/aggregate_detail_screen.dart';
import '../../features/detail/detail_screen.dart';
import '../../features/detail/providers/cross_site_provider.dart';
import '../../features/home/category_detail_screen.dart';
import '../../features/home/home_screen.dart';
import '../../features/library/library_screen.dart';
import '../../features/live/live_screen.dart';
import '../../features/live/live_subscriptions_screen.dart';
import '../../features/magnet/magnet_play_request.dart';
import '../../features/magnet/magnet_player_screen.dart';
import '../../features/mine/mine_screen.dart';
import '../../features/player/player_screen.dart';
import '../../features/private_media/private_player_screen.dart';
import '../../features/private_media/private_section.dart';
import '../../features/search/search_screen.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/source/source_manage_page.dart';
import '../../ui/launch.dart';
import '../../ui/root.dart';
import '../../ui/shell.dart';
import 'locations.dart';

/// StreamBox 路由。
///
/// 六个一级页面（首页、片库、直播、我的、搜索、设置）在 [SbShell] 里，共用
/// 顶部水滴导航，用 `context.go` 互相切换；详情页、播放器等用
/// `context.push` 盖在外壳上面（没有导航）。
GoRouter buildAppRouter({String initialLocation = '/'}) => GoRouter(
  initialLocation: initialLocation,
  redirect: (context, state) {
    // These pages require a public catalog as input. A restored or externally
    // opened public detail URL must never load inside a NAS account. Live TV
    // has its own sources and stays available whichever VOD source is active.
    if (!const {
      '/detail',
      '/aggregate-detail',
      '/player',
      '/category',
      '/source',
    }.contains(state.uri.path)) {
      return null;
    }
    final active = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(activePrivateConnectionProvider);
    if (active == null) return null;
    return state.uri.path == '/source' ? privateSourcesLocation : '/';
  },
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
          pageBuilder: (_, state) => _sourceSection(state, const HomeScreen()),
        ),
        GoRoute(
          path: '/library',
          pageBuilder: (_, state) =>
              _sourceSection(state, _library(state.extra)),
        ),
        // 直播源和点播片源分开：用着私人服务器时直播照常可看
        GoRoute(
          path: '/live',
          pageBuilder: (_, state) => sbSectionPage(state, const LiveScreen()),
        ),
        GoRoute(
          path: '/mine',
          pageBuilder: (_, state) => _sourceSection(state, const MineScreen()),
        ),
        GoRoute(
          path: '/search',
          pageBuilder: (_, state) {
            final extra = state.extra as Map<String, dynamic>?;
            return _sourceSection(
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
          pageBuilder: (_, state) => sbSectionPage(
            state,
            SettingsScreen(privateSources: opensPrivateSources(state.uri)),
          ),
        ),
      ],
    ),
    GoRoute(
      path: '/private-player',
      redirect: (context, state) {
        final active = ProviderScope.containerOf(
          context,
          listen: false,
        ).read(activePrivateConnectionProvider);
        final target = privatePlaybackOf(state.extra);
        if (target == null ||
            !identical(active, target.connection) ||
            !target.item.playable) {
          return '/';
        }
        return null;
      },
      pageBuilder: (_, state) {
        final target = privatePlaybackOf(state.extra)!;
        return sbPage(
          state,
          Consumer(
            builder: (context, ref, _) {
              if (identical(
                ref.watch(activePrivateConnectionProvider),
                target.connection,
              )) {
                return PrivatePlayerScreen(
                  connection: target.connection,
                  item: target.item,
                  episodes: target.episodes,
                );
              }
              // A deleted/reauthenticated account must also revoke an already
              // open decoder/relay, not just block future navigation to it.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (context.mounted &&
                    ModalRoute.isCurrentOf(context) == true &&
                    !identical(
                      ref.read(activePrivateConnectionProvider),
                      target.connection,
                    )) {
                  context.go('/');
                }
              });
              return const SizedBox.shrink();
            },
          ),
        );
      },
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
      // 磁力：只在电脑上、正用着请求里的那个磁力索引片源时（公共片源和别的
      // 私人片源下都进不去）
      path: '/magnet-player',
      redirect: (context, state) {
        final container = ProviderScope.containerOf(context, listen: false);
        final request = state.extra;
        final active = container.read(activePrivateConnectionProvider);
        final ok =
            container.read(magnetSupportedProvider) &&
            request is MagnetPlayRequest &&
            active != null &&
            active.kind == PrivateKind.magnet &&
            active.id == request.connection.id;
        return ok ? null : '/';
      },
      pageBuilder: (context, state) => sbPage(
        state,
        MagnetPlayerScreen(request: state.extra! as MagnetPlayRequest),
      ),
    ),
    GoRoute(
      path: castReceiverLocation,
      redirect: (_, _) => PlatformService.isTv ? null : '/',
      pageBuilder: (_, state) => sbPage(state, const CastReceiverScreen()),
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
      pageBuilder: (_, state) => sbPage(state, const _StandaloneSourceRoute()),
    ),
    // 旧入口：收藏和播放记录合并进「我的」
    GoRoute(path: '/favorites', redirect: (_, _) => '/mine'),
    GoRoute(path: '/history', redirect: (_, _) => '/mine'),
    // 旧入口：私人服务器改在设置 › 配置源里管理
    GoRoute(path: '/private-media', redirect: (_, _) => privateSourcesLocation),
  ],
);

final appRouter = buildAppRouter();

/// redirect handles entry/deep links; the picker can also change the account
/// while this route is already on the stack, including underneath another UI.
class _StandaloneSourceRoute extends ConsumerWidget {
  const _StandaloneSourceRoute();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(activePrivateConnectionProvider) == null) {
      return const SourceManagePage();
    }

    final route = ModalRoute.of(context)!;
    if (route.isCurrent) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted || !route.isCurrent) return;
        final router = GoRouter.of(context);
        if (router.state.matchedLocation == '/source' &&
            ref.read(activePrivateConnectionProvider) != null) {
          router.go(privateSourcesLocation);
        }
      });
    }
    // Drop public controls immediately; ModalRoute notifies us when a covering
    // page or pageless sheet closes. Only leave while we are the top entry:
    // the private server is managed in Settings › 配置源.
    return const SizedBox.shrink();
  }
}

/// Keep navigation/focus infrastructure, not public catalog widgets or their
/// providers, when switching sources. Existing public URLs remain unchanged.
Page<void> _sourceSection(GoRouterState state, Widget publicPage) =>
    sbSectionPage(
      state,
      Consumer(
        builder: (_, ref, _) {
          final c = ref.watch(activePrivateConnectionProvider);
          if (c == null) return publicPage;
          final extra = state.extra;
          return PrivateSection(
            key: ObjectKey(c),
            connection: c,
            path: state.uri.path,
            initialKeyword: extra is Map ? extra['keyword'] as String? : null,
            voiceRequest: extra is Map ? extra['voice'] as int? : null,
            initialView: extra is Map ? extra['privateView'] as String? : null,
            initialSort: extra is Map
                ? PrivateSort.values.asNameMap()[extra['privateSort']]
                : null,
          );
        },
      ),
    );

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
