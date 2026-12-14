import 'dart:async';
import 'dart:collection';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../data/local/source_storage.dart';
import '../../../data/models/site.dart';
import '../../../data/models/source_config.dart';
import '../../../data/models/source_health.dart';
import '../../../data/models/warehouse.dart';
import '../../../data/private_media/runtime.dart';
import '../../../data/sources/source_health_checker.dart';
import '../../../data/sources/source_parser.dart';
import '../../home/providers/categories_provider.dart';
import 'source_library_provider.dart';

// ── 基础设施 ──

/// 通过 main.dart 的 ProviderScope.overrides 注入已初始化实例
final sourceStorageProvider = Provider<SourceStorage>(
  (ref) => throw UnimplementedError('sourceStorageProvider must be overridden'),
);

final sourceParserProvider = Provider<SourceParser>((ref) {
  return SourceParser(ref.watch(dioProvider));
});

// ── 配置源列表 ──

/// 已保存的配置源 URL 列表
final savedSourceUrlsProvider = StateProvider<List<String>>((ref) => []);

/// 当前选中的配置源 URL
final selectedSourceUrlProvider = StateProvider<String?>((ref) => null);

/// 当前选中的仓库 URL（多仓模式下使用）
final selectedWarehouseUrlProvider = StateProvider<String?>((ref) => null);

// ── 片源健康检测 ──

final sourceHealthCheckerProvider = Provider<SourceHealthChecker>((ref) {
  return SourceHealthChecker(ref.watch(dioProvider));
});

/// 配置源 URL → 最近一次健康状态。
///
/// 首次恢复片源后延迟 2 秒后台检测，避免与首屏请求抢网络；
/// 之后每 15 分钟重新检测。
final sourceHealthProvider =
    StateNotifierProvider<SourceHealthNotifier, Map<String, SourceHealth>>((
      ref,
    ) {
      final notifier = SourceHealthNotifier(
        ref.watch(sourceHealthCheckerProvider),
        cmsOnly: true,
      );
      ref.listen(sourceHealthSitesProvider, (_, sites) {
        notifier.setSites(sites);
      }, fireImmediately: true);
      return notifier;
    });

final sourceHealthSitesProvider = Provider<List<Site>>((ref) {
  if (ref.watch(activePrivateConnectionProvider) != null) return const [];
  final library = ref.watch(sourceLibraryProvider);
  return library.allSites
      .where((s) => s.isSupported && !s.isJar)
      .toList(growable: false);
});

class SourceHealthNotifier extends StateNotifier<Map<String, SourceHealth>> {
  static const refreshInterval = Duration(minutes: 15);
  static const startupDelay = Duration(seconds: 2);

  final SourceHealthChecker _checker;
  final bool cmsOnly;
  final int maxConcurrentChecks;
  final Duration checkTimeout;
  Timer? _startupTimer;
  Timer? _periodicTimer;
  Map<String, _HealthSource> _sources = const {};
  final _pending = Queue<_HealthCheckJob>();
  final _jobs = <String, _HealthCheckJob>{};
  int _running = 0;
  bool _disposed = false;

  SourceHealthNotifier(
    this._checker, {
    this.cmsOnly = false,
    this.maxConcurrentChecks = 6,
    this.checkTimeout = const Duration(seconds: 12),
  }) : assert(maxConcurrentChecks > 0),
       assert(checkTimeout > Duration.zero),
       super(const {});

  /// 尚未解析的 URL 仍可指向配置文件或多仓。
  void setSources(List<String> urls) =>
      _setSources({for (final url in urls) url: _HealthSource(url)});

  void setSites(List<Site> sites) => _setSources({
    for (final site in sites) site.api: _HealthSource(site.api, site),
  });

