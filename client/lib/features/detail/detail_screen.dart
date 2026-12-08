import 'dart:async';
import 'dart:io' show InternetAddress;
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/source_error_message.dart';
import '../../data/models/cms_video_detail.dart';
import '../../data/models/episode.dart';
import '../../data/models/playback_resume.dart';
import '../../data/models/site.dart';
import '../../data/models/video_aggregation.dart';
import '../../data/models/video_item.dart';
import '../../data/models/watch_history.dart';
import '../../ui/appearance.dart';
import '../../ui/backdrop.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import '../shared/title_actions.dart';
import 'providers/aggregate_detail_provider.dart';
import 'providers/cross_site_provider.dart';
import 'providers/detail_provider.dart';
import 'providers/similar_provider.dart';
import 'widgets/detail_widgets.dart';
import 'widgets/source_sheet.dart';

/// 详情页的「片源」入口：聚合详情页（多个站点的同一部片子）或单站详情的
/// 按需跨站查找提供。
@immutable
class DetailSources {
  const DetailSources({
    required this.focusNode,
    required this.open,
    this.status,
    this.tone = SbDotTone.ok,
    this.pulse = false,
    this.note,
    this.linesFirst = false,
    this.adopt,
    this.crossSite,
  });

  /// 片源行的焦点（换源后把焦点放回这里）
  final FocusNode focusNode;

  /// 片源行右侧的说明（「320 ms · 共 3 个」）；null 时按当前站点的线路显示
  final String? status;
  final SbDotTone tone;
  final bool pulse;

  /// 接在默认说明后面（「另有 3 个片源」）
  final String? note;

  /// 换源面板里先列当前站点的线路（单站详情），否则先列各站点
  final bool linesFirst;

  /// 打开换源面板。[lines] 不为空时，面板里附上当前站点的线路。
  final void Function(List<Widget> Function(BuildContext sheet)? lines) open;

  /// 播放器里换到了别的站点：详情页跟着换过去
  final ValueChanged<SourceSwitchResume>? adopt;

  /// 播放失败时跨站找同一集用的查找（和详情页共用一份结果）
  final CrossSiteQuery? crossSite;
}

/// 详情页（v3 液态玻璃）。
///
/// 左侧是片名、元信息、简介；右侧深色玻璃面板里是播放 / 收藏、片源、选集；
/// 左下是相似内容。舞台背景就是这部片子（进入时立即切换）。
///
/// 单站详情（不传 [sources]）的片源行也能换到别的站点：打开「切换片源」时
/// 才按片名去其他站点找（[crossSiteProvider]），选中后按集名定位到正在看的那一集。
class DetailScreen extends ConsumerStatefulWidget {
  final Site site;
  final String videoId;
  final VideoItem? listing;
  final CmsVideoDetail? preloadedDetail;

  /// 聚合详情页的片源入口
  final DetailSources? sources;
  final int defaultGroupIndex;
  final ValueChanged<PlaybackResume>? onPlaybackResumeChanged;

  /// 来自「继续观看」的历史线路索引（可选）
  final int? initialGroupIndex;

  /// 来自「继续观看」的历史集数索引，用于续播定位（可选）
  final int? initialEpisodeIndex;

  /// 来自「继续观看」的历史播放位置（毫秒），用于续播定位（可选）
  final int? initialPositionMs;

  const DetailScreen({
    super.key,
    required this.site,
    required this.videoId,
    this.listing,
    this.preloadedDetail,
    this.sources,
    this.defaultGroupIndex = 0,
    this.onPlaybackResumeChanged,
    this.initialGroupIndex,
    this.initialEpisodeIndex,
    this.initialPositionMs,
  });

  @override
  ConsumerState<DetailScreen> createState() => _DetailScreenState();
}

class _DetailScreenState extends ConsumerState<DetailScreen> {
  final _sourceNode = FocusNode(debugLabel: 'detail-source-switch');

  /// 跨站查找（第一次拿到详情时定下来，换了站点也不变）
  CrossSiteQuery? _query;

  /// 换到的其他站点（null：进来时的站点）
  ResolvedVideoSource? _other;

  /// 正在看的那一集（换站点时按集名定位）
  PlaybackResume? _resume;

  @override
  void dispose() {
    _sourceNode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final key = (site: widget.site, videoId: widget.videoId);
    final detail = widget.preloadedDetail == null
        ? ref.watch(videoDetailProvider(key))
        : AsyncValue<CmsVideoDetail?>.data(widget.preloadedDetail);
    void retry() => ref.invalidate(videoDetailProvider(key));
    void back() => Navigator.maybePop(context);

    return detail.when(
      skipLoadingOnRefresh: false,
      loading: () => DetailSkeleton(compact: compact),
      error: (e, _) => SbStateView(
        icon: Icons.cloud_off_rounded,
        tone: SbColors.bad,
        title: '详情加载失败',
        text: sourceErrorMessage(e),
        actions: [
          SbStateAction(
            label: '重试',
            icon: Icons.refresh_rounded,
            debugLabel: 'detail-error-retry',
            onPressed: retry,
          ),
          SbStateAction(
            label: '返回',
            debugLabel: 'detail-error-back',
            onPressed: back,
          ),
        ],
      ),
      data: (vod) {
        if (vod == null) {
          return SbStateView(
            icon: Icons.movie_filter_outlined,
            title: '这个片源里找不到这部片子',
            text: '「${widget.site.name}」可能已经下架了它。可以返回上一页，换个片源或去搜索看看。',
            actions: [
              SbStateAction(
                label: '返回',
                debugLabel: 'detail-missing-back',
                onPressed: back,
              ),
              SbStateAction(
                label: '重新加载',
                icon: Icons.refresh_rounded,
                debugLabel: 'detail-missing-retry',
                onPressed: retry,
              ),
            ],
          );
        }
        final slot = widget.sources;
        if (slot != null) {
          // 聚合详情页自己管站点
          return _DetailContent(
            site: widget.site,
            vod: vod,
            crossSite: slot.crossSite ?? _queryFor(vod),
            sources: slot,
            defaultGroupIndex: widget.defaultGroupIndex,
            onPlaybackResumeChanged: widget.onPlaybackResumeChanged,
            initialGroupIndex: widget.initialGroupIndex,
            initialEpisodeIndex: widget.initialEpisodeIndex,
            initialPositionMs: widget.initialPositionMs,
          );
        }
        return _crossSite(vod);
      },
    );
  }

  CrossSiteQuery _queryFor(CmsVideoDetail vod) =>
      CrossSiteQuery.fromDetail(widget.site, vod, listing: widget.listing);

