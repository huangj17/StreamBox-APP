part of 'private_section.dart';

// ═══════════════ 电影 / 剧集详情页 ═══════════════

typedef _ItemKey = ({PrivateConnection connection, String id});

/// 详情页要的完整信息（演职人员、剧照、文件和流）；WebDAV 没有，为 null
final _fullDetails = FutureProvider.autoDispose
    .family<PrivateDetail?, _ItemKey>(
      (ref, k) => privateFullDetails(
        ref.watch(privateAdapterProvider(k.connection)),
        k.id,
      ),
    );

/// 服务器推荐的相似内容
final _similar = FutureProvider.autoDispose.family<List<PrivateItem>, _ItemKey>(
  (ref, k) =>
      privateSimilar(ref.watch(privateAdapterProvider(k.connection)), k.id),
);

/// 详情页从上到下的几行。遥控器上下键在行之间走，回到一行时落在上次停留的
/// 位置（没去过时落在默认的那一项：正在看的那一集、选中的季）。
enum _Row { hero, seasons, episodes, people, stills, similar, media }

/// 主推区下面内容的底色：舞台背景还透出一点
const _sheet = Color(0xEB030509);

/// 主推区和下面内容区交界处的颜色（不透明：两边的背景不一样，半透明会
/// 看出接缝）
const _seam = Color(0xFF030509);

/// 主推区文字的阴影：背景图上亮的地方字也看得清
const _lift = [Shadow(color: Color(0xA6000000), blurRadius: 16)];

/// 卡片里的文字：行高固定为 字号 × [height]。中文用的回退字体行高比西文
/// 大，不固定的话按西文算好的卡片高度会溢出。
Text _cardText(
  String text,
  TextStyle style, {
  double height = 1.3,
  int maxLines = 1,
  TextAlign? textAlign,
}) => Text(
  text,
  maxLines: maxLines,
  overflow: TextOverflow.ellipsis,
  textAlign: textAlign,
  style: style.copyWith(height: height),
  strutStyle: StrutStyle(
    fontSize: style.fontSize,
    height: height,
    forceStrutHeight: true,
  ),
);

/// 电影、剧集（或单独打开的一季）、单集、视频文件的详情页，整页竖向滚动：
///
/// - 第一屏是主推区：舞台背景是这部片子的背景图，左下角片名图（没有时用片名）、
///   评分 / 日期 / 类型 / 片长、文件规格、简介、导演主演、播放和收藏
/// - 往下是选集（季 + 分集剧照卡片，只有剧集和季有）、演职人员、剧照、相似内容、
///   媒体信息；单集多一个「查看剧集」，WebDAV 文件只有主推区
///
/// 所有图片只用这个连接自己的凭据取，不拿片名查第三方。
class _TitlePage extends ConsumerStatefulWidget {
  const _TitlePage({
    super.key,
    required this.section,
    required this.item,
    required this.active,
    required this.up,
  });
  final PrivateSection section;
  final PrivateItem item;
  final bool active;
  final VoidCallback up;

  @override
  ConsumerState<_TitlePage> createState() => _TitlePageState();
}

class _TitlePageState extends ConsumerState<_TitlePage> {
  final _scroll = ScrollController();

  /// 分集轨道的滚动（每一季一个：换季时直接定位到要看的那一集，不先显示
  /// 开头再跳过去）
  ScrollController? _episodeScroll;
  String? _episodeScrollFor;
  final _playNode = FocusNode(debugLabel: 'private-detail-play');
  final _favNode = FocusNode(debugLabel: 'private-detail-favorite');
  final _seriesNode = FocusNode(debugLabel: 'private-detail-series');
  final _groups = {
    for (final r in _Row.values)
      r: FocusNode(
        debugLabel: 'private-row-${r.name}',
        canRequestFocus: false,
        skipTraversal: true,
      ),
  };
  final _seasonNodes = <String, FocusNode>{};
  final _episodeNodes = <String, FocusNode>{};

  /// 本次构建里出现的行（从上到下），以及进入每一行时默认落在哪
  final _order = <_Row>[];
  final _entries = <_Row, FocusNode? Function()>{};

  /// 每一行上次停留的位置
  final _memory = <_Row, FocusNode>{};

  /// 用户选的季（null：正在看的那一季，否则第一季）
  String? _seasonId;

  /// 上一次显示出来的分集。换到还没加载好的季时先留着（调暗、不能选），
  /// 加载好再换，页面不跳。
  ({String key, List<PrivateItem> episodes})? _lastEpisodes;

  /// 分集轨道显示的是上一季的（新的一季还在加载）
  bool _episodesStale = false;

  /// 播放按钮那一集的文件信息：换成另一集、还在加载时先留着上一集的
  PrivateDetail? _lastFile;
  (String, Uri?)? _backdropFor;
  bool _wasActive = false;

  PrivateConnection get _c => widget.section.connection;
  bool get _series =>
      widget.item.kind == MediaKind.series ||
      widget.item.kind == MediaKind.season;
  _ItemKey get _key => (connection: _c, id: widget.item.id);

