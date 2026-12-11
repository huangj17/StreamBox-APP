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

/// 详情页从上到下的几行（上下键在行之间走，见 [TitleRows]）
enum _Row { hero, seasons, episodes, people, stills, similar, media }

/// 电影、剧集（或单独打开的一季）、单集、视频文件的详情页，整页竖向滚动：
///
/// - 第一屏是主推区：舞台背景是这部片子的背景图，左下角片名图（没有时用片名）、
///   评分 / 日期 / 类型 / 片长、文件规格、简介、导演主演、播放和收藏
/// - 往下是选集（季 + 分集剧照卡片，只有剧集和季有）、演职人员、剧照、相似内容、
///   媒体信息；单集多一个「查看剧集」，WebDAV 文件只有主推区
///
/// 所有图片只用这个连接自己的凭据取，不拿片名查第三方。页面骨架和公共片源
/// 的详情页共用（`features/shared/title_page.dart`）。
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
  late final _rows = TitleRows<_Row>(labelPrefix: 'private-row-')
    // 分集还在换：等它加载好，不要越过去跳到更下面的行
    ..hold = (row) => row == _Row.episodes && _episodesStale;

  /// 分集轨道的滚动（每一季一个：换季时直接定位到要看的那一集，不先显示
  /// 开头再跳过去）
  ScrollController? _episodeScroll;
  String? _episodeScrollFor;
  final _playNode = FocusNode(debugLabel: 'private-detail-play');
  final _favNode = FocusNode(debugLabel: 'private-detail-favorite');
  final _seriesNode = FocusNode(debugLabel: 'private-detail-series');
  final _seasonNodes = <String, FocusNode>{};
  final _episodeNodes = <String, FocusNode>{};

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

  /// 磁力索引：没资源时播放按钮显示索引的搜索状态，分集是文字卡片
  MagnetBackfillKey? get _backfillKey {
    if (_c.kind != PrivateKind.magnet) return null;
    final media = MagnetItemId.parse(widget.item.id)?.media;
    return media == null ? null : (connection: _c, media: media);
  }

  /// 上一次显示的季（索引搜到新资源时一起刷新）
  List<PrivateItem> _knownSeasons = const [];

  bool get _series =>
      widget.item.kind == MediaKind.series ||
      widget.item.kind == MediaKind.season;
  _ItemKey get _key => (connection: _c, id: widget.item.id);

  @override
  void initState() {
    super.initState();
    // 磁力索引：先把引擎启动起来（DHT 先连上），点播放时少等一步
    if (_backfillKey != null) {
      unawaited(ref.read(magnetStreamServiceProvider).warmUp());
    }
    // 刚按确认打开的新一层，旧焦点已经被排除：落在播放按钮上
    sbAfterFrame((_) {
      if (mounted && widget.active && _routeVisible(context)) {
        _playNode.requestFocus();
      }
    });
  }

  @override
  void dispose() {
    _rows.dispose();
    _episodeScroll?.dispose();
    _playNode.dispose();
    _favNode.dispose();
    _seriesNode.dispose();
    for (final n in [..._seasonNodes.values, ..._episodeNodes.values]) {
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

  /// 索引搜到了新资源：重新取季和分集（适配器里的缓存已经丢掉了）
  void _refreshSources() {
    ref.invalidate(_directory((connection: _c, key: widget.item.id)));
    for (final s in _knownSeasons) {
      ref.invalidate(_directory((connection: _c, key: s.id)));
    }
    ref.invalidate(_fullDetails(_key));
  }

  void _selectSeason(String id) {
    if (id == _seasonId) return;
    setState(() {
      _seasonId = id;
      _rows.forget(_Row.episodes);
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

    final backfillKey = _backfillKey;
    final backfill = backfillKey == null
        ? null
        : ref.watch(magnetBackfillProvider(backfillKey));
    if (backfillKey != null) {
      ref.listen(
        magnetBackfillProvider(backfillKey).select((s) => s.revision),
        (_, _) => _refreshSources(),
      );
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
        seasons = _knownSeasons = [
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

    _rows.begin();
    final hero = _rows.row(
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
          backfill: backfill,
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
          backfill: backfill,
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

    return TitlePageBody(rows: _rows, hero: hero, sections: sections);
  }

  // ───────────────────────── 主推区 ─────────────────────────

  Widget _actions({
    required bool compact,
    required PrivateItem info,
    required PrivateItem? playItem,
    required ({int index, bool resume, bool history})? target,
    required bool loading,
    required MagnetBackfillView? backfill,
    required List<PrivateItem> episodes,
    required String? seasonKey,
    required PrivateItem? series,
  }) {
    var icon = Icons.play_arrow_rounded;
    final String label;
    String? sub;
    // 磁力索引里没有资源：说明索引在不在搜索，按了也不播
    final noSource =
        backfill != null &&
        (_series ? playItem == null && !loading : backfill.empty);
    if (noSource) {
      label = '暂无资源';
      sub = backfill.note;
      icon = backfill.searching
          ? Icons.travel_explore_rounded
          : Icons.info_outline_rounded;
    } else if (_series) {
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
    return TitleActions(
      children: [
        // 宽度跟着内容（「继续观看 第 2 季 第 13 集 剩 45 分钟」不截断）
        ConstrainedBox(
          constraints: BoxConstraints(minWidth: compact ? 300 : 360),
          child: SbButton(
            focusNode: _playNode,
            primary: true,
            ensureVisible: false,
            icon: icon,
            label: label,
            sub: sub == null || sub.isEmpty ? null : sub,
            onPressed: () {
              if (playItem == null || noSource) return;
              _play(playItem, episodes: episodes, seasonKey: seasonKey);
            },
          ),
        ),
        DetailFavButton(
          focusNode: _favNode,
          debugLabel: 'private-detail-favorite',
          over: GlassOver.backdrop,
          favorited: privateIsFavorite(ref, _c, widget.item.id),
          onPressed: () => togglePrivateFavorite(ref, _c, widget.item),
        ),
        // 单集：打开整部剧（返回回到这里）
        if (series != null)
          SbButton(
            focusNode: _seriesNode,
            ensureVisible: false,
            icon: Icons.video_library_rounded,
            label: '查看剧集',
            onPressed: () => _openFolderFrom(context, series, _seriesNode),
          ),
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
    final logo = detail?.logo;
    final heading = logo == null
        ? TitleHeroText.title(title, compact: compact)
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
              placeholder: Align(
                alignment: Alignment.bottomLeft,
                child: TitleHeroText.titleText(title, compact: compact),
              ),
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
    final people = detail?.people ?? const <PrivatePerson>[];

    return TitleHero(
      pad: pad,
      // 舞台背景是柔化过的：主推区自己铺一张清晰的
      pictures: _heroPictures(
        preview: privateImageOf(_c, info, wide: true),
        full: detail?.backdrop,
      ),
      back: _BackChip(onPressed: widget.up),
      child: TitleHeroText(
        kicker: kicker,
        heading: heading,
        subtitle: episodeLine,
        tagline: detail?.tagline,
        scores: [
          if (info.rating != null)
            TitleScore(
              icon: Icons.star_rounded,
              text: info.rating!.toStringAsFixed(1),
            ),
          if (detail?.criticRating case final critic?)
            TitleScore(label: '影评', text: '$critic%'),
          if (detail?.officialRating case final rated?) TitlePill(rated),
        ],
        facts: [
          ?when,
          if (info.genres.isNotEmpty) info.genres.take(3).join(' / '),
          if (single && info.duration > Duration.zero)
            '${(info.duration.inSeconds / 60).round()} 分钟',
          if (_series && seasonCount > 1) '共 $seasonCount 季',
          if (detail != null && detail.studios.isNotEmpty) detail.studios.first,
        ],
        pills: _techTags(source),
        overview: info.overview,
        directors: [
          for (final p in people)
            if (p.type == PrivatePersonType.director) p.name,
        ].take(2).join(' / '),
        actors: [
          for (final p in people)
            if (p.type == PrivatePersonType.actor) p.name,
        ].take(4).join(' / '),
        actions: actions,
      ),
    );
  }

  /// 主推区的背景图：先铺列表里那张（多半已经下载过，进来就有），高清的下载
  /// 好后盖在上面；竖版海报放在右半边
  List<Widget> _heroPictures({required Uri? preview, required Uri? full}) {
    // 人物多在画面上半部分：往上取一点
    const alignment = Alignment(0, -.3);
    return [
      if (preview != null)
        PrivateHeroPicture(connection: _c, url: preview, alignment: alignment),
      if (full != null && full != preview)
        PrivateHeroPicture(connection: _c, url: full, alignment: alignment),
    ];
  }

  // ───────────────────────── 选集 ─────────────────────────

  List<Widget> _episodeRows({
    required double pad,
    required List<PrivateItem>? seasons,
    required PrivateItem? season,
    required String listKey,
    required AsyncValue<List<PrivateItem>> episodes,
    required List<PrivateItem>? shown,
    required bool stale,
    required MagnetBackfillView? backfill,
    required int? focusIndex,
    required ({int index, String text})? mark,
  }) {
    final eps = shown;
    final many = (seasons?.length ?? 0) > 1;
    final title = TitleSectionTitle(
      pad: pad,
      title: '选集',
      note: eps == null || eps.isEmpty ? null : '共 ${eps.length} 集',
    );

    final Widget list;
    if (eps == null || eps.isEmpty) {
      list = Padding(
        padding: EdgeInsets.symmetric(horizontal: pad),
        child: Text(
          eps != null && backfill != null && (seasons?.isEmpty ?? true)
              ? (backfill.searching
                    ? '索引正在全网搜索资源，搜到后这里会自动更新。'
                    : '索引里还没有这部剧的资源。')
              : eps != null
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
            child: TitleTrack(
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
        const SizedBox(height: TitlePageBody.gap),
        _rows.row(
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
      const SizedBox(height: TitlePageBody.gap),
      _rows.row(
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
      _rows.row(_Row.episodes, list, entry: current),
    ];
  }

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
    return _rows.section(
      _Row.people,
      pad: pad,
      title: '演职人员',
      note: '共 ${ordered.length} 人',
      child: TitleTrack(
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
    return _rows.section(
      _Row.stills,
      pad: pad,
      title: '剧照',
      note: '共 ${stills.length} 张',
      child: TitleTrack(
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
    return _rows.section(
      _Row.similar,
      pad: pad,
      title: '相似内容',
      note: '共 ${similar.length} 部',
      child: TitleTrack(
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
    return _rows.section(
      _Row.media,
      pad: pad,
      title: '媒体信息',
      note:
          note ?? (sources.length > 1 ? '共 ${sources.length} 个版本，显示第一个' : null),
      child: TitleTrack(
        pad: pad,
        height: _InfoCard.height,
        gap: 24,
        itemCount: cards.length,
        itemBuilder: (_, i) => cards[i],
      ),
    );
  }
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
    // 集名就是「第 N 集」时不再写一遍
    final named = ep.episode == null || ep.title != '第 ${ep.episode} 集';
    return SizedBox(
      width: SbSize.wideW,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          SbPosterCard(
            title: ep.title,
            imageUrl: null,
            // 磁力索引的分集没有剧照：大号集数
            image: connection.kind == PrivateKind.magnet && ep.image == null
                ? _EpisodeNumber(ep)
                : PrivateArtwork(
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
            titleCardText(head, SbText.sub.copyWith(fontSize: 21)),
          if (named) ...[
            const SizedBox(height: 6),
            titleCardText(ep.title, SbText.label),
          ],
          if (overview.isNotEmpty) ...[
            const SizedBox(height: 6),
            titleCardText(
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

/// 没有剧照的分集（磁力索引）：深色底上写集数
class _EpisodeNumber extends StatelessWidget {
  const _EpisodeNumber(this.episode);
  final PrivateItem episode;

  @override
  Widget build(BuildContext context) {
    final n = episode.episode;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xFF1F2633), SbColors.darkGlass],
        ),
      ),
      child: Center(
        child: Text(
          n == null ? episode.title : n.toString().padLeft(2, '0'),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: SbText.label.copyWith(
            fontSize: n == null ? 30 : 76,
            fontWeight: FontWeight.w700,
            color: SbColors.text2,
            height: 1,
          ),
        ),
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
          titleCardText(
            person.name,
            SbText.label.copyWith(
              fontSize: 22,
              color: focused ? SbColors.text : SbColors.text2,
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 4),
          titleCardText(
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
                titleCardText(title, SbText.label.copyWith(color: ink)),
                if (note != null) ...[
                  const SizedBox(width: 12),
                  Flexible(
                    child: titleCardText(
                      note!,
                      SbText.sub.copyWith(color: dim),
                    ),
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
                        child: titleCardText(
                          k,
                          SbText.sub.copyWith(fontSize: 21, color: dim),
                          height: 1.35,
                        ),
                      ),
                    Expanded(
                      child: titleCardText(
                        value,
                        SbText.sub.copyWith(fontSize: 21, color: ink),
                        height: 1.35,
                      ),
                    ),
                  ],
                ),
              ),
            if (more > 0)
              titleCardText(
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