  /// 单站详情：片源行能换到按需查到的其他站点
  Widget _crossSite(CmsVideoDetail vod) {
    final query = _query ??= _queryFor(vod);
    final provider = crossSiteProvider(query);
    final cross = ref.watch(provider);
    final other = _other;
    final shown = other?.identity ?? query.identity;
    final others = cross.candidates
        .where((v) => videoSourceIdentity(v) != shown)
        .length;
    final resume = _resume;
    // 没有别的站点可找（只配了这一个站点）：片源行还是只换线路
    final switchable =
        ref.read(provider.notifier).canSearch || others > 0 || other != null;
    return _DetailContent(
      site: other?.site ?? widget.site,
      vod: other?.detail ?? vod,
      crossSite: query,
      defaultGroupIndex: other?.recommendedGroup ?? widget.defaultGroupIndex,
      onPlaybackResumeChanged: (r) {
        _resume = r;
        widget.onPlaybackResumeChanged?.call(r);
      },
      initialGroupIndex:
          resume?.groupIndex ??
          (other == null ? widget.initialGroupIndex : null),
      initialEpisodeIndex:
          resume?.episodeIndex ??
          (other == null ? widget.initialEpisodeIndex : null),
      initialPositionMs:
          resume?.positionMs ??
          (other == null ? widget.initialPositionMs : null),
      sources: !switchable
          ? null
          : DetailSources(
              focusNode: _sourceNode,
              status: cross.searching
                  ? '正在找其他片源 ${cross.searched}/${cross.searchTotal}'
                  : null,
              tone: cross.searching ? SbDotTone.warn : SbDotTone.ok,
              pulse: cross.searching,
              note: others > 0 ? '另有 $others 个片源' : null,
              linesFirst: true,
              open: (lines) => _openSources(query, lines),
              adopt: _adopt,
            ),
    );
  }

  Future<void> _openSources(
    CrossSiteQuery query,
    List<Widget> Function(BuildContext sheet)? lines,
  ) async {
    final provider = crossSiteProvider(query);
    // 打开面板时才去其他站点找（不是每次进详情都搜全部站点）
    unawaited(ref.read(provider.notifier).search());
    await showSbSheet<void>(
      context,
      width: 820,
      builder: (ctx) => SourceSheet(
        provider: provider,
        selected: _other?.identity ?? query.identity,
        lines: lines,
        linesFirst: true,
        onPick: (source) {
          closeSbLayers(ctx);
          _switchTo(query, source);
        },
      ),
    );
    if (!mounted) return;
    // 面板关上后焦点回到片源行（换源后页面已经换了剧集）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && sbNodeAlive(_sourceNode)) _sourceNode.requestFocus();
    });
  }

  /// 换到 [target]：按集名定位正在看的那一集，对不上就保留当前站点
  void _switchTo(CrossSiteQuery query, ResolvedVideoSource target) {
    final current = _other?.identity ?? query.identity;
    if (target.identity == current) return;
    final resume = _resume;
    EpisodeLocation? at;
    if (resume != null) {
      at = matchingEpisodeLocation(
        target.detail.episodeGroups,
        resume.episodeName,
        preferredGroupIndex: target.recommendedGroup,
        playable: (ep) => canPlayEpisode(target.site, ep),
      );
      if (at == null) {
        SbToast.show(
          '「${target.site.name}」没有可匹配的「${resume.episodeName}」，已保留当前片源',
          icon: Icons.info_outline_rounded,
          tone: SbTone.warn,
        );
        return;
      }
    }
    setState(() {
      _other = target.identity == query.identity ? null : target;
      if (resume != null && at != null) {
        _resume = resume.at(
          at,
          target.detail.episodeGroups[at.groupIndex][at.episodeIndex].name,
        );
      }
    });
    SbToast.show('已切换到 ${target.site.name}', icon: Icons.alt_route_rounded);
  }

  /// 播放器里换到了别的站点：跟着换过去，选集落在播放器里那一集
  void _adopt(SourceSwitchResume resume) {
    final query = _query;
    if (query == null) return;
    if (!ref.read(crossSiteProvider(query).notifier).adopt(resume.source)) {
      return;
    }
    setState(() {
      _other = resume.source.identity == query.identity ? null : resume.source;
      _resume = resume;
    });
  }
}

class _DetailContent extends ConsumerStatefulWidget {
  final Site site;
  final CmsVideoDetail vod;
  final CrossSiteQuery crossSite;
  final DetailSources? sources;
  final int defaultGroupIndex;
  final ValueChanged<PlaybackResume>? onPlaybackResumeChanged;
  final int? initialGroupIndex;
  final int? initialEpisodeIndex;
  final int? initialPositionMs;

  const _DetailContent({
    required this.site,
    required this.vod,
    required this.crossSite,
    this.sources,
    this.defaultGroupIndex = 0,
    this.onPlaybackResumeChanged,
    this.initialGroupIndex,
    this.initialEpisodeIndex,
    this.initialPositionMs,
  });

  @override
  ConsumerState<_DetailContent> createState() => _DetailContentState();
}

/// 页面级的菜单键 / 播放键：焦点所在的控件不处理时由这里接住
class _PageKeys implements SbFocusTarget {
  _PageKeys(this._s);
  final _DetailContentState _s;

  @override
  void nudge(TraversalDirection direction) {}

  @override
  bool menu() {
    _s._openMenu();
    return true;
  }

  @override
  bool play() {
    _s._play();
    return true;
  }
}

/// 要播放的那一集
typedef _Target = ({int group, int episode, int positionMs});