  @override
  void initState() {
    super.initState();
    // 刚按确认打开的新一层，旧焦点已经被排除：落在播放按钮上
    sbAfterFrame((_) {
      if (mounted && widget.active && _routeVisible(context)) {
        _playNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    _episodeScroll?.dispose();
    _playNode.dispose();
    _favNode.dispose();
    _seriesNode.dispose();
    for (final n in [
      ..._groups.values,
      ..._seasonNodes.values,
      ..._episodeNodes.values,
    ]) {
      n.dispose();
    }
    super.dispose();
  }

  // ───────────────────────── 数据 ─────────────────────────

  /// 播放按钮所在的季：服务器续看清单里这部剧正在看的那一季，否则第一季
  /// （特别篇第 0 季不当默认）。和用户正在翻看的季无关。
  PrivateItem _playSeason(List<PrivateItem> seasons, PrivateItem info) {
    final watching = privateContinue(ref, _c).items
        .where(
          (i) =>
              i.kind == MediaKind.episode &&
              i.season != null &&
              i.seriesName == (info.seriesName ?? info.title),
        )
        .firstOrNull;
    if (watching != null) {
      final s = seasons.where((s) => s.episode == watching.season).firstOrNull;
      if (s != null) return s;
    }
    return seasons.where((s) => (s.episode ?? 1) > 0).firstOrNull ??
        seasons.first;
  }

  /// 一季能播放的分集
  AsyncValue<List<PrivateItem>> _episodesOf(String season) => ref
      .watch(_directory((connection: _c, key: season)))
      .whenData(
        (l) => [
          for (final e in l)
            if (e.playable) e,
        ],
      );

  /// 播放按钮播哪一集：看到一半的那集；否则看过的最后一集的下一集；
  /// 都没看过是第一集
  ({int index, bool resume, bool history})? _target(List<PrivateItem> eps) {
    if (eps.isEmpty) return null;
    final partial = eps.lastIndexWhere(
      (e) => e.position > Duration.zero && !e.watched,
    );
    if (partial >= 0) return (index: partial, resume: true, history: true);
    final last = eps.lastIndexWhere((e) => e.watched);
    if (last >= 0) {
      return (
        index: last + 1 < eps.length ? last + 1 : last,
        resume: false,
        history: true,
      );
    }
    return (index: 0, resume: false, history: false);
  }

  /// 「第 2 季 第 3 集」；没有编号用集名
  String _epName(PrivateItem e) {
    final label = privateEpisodeLabel(e);
    return label.isEmpty ? e.title : label;
  }

  // ───────────────────────── 动作 ─────────────────────────

  /// [episodes]：这一季按集号排好的分集。播放器里的选集、上下集、自动播下一集
  /// 都靠它（必须包含正在播的这一集）；电影、视频文件不传。[seasonKey]：这些
  /// 分集所在的季，回来后刷新进度。
  Future<void> _play(
    PrivateItem item, {
    List<PrivateItem> episodes = const [],
    String? seasonKey,
  }) async {
    final origin = FocusManager.instance.primaryFocus;
    await _playFrom(
      context,
      _c,
      item,
      origin,
      episodes: [
        for (final e in episodes)
          if (e.playable) e,
      ],
    );
    if (!mounted) return;
    // 退出播放器时进度还在上报：上报完再刷新进度
    await ref.read(privatePlaybackSyncProvider).settled(_c.id);
    if (!mounted) return;
    if (seasonKey != null) {
      ref.invalidate(_directory((connection: _c, key: seasonKey)));
    }
    ref.invalidate(_fullDetails((connection: _c, id: item.id)));
  }

  void _selectSeason(String id) {
    if (id == _seasonId) return;
    setState(() {
      _seasonId = id;
      _memory.remove(_Row.episodes);
    });
  }

  void _showBackdrop(PrivateItem info) {
    final spec = privateBackdropOf(ref, privateVideo(_c, info));
    if (spec != null) {
      ref.read(stageBackdropProvider.notifier).show(spec, instant: true);
    }
  }

  /// [key] 这一季的分集轨道，第一次显示时就停在第 [index] 集（它前面留
  /// 一张）。换季时旧的轨道这一帧还在用旧的控制器，下一帧再释放。
  ScrollController _episodeController(
    String key, {
    required int index,
    required int count,
    required double pad,
  }) {
    final current = _episodeScroll;
    if (current != null && _episodeScrollFor == key) return current;
    if (current != null) sbAfterFrame((_) => current.dispose());
    const step = SbSize.wideW + SbSize.cardGap;
    final content = pad * 2 + count * step - SbSize.cardGap;
    final end = math.max(0.0, content - context.design.size.width);
    _episodeScrollFor = key;
    return _episodeScroll = ScrollController(
      initialScrollOffset: (math.max(0, index - 1) * step).clamp(0.0, end),
    );
  }

  // ───────────────────────── 按键 ─────────────────────────

  FocusNode _seasonNode(String id) => _seasonNodes.putIfAbsent(
    id,
    () => FocusNode(debugLabel: 'private-season-$id'),
  );

  FocusNode _episodeNode(int index, String id) =>
      _episodeNodes.putIfAbsent(id, FocusNode.new)
        ..debugLabel = 'private-episode-$index';

  FocusNode? _entryOf(_Row row) {
    final group = _groups[row]!;
    bool usable(FocusNode? n) =>
        sbNodeAlive(n) &&
        n!.canRequestFocus &&
        group.traversalDescendants.contains(n);
    final remembered = _memory[row];
    if (usable(remembered)) return remembered;
    final preferred = _entries[row]?.call();
    if (usable(preferred)) return preferred;
    return group.traversalDescendants
        .where((n) => n.canRequestFocus)
        .firstOrNull;
  }

  /// 上下键：在行之间走（行里的左右由默认的方向键处理）。主推区再往上交给
  /// 外壳（进顶部导航）。
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.arrowDown;
    if (!down && key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final at = _order.indexWhere((r) => _groups[r]!.hasFocus);
    if (at < 0) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null) _memory[_order[at]] = focus;
    for (
      var i = at + (down ? 1 : -1);
      i >= 0 && i < _order.length;
      i += down ? 1 : -1
    ) {
      // 分集还在换：等它加载好，不要越过去跳到更下面的行
      if (_order[i] == _Row.episodes && _episodesStale) {
        return KeyEventResult.handled;
      }
      final target = _entryOf(_order[i]);
      if (target != null) {
        target.requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  /// 焦点进入一行：主推区回到顶部，其他行最小滚动到导航下面
  void _reveal(_Row row) {
    if (SbPointerFocus.active || !_scroll.hasClients) return;
    if (row == _Row.hero) {
      if (_scroll.offset <= 0) return;
      if (context.sbReduceMotion) {
        _scroll.jumpTo(0);
      } else {
        _scroll.animateTo(0, duration: SbMotion.page, curve: SbMotion.expoOut);
      }
      return;
    }
    final ctx = _groups[row]!.context;
    if (ctx != null) sbReveal(ctx, padStart: context.sbPageTop, padEnd: 60);
  }

  /// 一行：登记顺序和默认落点，焦点进来时滚动到可见
  Widget _row(_Row row, Widget child, {FocusNode? Function()? entry}) {
    _order.add(row);
    if (entry != null) _entries[row] = entry;
    return KeyedSubtree(
      key: ValueKey(row),
      child: Focus(
        focusNode: _groups[row],
        onFocusChange: (f) {
          if (f) _reveal(row);
        },
        child: child,
      ),
    );
  }

  // ───────────────────────── 界面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final pad = compact ? 48.0 : SbSize.gutter;
    final active = widget.active;
    final scope = SbShellScope.maybeOf(context);
    if (active && scope?.section.path == widget.section.path) {
      scope?.setEntry(_playNode);
    }

    final detail = ref.watch(_fullDetails(_key)).valueOrNull;
    // 没有详情接口（WebDAV）：进度看本机的继续观看
    final local = detail != null
        ? null
        : privateContinue(
            ref,
            _c,
          ).items.where((i) => i.id == widget.item.id).firstOrNull;
    final info = detail?.item ?? local ?? widget.item;
    final backdropKey = (info.id, info.backdrop);
    if (active && (!_wasActive || _backdropFor != backdropKey)) {
      _backdropFor = backdropKey;
      sbAfterFrame((_) {
        if (mounted && widget.active) _showBackdrop(info);
      });
    }
    _wasActive = active;

    // 季：剧集下面的季；单独打开的一季就是它自己。没有季的剧集直接列单集。
    List<PrivateItem>? seasons;
    var loose = const <PrivateItem>[];
    Object? childError;
    if (widget.item.kind == MediaKind.season) {
      seasons = [widget.item];
    } else if (_series) {
      final children = ref.watch(
        _directory((connection: _c, key: widget.item.id)),
      );
      final list = children.valueOrNull;
      if (list != null) {
        seasons = [
          for (final i in list)
            if (i.kind == MediaKind.season) i,
        ];
        loose = [
          for (final i in list)
            if (i.playable) i,
        ];
      } else if (children.hasError && !children.isLoading) {
        childError = children.error;
      }
    }

    // 播放按钮所在的季（正在看的那一季）和正在翻看的季分开：换季只换下面的
    // 分集，播放按钮、文件规格、媒体信息都不动
    final playSeason = seasons == null || seasons.isEmpty
        ? null
        : _playSeason(seasons, info);
    final shownSeason =
        seasons?.where((s) => s.id == _seasonId).firstOrNull ?? playSeason;
    final playKey = playSeason?.id ?? widget.item.id;
    final shownKey = shownSeason?.id ?? widget.item.id;
    AsyncValue<List<PrivateItem>> playEpisodes, shownEpisodes;
    if (!_series) {
      playEpisodes = shownEpisodes = const AsyncValue.data([]);
    } else if (seasons == null) {
      playEpisodes = shownEpisodes = childError != null
          ? AsyncValue.error(childError, StackTrace.empty)
          : const AsyncValue.loading();
    } else if (playSeason == null || shownSeason == null) {
      playEpisodes = shownEpisodes = AsyncValue.data(loose);
    } else {
      playEpisodes = _episodesOf(playKey);
      shownEpisodes = shownKey == playKey
          ? playEpisodes
          : _episodesOf(shownKey);
      // 相邻的季先取好：左右换季时多半已经加载完，不用等
      final at = seasons.indexOf(shownSeason);
      for (final i in [at - 1, at + 1]) {
        if (i >= 0 && i < seasons.length) _episodesOf(seasons[i].id);
      }
    }

    final playEps = _series ? playEpisodes.valueOrNull : null;
    final target = playEps == null ? null : _target(playEps);
    final playItem = !_series
        ? info
        : target == null
        ? null
        : playEps![target.index];

    // 正在翻看的季：还在加载时先显示上一次的分集（调暗、不能选）
    var shownEps = _series ? shownEpisodes.valueOrNull : null;
    var stale = false;
    if (shownEps != null) {
      _lastEpisodes = (key: shownKey, episodes: shownEps);
    } else if (shownEpisodes.isLoading && _lastEpisodes != null) {
      shownEps = _lastEpisodes!.episodes;
      stale = true;
    }
    _episodesStale = stale;
    final listKey = stale ? _lastEpisodes!.key : shownKey;
    final shownTarget = listKey == playKey
        ? target
        : shownEps == null
        ? null
        : _target(shownEps);

    // 文件信息：电影是它自己，剧集是播放按钮要播的那一集（换集时新的还没
    // 加载好，先留着上一集的）
    PrivateDetail? fileDetail = _series ? null : detail;
    if (_series && playItem != null) {
      final file = ref.watch(_fullDetails((connection: _c, id: playItem.id)));
      fileDetail = file.valueOrNull;
      if (fileDetail != null) {
        _lastFile = fileDetail;
      } else if (file.isLoading) {
        fileDetail = _lastFile;
      }
    }
    final sources = fileDetail?.sources ?? const <PrivateMediaSource>[];
    final similar =
        widget.item.kind == MediaKind.movie ||
            widget.item.kind == MediaKind.series
        ? ref.watch(_similar(_key)).valueOrNull ?? const <PrivateItem>[]
        : const <PrivateItem>[];

    // 单集：这一季的分集一起交给播放器（选集、上下集、自动下一集）；还没取到
    // 或者里面没有它时不传
    final seasonId = widget.item.kind == MediaKind.episode
        ? detail?.seasonId
        : null;
    var siblings = const <PrivateItem>[];
    if (seasonId != null) {
      final list = _episodesOf(seasonId).valueOrNull ?? const <PrivateItem>[];
      if (list.any((e) => e.id == info.id)) siblings = list;
    }
    final seriesId = widget.item.kind == MediaKind.episode
        ? detail?.seriesId
        : null;

    _order.clear();
    _entries.clear();
    final hero = _row(
      _Row.hero,
      _hero(
        compact: compact,
        pad: pad,
        info: info,
        detail: detail,
        source: sources.firstOrNull,
        seasonCount: seasons?.length ?? 0,
        actions: _actions(
          compact: compact,
          info: info,
          playItem: playItem,
          target: target,
          loading: _series && playEps == null && !playEpisodes.hasError,
          episodes: _series ? playEps ?? const [] : siblings,
          seasonKey: _series ? playKey : seasonId,
          series: seriesId == null
              ? null
              : PrivateItem(
                  id: seriesId,
                  title: info.seriesName ?? '',
                  kind: MediaKind.series,
                ),
        ),
      ),
    );

    final sections = <Widget>[
      if (_series)
        ..._episodeRows(
          pad: pad,
          seasons: seasons,
          season: shownSeason,
          listKey: listKey,
          episodes: shownEpisodes,
          shown: shownEps,
          stale: stale,
          focusIndex: shownTarget?.index,
          mark: !stale && listKey == playKey && target != null && target.history
              ? (index: target.index, text: target.resume ? '正在看' : '下一集')
              : null,
        ),
      ?_peopleRow(pad, detail?.people ?? const []),
      ?_stillsRow(pad, detail?.stills ?? const []),
      ?_similarRow(pad, similar),
      ?_mediaRow(
        pad,
        sources,
        note: _series && playItem != null
            ? [
                _epName(playItem),
                if (playItem.title != _epName(playItem)) playItem.title,
              ].join(' · ')
            : null,
      ),
    ];

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: SingleChildScrollView(
        controller: _scroll,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            hero,
            DecoratedBox(
              decoration: const BoxDecoration(color: _sheet),
              child: Stack(
                children: [
                  // 从主推区底部的不透明色慢慢过渡到半透明的底色
                  const Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: 240,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [_seam, Color(0x00030509)],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.only(bottom: 140),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: sections,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ───────────────────────── 主推区 ─────────────────────────

  Widget _actions({
    required bool compact,
    required PrivateItem info,
    required PrivateItem? playItem,
    required ({int index, bool resume, bool history})? target,
    required bool loading,
    required List<PrivateItem> episodes,
    required String? seasonKey,
    required PrivateItem? series,
  }) {
    final String label;
    String? sub;
    if (_series) {
      label = playItem == null
          ? (loading ? '正在加载剧集' : '暂无可播放的剧集')
          : (target!.history ? '继续观看' : '播放');
      if (playItem != null) {
        sub = [
          _epName(playItem),
          if (target!.resume) _left(playItem),
        ].whereType<String>().join('  ');
      }
    } else {
      final resume = info.position > Duration.zero && !info.isFinished();
      label = resume ? '继续播放' : '播放';
      sub = resume ? _left(info) : null;
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        // 宽度跟着内容（「继续观看 第 2 季 第 13 集 剩 45 分钟」不截断）
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: compact ? 300 : 360),
          child: SbButton(
            focusNode: _playNode,
            primary: true,
            ensureVisible: false,
            icon: Icons.play_arrow_rounded,
            label: label,
            sub: sub == null || sub.isEmpty ? null : sub,
            onPressed: () {
              if (playItem == null) return;
              _play(playItem, episodes: episodes, seasonKey: seasonKey);
            },
          ),
        ),
        const SizedBox(width: 18),
        DetailFavButton(
          focusNode: _favNode,
          debugLabel: 'private-detail-favorite',
          over: GlassOver.backdrop,
          favorited: privateIsFavorite(ref, _c, widget.item.id),
          onPressed: () => togglePrivateFavorite(ref, _c, widget.item),
        ),
        // 单集：打开整部剧（返回回到这里）
        if (series != null) ...[
          const SizedBox(width: 18),
          SbButton(
            focusNode: _seriesNode,
            ensureVisible: false,
            icon: Icons.video_library_rounded,
            label: '查看剧集',
            onPressed: () => _openFolderFrom(context, series, _seriesNode),
          ),
        ],
      ],
    );
  }

  Widget _hero({
    required bool compact,
    required double pad,
    required PrivateItem info,
    required PrivateDetail? detail,
    required PrivateMediaSource? source,
    required int seasonCount,
    required Widget actions,
  }) {
    final size = context.design.size;
    // 下面留出下一行的标题，提示还能往下翻
    final height = math.max(compact ? 720.0 : 800.0, size.height - 150);
    final kind = widget.item.kind;
    final seasonOnly = kind == MediaKind.season;
    final episode = kind == MediaKind.episode;
    // 电影、单集、视频文件：一个文件
    final single = !_series;
    // 单集和季用剧名（和剧名的片名图）做大标题，下面一行写第几集、集名
    final series = (seasonOnly || episode) ? info.seriesName : null;
    final title = series ?? info.title;
    final episodeLine = episode
        ? [
            privateEpisodeLabel(info),
            if (series != null) info.title,
          ].where((t) => t.isNotEmpty).join(' · ')
        : '';
    final titleStyle = SbText.detailTitle.copyWith(
      fontSize: compact ? 72 : 100,
      letterSpacing: compact ? -2.4 : -4,
      shadows: const [
        Shadow(color: Color(0x66000000), offset: Offset(0, 8), blurRadius: 40),
      ],
    );
    final plain = SbFitTitle(
      title,
      style: titleStyle,
      minSize: compact ? 48 : 68,
    );
    final logo = detail?.logo;
    final heading = logo == null
        ? ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1240),
            child: plain,
          )
        : SizedBox(
            width: compact ? 520 : 760,
            height: compact ? 120 : 180,
            child: PrivatePicture(
              connection: _c,
              url: logo,
              fit: BoxFit.contain,
              alignment: Alignment.bottomLeft,
              cacheWidth: 900,
              // 片名图还没下载好或者坏了：显示片名
              placeholder: Align(alignment: Alignment.bottomLeft, child: plain),
            ),
          );

    final kicker = [
      switch (kind) {
        MediaKind.movie => '电影',
        MediaKind.season => '剧集 · ${info.title}',
        MediaKind.series || MediaKind.episode => '剧集',
        _ => '视频',
      },
      _c.name,
    ].join('   ');
    final premiere = detail?.premiere;
    final when = single
        ? (premiere == null ? info.year?.toString() : _fullDate(premiere))
        : _years(detail, info);
    final facts = [
      ?when,
      if (info.genres.isNotEmpty) info.genres.take(3).join(' / '),
      if (single && info.duration > Duration.zero)
        '${(info.duration.inSeconds / 60).round()} 分钟',
      if (_series && seasonCount > 1) '共 $seasonCount 季',
      if (detail != null && detail.studios.isNotEmpty) detail.studios.first,
    ];
    final scores = <Widget>[
      if (info.rating != null)
        _Score(icon: Icons.star_rounded, text: info.rating!.toStringAsFixed(1)),
      if (detail?.criticRating case final critic?)
        _Score(label: '影评', text: '$critic%'),
      if (detail?.officialRating case final rated?) _Pill(rated),
    ];
    final meta = <Widget>[];
    for (final w in scores) {
      meta
        ..add(w)
        ..add(const SizedBox(width: 22));
    }
    if (facts.isNotEmpty) {
      meta.add(
        Flexible(
          child: Text(
            facts.join('  ·  '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.meta.copyWith(fontSize: 24, shadows: _lift),
          ),
        ),
      );
    } else if (meta.isNotEmpty) {
      meta.removeLast();
    }
    final tech = _techTags(source);
    final people = detail?.people ?? const <PrivatePerson>[];
    final directors = [
      for (final p in people)
        if (p.type == PrivatePersonType.director) p.name,
    ].take(2).join(' / ');
    final actors = [
      for (final p in people)
        if (p.type == PrivatePersonType.actor) p.name,
    ].take(4).join(' / ');
    final overview = info.overview?.trim() ?? '';
    final tagline = detail?.tagline;

    final column = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          kicker,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: SbText.meta.copyWith(fontSize: 24, shadows: _lift),
        ),
        const SizedBox(height: 12),
        heading,
        if (episodeLine.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            episodeLine,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.h3.copyWith(
              fontSize: compact ? 28 : 34,
              shadows: _lift,
            ),
          ),
        ],
        if (tagline != null) ...[
          const SizedBox(height: 10),
          Text(
            tagline,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.h3.copyWith(
              fontSize: compact ? 24 : 28,
              fontWeight: FontWeight.w500,
              color: SbColors.text2,
              shadows: _lift,
            ),
          ),
        ],
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 22),
          SizedBox(height: 40, child: Row(children: meta)),
        ],
        if (tech.isNotEmpty) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [for (final t in tech) _Pill(t)],
          ),
        ],
        if (overview.isNotEmpty) ...[
          const SizedBox(height: 22),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Text(
              overview,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: SbText.body.copyWith(
                fontSize: 25,
                height: 1.6,
                color: SbColors.text2,
                shadows: _lift,
              ),
            ),
          ),
        ],
        if (directors.isNotEmpty || actors.isNotEmpty) ...[
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Text.rich(
              TextSpan(
                children: [
                  if (directors.isNotEmpty) ...[
                    const TextSpan(text: '导演  ', style: _crewLabel),
                    TextSpan(text: directors),
                    if (actors.isNotEmpty) const TextSpan(text: '      '),
                  ],
                  if (actors.isNotEmpty) ...[
                    const TextSpan(text: '主演  ', style: _crewLabel),
                    TextSpan(text: actors),
                  ],
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SbText.meta.copyWith(fontSize: 23, shadows: _lift),
            ),
          ),
        ],
        const SizedBox(height: 34),
        actions,
      ],
    );

    return SizedBox(
      height: height,
      child: Stack(
        children: [
          // 舞台背景是柔化过的：主推区自己铺一张清晰的
          Positioned.fill(
            child: _HeroBackdrop(
              connection: _c,
              preview: privateImageOf(_c, info, wide: true),
              full: detail?.backdrop,
            ),
          ),
          Positioned(
            left: pad,
            top: context.sbPageTop - 40,
            child: _BackChip(onPressed: widget.up),
          ),
          Positioned(
            left: pad,
            right: pad,
            bottom: compact ? 28 : 44,
            child: column,
          ),
        ],
      ),
    );
  }

  static const _crewLabel = TextStyle(
    color: SbColors.text,
    fontWeight: FontWeight.w600,
  );

  // ───────────────────────── 选集 ─────────────────────────

  List<Widget> _episodeRows({
    required double pad,
    required List<PrivateItem>? seasons,
    required PrivateItem? season,
    required String listKey,
    required AsyncValue<List<PrivateItem>> episodes,
    required List<PrivateItem>? shown,
    required bool stale,
    required int? focusIndex,
    required ({int index, String text})? mark,
  }) {
    final eps = shown;
    final many = (seasons?.length ?? 0) > 1;
    final title = _SectionTitle(
      pad: pad,
      title: '选集',
      note: eps == null || eps.isEmpty ? null : '共 ${eps.length} 集',
    );

    final Widget list;
    if (eps == null || eps.isEmpty) {
      list = Padding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        child: Text(
          eps != null
              ? '这一季还没有可以播放的单集。'
              : episodes.hasError
              ? '无法加载剧集，请检查服务器连接和账号权限。按返回键回到上一级。'
              : '正在加载剧集…',
          style: SbText.body.copyWith(color: SbColors.text2),
        ),
      );
    } else {
      list = AnimatedOpacity(
        opacity: stale ? .35 : 1,
        duration: context.sbDur(SbMotion.fast),
        child: ExcludeFocus(
          excluding: stale,
          child: IgnorePointer(
            ignoring: stale,
            child: _Track(
              key: ValueKey(('private-episodes', listKey)),
              controller: _episodeController(
                listKey,
                index: focusIndex ?? 0,
                count: eps.length,
                pad: pad,
              ),
              pad: pad,
              height: _EpisodeCard.height,
              itemCount: eps.length,
              itemBuilder: (context, i) {
                final ep = eps[i];
                return Builder(
                  builder: (ctx) => _EpisodeCard(
                    connection: _c,
                    episode: ep,
                    focusNode: _episodeNode(i, ep.id),
                    mark: mark?.index == i ? mark!.text : null,
                    onPlay: () => _play(ep, episodes: eps, seasonKey: listKey),
                    onMenu: () => showPrivateTitleMenu(context, ref, (
                      connection: _c,
                      item: ep,
                    ), from: ctx),
                  ),
                );
              },
            ),
          ),
        ),
      );
    }

    FocusNode? current() {
      final i = focusIndex;
      return i == null || eps == null || i >= eps.length
          ? null
          : _episodeNodes[eps[i].id];
    }

    if (!many) {
      return [
        _gap,
        _row(
          _Row.episodes,
          Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [title, const SizedBox(height: 26), list],
          ),
          entry: current,
        ),
      ];
    }
    final ids = [for (final s in seasons!) s.id];
    final names = {for (final s in seasons) s.id: s.title};
    return [
      _gap,
      _row(
        _Row.seasons,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            title,
            const SizedBox(height: 18),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: pad),
              child: Align(
                alignment: Alignment.centerLeft,
                child: SbSegmented<String>(
                  options: ids,
                  selected: season!.id,
                  height: 58,
                  fontSize: 22,
                  over: GlassOver.content,
                  scrollable: true,
                  debugLabelPrefix: 'private-season-',
                  labelOf: (id) => names[id] ?? '',
                  focusNodeOf: _seasonNode,
                  onSelected: _selectSeason,
                ),
              ),
            ),
          ],
        ),
        entry: () => _seasonNode(season.id),
      ),
      const SizedBox(height: 30),
      _row(_Row.episodes, list, entry: current),
    ];
  }

  static const _gap = SizedBox(height: 56);

  // ───────────────────────── 其他行 ─────────────────────────

  Widget? _peopleRow(double pad, List<PrivatePerson> people) {
    if (people.isEmpty) return null;
    // 演员在前，导演、编剧等在后
    final ordered = [
      for (final p in people)
        if (p.type == PrivatePersonType.actor ||
            p.type == PrivatePersonType.guest)
          p,
      for (final p in people)
        if (p.type != PrivatePersonType.actor &&
            p.type != PrivatePersonType.guest)
          p,
    ];
    return _section(
      _Row.people,
      pad: pad,
      title: '演职人员',
      note: '共 ${ordered.length} 人',
      child: _Track(
        pad: pad,
        height: _PersonCard.height,
        gap: 26,
        itemCount: ordered.length,
        itemBuilder: (_, i) => _PersonCard(
          connection: _c,
          person: ordered[i],
          debugLabel: 'private-person-$i',
        ),
      ),
    );
  }

  Widget? _stillsRow(double pad, List<Uri> stills) {
    if (stills.isEmpty) return null;
    return _section(
      _Row.stills,
      pad: pad,
      title: '剧照',
      note: '共 ${stills.length} 张',
      child: _Track(
        pad: pad,
        height: SbSize.wideH,
        itemCount: stills.length,
        itemBuilder: (_, i) => SbPosterCard(
          title: '剧照 ${i + 1}',
          imageUrl: null,
          image: PrivatePicture(
            connection: _c,
            url: stills[i],
            cacheWidth: 840,
          ),
          wide: true,
          width: SbSize.wideW,
          height: SbSize.wideH,
          showTitle: false,
          debugLabel: 'private-still-$i',
        ),
      ),
    );
  }

  Widget? _similarRow(double pad, List<PrivateItem> similar) {
    if (similar.isEmpty) return null;
    return _section(
      _Row.similar,
      pad: pad,
      title: '相似内容',
      note: '共 ${similar.length} 部',
      child: _Track(
        pad: pad,
        height: SbSize.gridPosterH,
        itemCount: similar.length,
        itemBuilder: (context, i) {
          final item = similar[i];
          final title = (connection: _c, item: item);
          return Builder(
            builder: (ctx) => SbPosterCard.poster(
              title: item.title,
              imageUrl: null,
              image: PrivateArtwork(connection: _c, item: item, letter: true),
              subtitle: [
                item.kind.display.$1,
                if (item.year != null) '${item.year}',
              ].join('  '),
              width: SbSize.gridPosterW,
              height: SbSize.gridPosterH,
              debugLabel: 'private-similar-${item.id}',
              onPressed: () => openPrivateTitle(context, ref, title),
              onPlay: item.playable
                  ? () => playPrivateTitle(context, ref, title)
                  : null,
              onMenu: () =>
                  showPrivateTitleMenu(context, ref, title, from: ctx),
            ),
          );
        },
      ),
    );
  }

  Widget? _mediaRow(
    double pad,
    List<PrivateMediaSource> sources, {
    String? note,
  }) {
    final s = sources.firstOrNull;
    if (s == null) return null;
    final cards = _mediaCards(s, versions: sources.length);
    if (cards.isEmpty) return null;
    return _section(
      _Row.media,
      pad: pad,
      title: '媒体信息',
      note:
          note ?? (sources.length > 1 ? '共 ${sources.length} 个版本，显示第一个' : null),
      child: _Track(
        pad: pad,
        height: _InfoCard.height,
        gap: 24,
        itemCount: cards.length,
        itemBuilder: (_, i) => cards[i],
      ),
    );
  }

  /// 一个分区：标题 + 内容，作为一行
  Widget _section(
    _Row row, {
    required double pad,
    required String title,
    String? note,
    required Widget child,
  }) => Padding(
    key: ValueKey(('section', row)),
    padding: const EdgeInsets.only(top: 56),
    child: _row(
      row,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _SectionTitle(pad: pad, title: title, note: note),
          const SizedBox(height: 26),
          child,
        ],
      ),
    ),
  );
}

