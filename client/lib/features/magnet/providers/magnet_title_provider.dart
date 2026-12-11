import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/magnet/magnet_index_api.dart';
import '../../../data/magnet/magnet_models.dart';
import '../../../data/magnet/magnet_query.dart';

/// 详情页磁力分区的阶段
enum MagnetTitlePhase {
  /// 正在查找
  loading,

  /// 有可以播的集（电影：有资源）
  ready,

  /// 索引里有这部片子，但还没有资源（[MagnetTitleState.searching] 时正在找）
  empty,

  /// 索引里没有这部片子
  missing,

  /// 索引服务器出错
  failed,
}

@immutable
class MagnetTitleState {
  const MagnetTitleState({
    required this.phase,
    this.media,
    this.seasons = const [],
    this.magnets = 0,
    this.seasonHint,
    this.searching = false,
    this.paused = false,
    this.ahead,
    this.error,
    this.retryable = false,
  });

  static const loading = MagnetTitleState(phase: MagnetTitlePhase.loading);

  final MagnetTitlePhase phase;
  final MagnetMedia? media;

  /// 剧集每季有资源的集（电影为空）
  final List<MagnetSeason> seasons;

  /// 资源总数
  final int magnets;

  /// 片名里写的季号
  final int? seasonHint;

  /// 索引正在全网找这部片子的资源（轮询中）
  final bool searching;

  /// 索引后台暂停了搜索
  final bool paused;

  /// 排队时前面还有几部
  final int? ahead;
  final String? error;

  /// 没找到是因为 TMDB 超时 / 限流 / 不可用：可以「重新查找」
  final bool retryable;

  int get episodeCount =>
      seasons.fold(0, (sum, season) => sum + season.episodes.length);
}

/// 一部片子在磁力索引里的情况：先按片名找作品，再取分集；索引正在全网搜索时
/// 每 5 秒看一次进度（最多 2 分钟，限流时放慢），有新资源就刷新分集。
class MagnetTitleNotifier extends StateNotifier<MagnetTitleState> {
  MagnetTitleNotifier(
    this._api,
    this._query, {
    this.poll = const Duration(seconds: 5),
    this.pollFor = const Duration(minutes: 2),
    this.retryAfter = const Duration(seconds: 3),
  }) : super(MagnetTitleState.loading) {
    _load();
  }

  final MagnetIndexApi? _api;
  final MagnetLookupQuery _query;
  final Duration poll;
  final Duration pollFor;

  /// TMDB 补录超时后自动再查一次的间隔
  final Duration retryAfter;

  Timer? _timer;
  int _generation = 0;
  bool _retried = false;

  /// 「重试」「重新查找」
  Future<void> retry() => _load(refresh: true);

  bool _stale(int gen) => !mounted || gen != _generation;

  Future<void> _load({bool refresh = false}) async {
    final api = _api;
    if (api == null || !_query.valid) {
      state = const MagnetTitleState(phase: MagnetTitlePhase.missing);
      return;
    }
    final gen = ++_generation;
    _timer?.cancel();
    if (state.phase != MagnetTitlePhase.loading) {
      state = MagnetTitleState.loading;
    }
    try {
      final r = await api.lookup(_query, refresh: refresh);
      if (_stale(gen)) return;
      final match = r.match;
      if (match == null) {
        // 索引去 TMDB 补录超过 8 秒先返回了，补录在后台继续：过一会儿再查一次
        if (r.remote == MagnetRemote.timeout && !_retried) {
          _retried = true;
          _timer = Timer(retryAfter, () => _load(refresh: true));
          return;
        }
        state = MagnetTitleState(
          phase: MagnetTitlePhase.missing,
          retryable:
              r.remote == MagnetRemote.timeout ||
              r.remote == MagnetRemote.limited ||
              r.remote == MagnetRemote.unavailable,
        );
        return;
      }
      final seasons = match.movie
          ? const <MagnetSeason>[]
          : await api.episodes(match.id);
      if (_stale(gen)) return;
      final searching = r.backfill?.searching ?? false;
      _publish(
        match,
        seasons,
        magnets: match.magnetCount,
        hint: r.seasonHint,
        backfill: r.backfill,
        searching: searching,
      );
      if (searching) _schedule(gen, DateTime.now(), poll);
    } on MagnetIndexException catch (e) {
      if (_stale(gen)) return;
      state = MagnetTitleState(
        phase: MagnetTitlePhase.failed,
        error: e.message,
      );
    } catch (_) {
      if (_stale(gen)) return;
      state = const MagnetTitleState(
        phase: MagnetTitlePhase.failed,
        error: '索引服务器返回的格式不对',
      );
    }
  }