class _DetailContentState extends ConsumerState<_DetailContent>
    with SingleTickerProviderStateMixin {
  late bool _fav;
  int? _resumeGroupIndex;
  int? _resumeEpisodeIndex;
  int? _resumePositionMs;

  /// 当前显示的线路
  int _line = 0;

  /// 当前显示的选集分段（每段 30 集）
  int _range = 0;
  bool _warmed = false;
  bool _wasCurrent = false;

  final _pageNode = FocusNode(
    debugLabel: 'detail-page',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _panelNode = FocusNode(
    debugLabel: 'detail-panel-keys',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _similarKeysNode = FocusNode(
    debugLabel: 'detail-similar-keys',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _playNode = FocusNode(debugLabel: 'detail-play');
  final _ownSourceNode = FocusNode(debugLabel: 'detail-source-switch');

  /// 一段最多 30 集：每个位置一个焦点，翻页后复用
  final _rowNodes = List.generate(kEpisodeRange, (k) => FocusNode());

  /// 选集分段控件每一项的焦点（从上 / 下进入时落在已选的那一段上）
  final _rangeNodes = <int, FocusNode>{};

  /// 选集列表里上次停留的位置（从上面按下键回到这里）
  int? _epMemory;
  final _similarNodes = List.generate(
    6,
    (i) => FocusNode(debugLabel: 'detail-similar-$i'),
  );
  int _lastSimilar = 0;
  int _similarCount = 0;

  /// 从右侧面板进入相似内容前的焦点（从相似内容最右端按右回到这里）
  FocusNode? _returnTo;

  final _epScroll = ScrollController();
  late final AnimationController _epFade = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
    value: 1,
  );
  late final _PageKeys _keys = _PageKeys(this);

  FocusNode get _sourceNode => widget.sources?.focusNode ?? _ownSourceNode;
  List<List<Episode>> get _groups => widget.vod.episodeGroups;

  @override
  void initState() {
    super.initState();
    SbFocusRegistry.attach(_pageNode, _keys);
    _load();
  }

  @override
  void didUpdateWidget(covariant _DetailContent old) {
    super.didUpdateWidget(old);
    if (old.site.key != widget.site.key || old.vod.vodId != widget.vod.vodId) {
      // 聚合详情页换了站点：同一个页面，换成新站点的剧集
      _warmed = false;
      _returnTo = null;
      _load();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _showBackdrop();
        _scrollToCurrent();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // 回到这个页面（从播放器、浮层、相似内容的详情页返回）时，背景换回这部片子
    final current = ModalRoute.isCurrentOf(context) ?? true;
    if (current && !_wasCurrent) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _showBackdrop();
      });
    }
    _wasCurrent = current;
  }

  @override
  void dispose() {
    SbFocusRegistry.detach(_pageNode, _keys);
    _pageNode.dispose();
    _panelNode.dispose();
    _similarKeysNode.dispose();
    _playNode.dispose();
    _ownSourceNode.dispose();
    for (final n in _rowNodes) {
      n.dispose();
    }
    for (final n in _rangeNodes.values) {
      n.dispose();
    }
    for (final n in _similarNodes) {
      n.dispose();
    }
    _epScroll.dispose();
    _epFade.dispose();
    super.dispose();
  }

  void _load() {
    _fav = ref
        .read(favoriteStorageProvider)
        .isFavorited(widget.vod.vodId.toString(), widget.site.key);
    _resumeGroupIndex = widget.initialGroupIndex;
    _resumeEpisodeIndex = widget.initialEpisodeIndex;
    _resumePositionMs = widget.initialPositionMs;

    // 外部没传历史信息时，自动从历史记录中查找
    if (widget.initialGroupIndex == null) {
      final history = _savedHistory();
      if (history != null) {
        final match = matchingEpisodeLocation(
          _groups,
          history.episodeName,
          preferredGroupIndex: history.groupIndex,
          playable: _playable,
        );
        if (match != null) {
          _resumeGroupIndex = match.groupIndex;
          _resumeEpisodeIndex = match.episodeIndex;
          _resumePositionMs = history.positionMs;
        }
      }
    }
    final resume = _currentResume();
    _line = resume?.groupIndex ?? _firstPlayableGroup() ?? 0;
    _range = _rangeOf(_currentIn(_line) ?? 0);
    _epMemory = null;
    if (resume != null && _hasHistory) {
      widget.onPlaybackResumeChanged?.call(resume);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToCurrent();
    });
    // 预热播放 URL 的 DNS，节省 libmpv 起播时的解析时间
    _warmPlaybackUrl();
  }

  bool _playable(Episode ep) => canPlayEpisode(widget.site, ep);

  /// 对"用户最可能播放的那一集"做 DNS 预解析，提前填充系统 DNS 缓存。
  ///
  /// 不发任何 HTTP 请求（部分站点的链接是单次有效 token），只做 DNS lookup。
  /// fire-and-forget：失败（无网/host 无效/超时）均静默。
  Future<void> _warmPlaybackUrl() async {
    if (_warmed) return;
    _warmed = true;
    try {
      final target = _target();
      if (target == null) return;
      final url = _groups[target.group][target.episode].url;
      if (url.isEmpty || !url.startsWith('http')) return;
      final host = Uri.tryParse(url)?.host;
      if (host == null || host.isEmpty) return;
      await InternetAddress.lookup(host).timeout(const Duration(seconds: 2));
    } catch (_) {
      // 预热失败（DNS 超时 / 无网）均静默
    }
  }

  void _showBackdrop() {
    final vod = widget.vod;
    ref
        .read(stageBackdropProvider.notifier)
        .show(
          BackdropSpec(
            url: vod.vodPic.trim().isEmpty ? null : vod.vodPic,
            title: vod.vodName,
            year: vod.vodYear,
          ),
          instant: true,
        );
  }

  // ───────────────────────── 续播 ─────────────────────────

  /// 有观看记录（或在这里播放过）
  bool get _hasHistory => _resumeEpisodeIndex != null;

  WatchHistory? _savedHistory() => ref
      .read(historyStorageProvider)
      .getAllUnfiltered()
      .where(
        (h) => h.videoId == widget.vod.vodId && h.siteKey == widget.site.key,
      )
      .firstOrNull;

  int? _firstPlayableGroup() {
    for (var i = 0; i < _groups.length; i++) {
      if (_groups[i].any(_playable)) return i;
    }
    return null;
  }

  PlaybackResume? _currentResume() {
    final groups = _groups;
    final playable = List.generate(
      groups.length,
      (i) => i,
    ).where((i) => groups[i].any(_playable)).toList();
    if (playable.isEmpty) return null;
    final desiredGroup = _resumeGroupIndex ?? widget.defaultGroupIndex;
    final group = playable.contains(desiredGroup)
        ? desiredGroup
        : playable.first;
    final desiredEpisode = _resumeEpisodeIndex ?? 0;
    final episode =
        desiredEpisode >= 0 &&
            desiredEpisode < groups[group].length &&
            _playable(groups[group][desiredEpisode])
        ? desiredEpisode
        : groups[group].indexWhere(_playable);
    return PlaybackResume(
      episodeName: groups[group][episode].name,
      groupIndex: group,
      episodeIndex: episode,
      positionMs: _resumePositionMs ?? 0,
    );
  }

  /// 正在看的那一集在线路 [line] 里的位置（没有观看记录时为 null）
  int? _currentIn(int line) {
    if (!_hasHistory || line < 0 || line >= _groups.length) return null;
    final r = _currentResume();
    if (r == null) return null;
    if (r.groupIndex == line) return r.episodeIndex;
    return matchingEpisodeIndex(
      _groups[line],
      r.episodeName,
      playable: _playable,
    );
  }

  /// 播放键 / 播放按钮要播的那一集：当前线路里的续播集，没有就第一集
  _Target? _target() {
    final r = _currentResume();
    if (r == null) return null;
    final line = _line;
    if (line == r.groupIndex || line < 0 || line >= _groups.length) {
      return (
        group: r.groupIndex,
        episode: r.episodeIndex,
        positionMs: r.positionMs,
      );
    }
    final cur = _currentIn(line);
    if (cur != null) {
      return (group: line, episode: cur, positionMs: r.positionMs);
    }
    final first = _groups[line].indexWhere(_playable);
    if (first < 0) {
      return (
        group: r.groupIndex,
        episode: r.episodeIndex,
        positionMs: r.positionMs,
      );
    }
    return (group: line, episode: first, positionMs: 0);
  }

  int _rangeOf(int episode) => episode < 0 ? 0 : episode ~/ kEpisodeRange;

  void _applyResume(PlaybackResume resume) {
    setState(() {
      _resumeGroupIndex = resume.groupIndex;
      _resumeEpisodeIndex = resume.episodeIndex;
      _resumePositionMs = resume.positionMs;
      _line = resume.groupIndex;
    });
    widget.onPlaybackResumeChanged?.call(resume);
  }

  /// 剩余时长或看到的位置：「剩 21 分钟」「看到 3:20」
  String? _progressNote(String episodeName, int positionMs, WatchHistory? h) {
    if (positionMs <= 0) return null;
    if (h != null &&
        h.durationMs > 0 &&
        h.episodeName == episodeName &&
        h.positionMs == positionMs) {
      final left = ((h.durationMs - positionMs) / 60000).ceil();
      if (left > 0) return '剩 $left 分钟';
    }
    return '看到 ${_formatHms(positionMs)}';
  }

  double? _progressOf(String episodeName, int positionMs, WatchHistory? h) {
    if (h == null || h.durationMs <= 0 || h.episodeName != episodeName) {
      return null;
    }
    return (positionMs / h.durationMs).clamp(0.0, 1.0);
  }

  // ───────────────────────── 动作 ─────────────────────────

  Future<void> _openPlayer({
    required int groupIndex,
    required int episodeIndex,
    int positionMs = 0,
  }) async {
    final groups = _groups;
    final sourceNames = widget.vod.sourceNames;
    final previousHistory = _savedHistory();
    _applyResume(
      PlaybackResume(
        episodeName: groups[groupIndex][episodeIndex].name,
        groupIndex: groupIndex,
        episodeIndex: episodeIndex,
        positionMs: positionMs,
      ),
    );
    final range = _range;
    final resume = await context.push<PlaybackResume>(
      '/player',
      extra: {
        'videoId': widget.vod.vodId.toString(),
        'site': widget.site,
        'videoTitle': widget.vod.vodName,
        'cover': widget.vod.vodPic,
        'episodeGroups': groups,
        'sourceNames': sourceNames,
        'initialGroupIndex': groupIndex,
        'initialEpisodeIndex': episodeIndex,
        'initialPositionMs': positionMs,
        'category': widget.vod.vodClass,
        'crossSite': widget.crossSite,
      },
    );

    // 播放器返回后，刷新历史记录以便下次播放能续播
    if (!mounted) return;
    if (resume is SourceSwitchResume &&
        resume.source.identity != '${widget.site.key}:${widget.vod.vodId}') {
      // 播放器里换到了别的站点：页面跟着换过去（换站点时会重新定位选集）
      widget.sources?.adopt?.call(resume);
      return;
    }
    if (resume != null) {
      _applyResume(resume);
    } else {
      final history = _savedHistory();
      if (history != null &&
          (previousHistory == null ||
              history.updatedAt != previousHistory.updatedAt ||
              history.episodeName != previousHistory.episodeName ||
              history.positionMs != previousHistory.positionMs)) {
        final match = matchingEpisodeLocation(
          groups,
          history.episodeName,
          preferredGroupIndex: history.groupIndex,
          playable: _playable,
        );
        if (match != null) {
          _applyResume(
            PlaybackResume(
              episodeName: groups[match.groupIndex][match.episodeIndex].name,
              groupIndex: match.groupIndex,
              episodeIndex: match.episodeIndex,
              positionMs: history.positionMs,
            ),
          );
        }
      }
    }
    // 选集落点换成正在看的那一集并滚到它：在播放器里自动播到下一集后返回，
    // 从片源行按下键落在新的那一集上，不是进播放器前的那一集
    _epMemory = null;
    final cur = _currentIn(_line);
    if (cur != null && _rangeOf(cur) != range) {
      _switchRange(_rangeOf(cur));
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scrollToCurrent();
      });
    }
    // 焦点停在选集上（从某一集进的播放器）时，跟着落到正在看的那一集
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final k = _currentInPage();
      if (k == null || !_rowNodes.any((n) => n.hasPrimaryFocus)) return;
      final node = _rowNodes[k];
      if (!node.hasPrimaryFocus && sbNodeAlive(node)) node.requestFocus();
    });
  }

  void _play({bool restart = false}) {
    final t = _target();
    if (t == null) {
      SbToast.show(
        '这个片源暂时没有可播放的剧集',
        icon: Icons.info_outline_rounded,
        tone: SbTone.warn,
      );
      return;
    }
    _openPlayer(
      groupIndex: t.group,
      episodeIndex: t.episode,
      positionMs: restart ? 0 : t.positionMs,
    );
  }

  void _playEpisode(int line, int episode) {
    final ep = _groups[line][episode];
    if (!_playable(ep)) {
      SbToast.show(
        '这一集的播放地址暂时不可用',
        icon: Icons.info_outline_rounded,
        tone: SbTone.warn,
      );
      return;
    }
    // 正在看的那一集从上次的位置接着播，其他集从头播
    final cur = _currentIn(line);
    _openPlayer(
      groupIndex: line,
      episodeIndex: episode,
      positionMs: cur == episode ? (_resumePositionMs ?? 0) : 0,
    );
  }

  VideoItem get _asVideo => VideoItem(
    id: widget.vod.vodId.toString(),
    title: widget.vod.vodName,
    cover: widget.vod.vodPic,
    siteKey: widget.site.key,
    year: widget.vod.vodYear,
    category: widget.vod.vodClass,
    remarks: widget.vod.vodRemarks,
    mediaType: widget.vod.mediaType,
  );

  Future<void> _toggleFavorite() async {
    final on = await toggleFavorite(ref, _asVideo);
    if (mounted) setState(() => _fav = on);
  }

  void _switchRange(int range) {
    if (range == _range) return;
    setState(() {
      _range = range;
      _epMemory = null;
    });
    if (!context.sbReduceMotion) _epFade.forward(from: 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToCurrent();
    });
  }

  void _selectLine(int line) {
    if (line == _line) return;
    setState(() {
      _line = line;
      _range = _rangeOf(_currentIn(line) ?? 0);
      _epMemory = null;
    });
    if (!context.sbReduceMotion) _epFade.forward(from: 0);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _scrollToCurrent();
    });
    SbToast.show(
      '已切换到 ${_lineName(line)}',
      icon: Icons.alt_route_rounded,
      tone: SbTone.ok,
    );
  }

  String _lineName(int i) {
    final names = widget.vod.sourceNames;
    return i < names.length && names[i].trim().isNotEmpty
        ? names[i]
        : '线路 ${i + 1}';
  }

  /// 选集列表滚到正在看的那一集（最小滚动：上 10 / 下 110）
  void _scrollToCurrent() {
    if (!_epScroll.hasClients || _epScroll.positions.length != 1) return;
    final pos = _epScroll.position;
    final cur = _currentIn(_line);
    final inPage = cur != null && _rangeOf(cur) == _range
        ? cur - _range * kEpisodeRange
        : null;
    if (inPage == null) {
      pos.jumpTo(0);
      return;
    }
    final top = 8 + inPage * kEpisodeExtent;
    final view = pos.viewportDimension;
    var target = 0.0;
    if (top + 78 > view - 110) target = top + 78 - (view - 110);
    pos.jumpTo(target.clamp(0.0, pos.maxScrollExtent));
  }

  /// 换源：打开「切换片源」面板（各站点 + 当前站点的线路）
  void _openSources() {
    final lines = _groups.length > 1 ? _lineRows : null;
    final slot = widget.sources;
    if (slot != null) {
      slot.open(lines);
      return;
    }
    if (lines == null) {
      SbFocusRegistry.nudgePrimary(TraversalDirection.right);
      SbToast.show(
        '这个片源只有一条线路',
        icon: Icons.info_outline_rounded,
        tone: SbTone.neutral,
      );
      return;
    }
    showSbSheet<void>(
      context,
      width: 820,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SbSheetHeader(title: '切换线路', lead: '这个站点提供了多条线路，播放卡顿时可以换一条。'),
          SbOptionList(scroll: true, children: lines(ctx)),
        ],
      ),
    );
  }

  /// 换源面板里的线路
  List<Widget> _lineRows(BuildContext sheet) => [
    for (var i = 0; i < _groups.length; i++)
      Builder(
        builder: (_) {
          final playable = _groups[i].where(_playable).length;
          return DetailSheetRow(
            debugLabel: 'detail-line-$i',
            // 先列线路的面板（单站详情）里焦点落在当前线路上
            autofocus: (widget.sources?.linesFirst ?? true) && i == _line,
            badge: DetailBadge(text: '${i + 1}', seed: _lineName(i)),
            title: _lineName(i),
            status: playable == 0
                ? '暂无可播放的剧集'
                : playable == _groups[i].length
                ? '共 ${_groups[i].length} 集'
                : '共 ${_groups[i].length} 集，$playable 集可播放',
            tone: playable == 0 ? SbDotTone.bad : SbDotTone.ok,
            selected: i == _line,
            disabled: playable == 0,
            onPressed: () {
              closeSbLayers(sheet);
              _selectLine(i);
            },
          );
        },
      ),
  ];

  /// 菜单键：这部片子的菜单（播放、从头播放、收藏、换源、移除记录）
  void _openMenu() {
    final vod = widget.vod;
    final t = _target();
    final playName = t == null ? null : _groups[t.group][t.episode].name;
    final h = _savedHistory();
    final meta = [
      vod.mediaType ?? vod.vodClass,
      vod.vodYear,
      vod.vodRemarks,
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join('  ');
    showSbQuickMenu(
      context,
      title: vod.vodName,
      meta: meta,
      imageUrl: vod.vodPic,
      year: vod.vodYear,
      items: [
        SbMenuItem(
          icon: Icons.play_arrow_rounded,
          filled: true,
          title: _hasHistory ? '继续播放' : '播放',
          subtitle: _hasHistory && t != null && playName != null
              ? [
                  if (_isSeries) playName,
                  _progressNote(playName, t.positionMs, h),
                ].whereType<String>().join('  ')
              : null,
          debugLabel: 'menu-play',
          onSelected: _play,
        ),
        if ((_resumePositionMs ?? 0) > 0)
          SbMenuItem(
            icon: Icons.replay_rounded,
            title: '从头播放',
            debugLabel: 'menu-restart',
            onSelected: () => _play(restart: true),
          ),
        SbMenuItem(
          icon: _fav ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          filled: _fav,
          title: _fav ? '取消收藏' : '加入收藏',
          debugLabel: 'menu-fav',
          onSelected: _toggleFavorite,
        ),
        if (widget.sources != null || _groups.length > 1)
          SbMenuItem(
            icon: Icons.alt_route_rounded,
            title: widget.sources != null ? '切换片源' : '切换线路',
            subtitle: widget.sources != null
                ? [
                    widget.site.name,
                    if (_groups.length > 1) _lineName(_line),
                  ].join(' · ')
                : _lineName(_line),
            debugLabel: 'menu-source',
            onSelected: _openSources,
          ),
        if (h != null)
          SbMenuItem(
            icon: Icons.delete_outline_rounded,
            title: '从继续观看中移除',
            subtitle: '播放记录会一起删除',
            debugLabel: 'menu-drop',
            onSelected: () async {
              await dropProgress(ref, _asVideo);
              if (!mounted) return;
              setState(() {
                _resumeGroupIndex = null;
                _resumeEpisodeIndex = null;
                _resumePositionMs = null;
              });
            },
          ),
      ],
    );
  }

  /// 选集长按 OK：这一集的操作
  void _openEpisodeMenu(int line, int episode) {
    final ep = _groups[line][episode];
    showSbSheet<void>(
      context,
      width: 640,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SbSheetHeader(title: ep.name, lead: _lineName(line)),
          SbOptionList(
            children: [
              SbOptionRow(
                autofocus: true,
                icon: Icons.replay_rounded,
                title: '从头播放',
                debugLabel: 'episode-menu-restart',
                onPressed: () {
                  closeSbLayers(ctx);
                  if (_playable(ep)) {
                    _openPlayer(groupIndex: line, episodeIndex: episode);
                  } else {
                    _playEpisode(line, episode);
                  }
                },
              ),
              SbOptionRow(
                icon: Icons.link_rounded,
                title: '复制播放链接',
                debugLabel: 'episode-menu-copy',
                onPressed: () async {
                  closeSbLayers(ctx);
                  await Clipboard.setData(ClipboardData(text: ep.url));
                  SbToast.show('链接已复制', icon: Icons.link_rounded);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ───────────────────────── 按键 ─────────────────────────

  bool get _isSeries => _groups.any((g) => g.length > 1);

  /// 右侧面板里按左：同一行还有按钮就走过去，否则进入左下的相似内容
  KeyEventResult _onPanelKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent ||
        event.logicalKey != LogicalKeyboardKey.arrowLeft ||
        _similarCount == 0 ||
        context.design.compact) {
      return KeyEventResult.ignored;
    }
    final cur = FocusManager.instance.primaryFocus;
    if (cur == null) return KeyEventResult.ignored;
    final a = cur.rect;
    final sideways = _panelNode.traversalDescendants.any((n) {
      if (identical(n, cur) || !n.canRequestFocus) return false;
      final b = n.rect;
      return b.center.dx < a.center.dx - 2 &&
          b.right <= a.right - 4 &&
          b.top < a.bottom &&
          b.bottom > a.top;
    });
    if (sideways) return KeyEventResult.ignored;
    _returnTo = cur;
    final i = _lastSimilar.clamp(0, _similarCount - 1);
    _similarNodes[i].requestFocus();
    return KeyEventResult.handled;
  }

  /// 相似内容：上下回弹；最右端按右回到离开面板时的位置
  KeyEventResult _onSimilarKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      SbFocusRegistry.nudgePrimary(
        key == LogicalKeyboardKey.arrowUp
            ? TraversalDirection.up
            : TraversalDirection.down,
      );
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      final i = _similarNodes.indexWhere((n) => n.hasPrimaryFocus);
      if (i < 0 || i < _similarCount - 1) return KeyEventResult.ignored;
      final back = _returnTo;
      (back != null && back.context != null && back.canRequestFocus
              ? back
              : _playNode)
          .requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  FocusNode _rangeNode(int i) => _rangeNodes.putIfAbsent(
    i,
    () => FocusNode(debugLabel: 'detail-range-$i'),
  );

  /// 当前这一段里正在看的那一集的位置
  int? _currentInPage() {
    final cur = _currentIn(_line);
    if (cur == null || _rangeOf(cur) != _range) return null;
    return cur - _range * kEpisodeRange;
  }

  int get _pageCount {
    if (_line >= _groups.length) return 0;
    final n = _groups[_line].length - _range * kEpisodeRange;
    return n.clamp(0, kEpisodeRange);
  }

  bool get _hasRanges =>
      _line < _groups.length && _groups[_line].length > kEpisodeRange;

  bool _isDown(KeyEvent e) =>
      e is! KeyUpEvent && e.logicalKey == LogicalKeyboardKey.arrowDown;

  bool _isUp(KeyEvent e) =>
      e is! KeyUpEvent && e.logicalKey == LogicalKeyboardKey.arrowUp;

  /// 片源行按下键：进入选集分段时落在已选的那一段（否则停留 0.4 秒就翻页了）；
  /// 没有分段时直接进选集
  KeyEventResult _onSourceKey(FocusNode node, KeyEvent event) {
    if (!_isDown(event)) return KeyEventResult.ignored;
    if (_hasRanges) {
      final seg = _rangeNode(_range);
      if (seg.parent == null) return KeyEventResult.ignored;
      seg.requestFocus();
      return KeyEventResult.handled;
    }
    return _enterEpisodes();
  }

  /// 从选集上面按下键：回到上次停留的那一集，没有就落在正在看的那一集上
  /// （不是第 1 集）
  KeyEventResult _enterEpisodes() {
    final count = _pageCount;
    if (count == 0) return KeyEventResult.ignored;
    final k = (_epMemory ?? _currentInPage() ?? 0).clamp(0, count - 1);
    final target = _rowNodes[k];
    if (target.parent == null || !target.canRequestFocus) {
      return KeyEventResult.ignored;
    }
    target.requestFocus();
    return KeyEventResult.handled;
  }

  /// 选集第一行按上键：回到已选的那一段（或片源行）
  KeyEventResult _onFirstRowKey(FocusNode node, KeyEvent event) {
    if (!_isUp(event)) return KeyEventResult.ignored;
    final target = _hasRanges ? _rangeNode(_range) : _sourceNode;
    if (target.parent == null) return KeyEventResult.ignored;
    target.requestFocus();
    return KeyEventResult.handled;
  }

  // ───────────────────────── 界面 ─────────────────────────

  DetailInfo _info() {
    final vod = widget.vod;
    String? clean(String? s) {
      final v = s?.replaceAll(RegExp(r'\s+'), ' ').trim();
      return v == null || v.isEmpty || v == '0' ? null : v;
    }

    final series = _isSeries;
    final count = _line < _groups.length ? _groups[_line].length : 0;
    final remarks = clean(vod.vodRemarks);
    final score = _hasScore(vod.vodDoubanScore)
        ? vod.vodDoubanScore
        : _hasScore(vod.vodScore)
        ? vod.vodScore
        : null;
    final names = vod.sourceNames;
    final lineName = _line < names.length ? names[_line] : '';
    final quality = RegExp(
      r'(4K|1080P|720P|480P)$',
    ).firstMatch(lineName)?.group(1);
    return DetailInfo(
      title: vod.vodName,
      kind: clean(vod.mediaType) ?? (series ? '剧集' : '电影'),
      series: series,
      region: clean(vod.vodArea),
      score: score,
      year: clean(vod.vodYear),
      genre: clean(vod.vodClass)?.replaceAll(RegExp(r'\s*[,，/]\s*'), ' / '),
      extra: remarks ?? (series && count > 1 ? '全 $count 集' : null),
      pill: quality,
      description: clean(vod.vodContent),
      director: clean(vod.vodDirector),
      actor: clean(vod.vodActor),
    );
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final vod = widget.vod;
    final similar = ref
        .watch(
          similarTitlesProvider((
            siteKey: widget.site.key,
            videoId: vod.vodId.toString(),
            typeName: vod.mediaType,
          )),
        )
        .valueOrNull;
    final showSimilar =
        similar != null &&
        similar.isNotEmpty &&
        (compact || context.design.size.height >= 980);
    _similarCount = showSimilar ? math.min(similar.length, 6) : 0;

    final info = DetailInfoColumn(info: _info(), compact: compact);
    final panel = _panel(compact: compact);
    final similarRow = showSimilar
        ? _similarRow(similar.take(6).toList(), compact: compact)
        : null;

    Widget body;
    if (compact) {
      body = SingleChildScrollView(
        // 手机上从状态栏下面开始，不压住挖孔
        padding: EdgeInsets.fromLTRB(
          48,
          math.max(60, context.sbStatusBar + 24),
          48,
          80,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            info,
            const SizedBox(height: 36),
            Glass(
              radius: 40,
              dark: true,
              padding: const EdgeInsets.fromLTRB(28, 32, 28, 28),
              child: panel,
            ),
            if (similarRow != null) ...[const SizedBox(height: 44), similarRow],
          ],
        ),
      );
    } else {
      final size = context.design.size;
      final infoWidth = math.min(900.0, size.width - 96 - 640 - 120 - 40);
      body = Stack(
        children: [
          // 带 key：相似内容异步出现时，不能让面板的 element 被挪去给相似内容用
          Positioned(
            key: const ValueKey('detail-info'),
            left: 120,
            top: size.height >= 980 ? 168 : 96,
            width: infoWidth,
            child: info,
          ),
          if (similarRow != null)
            Positioned(
              key: const ValueKey('detail-similar'),
              left: 0,
              bottom: 64,
              width: size.width - 96 - 640 - 4,
              child: similarRow,
            ),
          Positioned(
            key: const ValueKey('detail-panel'),
            right: 96,
            top: 60,
            bottom: 60,
            width: 640,
            child: _EnterFromRight(
              child: Glass(radius: 48, dark: true, child: panel),
            ),
          ),
        ],
      );
    }
    return Focus(
      focusNode: _pageNode,
      canRequestFocus: false,
      skipTraversal: true,
      child: body,
    );
  }

  /// 右侧面板（手机上是信息下面的一块）：播放 / 收藏、片源、选集
  Widget _panel({required bool compact}) {
    final groups = _groups;
    final line = _line < groups.length ? _line : 0;
    final episodes = groups.isEmpty ? const <Episode>[] : groups[line];
    final t = _target();
    final h = _savedHistory();
    final playName = t == null ? null : groups[t.group][t.episode].name;
    final hasResume = (_resumePositionMs ?? 0) > 0 && t != null;
    final sub = _hasHistory && t != null && playName != null
        ? [
            if (_isSeries) _short(playName),
            _progressNote(playName, t.positionMs, h),
          ].whereType<String>().join('  ')
        : null;
    final playable = episodes.where(_playable).length;
    final ranges = (episodes.length / kEpisodeRange).ceil();
    final range = math.min(_range, math.max(0, ranges - 1));

    final play = SbButton(
      focusNode: _playNode,
      // 手机上没有遥控器：不预先点亮（也不会因此把页面滚到播放按钮）
      autofocus: !context.design.mobile,
      primary: true,
      expand: true,
      over: GlassOver.content,
      ensureVisible: compact,
      icon: Icons.play_arrow_rounded,
      label: t == null ? '暂无可播放的剧集' : (_hasHistory ? '继续观看' : '播放'),
      sub: sub == null || sub.isEmpty ? null : sub,
      onPressed: _play,
    );
    final buttons = Row(
      children: [
        if (hasResume) ...[
          Expanded(
            child: SbButton(
              debugLabel: 'detail-restart',
              expand: true,
              over: GlassOver.content,
              ensureVisible: compact,
              icon: Icons.replay_rounded,
              label: '从头播放',
              onPressed: () => _play(restart: true),
            ),
          ),
          const SizedBox(width: 16),
        ],
        Expanded(
          child: DetailFavButton(
            debugLabel: 'detail-favorite',
            favorited: _fav,
            ensureVisible: compact,
            onPressed: _toggleFavorite,
          ),
        ),
      ],
    );

    final slot = widget.sources;
    final lineSuffix = groups.length > 1 ? ' · ${_lineName(line)}' : '';
    final ownStatus = [
      playable == 0
          ? '暂无可播放的剧集'
          : groups.length > 1
          ? '${groups.length} 条线路'
          : '可以播放',
      ?slot?.note,
    ].join(' · ');
    final sourceRow = DetailSourceRow(
      focusNode: _sourceNode,
      value: '${widget.site.name}$lineSuffix',
      status: slot?.status ?? ownStatus,
      tone: slot?.status != null
          ? slot!.tone
          : (playable == 0 ? SbDotTone.bad : SbDotTone.ok),
      pulse: slot?.status != null && slot!.pulse,
      chevron: slot != null || groups.length > 1,
      ensureVisible: compact,
      onPressed: _openSources,
      onKeyEvent: _onSourceKey,
    );

    final seg = ranges > 1
        ? Padding(
            padding: const EdgeInsets.only(bottom: 14),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SbSegmented<int>(
                options: List.generate(ranges, (i) => i),
                selected: range,
                height: 58,
                fontSize: 22,
                over: GlassOver.content,
                // 段数多或字号放大时放不下，横向滚动（焦点移动时自动滚到可见）
                scrollable: true,
                debugLabelPrefix: 'detail-range-',
                labelOf: (i) =>
                    '${i * kEpisodeRange + 1}–${math.min(episodes.length, (i + 1) * kEpisodeRange)}',
                onSelected: _switchRange,
                focusNodeOf: _rangeNode,
                onKeyEvent: (_, node, event) =>
                    _isDown(event) ? _enterEpisodes() : KeyEventResult.ignored,
              ),
            ),
          )
        : null;

    final start = range * kEpisodeRange;
    final pageCount = math.max(
      0,
      math.min(kEpisodeRange, episodes.length - start),
    );
    final cur = _currentIn(line);
    Widget row(int k) {
      final i = start + k;
      final ep = episodes[i];
      final isCur = cur == i;
      final ok = _playable(ep);
      return DetailEpisodeRow(
        focusNode: _rowNodes[k]..debugLabel = 'episode-$line-$i',
        onFocusChange: (f) {
          if (f) _epMemory = k;
        },
        onKeyEvent: k == 0 ? _onFirstRowKey : null,
        number: i + 1,
        name: ep.name.trim().isEmpty ? '第 ${i + 1} 集' : ep.name,
        current: isCur,
        progress: isCur
            ? _progressOf(ep.name, _resumePositionMs ?? 0, h)
            : (cur != null && i < cur ? 1.0 : null),
        trailing: !ok
            ? '不可播放'
            : isCur
            ? _progressNote(ep.name, _resumePositionMs ?? 0, h)
            : null,
        disabled: !ok,
        reveal: !compact,
        onPressed: () => _playEpisode(line, i),
        onPlay: () => _playEpisode(line, i),
        onLongPress: () => _openEpisodeMenu(line, i),
      );
    }

    final Widget list;
    if (episodes.isEmpty || playable == 0) {
      list = Padding(
        padding: const EdgeInsets.fromLTRB(8, 16, 8, 24),
        child: _PanelNotice(
          title: '这个片源暂时没有可播放的剧集',
          text: slot != null || groups.length > 1
              ? '可能已经下架或线路失效，可以按上面的「片源」换一个试试。'
              : '可能已经下架或线路失效，可以返回后换个片源或去搜索看看。',
        ),
      );
    } else if (compact) {
      list = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var k = 0; k < pageCount; k++) ...[
            if (k > 0) const SizedBox(height: 6),
            row(k),
          ],
        ],
      );
    } else {
      Widget scroller = ListView.builder(
        controller: _epScroll,
        padding: const EdgeInsets.fromLTRB(36, 8, 36, 120),
        itemExtent: kEpisodeExtent,
        // 一段最多 30 集，全部建出来：方向键在列表里连续走不会断
        scrollCacheExtent: const ScrollCacheExtent.pixels(
          kEpisodeExtent * kEpisodeRange,
        ),
        clipBehavior: Clip.hardEdge,
        itemCount: pageCount,
        itemBuilder: (context, k) =>
            Padding(padding: const EdgeInsets.only(bottom: 6), child: row(k)),
      );
      if (context.sbFx != FxTier.lite) {
        scroller = ShaderMask(
          blendMode: BlendMode.dstIn,
          shaderCallback: (r) => LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: const [Colors.white, Colors.white, Color(0x00FFFFFF)],
            stops: [0, r.height <= 90 ? 0 : (r.height - 90) / r.height, 1],
          ).createShader(r),
          child: scroller,
        );
      }
      list = scroller;
    }
    final animatedList = AnimatedBuilder(
      animation: _epFade,
      // 结构保持不变（动画结束后换掉外层会让列表重建、滚动位置丢失）
      builder: (context, child) {
        final v = SbMotion.expoOut.transform(_epFade.value);
        return Opacity(
          opacity: v,
          child: Transform.translate(
            offset: Offset(0, 20 * (1 - v)),
            child: child,
          ),
        );
      },
      child: list,
    );

    final header = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        play,
        const SizedBox(height: 16),
        buttons,
        const SizedBox(height: 26),
        sourceRow,
        const SizedBox(height: 34),
        DetailSectionTitle(
          title: _isSeries ? '选集' : '视频',
          note: episodes.isEmpty
              ? null
              : _isSeries
              ? '共 ${episodes.length} 集'
              : '${episodes.length} 个',
        ),
        const SizedBox(height: 16),
        ?seg,
      ],
    );

    final Widget content = compact
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [header, animatedList],
          )
        : Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(36, 40, 36, 0),
                child: header,
              ),
              Expanded(child: animatedList),
            ],
          );
    return SbFocusRegion(
      name: 'detail-panel',
      child: Focus(
        focusNode: _panelNode,
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onPanelKey,
        child: content,
      ),
    );
  }

  /// 左下的相似内容（`.d-similar`）：海报 150×225
  Widget _similarRow(List<VideoItem> items, {required bool compact}) {
    final cards = <Widget>[];
    for (var i = 0; i < items.length; i++) {
      final v = items[i];
      if (i > 0) cards.add(const SizedBox(width: 26));
      cards.add(
        Builder(
          builder: (ctx) => SbPosterCard.poster(
            focusNode: _similarNodes[i],
            title: v.title,
            imageUrl: v.cover,
            year: v.year,
            subtitle: [
              v.mediaType ?? v.category,
              v.year,
            ].whereType<String>().where((s) => s.trim().isNotEmpty).join('  '),
            width: 150,
            height: 225,
            titleSize: 22,
            ensureVisible: compact,
            onFocusChange: (f) {
              if (f) _lastSimilar = i;
            },
            onPressed: () => openTitle(context, ref, v),
            onPlay: () => playTitle(context, ref, v),
            onMenu: () => showTitleMenu(context, ref, v, from: ctx),
          ),
        ),
      );
    }
    return SbFocusRegion(
      name: 'detail-similar',
      child: Focus(
        focusNode: _similarKeysNode,
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: compact ? null : _onSimilarKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: EdgeInsets.only(left: compact ? 0 : 120, bottom: 20),
              child: Text(
                '相似内容',
                style: SbText.label.copyWith(color: SbColors.text2),
              ),
            ),
            SizedBox(
              height: 225,
              child: compact
                  ? ListView(
                      scrollDirection: Axis.horizontal,
                      clipBehavior: Clip.none,
                      children: cards,
                    )
                  : Padding(
                      padding: const EdgeInsets.only(left: 120),
                      child: Row(children: cards),
                    ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 面板进入时从右侧滑入（`gsap.from(.d-panel, { x: 120, opacity: 0 })`）
class _EnterFromRight extends StatelessWidget {
  const _EnterFromRight({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: context.sbDur(const Duration(milliseconds: 500)),
      curve: const Interval(.2, 1, curve: SbMotion.expoOut),
      // 结构保持不变：动画结束后换掉外层会让整个面板重建
      builder: (context, v, child) => Opacity(
        opacity: v.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(120 * (1 - v), 0),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// 面板里的提示（片源下架、没有可播放的剧集）
class _PanelNotice extends StatelessWidget {
  const _PanelNotice({required this.title, required this.text});
  final String title;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(26),
      decoration: BoxDecoration(
        color: SbColors.faint,
        borderRadius: BorderRadius.circular(26),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(top: 2),
            child: Icon(
              Icons.info_outline_rounded,
              size: 30,
              color: SbColors.warn,
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: SbText.label),
                const SizedBox(height: 8),
                Text(text, style: SbText.sub.copyWith(height: 1.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 按钮副标题太长时截断（按钮里的副标题不会自己省略）
String _short(String s, [int max = 14]) =>
    s.characters.length <= max ? s : '${s.characters.take(max - 1)}…';

/// 评分是否有效（非空、非 0、非 0.0）
bool _hasScore(String? score) {
  if (score == null || score.isEmpty) return false;
  final v = double.tryParse(score);
  return v != null && v > 0;
}

/// 毫秒 → "h:mm:ss" 或 "m:ss"
String _formatHms(int ms) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600;
  final m = (s % 3600) ~/ 60;
  final sec = s % 60;
  String two(int n) => n.toString().padLeft(2, '0');
  if (h > 0) return '$h:${two(m)}:${two(sec)}';
  return '$m:${two(sec)}';
}