// ═══════════════ 格式 ═══════════════

String _fullDate(DateTime d) => '${d.year}年${d.month}月${d.day}日';

/// 剧集的年份：「2008」「2008 – 2013」
String? _years(PrivateDetail? d, PrivateItem info) {
  final from = d?.premiere?.year ?? info.year;
  if (from == null) return null;
  final to = d?.ended?.year;
  return to == null || to == from ? '$from' : '$from – $to';
}

String _fileSize(int bytes) {
  const gb = 1 << 30, mb = 1 << 20;
  if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
  return '${(bytes / mb).toStringAsFixed(bytes >= 100 * mb ? 0 : 1)} MB';
}

String _mbps(int bps) => '${(bps / 1e6).toStringAsFixed(1)} Mbps';

String? _resolution(PrivateMediaStream? v) {
  final w = v?.width ?? 0, h = v?.height ?? 0;
  if (w == 0 && h == 0) return null;
  // 按宽度认（2.39:1 的 1920×800 也是 1080p）
  if (w >= 3800 || h >= 2000) return '4K';
  if (w >= 2500 || h >= 1400) return '1440p';
  if (w >= 1900 || h >= 1000) return '1080p';
  if (w >= 1260 || h >= 700) return '720p';
  return '${h}p';
}

String _codec(String? codec) => switch (codec?.toLowerCase()) {
  null || '' => '',
  'hevc' || 'h265' => 'HEVC',
  'h264' || 'avc' => 'H.264',
  'mpeg2video' => 'MPEG-2',
  'eac3' => 'E-AC3',
  'truehd' => 'TrueHD',
  'opus' => 'Opus',
  'subrip' || 'srt' => 'SRT',
  'pgssub' => 'PGS',
  'dvdsub' || 'dvd_subtitle' => 'VobSub',
  'mov_text' => 'MOV Text',
  'webvtt' => 'WebVTT',
  final other => other.toUpperCase(),
};

