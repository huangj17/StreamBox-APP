import 'dart:async';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/models/cms_video_detail.dart';
import '../../../data/models/episode.dart';
import '../../../data/models/playback_resume.dart';
import '../../../data/models/site.dart';
import '../../../data/models/source_health.dart';
import '../../../data/models/video_aggregation.dart';
import '../../../data/models/video_item.dart';
import '../../../data/models/video_list_result.dart';
import '../../home/providers/categories_provider.dart';
import '../../source/providers/source_playback_provider.dart';
import '../../source/providers/source_library_provider.dart';
import '../../source/providers/source_provider.dart';
import 'aggregate_detail_provider.dart';

/// 跨站查找的依据：某个站点上的这部片子。
///
/// 详情页将同一个查询传给播放器，共用已经查到的结果。不能复用另一个只知道片名、
/// 或者来自不同聚合候选集合的查询，否则会丢掉原作的校验条件。
@immutable
class CrossSiteQuery {
  const CrossSiteQuery({
    required this.siteKey,
    required this.videoId,
    required this.title,
    this.year,
    this.mediaType,
    this.category,
    this.doubanId,
    this.site,
    this.detail,
    this.known = const [],
    this.work,
  });

  factory CrossSiteQuery.fromDetail(
    Site site,
    CmsVideoDetail vod, {
    VideoItem? listing,
    List<VideoItem> known = const [],
    VideoWorkFacts? work,
  }) {
    final actual = VideoWorkFacts.fromDetail(vod);
    // 详情片名是查找依据。不能仅凭相同 ID 把旧片名/别名的列表字段当作原作事实。
    final fallback =
        listing != null &&
            listing.siteKey == site.key &&
            listing.id == vod.vodId &&
            actual.compatibleWith(VideoWorkFacts(listing))
        ? listing
        : null;
    return CrossSiteQuery(
      siteKey: site.key,
      videoId: vod.vodId,
      title: vod.vodName,
      year: actual.year ?? fallback?.year,
      doubanId: actual.doubanId ?? fallback?.doubanId,
      mediaType:
          (actual.kind == null ? fallback?.mediaType : null) ?? vod.mediaType,
      category:
          (actual.kind == null ? fallback?.category : null) ?? vod.vodClass,
      site: site,
      detail: vod,
      known: known,
      work: work,
    );
  }

  final String siteKey;
  final String videoId;
  final String title;
  final String? year;
  final String? mediaType;
  final String? category;
  final String? doubanId;
  final Site? site;
  final CmsVideoDetail? detail;
  final VideoWorkFacts? work;

  /// 已经知道的各站点（聚合详情：搜索页已经查过所有站点，不用再搜）
  final List<VideoItem> known;

  String get identity => '$siteKey:$videoId';

  VideoItem get origin => VideoItem(
    id: videoId,
    title: title,
    cover: detail?.vodPic ?? '',
    siteKey: siteKey,
    year: year,
    category: category,
    mediaType: mediaType,
    doubanId: doubanId,
  );

  VideoWorkFacts get originWork {
    final listFacts = VideoWorkFacts(origin);
    final detailFacts = detail == null
        ? null
        : VideoWorkFacts.fromDetail(detail!);
    var facts = work ?? detailFacts ?? listFacts;
    facts = facts.merge(listFacts) ?? facts;
    if (detailFacts != null) facts = facts.merge(detailFacts) ?? facts;
    for (final item in known) {
      if (videoSourceIdentity(item) == identity) {
        facts = facts.merge(VideoWorkFacts(item)) ?? facts;
      }
    }
    return facts;
  }

  Object get _key => (
    siteKey,
    videoId,
    title,
    year,
    mediaType,
    category,
    doubanId,
    site,
    detail,
    known,
    work,
  );

  @override
  bool operator ==(Object other) =>
      other is CrossSiteQuery && _key == other._key;

  @override
  int get hashCode => _key.hashCode;
}

/// 找到的、能播这一集的其他站点
typedef CrossSitePick = ({ResolvedVideoSource source, EpisodeLocation at});

