import 'dart:async';
import 'dart:io' show InternetAddress;
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/source_error_message.dart';
import '../../data/magnet/magnet_query.dart';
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
import '../../data/magnet/magnet_providers.dart';
import '../magnet/magnet_detail_rows.dart';
import '../magnet/magnet_player_screen.dart';
import '../shared/title_actions.dart';
import '../shared/title_page.dart';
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

/// 详情页（v3 液态玻璃），和私人服务器的详情页同一套骨架（`TitlePageBody`）：
/// 整页竖向滚动，第一屏是主推区（左下角类型、片名、元信息、简介、导演主演，
/// 播放 / 从头播放 / 收藏 / 片源），往下是选集（分段 + 选集卡片）、相似内容。
/// 舞台背景就是这部片子（进入时立即切换），主推区透出它。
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

/// 详情页从上到下的几行
enum _Row { hero, ranges, episodes, magnetChoice, magnet, similar }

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
  final _playNode = FocusNode(debugLabel: 'detail-play');
  final _ownSourceNode = FocusNode(debugLabel: 'detail-source-switch');

  /// 从上到下的几行：上下键在行之间走，回到一行时落在上次停留的位置
  final _rows = TitleRows<_Row>(labelPrefix: 'detail-row-');

  /// 磁力分区（只在电脑上、填了索引服务器时有）
  final _magnet = MagnetRowsController();

  /// 选集卡片的焦点（见 [_episodeNode]）
  final _episodeNodes = <String, FocusNode>{};

  /// 选集分段控件每一项的焦点（从上 / 下进入时落在已选的那一段上）
  final _rangeNodes = <int, FocusNode>{};

  /// 选集轨道的滚动（每一段一个：换段时直接停在要看的那一集，不先显示
  /// 开头再跳过去）
  ScrollController? _epScroll;
  Object? _epScrollFor;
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
    _magnet.addListener(_onMagnet);
    _load();
  }

  void _onMagnet() {
    if (mounted) setState(() {});
  }

  /// 磁力分区里点了一集：安装包里有引擎才进播放器
  void _playMagnet(MagnetPlayRequest request) {
    if (MagnetPlayerScreen.showing) return;
    if (!ref.read(magnetEngineAvailableProvider)) {
      SbToast.show(
        kDebugMode
            ? '没有找到 rqbit：先在 client/ 下运行 tool/fetch_rqbit.sh，再重新构建'
            : '这个安装包缺少磁力播放组件，请重新下载安装最新版本',
        icon: Icons.info_outline_rounded,
        tone: SbTone.warn,
      );
      return;
    }
    unawaited(context.push('/magnet-player', extra: request));
  }

  @override
  void didUpdateWidget(covariant _DetailContent old) {
    super.didUpdateWidget(old);
    if (old.site.key != widget.site.key || old.vod.vodId != widget.vod.vodId) {
      // 聚合详情页换了站点：同一个页面，换成新站点的剧集
      _warmed = false;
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
    _playNode.dispose();
    _ownSourceNode.dispose();
    _rows.dispose();
    for (final n in [..._episodeNodes.values, ..._rangeNodes.values]) {
      n.dispose();
    }
    _epScroll?.dispose();
    _epFade.dispose();
    _magnet
      ..removeListener(_onMagnet)
      ..dispose();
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
    _rows.forget(_Row.episodes);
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
    // 从某一集进的播放器：回来后焦点跟着落到正在看的那一集
    final fromEpisode = _episodeFocused;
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
    // 从上面按下键落在新的那一集上，不是进播放器前的那一集
    _rows.forget(_Row.episodes);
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
      if (!mounted || !(fromEpisode || _episodeFocused)) return;
      final now = _currentIn(_line);
      if (now == null) return;
      final node = _episodeNode(_line, now);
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
    setState(() => _range = range);
    _rows.forget(_Row.episodes);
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
    });
    _rows.forget(_Row.episodes);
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

  FocusNode _rangeNode(int i) => _rangeNodes.putIfAbsent(
    i,
    () => FocusNode(debugLabel: 'detail-range-$i'),
  );

  /// 第 [episode] 集的焦点：按站点、线路、集分开，换分段、换线路、换站点时
  /// 不会两张卡片共用一个
  FocusNode _episodeNode(int line, int episode) => _episodeNodes.putIfAbsent(
    '${widget.site.key}:${widget.vod.vodId}/$line/$episode',
    () => FocusNode(debugLabel: 'episode-$line-$episode'),
  );

  bool get _episodeFocused =>
      _episodeNodes.values.any((n) => n.hasPrimaryFocus);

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

  // ───────────────────────── 界面 ─────────────────────────

  double get _pad => context.design.compact ? 48.0 : SbSize.gutter;

  /// 选集轨道停在第 [index] 张时的位置（它前面留一张）
  double _episodeOffset(int index, int count) {
    const step = DetailEpisodeCard.width + DetailEpisodeCard.gap;
    final content = _pad * 2 + count * step - DetailEpisodeCard.gap;
    final end = math.max(0.0, content - context.design.size.width);
    return (math.max(0, index - 1) * step).clamp(0.0, end);
  }

  /// [key] 这一段的选集轨道，第一次显示时就停在正在看的那一集。换段时旧的
  /// 轨道这一帧还在用旧的控制器，下一帧再释放。
  ScrollController _episodeController(
    Object key, {
    required int index,
    required int count,
  }) {
    final current = _epScroll;
    if (current != null && _epScrollFor == key) return current;
    if (current != null) sbAfterFrame((_) => current.dispose());
    _epScrollFor = key;
    return _epScroll = ScrollController(
      initialScrollOffset: _episodeOffset(index, count),
    );
  }

  /// 选集轨道滚到正在看的那一集（不在这一段时回到开头）
  void _scrollToCurrent() {
    final c = _epScroll;
    if (c == null || !c.hasClients || c.positions.length != 1) return;
    final target = _episodeOffset(_currentInPage() ?? 0, _pageCount);
    c.jumpTo(target.clamp(0.0, c.position.maxScrollExtent));
  }

  static String? _clean(String? s) {
    final v = s?.replaceAll(RegExp(r'\s+'), ' ').trim();
    return v == null || v.isEmpty || v == '0' ? null : v;
  }

  /// 「伍镇焯,王裕仁」→「伍镇焯 / 王裕仁」，最多 [max] 个
  static String _names(String? s, int max) => (s ?? '')
      .split(RegExp(r'\s*[,，/、|]\s*'))
      .map((n) => n.trim())
      .where((n) => n.isNotEmpty)
      .take(max)
      .join(' / ');

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final pad = _pad;
    final vod = widget.vod;
    final similar =
        ref
            .watch(
              similarTitlesProvider((
                siteKey: widget.site.key,
                videoId: vod.vodId.toString(),
                typeName: vod.mediaType,
              )),
            )
            .valueOrNull ??
        const <VideoItem>[];
    final groups = _groups;
    final line = _line < groups.length ? _line : 0;
    final episodes = groups.isEmpty ? const <Episode>[] : groups[line];
    final playable = episodes.where(_playable).length;

    _rows.begin();
    final hero = _rows.row(
      _Row.hero,
      TitleHero(
        pad: pad,
        back: TitleBackChip(
          debugLabel: 'detail-back',
          onPressed: () => Navigator.maybePop(context),
        ),
        child: _heroText(compact: compact, line: line, playable: playable),
      ),
    );
    final sections = <Widget>[
      if (playable == 0)
        _notice(pad)
      else if (episodes.length > 1)
        ..._episodeRows(pad: pad, line: line, episodes: episodes),
      ...buildMagnetRows(
        context: context,
        ref: ref,
        rows: _rows,
        choiceRow: _Row.magnetChoice,
        episodesRow: _Row.magnet,
        controller: _magnet,
        query: () => MagnetLookupQuery.fromWork(
          vod.vodName,
          widget.crossSite.originWork,
        ),
        displayTitle: vod.vodName,
        pad: pad,
        onPlay: _playMagnet,
      ),
      ?_similarRow(pad, similar),
    ];
    return Focus(
      focusNode: _pageNode,
      canRequestFocus: false,
      skipTraversal: true,
      child: TitlePageBody(rows: _rows, hero: hero, sections: sections),
    );
  }

  /// 主推区：类型、片名、评分 / 年份 / 类型 / 集数、画质、简介、导演主演，
  /// 播放 / 从头播放 / 收藏 / 片源
  Widget _heroText({
    required bool compact,
    required int line,
    required int playable,
  }) {
    final vod = widget.vod;
    final groups = _groups;
    final series = _isSeries;
    final count = line < groups.length ? groups[line].length : 0;
    final score = _hasScore(vod.vodDoubanScore)
        ? vod.vodDoubanScore
        : _hasScore(vod.vodScore)
        ? vod.vodScore
        : null;
    final names = vod.sourceNames;
    final quality = RegExp(
      r'(4K|1080P|720P|480P)$',
    ).firstMatch(line < names.length ? names[line] : '')?.group(1);

    final t = _target();
    final h = _savedHistory();
    final playName = t == null ? null : groups[t.group][t.episode].name;
    final sub = _hasHistory && t != null && playName != null
        ? [
            if (series) _short(playName),
            _progressNote(playName, t.positionMs, h),
          ].whereType<String>().join('  ')
        : null;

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

    return TitleHeroText(
      kicker: [
        _clean(vod.mediaType) ?? (series ? '剧集' : '电影'),
        ?_clean(vod.vodArea),
      ].join('   '),
      heading: TitleHeroText.title(vod.vodName, compact: compact),
      scores: [
        if (score != null) TitleScore(icon: Icons.star_rounded, text: score),
      ],
      facts: [
        ?_clean(vod.vodYear),
        ?_clean(vod.vodClass)?.replaceAll(RegExp(r'\s*[,，/]\s*'), ' / '),
        ?(_clean(vod.vodRemarks) ??
            (series && count > 1 ? '全 $count 集' : null)),
      ],
      pills: [?quality],
      overview: _clean(vod.vodContent),
      directors: _names(_clean(vod.vodDirector), 2),
      actors: _names(_clean(vod.vodActor), 4),
      actions: TitleActions(
        children: [
          // 宽度跟着内容（「继续观看 第36集 剩 24 分钟」不截断）
          ConstrainedBox(
            constraints: BoxConstraints(minWidth: compact ? 300 : 360),
            child: SbButton(
              focusNode: _playNode,
              // 手机上没有遥控器：不预先点亮
              autofocus: !context.design.mobile,
              primary: true,
              ensureVisible: false,
              icon: Icons.play_arrow_rounded,
              label: t == null ? '暂无可播放的剧集' : (_hasHistory ? '继续观看' : '播放'),
              sub: sub == null || sub.isEmpty ? null : sub,
              onPressed: _play,
            ),
          ),
          if ((_resumePositionMs ?? 0) > 0 && t != null)
            SbButton(
              debugLabel: 'detail-restart',
              ensureVisible: false,
              icon: Icons.replay_rounded,
              label: '从头播放',
              onPressed: () => _play(restart: true),
            ),
          DetailFavButton(
            debugLabel: 'detail-favorite',
            over: GlassOver.backdrop,
            favorited: _fav,
            onPressed: _toggleFavorite,
          ),
          // 四个按钮放不下时片源按钮缩短（站点名、说明省略）
          Flexible(
            child: DetailSourceButton(
              focusNode: _sourceNode,
              value: '${widget.site.name}$lineSuffix',
              status: slot?.status ?? ownStatus,
              tone: slot?.status != null
                  ? slot!.tone
                  : (playable == 0 ? SbDotTone.bad : SbDotTone.ok),
              pulse: slot?.status != null && slot!.pulse,
              chevron: slot != null || groups.length > 1,
              onPressed: _openSources,
            ),
          ),
        ],
      ),
    );
  }

  /// 选集：集数超过一段时上面是分段（1–30、31–60…），下面是这一段的选集卡片
  List<Widget> _episodeRows({
    required double pad,
    required int line,
    required List<Episode> episodes,
  }) {
    final h = _savedHistory();
    final ranges = (episodes.length / kEpisodeRange).ceil();
    final range = math.min(_range, math.max(0, ranges - 1));
    final start = range * kEpisodeRange;
    final count = math.min(kEpisodeRange, episodes.length - start);
    final cur = _currentIn(line);
    final inPage = cur != null && _rangeOf(cur) == range ? cur - start : null;
    final listKey = ('${widget.site.key}:${widget.vod.vodId}', line, range);

    Widget card(int k) {
      final i = start + k;
      final ep = episodes[i];
      final isCur = cur == i;
      final ok = _playable(ep);
      final position = _resumePositionMs ?? 0;
      return DetailEpisodeCard(
        focusNode: _episodeNode(line, i),
        name: ep.name.trim().isEmpty ? '第 ${i + 1} 集' : ep.name,
        current: isCur,
        progress: isCur
            ? _progressOf(ep.name, position, h)
            : (cur != null && i < cur ? 1.0 : null),
        note: !ok
            ? '不可播放'
            : isCur
            ? ['正在看', ?_progressNote(ep.name, position, h)].join(' · ')
            : null,
        disabled: !ok,
        onPressed: () => _playEpisode(line, i),
        onLongPress: () => _openEpisodeMenu(line, i),
      );
    }

    final track = AnimatedBuilder(
      animation: _epFade,
      // 结构保持不变（动画结束后换掉外层会让轨道重建、滚动位置丢失）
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
      child: TitleTrack(
        key: ValueKey(('detail-episodes', listKey)),
        controller: _episodeController(
          listKey,
          index: inPage ?? 0,
          count: count,
        ),
        pad: pad,
        height: DetailEpisodeCard.height,
        gap: DetailEpisodeCard.gap,
        itemExtent: DetailEpisodeCard.width,
        itemCount: count,
        itemBuilder: (_, k) => card(k),
      ),
    );

    // 进入选集时落在正在看的那一集上（不在这一段时是这一段的第一集）
    FocusNode? current() =>
        count <= 0 ? null : _episodeNode(line, start + (inPage ?? 0));
    final title = TitleSectionTitle(
      pad: pad,
      title: '选集',
      note: '共 ${episodes.length} 集',
    );
    if (ranges <= 1) {
      return [
        const SizedBox(height: TitlePageBody.gap),
        _rows.row(
          _Row.episodes,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [title, const SizedBox(height: 26), track],
          ),
          entry: current,
        ),
      ];
    }
    return [
      const SizedBox(height: TitlePageBody.gap),
      _rows.row(
        _Row.ranges,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            title,
            const SizedBox(height: 18),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: pad),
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
                ),
              ),
            ),
          ],
        ),
        // 从上下进来时落在已选的那一段（否则停留 0.4 秒就翻页了）
        entry: () => _rangeNode(range),
        remember: false,
      ),
      const SizedBox(height: 30),
      _rows.row(_Row.episodes, track, entry: current),
    ];
  }

  /// 片源下架：没有可播放的剧集
  Widget _notice(double pad) {
    final slot = widget.sources;
    return Padding(
      padding: EdgeInsets.fromLTRB(pad, TitlePageBody.gap, pad, 0),
      child: Align(
        alignment: Alignment.centerLeft,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 900),
          child: _PanelNotice(
            title: '这个片源暂时没有可播放的剧集',
            text: slot != null || _groups.length > 1
                ? '可能已经下架或线路失效，可以按上面的「片源」换一个试试。'
                : '可能已经下架或线路失效，可以返回后换个片源或去搜索看看。',
          ),
        ),
      ),
    );
  }

  Widget? _similarRow(double pad, List<VideoItem> items) {
    if (items.isEmpty) return null;
    return _rows.section(
      _Row.similar,
      pad: pad,
      title: '相似内容',
      note: '共 ${items.length} 部',
      child: TitleTrack(
        pad: pad,
        height: SbSize.gridPosterH,
        itemCount: items.length,
        itemBuilder: (context, i) {
          final v = items[i];
          return Builder(
            builder: (ctx) => SbPosterCard.poster(
              title: v.title,
              imageUrl: v.cover,
              year: v.year,
              subtitle: [v.mediaType ?? v.category, v.year]
                  .whereType<String>()
                  .where((s) => s.trim().isNotEmpty)
                  .join('  '),
              width: SbSize.gridPosterW,
              height: SbSize.gridPosterH,
              debugLabel: 'detail-similar-$i',
              onPressed: () => openTitle(context, ref, v),
              onPlay: () => playTitle(context, ref, v),
              onMenu: () => showTitleMenu(context, ref, v, from: ctx),
            ),
          );
        },
      ),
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