String? _channels(PrivateMediaStream a) {
  final text = '${a.profile ?? ''} ${a.title ?? ''}'.toLowerCase();
  if (text.contains('atmos')) return '杜比全景声';
  return switch (a.channels) {
    null => null,
    1 => '单声道',
    2 => '立体声',
    6 => '5.1',
    8 => '7.1',
    final n => '$n 声道',
  };
}

/// 主推区的文件规格：「16.77 GB」「4K」「HDR10」「5.1」「MKV」
List<String> _techTags(PrivateMediaSource? s) {
  if (s == null) return const [];
  final v = s.video;
  final a =
      s.audio.where((x) => x.isDefault).firstOrNull ?? s.audio.firstOrNull;
  final range = v?.range;
  return [
    if (s.size != null) _fileSize(s.size!),
    ?_resolution(v),
    if (range != null && range != 'SDR') range,
    if (a != null) ?_channels(a),
    if (s.container case final c?) c.split(',').first.toUpperCase(),
  ];
}

String _streamText(PrivateMediaStream s) {
  final title = s.title;
  final text = title != null && title.isNotEmpty
      ? title
      : [
          ?s.language,
          _codec(s.codec),
          if (s.kind == PrivateStreamKind.audio) ?_channels(s),
        ].where((x) => x.isNotEmpty).join(' · ');
  return s.external ? '$text（外挂）' : text;
}