/// 播放器里换到了别的站点：返回详情页时带上这个站点，详情页跟着换过去
class SourceSwitchResume extends PlaybackResume {
  const SourceSwitchResume({
    required this.source,
    required super.episodeName,
    required super.groupIndex,
    required super.episodeIndex,
    required super.positionMs,
  });

  final ResolvedVideoSource source;
}

/// 按需跨站查找同一部片子。
///
/// 进详情页时不查（电视性能弱、站点可能上百个），只在打开「切换片源」、
/// 播放失败要换源时才按片名搜其他站点（[search]）；搜到的站点不取详情，
/// 选中或自动换源时才取（[resolve]）。候选、详情、失败原因和聚合详情一样
/// 放在 [AggregateDetailState] 里，换源面板共用一套界面。
class CrossSiteNotifier extends AggregateDetailNotifier {
  CrossSiteNotifier({
    required super.api,
    required super.sites,
    required super.scoreSource,
    required this.query,
    required List<Site> searchSites,
    this.health = const {},
  }) : _searchSites = searchSites,
       super(
         origin: query.originWork,
         candidates: [
           if (!query.known.any(
             (v) => videoSourceIdentity(v) == query.identity,
           ))
             query.origin,
           ...query.known,
         ],
       ) {
    final site = query.site, detail = query.detail;
    if (site != null && detail != null) {
      adopt(
        ResolvedVideoSource(
          video: query.origin,
          site: site,
          detail: detail,
          responseMs: 0,
          sourceScore: scoreSource(site),
        ),
      );
    }
  }

  static const perSiteBudget = Duration(seconds: 4);
  static const workers = 4;

  final CrossSiteQuery query;
  final List<Site> _searchSites;
  late final _hasKnownAlternatives = query.known.any(
    (v) => videoSourceIdentity(v) != query.identity,
  );

  /// 创建时的站点健康状态（换源面板没取详情的站点按它显示可用 / 不可用）
  final Map<String, SourceHealth> health;

  Future<void>? _search;
  final _searchTokens = <CancelToken>{};

  /// 要搜的其他站点
  List<Site> get _targets => _searchSites
      .where((s) => s.key != query.siteKey && s.isEnabled && s.searchable)
      .toList();

  /// 有没有别的站点可以找（没有时不显示换源入口）
  bool get canSearch => _hasKnownAlternatives || _targets.isNotEmpty;

  /// 搜过了（或者不用搜）
  bool get searchFinished => _search != null && !state.searching;

  /// 按片名在其他站点里找同一部片子。多次调用只搜一次。
  Future<void> search() => _search ??= _runSearch();

  Future<void> _runSearch() async {
    // 聚合详情：搜索页已经查过所有站点
    if (_hasKnownAlternatives || !mounted) return;
    final targets = _targets;
    if (targets.isEmpty) return;
    state = state.copyWith(
      searching: true,
      searched: 0,
      searchTotal: targets.length,
    );
    final origin = query.originWork;
    var next = 0, done = 0;
    Future<void> worker() async {
      while (mounted && next < targets.length) {
        final site = targets[next++];
        final token = CancelToken();
        _searchTokens.add(token);
        try {
          final result = await api
              .search(site: site, keyword: query.title, cancelToken: token)
              .timeout(
                perSiteBudget,
                onTimeout: () {
                  token.cancel('跨站查找超时');
                  return const VideoListResult(
                    items: [],
                    total: 0,
                    pageCount: 1,
                  );
                },
              );
          if (!mounted) return;
          addCandidates(_matches(origin, result.items));
        } catch (_) {
          // 这个站点搜不到就跳过，不影响其他站点
        } finally {
          _searchTokens.remove(token);
        }
        if (!mounted) return;
        state = state.copyWith(searched: ++done);
      }
    }

    await Future.wait(
      List.generate(math.min(workers, targets.length), (_) => worker()),
    );
    if (mounted) state = state.copyWith(searching: false);
  }