  void _setSources(Map<String, _HealthSource> sources) {
    if (_disposed) return;
    final previous = _sources;
    _sources = sources;
    // 状态仍按 API 查询，但请求头变更后，旧结果与在途任务都不能复用。
    final changed = {
      for (final entry in sources.entries)
        if (!entry.value.matches(previous[entry.key])) entry.key,
    };
    for (final job in _jobs.values.toList()) {
      if (sources.containsKey(job.url) && !changed.contains(job.url)) continue;
      _jobs.remove(job.url);
      _pending.remove(job);
      job.cancel('片源已移除或更新');
    }
    state = {
      for (final url in sources.keys)
        url: changed.contains(url) ? const SourceHealth.queued() : state[url]!,
    };

    if (sources.isEmpty) {
      _startupTimer?.cancel();
      _startupTimer = null;
      _periodicTimer?.cancel();
      _periodicTimer = null;
      return;
    }
    _periodicTimer ??= Timer.periodic(refreshInterval, (_) {
      unawaited(refreshAll());
    });

    if (previous.isEmpty) {
      _startupTimer?.cancel();
      _startupTimer = Timer(startupDelay, () => unawaited(refreshAll()));
    } else if (!(_startupTimer?.isActive ?? false)) {
      unawaited(_refresh(changed));
    }
  }

  Future<void> refreshAll() {
    _startupTimer?.cancel();
    _startupTimer = null;
    return _refresh(_sources.keys);
  }

  Future<void> refreshUrls(List<String> urls) => _refresh(urls);

  /// 前台恢复仅检测过期项，已排队或正在检测的项目共享原任务。
  Future<void> refreshStale({Duration maxAge = refreshInterval}) {
    final cutoff = DateTime.now().subtract(maxAge);
    return _refresh(
      _sources.keys.where((url) {
        final health = state[url];
        if (health?.isPending ?? false) return false;
        final checkedAt = health?.checkedAt;
        return checkedAt == null || checkedAt.isBefore(cutoff);
      }),
    );
  }

  Future<void> _refresh(Iterable<String> requested) async {
    if (_disposed || requested.isEmpty) return;
    final waiting = <Future<void>>[];
    final nextState = {...state};
    for (final url in requested.toSet()) {
      final source = _sources[url];
      if (source == null) continue;
      var job = _jobs[url];
      if (job == null) {
        job = _HealthCheckJob(source);
        _jobs[url] = job;
        _pending.add(job);
        nextState[url] = const SourceHealth.queued();
      }
      waiting.add(job.done.future);
    }
    state = nextState;
    _pump();
    await Future.wait(waiting);
  }

  /// 每空出一个位置就立即补一个任务，不等待同批最慢的片源。
  void _pump() {
    while (!_disposed &&
        _running < maxConcurrentChecks &&
        _pending.isNotEmpty) {
      final job = _pending.removeFirst();
      if (!_isCurrent(job)) continue;
      _running++;
      unawaited(_checkOne(job));
    }
  }

  bool _isCurrent(_HealthCheckJob job) =>
      !_disposed && identical(_jobs[job.url], job);

  Future<void> _checkOne(_HealthCheckJob job) async {
    try {
      state = {...state, job.url: const SourceHealth.checking()};
      final result =
          await Future.any<SourceHealth>([
            Future.sync(() => job.source.check(_checker, job.token, cmsOnly)),
            job.token.whenCancel.then<SourceHealth>((error) => throw error),
          ]).timeout(
            checkTimeout,
            onTimeout: () {
              // Cancel the HTTP/stream work as well as releasing the worker slot.
              job.token.cancel('片源检测超时');
              return SourceHealth.unavailable(
                message: '检测超时（${checkTimeout.inSeconds} 秒），可重新检测',
              );
            },
          );
      if (_isCurrent(job)) state = {...state, job.url: result};
    } catch (_) {
      if (_isCurrent(job)) {
        state = {
          ...state,
          job.url: SourceHealth.unavailable(message: '检测失败，可重试'),
        };
      }
    } finally {
      if (_isCurrent(job)) _jobs.remove(job.url);
      job.cancel('检测结束');
      _running--;
      _pump();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _startupTimer?.cancel();
    _periodicTimer?.cancel();
    for (final job in _jobs.values) {
      job.cancel('检测器已关闭');
    }
    _jobs.clear();
    _pending.clear();
    super.dispose();
  }
}

class _HealthSource {
  final String url;
  final Site? site;
  final Map<String, String> headers;