List<Widget> _mediaCards(PrivateMediaSource s, {required int versions}) {
  final v = s.video;
  final audio = s.audio;
  final subs = s.subtitles;
  final fps = v?.frameRate;
  final file = <(String, String)>[
    if (versions > 1 && s.name != null) ('版本', s.name!),
    if (s.fileName != null) ('文件名', s.fileName!),
    if (s.size != null) ('大小', _fileSize(s.size!)),
    if (s.bitrate != null) ('总码率', _mbps(s.bitrate!)),
    if (s.container != null) ('容器', s.container!.toUpperCase()),
  ];
  return [
    if (file.isNotEmpty)
      _InfoCard(
        icon: Icons.insert_drive_file_outlined,
        title: '文件',
        lines: file,
        debugLabel: 'private-media-file',
      ),
    if (v != null)
      _InfoCard(
        icon: Icons.movie_outlined,
        title: '视频',
        debugLabel: 'private-media-video',
        lines: [
          if (v.width != null && v.height != null)
            (
              '分辨率',
              '${v.width}×${v.height}'
                  '${_resolution(v) == null ? '' : '（${_resolution(v)}）'}',
            ),
          if (v.codec != null)
            ('编码', [_codec(v.codec), ?v.profile].join(' · ')),
          if (v.range != null) ('动态范围', v.range!),
          if (v.bitDepth != null) ('位深', '${v.bitDepth} bit'),
          if (fps != null)
            ('帧率', '${fps.toStringAsFixed(fps % 1 == 0 ? 0 : 3)} fps'),
          if (v.bitrate != null) ('码率', _mbps(v.bitrate!)),
        ],
      ),
    if (audio.isNotEmpty)
      _InfoCard(
        icon: Icons.graphic_eq_rounded,
        title: '音频',
        note: '${audio.length} 条',
        debugLabel: 'private-media-audio',
        lines: [for (final a in audio) ('', _streamText(a))],
      ),
    if (subs.isNotEmpty)
      _InfoCard(
        icon: Icons.subtitles_outlined,
        title: '字幕',
        note: '${subs.length} 条',
        debugLabel: 'private-media-subtitles',
        lines: [for (final t in subs) ('', _streamText(t))],
      ),
  ];
}

