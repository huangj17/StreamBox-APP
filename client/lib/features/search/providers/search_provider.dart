import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../../data/hot/hot_search_repository.dart';
import '../../../data/models/video_item.dart';
import '../../../data/models/site.dart';
import '../../../data/models/video_list_result.dart';
import '../../../data/models/video_aggregation.dart';
import '../../home/providers/categories_provider.dart';

/// 搜索结果状态（AsyncNotifier，支持跨源聚合）
///
/// autoDispose：离开搜索页即取消进行中的请求；详情页压在搜索页之上时仍保留。
class SearchNotifier extends AutoDisposeAsyncNotifier<List<VideoItem>> {
  static const _perSiteBudget = Duration(seconds: 4);
  static const _publishInterval = Duration(milliseconds: 250);
  int _generation = 0;
  String? _activeKeyword;
  List<CancelToken> _activeTokens = [];
  bool _disposed = false;
  Timer? _publishTimer;
  final _sincePublish = Stopwatch();

  @override
  FutureOr<List<VideoItem>> build() {
    // Progress is only meaningful while this search exists.
    ref.listen(searchProgressProvider, (_, _) {});
    ref.listen(searchSiteStatusProvider, (_, _) {});
    ref.onDispose(() {
      _disposed = true;
      _cancelActiveSearch();
    });
    ref.listen(searchSitesProvider, (previous, next) {
      final keyword = _activeKeyword;
      if (keyword == null || previous == null) return;
      // 健康检测和播放反馈会重新排序，不影响本轮的结果、进度和焦点。
      if (mapEquals(_signature(previous), _signature(next))) return;
      unawaited(_run(keyword, next));
    });
    return [];
  }

  static bool _eligible(Site site) => site.isEnabled && site.searchable;

  static Map<String, String> _signature(List<Site> sites) => {
    for (final site in sites.where(_eligible))
      site.key: jsonEncode(
        site.isJar ? site.toJson() : [site.api, site.type, site.headers],
      ),
  };

  Future<void> search(String keyword) async {
    final trimmed = keyword.trim();
    if (trimmed.isEmpty) {
      clear();
      return;
    }

    // 后台重搜不重复写入历史，也不会恢复用户已经删除的记录。
    unawaited(ref.read(searchHistoryStorageProvider).add(trimmed));
    ref.invalidate(searchHistoryProvider);
    await _run(trimmed, ref.read(searchSitesProvider));
  }

  Future<void> _run(String trimmed, List<Site> sites) async {
    _activeKeyword = trimmed;
    final generation = ++_generation;
    _cancelActiveSearch();
    state = const AsyncValue.loading();
    try {
      final api = ref.read(cmsApiProvider);
      final eligibleSites = sites.where(_eligible).toList();
      final tokens = List.generate(eligibleSites.length, (_) => CancelToken());
      _activeTokens = tokens;
      ref.read(searchProgressProvider.notifier).state = (
        completed: 0,
        total: eligibleSites.length,
      );
      ref.read(searchSiteStatusProvider.notifier).state = [
        for (final site in eligibleSites)
          SearchSiteStatus(key: site.key, name: site.name),
      ];
      final sourceOrder = {
        for (var i = 0; i < eligibleSites.length; i++) eligibleSites[i].key: i,
      };
      final aggregator = VideoAggregator(
        compareSources: (a, b) =>
            (sourceOrder[a.siteKey] ?? eligibleSites.length).compareTo(
              sourceOrder[b.siteKey] ?? eligibleSites.length,
            ),
      );
      var nextIndex = 0;
      var completed = 0;
      Future<void> worker() async {
        while (nextIndex < eligibleSites.length &&
            !_disposed &&
            generation == _generation) {
          final index = nextIndex++;
          final site = eligibleSites[index];
          final token = tokens[index];
          var timedOut = false;
          try {
            final result = await api
                .search(site: site, keyword: trimmed, cancelToken: token)
                .timeout(
                  _perSiteBudget,
                  onTimeout: () {
                    timedOut = true;
                    token.cancel('搜索数据源超时');
                    return const VideoListResult(
                      items: [],
                      total: 0,
                      pageCount: 1,
                    );
                  },
                );
            if (_disposed || generation != _generation) return;
            aggregator.addAll(result.items);
            _setSiteState(
              index,
              timedOut ? SearchSiteState.timeout : SearchSiteState.done,
              result.items.length,
            );
          } catch (_) {
            if (_disposed || generation != _generation) return;
            _setSiteState(index, SearchSiteState.failed, 0);
          }
          completed++;
          ref.read(searchProgressProvider.notifier).state = (
            completed: completed,
            total: eligibleSites.length,
          );
          if (!aggregator.isEmpty) _schedulePublish(aggregator, generation);
        }
      }

      await Future.wait(
        List.generate(eligibleSites.length.clamp(0, 4), (_) => worker()),
      );
      if (_disposed || generation != _generation) return;
      _publishTimer?.cancel();
      state = AsyncValue.data(aggregator.snapshot());
    } catch (error, stackTrace) {
      if (generation != _generation) return;
      if (!_disposed && generation == _generation) {
        state = AsyncValue.error(error, stackTrace);
      }
    } finally {
      if (!_disposed && generation == _generation) {
        _activeTokens = [];
        final progress = ref.read(searchProgressProvider);
        ref.read(searchProgressProvider.notifier).state = (
          completed: progress.total,
          total: progress.total,
        );
      }
    }
  }