  void _schedule(int gen, DateTime start, Duration interval) {
    _timer?.cancel();
    _timer = Timer(interval, () => _poll(gen, start, interval));
  }

  Future<void> _poll(int gen, DateTime start, Duration interval) async {
    final api = _api;
    final media = state.media;
    if (api == null || media == null || _stale(gen)) return;
    final over = DateTime.now().difference(start) >= pollFor;
    try {
      final s = await api.backfill(media.id);
      if (_stale(gen)) return;
      final searching = (s.backfill?.searching ?? false) && !over;
      final magnets = s.magnets ?? state.magnets;
      var seasons = state.seasons;
      if (!media.movie && (magnets != state.magnets || !searching)) {
        seasons = await api.episodes(media.id);
        if (_stale(gen)) return;
      }
      _publish(
        media,
        seasons,
        magnets: magnets,
        hint: state.seasonHint,
        backfill: s.backfill,
        searching: searching,
      );
      if (searching) _schedule(gen, start, poll);
    } on MagnetIndexException catch (e) {
      if (_stale(gen)) return;
      if (e.busy && !over) {
        _schedule(gen, start, _slower(interval));
        return;
      }
      _stopSearching();
    } catch (_) {
      if (_stale(gen)) return;
      _stopSearching();
    }
  }

  static Duration _slower(Duration d) =>
      Duration(milliseconds: math.min(d.inMilliseconds * 2, 30000));

  /// 轮询停了：留着已经有的内容，不再说「正在搜索」
  void _stopSearching() {
    final s = state;
    final media = s.media;
    if (media == null) return;
    _publish(
      media,
      s.seasons,
      magnets: s.magnets,
      hint: s.seasonHint,
      backfill: null,
      searching: false,
    );
  }

  void _publish(
    MagnetMedia media,
    List<MagnetSeason> seasons, {
    required int magnets,
    required int? hint,
    required MagnetBackfill? backfill,
    required bool searching,
  }) {
    final playable = [
      for (final s in seasons)
        if (s.episodes.isNotEmpty) s,
    ];
    final has = media.movie ? magnets > 0 : playable.isNotEmpty;
    state = MagnetTitleState(
      phase: has ? MagnetTitlePhase.ready : MagnetTitlePhase.empty,
      media: media,
      seasons: playable,
      magnets: magnets,
      seasonHint: hint,
      searching: searching,
      paused: searching && (backfill?.paused ?? false),
      ahead: searching ? backfill?.ahead : null,
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// 详情页磁力分区的数据（离开页面时停止轮询）。磁力没启用时一直是 missing。
final magnetTitleProvider = StateNotifierProvider.autoDispose
    .family<MagnetTitleNotifier, MagnetTitleState, MagnetLookupQuery>(
      (ref, query) =>
          MagnetTitleNotifier(ref.watch(magnetIndexApiProvider), query),
    );

/// 一集（电影 [season] / [episode] 为 null）
typedef MagnetEpisodeRef = ({String mediaId, int? season, int? episode});

/// 一集可以播的资源（选择资源面板用）
final magnetPlaySourcesProvider = FutureProvider.autoDispose
    .family<MagnetPlaySources, MagnetEpisodeRef>((ref, e) {
      final api = ref.watch(magnetIndexApiProvider);
      if (api == null) throw const MagnetIndexException('磁力播放没有启用');
      return api.playSources(e.mediaId, season: e.season, episode: e.episode);
    });