// ═══════════════ 组件 ═══════════════

/// 主推区的背景图：先铺列表里那张（多半已经下载过，进来就有），高清的下载
/// 好后盖在上面；竖版海报放在右半边。三层遮罩：左边压暗给文字、底部接下面的内容区、顶部给导航。
class _HeroBackdrop extends StatelessWidget {
  const _HeroBackdrop({
    required this.connection,
    required this.preview,
    required this.full,
  });
  final PrivateConnection connection;
  final Uri? preview, full;

  /// 人物多在画面上半部分：往上取一点
  static const _alignment = Alignment(0, -.3);

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Stack(
      fit: StackFit.expand,
      children: [
        if (preview != null)
          PrivateHeroPicture(
            connection: connection,
            url: preview,
            alignment: _alignment,
          ),
        if (full != null && full != preview)
          PrivateHeroPicture(
            connection: connection,
            url: full,
            alignment: _alignment,
          ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              colors: [
                Color(0xF0030509),
                Color(0xB8030509),
                Color(0x52030509),
                Color(0x00030509),
              ],
              stops: [0, .3, .55, .8],
            ),
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Color(0x00030509),
                Color(0x66030509),
                Color(0xD9030509),
                _seam,
              ],
              stops: [.3, .55, .84, 1],
            ),
          ),
        ),
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0x99030509), Color(0x00030509)],
              stops: [0, .22],
            ),
          ),
        ),
      ],
    ),
  );
}