  _HealthSource(this.url, [this.site]) : headers = site?.headers ?? const {};

  bool matches(_HealthSource? other) =>
      other != null &&
      (site == null) == (other.site == null) &&
      mapEquals(headers, other.headers);

  Future<SourceHealth> check(
    SourceHealthChecker checker,
    CancelToken token,
    bool cmsOnly,
  ) {
    if (headers.isNotEmpty) {
      return checker.checkCmsSite(site!, cancelToken: token);
    }
    if (site != null || cmsOnly) {
      return checker.checkCms(url, cancelToken: token);
    }
    return checker.check(url, cancelToken: token);
  }
}

class _HealthCheckJob {
  final _HealthSource source;
  String get url => source.url;
  final token = CancelToken();
  final done = Completer<void>();
  _HealthCheckJob(this.source);

  void cancel(String reason) {
    token.cancel(reason);
    if (!done.isCompleted) done.complete();
  }
}

// ── 多仓解析 ──

/// 当前普通配置 URL 的单次解析结果。仓库列表和单仓配置共享这个 Future，
/// 避免先判多仓、再解析单仓时把同一文档下载两次。
final sourceDocumentProvider = FutureProvider<ParsedSourceDocument?>((
  ref,
) async {
  final url = ref.watch(selectedSourceUrlProvider);
  if (url == null || url.isEmpty) return null;
  if (SourceParser.isCmsApiUrl(url)) {
    return null;
  }
  return ref.read(sourceParserProvider).parseDocument(url);
});

/// 多仓解析结果：如果当前选中源是多仓，返回仓库列表；否则返回空列表
final warehouseListProvider = FutureProvider<List<Warehouse>>((ref) async {
  final url = ref.watch(selectedSourceUrlProvider);
  if (url == null || url.isEmpty) return [];
  if (SourceParser.isCmsApiUrl(url)) return [];

  final document = await ref.watch(sourceDocumentProvider.future);
  return document?.warehouses ?? [];
});

// ── 配置源解析 ──

/// 当前选中配置源的解析结果
/// 直接 CMS API、TVBox 单仓 JSON、或多仓 JSON。
final sourceConfigProvider = FutureProvider<SourceConfig?>((ref) async {
  final raw = ref.watch(selectedSourceUrlProvider);
  if (raw == null || raw.isEmpty) return null;

  final parser = ref.read(sourceParserProvider);

  final url = raw;
  if (SourceParser.isCmsApiUrl(url)) return SourceParser.wrapCmsUrl(url);

  // 单仓/多仓共享同一份已下载文档。
  final document = await ref.watch(sourceDocumentProvider.future);
  final warehouses = document?.warehouses ?? [];
  if (warehouses.isNotEmpty) {
    // 多仓：等待用户选择仓库
    final whUrl = ref.watch(selectedWarehouseUrlProvider);
    if (whUrl == null || whUrl.isEmpty) return null;

    // 仓库 URL 可能本身就是 CMS API
    if (SourceParser.isCmsApiUrl(whUrl)) {
      return SourceParser.wrapCmsUrl(whUrl);
    }
    return parser.parse(whUrl);
  }

  // 单仓：直接解析
  return document?.config;
});

/// 当前设备可用站点：全平台 CMS，Android 本机 JAR。
final availableSitesProvider = Provider<List<Site>>((ref) {
  final configAsync = ref.watch(sourceConfigProvider);
  return configAsync.whenOrNull(
        data: (config) {
          if (config == null) return <Site>[];
          return config.sites.where((site) => site.isSupported).toList();
        },
      ) ??
      [];
});
