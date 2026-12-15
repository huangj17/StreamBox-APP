import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import 'magnet_cache.dart';
import 'magnet_settings.dart';
import 'magnet_stream_service.dart';
import 'rqbit/rqbit_process.dart';

Future<Directory> _under(Future<Directory> Function() base, String sub) async {
  final dir = await base();
  return Directory('${dir.path}${Platform.pathSeparator}$sub');
}

/// 随包附带的 rqbit（用到时才启动）。ProviderScope 销毁时关掉。
final magnetEngineProvider = Provider<MagnetEngine>((ref) {
  final engine = RqbitProcess(
    downloads: () => _under(
      getApplicationCacheDirectory,
      'magnet${Platform.pathSeparator}downloads',
    ),
    state: () => _under(getApplicationSupportDirectory, 'magnet'),
  );
  ref.onDispose(engine.close);
  return engine;
});

/// 这个安装包能不能磁力播放（有没有附带 rqbit）
final magnetEngineAvailableProvider = Provider<bool>(
  (ref) => ref.watch(magnetEngineProvider).available,
);

final magnetCacheProvider = Provider<MagnetCache>(
  (ref) => MagnetCache(
    () => _under(
      getApplicationCacheDirectory,
      'magnet${Platform.pathSeparator}downloads',
    ),
  ),
);

final magnetStreamServiceProvider = Provider<MagnetStreamService>((ref) {
  final service = MagnetStreamService(
    engine: ref.watch(magnetEngineProvider),
    cache: ref.watch(magnetCacheProvider),
    cacheLimit: () => ref.read(magnetSettingsProvider).cacheLimitBytes,
    deleteAfterPlayback: () =>
        ref.read(magnetSettingsProvider).deleteAfterPlayback,
  );
  ref.onDispose(service.dispose);
  return service;
});

/// 磁力缓存占用（设置页显示；清空后 invalidate）
final magnetCacheSizeProvider = FutureProvider.autoDispose<int>(
  (ref) => ref.watch(magnetCacheProvider).size(),
);

/// 回传播放结果时带上的 App 版本
final magnetAppVersionProvider = FutureProvider<String?>(
  (ref) async => (await PackageInfo.fromPlatform()).version,
);