/// 横向轨道：左右留 [pad]，焦点到边缘时最小滚动。电视上只跟着焦点滚，电脑和
/// 手机上还能用触控板 / 手指拖。
class _Track extends StatelessWidget {
  const _Track({
    super.key,
    required this.pad,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.gap = SbSize.cardGap,
    this.controller,
  });
  final double pad, height, gap;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ScrollController? controller;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: ListView.separated(
      controller: controller,
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      padding: EdgeInsets.symmetric(horizontal: pad),
      physics: PlatformService.isTv
          ? const NeverScrollableScrollPhysics()
          : null,
      itemCount: itemCount,
      separatorBuilder: (_, _) => SizedBox(width: gap),
      itemBuilder: (context, i) => SbRevealOnFocus(
        axis: Axis.horizontal,
        padStart: pad,
        padEnd: pad,
        child: itemBuilder(context, i),
      ),
    ),
  );
}

class _SectionTitle extends StatelessWidget {
  const _SectionTitle({required this.pad, required this.title, this.note});
  final double pad;
  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: pad),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(title, style: SbText.h3),
        if (note != null) ...[
          const SizedBox(width: 18),
          Flexible(
            child: Text(
              note!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SbText.sub.copyWith(fontSize: 23),
            ),
          ),
        ],
      ],
    ),
  );
}

/// 评分：「★ 8.8」「影评 84%」
class _Score extends StatelessWidget {
  const _Score({this.icon, this.label, required this.text});
  final IconData? icon;
  final String? label;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[
        Icon(icon, size: 28, color: SbColors.text, shadows: _lift),
        const SizedBox(width: 6),
      ],
      if (label != null) ...[
        Text(label!, style: SbText.meta.copyWith(fontSize: 23, shadows: _lift)),
        const SizedBox(width: 8),
      ],
      Text(
        text,
        style: SbText.label.copyWith(fontSize: 26, height: 1.2, shadows: _lift),
      ),
    ],
  );
}

/// 细边框小标签（分级、文件规格）
class _Pill extends StatelessWidget {
  const _Pill(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(9),
      color: const Color(0x14FFFFFF),
      border: Border.all(color: const Color(0x66FFFFFF), width: 1.5),
    ),
    child: Text(
      text,
      style: SbText.tiny.copyWith(
        fontSize: 20,
        color: SbColors.text,
        height: 1.2,
      ),
    ),
  );
}