  /// 相同年份或豆瓣 ID 的优先，保留同站的其他可选 ID，等拿到详情再校验。
  static Iterable<VideoItem> _matches(
    VideoWorkFacts origin,
    List<VideoItem> items,
  ) {
    final strong = <VideoItem>[], loose = <VideoItem>[];
    for (final item in items) {
      final facts = VideoWorkFacts(item);
      if (!origin.compatibleWith(facts)) continue;
      (origin.sameWorkAs(facts) ? strong : loose).add(item);
    }
    return strong.followedBy(loose);
  }

  /// 播放失败时自动换源：按找到的先后，取第一个能播 [episodeName] 的其他站点。
  ///
  /// 跳过 [exclude] 里的片源和健康检测不可用的站点；最多取 [limit] 个详情，
  /// 都不行返回 null。
  Future<CrossSitePick?> findEpisode(
    String episodeName, {
    Set<String> exclude = const {},
    int limit = 4,
  }) async {
    unawaited(search());
    var index = 0, fetched = 0;
    while (mounted && fetched < limit) {
      while (mounted && index >= state.candidates.length && state.searching) {
        await _changed();
      }
      if (!mounted || index >= state.candidates.length) return null;
      final candidate = state.candidates[index++];
      final id = videoSourceIdentity(candidate);
      if (exclude.contains(id)) continue;
      final site = sites[candidate.siteKey];
      if (site == null) continue;
      if (health[site.api]?.status == SourceHealthStatus.unavailable) continue;
      var source = state.resolvedOf(id);
      if (source == null) {
        if (state.failures.containsKey(id)) continue;
        fetched++;
        source = await resolve(candidate);
      }
      if (source == null || !mounted) continue;
      final at = matchingEpisodeLocation(
        source.detail.episodeGroups,
        episodeName,
        preferredGroupIndex: source.recommendedGroup,
        playable: (ep) => canPlayEpisode(source!.site, ep),
      );
      if (at != null) return (source: source, at: at);
    }
    return null;
  }

  Future<void> _changed() async {
    try {
      await stream.first;
    } catch (_) {
      // 已经释放
    }
  }

  @override
  void dispose() {
    for (final token in _searchTokens) {
      token.cancel('已离开影片');
    }
    super.dispose();
  }
}

/// 站点健康状态。
///
/// 只读已经在跑的健康检测（应用启动时就建好了），不去新建：配置源还没加载
/// （测试、启动早期）时为空，换源面板和播放器不会跟着出错。
final crossSiteHealthProvider = Provider.autoDispose<Map<String, SourceHealth>>(
  (ref) {
    if (!ref.exists(sourceHealthProvider)) return const {};
    return ref.watch(sourceHealthProvider);
  },
);

/// 跨站查找要搜的站点（按推荐顺序，和搜索页一致）。配置源还没加载时为空。
final crossSiteSearchSitesProvider = Provider.autoDispose<List<Site>>((ref) {
  if (!ref.exists(sourceHealthProvider)) return const [];
  return ref.watch(searchSitesProvider);
});

/// 所有启用的站点（片源名称、取详情用）。配置源还没加载时为空。
final crossSiteSitesProvider = Provider.autoDispose<List<Site>>((ref) {
  if (!ref.exists(sitesProvider) && !ref.exists(sourceLibraryProvider)) {
    return const [];
  }
  return ref.watch(sitesProvider);
});

/// 某部片子的跨站查找（autoDispose：详情页和播放器都不用了就释放）
final crossSiteProvider = StateNotifierProvider.autoDispose
    .family<CrossSiteNotifier, AggregateDetailState, CrossSiteQuery>((
      ref,
      query,
    ) {
      final searchSites = ref.read(crossSiteSearchSitesProvider);
      final health = ref.read(crossSiteHealthProvider);
      final playback = ref.read(sourcePlaybackProvider);
      return CrossSiteNotifier(
        api: ref.read(cmsApiProvider),
        sites: {
          for (final site in ref.read(crossSiteSitesProvider)) site.key: site,
          for (final site in searchSites) site.key: site,
          if (query.site != null) query.siteKey: query.site!,
        },
        scoreSource: (site) =>
            sourceRecommendationScore(site, health, playback),
        query: query,
        searchSites: searchSites,
        health: health,
      );
    });
