import 'dart:async';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:media_kit/media_kit.dart';
import 'package:window_manager/window_manager.dart';
import 'core/theme/app_theme.dart';
import 'core/router/app_router.dart';
import 'core/router/locations.dart';
import 'core/platform/platform_service.dart';
import 'data/cover/cover_cache.dart';
import 'data/cover/providers.dart';
import 'data/local/danmaku_settings.dart';
import 'data/magnet/magnet_providers.dart';
import 'data/magnet/magnet_settings.dart';
import 'data/cast/cast_settings.dart';
import 'data/magnet/rqbit/rqbit_process.dart';
import 'data/local/app_settings_storage.dart';
import 'data/local/source_storage.dart';
import 'data/local/history_storage.dart';
import 'data/local/favorite_storage.dart';
import 'data/local/player_settings_storage.dart';
import 'data/local/search_history_storage.dart';
import 'data/local/live_storage.dart';
import 'data/private_media/runtime.dart';
import 'data/private_media/store.dart';
import 'features/cast/cast_receiver.dart';
import 'features/live/providers/live_provider.dart';
import 'features/source/providers/source_provider.dart';
import 'features/source/providers/source_library_provider.dart';
import 'features/home/providers/categories_provider.dart';
import 'features/update/app_update_controller.dart';
import 'ui/root.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final isDesktop =
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  // media_kit：桌面端全部播放，以及 iOS 的私人服务器播放（其余移动 / TV 走
  // video_player）
  if (isDesktop || defaultTargetPlatform == TargetPlatform.iOS) {
    MediaKit.ensureInitialized();
  }

  // 检测当前 Android 设备是否为 TV（决定走 TV 布局还是手机布局）
  await PlatformService.init();

  // 桌面端初始化窗口管理
  if (isDesktop) {
    await windowManager.ensureInitialized();
    await windowManager.waitUntilReadyToShow(
      const WindowOptions(
        size: Size(1000, 700), // 初始窗口尺寸（接近 10:7 比例）
        minimumSize: Size(800, 600), // 最小尺寸限制
        center: true, // 居中显示
      ),
      () async {
        await windowManager.show();
        await windowManager.focus();
      },
    );
  }

  await Hive.initFlutter();

  // 并行初始化本地存储（减少冷启动耗时）
  final sourceStorage = SourceStorage();
  final historyStorage = HistoryStorage();
  final favoriteStorage = FavoriteStorage();
  final playerSettingsStorage = PlayerSettingsStorage();
  final searchHistoryStorage = SearchHistoryStorage();
  final appSettingsStorage = AppSettingsStorage();
  final coverCache = CoverCache();
  final liveStorage = LiveStorage();
  final privateStore = PrivateStore();
  late final DanmakuSettings danmakuSettings;
  late final MagnetSettings magnetSettings;
  late final CastSettings castSettings;

  await Future.wait([
    sourceStorage.init(),
    historyStorage.init(),
    favoriteStorage.init(),
    playerSettingsStorage.init(),
    searchHistoryStorage.init(),
    appSettingsStorage.init(),
    coverCache.init(),
    liveStorage.init(),
    privateStore.init(),
    DanmakuSettings.open().then((s) => danmakuSettings = s),
    MagnetSettings.open().then((s) => magnetSettings = s),
    CastSettings.open().then((s) => castSettings = s),
  ]);

  // 限制内存中图片缓存（默认 100MB / 1000 张，降至 50MB / 200 张以控制内存）
  PaintingBinding.instance.imageCache.maximumSizeBytes = 50 << 20; // 50 MB
  PaintingBinding.instance.imageCache.maximumSize = 200;

  runApp(
    ProviderScope(
      overrides: [
        // 注入已初始化的存储实例
        sourceStorageProvider.overrideWithValue(sourceStorage),
        historyStorageProvider.overrideWithValue(historyStorage),
        favoriteStorageProvider.overrideWithValue(favoriteStorage),
        playerSettingsStorageProvider.overrideWithValue(playerSettingsStorage),
        searchHistoryStorageProvider.overrideWithValue(searchHistoryStorage),
        appSettingsStorageProvider.overrideWithValue(appSettingsStorage),
        coverCacheProvider.overrideWithValue(coverCache),
        liveStorageProvider.overrideWithValue(liveStorage),
        privateStoreProvider.overrideWithValue(privateStore),
        danmakuSettingsProvider.overrideWith((_) => danmakuSettings),
        magnetSettingsProvider.overrideWith((_) => magnetSettings),
        castSettingsProvider.overrideWith((_) => castSettings),
        // 电视上收到投屏时打开投屏播放页
        castReceiverOpenerProvider.overrideWithValue(
          () => unawaited(appRouter.push(castReceiverLocation)),
        ),
      ],
      child: const StreamBoxApp(),
    ),
  );
}