/// 分集：横版剧照卡片（进度、「正在看」），下面是集号 · 时长、集名、简介
class _EpisodeCard extends StatelessWidget {
  const _EpisodeCard({
    required this.connection,
    required this.episode,
    required this.focusNode,
    required this.onPlay,
    required this.onMenu,
    this.mark,
  });
  final PrivateConnection connection;
  final PrivateItem episode;
  final FocusNode focusNode;
  final VoidCallback onPlay, onMenu;

  /// 播放按钮要播的那一集：「正在看」「下一集」
  final String? mark;

  static const height = SbSize.wideH + 160;

  @override
  Widget build(BuildContext context) {
    final ep = episode;
    final partial = ep.position > Duration.zero && !ep.watched;
    final head = [
      if (ep.episode != null) '第 ${ep.episode} 集',
      if (ep.duration > Duration.zero)
        '${math.max(1, (ep.duration.inSeconds / 60).round())} 分钟',
    ].join('  ·  ');
    final overview = ep.overview?.trim() ?? '';
    return SizedBox(
      width: SbSize.wideW,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SbPosterCard(
            title: ep.title,
            imageUrl: null,
            image: PrivateArtwork(
              connection: connection,
              item: ep,
              letter: true,
              radius: 0,
              cacheWidth: 640,
            ),
            wide: true,
            width: SbSize.wideW,
            height: SbSize.wideH,
            showTitle: false,
            badge: mark,
            progress: ep.watched
                ? 1.0
                : partial && ep.duration > Duration.zero
                ? ep.position.inMilliseconds / ep.duration.inMilliseconds
                : null,
            progressLabel: partial ? _left(ep) : (ep.watched ? '已看完' : null),
            focusNode: focusNode,
            onPressed: onPlay,
            onPlay: onPlay,
            onMenu: onMenu,
          ),
          // 下面最多 22 + 27.3 + 6 + 31.2 + 6 + 58 = 150.5，[height] 留了余量
          const SizedBox(height: 22),
          if (head.isNotEmpty)
            _cardText(head, SbText.sub.copyWith(fontSize: 21)),
          const SizedBox(height: 6),
          _cardText(ep.title, SbText.label),
          if (overview.isNotEmpty) ...[
            const SizedBox(height: 6),
            _cardText(
              overview,
              SbText.sub.copyWith(fontSize: 20),
              height: 1.45,
              maxLines: 2,
            ),
          ],
        ],
      ),
    );
  }
}

/// 演职人员：圆形头像、名字、角色
class _PersonCard extends StatelessWidget {
  const _PersonCard({
    required this.connection,
    required this.person,
    required this.debugLabel,
  });
  final PrivateConnection connection;
  final PrivatePerson person;
  final String debugLabel;

  static const _size = 150.0;
  static const height = _size + 96;

  String get _role => switch (person.type) {
    PrivatePersonType.director => '导演',
    PrivatePersonType.writer => '编剧',
    PrivatePersonType.producer => '制片',
    PrivatePersonType.guest => person.role ?? '客串',
    PrivatePersonType.actor => person.role ?? '演员',
    PrivatePersonType.other => person.role ?? '',
  };

  @override
  Widget build(BuildContext context) => TvFocusable(
    debugLabel: debugLabel,
    ensureVisibleOnFocus: false,
    builder: (context, focused) => SizedBox(
      width: _size + 20,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          SbFocusScale(
            focused: focused,
            scale: 1.08,
            child: Container(
              width: _size,
              height: _size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: SbColors.faint,
                border: Border.all(
                  color: focused ? Colors.white : SbColors.hairline,
                  width: focused ? 4 : 1.5,
                ),
                boxShadow: focused
                    ? const [
                        BoxShadow(
                          color: Color(0xB3000000),
                          offset: Offset(0, 18),
                          blurRadius: 34,
                          spreadRadius: -12,
                        ),
                      ]
                    : null,
              ),
              child: ClipOval(
                child: PrivatePicture(
                  connection: connection,
                  url: person.image,
                  cacheWidth: 300,
                  alignment: Alignment.topCenter,
                  placeholder: const Center(
                    child: Icon(
                      Icons.person_rounded,
                      size: 72,
                      color: SbColors.text3,
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(height: 18),
          _cardText(
            person.name,
            SbText.label.copyWith(
              fontSize: 22,
              color: focused ? SbColors.text : SbColors.text2,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          _cardText(
            _role,
            SbText.sub.copyWith(fontSize: 19),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    ),
  );
}

/// 媒体信息卡片：标题 + 「名称 值」几行（只看，不能操作；遥控器能走过去）
class _InfoCard extends StatelessWidget {
  const _InfoCard({
    required this.icon,
    required this.title,
    required this.lines,
    required this.debugLabel,
    this.note,
  });
  final IconData icon;
  final String title;
  final String? note;

  /// 名称为空时整行是值（音轨、字幕）
  final List<(String, String)> lines;
  final String debugLabel;

  static const height = 320.0;
  static const _width = 540.0;
  static const _maxLines = 6;

  @override
  Widget build(BuildContext context) => SizedBox(
    width: _width,
    child: SbFocusRow(
      debugLabel: debugLabel,
      height: height,
      radius: 26,
      padding: const EdgeInsets.fromLTRB(28, 26, 28, 22),
      background: const Color(0x14FFFFFF),
      ensureVisible: false,
      builder: (context, f) {
        final dim = f ? SbColors.ink2 : SbColors.text3;
        final ink = f ? SbColors.ink : SbColors.text;
        final shown = lines.length > _maxLines
            ? lines.take(_maxLines - 1).toList()
            : lines;
        final more = lines.length - shown.length;
        // 最多 31.2 + 14 + 6 × (28.35 + 6) = 251.3，加上下内边距 48 共
        // 299.3，[height] 留了余量
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 28, color: ink),
                const SizedBox(width: 12),
                _cardText(title, SbText.label.copyWith(color: ink)),
                if (note != null) ...[
                  const SizedBox(width: 12),
                  Flexible(
                    child: _cardText(note!, SbText.sub.copyWith(color: dim)),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 14),
            for (final (k, value) in shown)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (k.isNotEmpty)
                      SizedBox(
                        width: 108,
                        child: _cardText(
                          k,
                          SbText.sub.copyWith(fontSize: 21, color: dim),
                          height: 1.35,
                        ),
                      ),
                    Expanded(
                      child: _cardText(
                        value,
                        SbText.sub.copyWith(fontSize: 21, color: ink),
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            if (more > 0)
              _cardText(
                '还有 $more 条',
                SbText.sub.copyWith(fontSize: 19, color: dim),
                height: 1.35,
              ),
          ],
        );
      },
    ),
  );
}