  void clear() {
    _activeKeyword = null;
    _generation++;
    _cancelActiveSearch();
    ref.read(searchProgressProvider.notifier).state = (completed: 0, total: 0);
    ref.read(searchSiteStatusProvider.notifier).state = const [];
    state = const AsyncValue.data([]);
  }

  void _setSiteState(int index, SearchSiteState siteState, int count) {
    final notifier = ref.read(searchSiteStatusProvider.notifier);
    final list = notifier.state;
    if (index >= list.length) return;
    notifier.state = [
      for (var i = 0; i < list.length; i++)
        i == index ? list[i].copyWith(state: siteState, count: count) : list[i],
    ];
  }

  /// First results appear immediately; later sources are coalesced so the
  /// result grid is not rebuilt once per completed site.
  void _schedulePublish(VideoAggregator aggregator, int generation) {
    if (_publishTimer?.isActive ?? false) return;
    void publish() {
      if (_disposed || generation != _generation) return;
      _sincePublish
        ..reset()
        ..start();
      state = AsyncValue.data(aggregator.snapshot());
    }

    final elapsed = _sincePublish.elapsed;
    if (!_sincePublish.isRunning || elapsed >= _publishInterval) {
      publish();
    } else {
      _publishTimer = Timer(_publishInterval - elapsed, publish);
    }
  }

  void _cancelActiveSearch() {
    _publishTimer?.cancel();
    _publishTimer = null;
    _sincePublish
      ..stop()
      ..reset();
    for (final token in _activeTokens) {
      if (!token.isCancelled) token.cancel('搜索请求已被替换');
    }
    _activeTokens = [];
  }
}

/// 单个站点在这次搜索里的状态
enum SearchSiteState { waiting, done, timeout, failed }

/// 搜索结果页逐个显示的站点进度（返回条数、检测中、超时）
class SearchSiteStatus {
  const SearchSiteStatus({
    required this.key,
    required this.name,
    this.state = SearchSiteState.waiting,
    this.count = 0,
  });

  final String key;
  final String name;
  final SearchSiteState state;

  /// 这个站点返回的条数（合并前）
  final int count;

  bool get finished => state != SearchSiteState.waiting;

  SearchSiteStatus copyWith({SearchSiteState? state, int? count}) =>
      SearchSiteStatus(
        key: key,
        name: name,
        state: state ?? this.state,
        count: count ?? this.count,
      );
}

final searchSiteStatusProvider =
    StateProvider.autoDispose<List<SearchSiteStatus>>((ref) => const []);

final searchProgressProvider =
    StateProvider.autoDispose<({int completed, int total})>(
      (ref) => (completed: 0, total: 0),
    );

final searchProvider =
    AsyncNotifierProvider.autoDispose<SearchNotifier, List<VideoItem>>(
      SearchNotifier.new,
    );

/// 搜索页输入的首字母和正在看结果的关键词。原型里是全局状态：切到别的分区
/// 再回搜索页还在（本次运行内）。搜索页构建时写入、进入时读出，不需要通知。
class SearchInputMemory {
  String letters = '';
  String? keyword;

  /// 最新的那个搜索页：来回切分区时旧页面还在淡出，只让新页面写
  Object? owner;
}

final searchInputMemoryProvider = Provider<SearchInputMemory>(
  (ref) => SearchInputMemory(),
);

/// 私人服务器的搜索页各记各的（按连接编号），不和公共片源的混在一起
final privateSearchInputMemoryProvider =
    Provider.family<SearchInputMemory, String>((ref, _) => SearchInputMemory());

/// 搜索历史关键词列表
final searchHistoryProvider = Provider<List<String>>((ref) {
  final storage = ref.watch(searchHistoryStorageProvider);
  return storage.getAll();
});

/// 私人服务器连接的搜索历史（按连接编号）
final privateSearchHistoryProvider = Provider.family<List<String>, String>((
  ref,
  account,
) {
  final storage = ref.watch(searchHistoryStorageProvider);
  return storage.getAccount(account);
});

/// 最近更新（取第一个 site 的第一页数据，不指定分类）
final latestUpdatesProvider = FutureProvider.autoDispose<List<VideoItem>>((
  ref,
) async {
  final sites = ref.watch(homeSitesProvider);
  if (sites.isEmpty) return [];

  final api = ref.read(cmsApiProvider);
  try {
    final result = await api.fetchVideoList(
      site: sites.first,
      categoryId: '',
      page: 1,
    );
    return result.items.take(12).toList();
  } catch (_) {
    return [];
  }
});

/// 热搜（「大家都在搜」）：豆瓣热门剧集和电影。取到后本次启动一直保留；
/// 失败为空列表（搜索页退回到「最近更新」），下次进搜索页再试。
final hotSearchRepositoryProvider = Provider<HotSearchRepository>(
  (ref) => HotSearchRepository(ref.watch(dioProvider)),
);

final hotSearchProvider = FutureProvider.autoDispose<List<HotTitle>>((
  ref,
) async {
  final list = await ref.watch(hotSearchRepositoryProvider).fetch();
  if (list.isNotEmpty) ref.keepAlive();
  return list;
});