class StreamBoxApp extends ConsumerStatefulWidget {
  const StreamBoxApp({super.key});

  @override
  ConsumerState<StreamBoxApp> createState() => _StreamBoxAppState();
}

class _StreamBoxAppState extends ConsumerState<StreamBoxApp>
    with WidgetsBindingObserver {
  bool _foreground = true;
  bool _publicStarted = false;
  bool _liveStarted = false;

  void _updateCatalogActivity({bool force = false}) {
    _updateLiveActivity(force: force);
    _updatePublicActivity();
  }

  /// 直播源和点播片源分开：用着私人服务器时直播配置照常同步，只看前后台。
  void _updateLiveActivity({bool force = false}) {
    final live = ref.read(liveProvider.notifier);
    live.setForeground(_foreground);
    if (!_foreground) return;
    final first = !_liveStarted;
    _liveStarted = true;
    unawaited(live.syncCatalog(force: force || first));
  }

  /// 公共点播片源（CMS / TVBox）：用着私人服务器时休眠。
  void _updatePublicActivity() {
    final active =
        _foreground && ref.read(activePrivateConnectionProvider) == null;
    if (!active && !_publicStarted) return; // cold start straight into a NAS
    final sources = ref.read(sourceLibraryProvider.notifier);
    sources.setForeground(active);
    if (!active) return;
    final first = !_publicStarted;
    _publicStarted = true;
    final health = ref.read(sourceHealthProvider.notifier);
    unawaited(sources.restore());
    if (!first) unawaited(health.refreshStale());
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Startup work changes notifier state synchronously. Wait until the root
    // ProviderScope has mounted before starting foreground work.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _updateCatalogActivity(force: true);
      // 电视上的投屏接收：只在前台开着（设置里关掉时接收端自己停）
      ref.read(castReceiverProvider).setForeground(true);
      // 上次崩溃留下的磁力引擎（macOS）：现在就结束，别一直在后台做种
      if (MagnetSupport.platformSupported) {
        final engine = ref.read(magnetEngineProvider);
        if (engine is RqbitProcess) unawaited(engine.reapStale());
      }
      // Only record update availability; never interrupt navigation or playback.
      unawaited(ref.read(appUpdateProvider.notifier).check());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _updateCatalogActivity();
    // 系统浮层（inactive）不算退到后台，免得正在投屏播放时被关掉
    ref
        .read(castReceiverProvider)
        .setForeground(
          state == AppLifecycleState.resumed ||
              state == AppLifecycleState.inactive,
        );
    if (_foreground) {
      unawaited(ref.read(appUpdateProvider.notifier).resumed());
    }
  }

  /// 退出 App 时关掉磁力引擎（rqbit 是子进程，不关会一直留在后台做种）
  @override
  Future<AppExitResponse> didRequestAppExit() async {
    if (ref.exists(magnetEngineProvider)) {
      final engine = ref.read(magnetEngineProvider);
      // 预热中的子进程还没通过就绪检查，running 也会是 false。
      final stop = engine is RqbitProcess ? engine.close() : engine.shutdown();
      await stop.timeout(const Duration(seconds: 2), onTimeout: () {});
    }
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Keep ownership of account requests alive across page transitions, but
    // dispose old credentials and cancel their requests on an actual switch.
    ref.watch(currentPrivateAdapterProvider);
    ref.listen(
      activePrivateConnectionProvider.select((c) => c == null),
      (_, _) => _updatePublicActivity(),
    );
    return MaterialApp.router(
      title: 'StreamBox',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      color: const Color(0xFF05070A),
      routerConfig: appRouter,
      builder: (context, child) =>
          SbRoot(router: appRouter, child: child ?? const SizedBox.shrink()),
    );
  }
}
