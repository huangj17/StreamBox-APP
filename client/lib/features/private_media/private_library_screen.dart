import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/video_item.dart';
import '../../data/models/video_list_result.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/nav.dart';
import '../../ui/overlays.dart';
import '../../ui/page_keys.dart';
import '../../ui/shell.dart';
import '../../ui/backdrop.dart';
import '../../ui/tokens.dart';
import '../library/library_data.dart';
import '../library/library_grid.dart';
import 'private_titles.dart';

/// 私人服务器的一个媒体库（按 [sort] 排序）。WebDAV 不能分页：第一页就是
/// 整个目录。[parent] 为空表示 WebDAV 根目录里直接放的视频。
class PrivateLibraryFeed extends TitleFeed {
  PrivateLibraryFeed({
    required this.connection,
    required this.parent,
    required this.sort,
  });

  static const pageSize = 60;

  final PrivateConnection connection;
  final String? parent;
  final PrivateSort sort;

  @override
  Future<void> loadMore(WidgetRef ref) => loadNext((page) async {
    final session = ref.read(privateAdapterProvider(connection));
    final parent = this.parent;
    if (parent == null) {
      final loose = (await session.browse(null)).where((i) => i.playable);
      final items = [for (final i in loose) privateVideo(connection, i)];
      return VideoListResult(items: items, total: items.length, pageCount: 1);
    }
    final start = (page - 1) * pageSize;
    final r = await privatePage(
      session,
      parent,
      start: start,
      limit: pageSize,
      sort: sort,
    );
    final loaded = start + r.items.length;
    final total = r.total ?? loaded;
    final more = r.total != null
        ? loaded < r.total!
        : r.items.length >= pageSize;
    return VideoListResult(
      items: [for (final i in r.items) privateVideo(connection, i)],
      total: total,
      pageCount: more ? page + 1 : page,
    );
  });
}

/// 私人片库的分页缓存（只给当前连接用，最近 12 个，10 分钟过期）
class PrivateLibraryFeeds {
  static const _max = 12;
  static const _ttl = Duration(minutes: 10);

  PrivateConnection? _owner;
  final _feeds = <String, PrivateLibraryFeed>{};

  PrivateLibraryFeed feed(
    PrivateConnection c,
    String? parent,
    PrivateSort sort,
  ) {
    if (!identical(_owner, c)) {
      _feeds.clear();
      _owner = c;
    }
    final key = '${parent ?? ''}|${sort.name}';
    final hit = _feeds.remove(key);
    final at = hit?.loadedAt;
    if (hit != null &&
        (at == null || hit.loading || DateTime.now().difference(at) <= _ttl)) {
      _feeds[key] = hit;
      return hit;
    }
    final f = PrivateLibraryFeed(connection: c, parent: parent, sort: sort);
    _feeds[key] = f;
    while (_feeds.length > _max) {
      _feeds.remove(_feeds.keys.first);
    }
    return f;
  }

  void drop(String? parent, PrivateSort sort) =>
      _feeds.remove('${parent ?? ''}|${sort.name}');

  /// 这个连接已经加载过的片子，最近用过的媒体库在前（搜索联想用，只读）
  Iterable<VideoItem> loaded(PrivateConnection c) sync* {
    if (!identical(_owner, c)) return;
    for (final f in _feeds.values.toList().reversed) {
      yield* f.items;
    }
  }
}

final privateLibraryFeedsProvider = Provider((_) => PrivateLibraryFeeds());

/// 片库上次选的媒体库和排序（按连接记）
final privateLibrarySelectionProvider =
    StateProvider.family<({String? view, PrivateSort? sort}), String>(
      (_, _) => (view: null, sort: null),
    );

/// 根目录视频的分段 ID（WebDAV）
const _rootId = '';

/// 私人片库：和公共片库同一套页面。标题 + 媒体库分段控件（停留 400ms 切换）
/// + 排序，下面是海报网格，滚到底自动加载下一页。
///
/// 从首页某一行的「查看全部」进入时传 [initialView]：选中这个媒体库。
class PrivateLibraryScreen extends ConsumerStatefulWidget {
  const PrivateLibraryScreen({
    super.key,
    required this.connection,
    this.initialView,
    this.initialSort,
  });

  final PrivateConnection connection;
  final String? initialView;

  /// 同时要选中的排序（不是这个片源支持的排序时不管）
  final PrivateSort? initialSort;

  @override
  ConsumerState<PrivateLibraryScreen> createState() =>
      _PrivateLibraryScreenState();
}

class _PrivateLibraryScreenState extends ConsumerState<PrivateLibraryScreen> {
  final _scroll = ScrollController();
  final _segNodes = <String, FocusNode>{};
  final _stateNode = FocusNode(debugLabel: 'lib-state-first');
  final _sortKey = GlobalKey();
  Listenable? _toTop;
  SbShellScope? _shell;

  String? _viewId;
  late PrivateSort _sort;
  bool _initialFocusDone = false;
  bool _backdropDone = false;
  String? _effectiveId;

  PrivateConnection get _c => widget.connection;
  bool get _canSort => privateCanSort(_c);
  List<PrivateSort> get _sorts => privateSortsOf(_c);

  @override
  void initState() {
    super.initState();
    final mem = ref.read(privateLibrarySelectionProvider(_c.id));
    _viewId = widget.initialView ?? mem.view;
    final wanted = widget.initialSort ?? mem.sort;
    _sort = _sorts.contains(wanted) ? wanted! : _sorts.first;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shell = SbShellScope.maybeOf(context);
    final t = shell?.toTop;
    if (t != _toTop) {
      _toTop?.removeListener(_onToTop);
      _toTop = t?..addListener(_onToTop);
    }
    if (shell == null || shell.section == SbSection.library) _shell = shell;
  }

  @override
  void didUpdateWidget(PrivateLibraryScreen old) {
    super.didUpdateWidget(old);
    final v = widget.initialView;
    final sort = widget.initialSort;
    if ((v != null && v != old.initialView) ||
        (sort != old.initialSort && _sorts.contains(sort))) {
      if (v != null) _viewId = v;
      if (sort != null && _sorts.contains(sort)) _sort = sort;
      _remember();
    }
  }

  @override
  void dispose() {
    _shell?.setEntry(null);
    _toTop?.removeListener(_onToTop);
    _scroll.dispose();
    for (final n in _segNodes.values) {
      n.dispose();
    }
    _stateNode.dispose();
    super.dispose();
  }

  /// 打开了剧集或文件夹时片库在目录栈底下，不在前台
  bool get _active => TickerMode.valuesOf(context).enabled;

  void _onToTop() {
    if (!_active) return;
    if (_scroll.hasClients && _scroll.positions.length == 1) {
      _scroll.animateTo(0, duration: SbMotion.page, curve: SbMotion.expoOut);
    }
    _revealSelectedSeg();
  }

  void _remember() =>
      ref.read(privateLibrarySelectionProvider(_c.id).notifier).state = (
        view: _viewId,
        sort: _sort,
      );

  FocusNode _segNode(String id) =>
      _segNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'lib-cat:$id'));

  void _selectView(String id) {
    if (id == _effectiveId) return;
    setState(() {
      _viewId = id;
      _backdropDone = false;
    });
    _remember();
  }

  bool _focusSelectedSeg() {
    final id = _effectiveId;
    final node = id == null ? null : _segNodes[id];
    if (!sbNodeAlive(node) || !node!.canRequestFocus) return false;
    node.requestFocus();
    return true;
  }

  void _revealSelectedSeg() {
    final id = _effectiveId;
    final ctx = id == null ? null : _segNodes[id]?.context;
    if (ctx == null || !ctx.mounted) return;
    Scrollable.ensureVisible(
      ctx,
      alignment: .5,
      duration: SbMotion.page,
      curve: SbMotion.expoOut,
    );
  }

  /// 用方向键进入分段控件时先落在已选的那一项（不然停留 400ms 会误切）
  void _onSegFocus(bool has) {
    if (!has) return;
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    if (!keys.contains(LogicalKeyboardKey.arrowDown) &&
        !keys.contains(LogicalKeyboardKey.arrowUp)) {
      return;
    }
    final sel = _effectiveId == null ? null : _segNodes[_effectiveId];
    if (sel == null || sel.hasPrimaryFocus || !sel.canRequestFocus) return;
    sel.requestFocus();
  }

  /// 标题区按下键：空 / 出错状态时直接落在第一个按钮上
  KeyEventResult _headKey(KeyEvent e) {
    if ((e is KeyDownEvent || e is KeyRepeatEvent) &&
        e.logicalKey == LogicalKeyboardKey.arrowDown &&
        sbNodeAlive(_stateNode) &&
        _stateNode.canRequestFocus) {
      _stateNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _openSort() {
    if (!_canSort) return;
    showSbSheet<void>(
      context,
      from: _sortKey.currentContext,
      width: 720,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SbSheetHeader(title: '排序方式', lead: '由服务器排序，会重新加载。'),
          SbOptionList(
            children: [
              for (final s in _sorts)
                SbOptionRow(
                  title: s.label,
                  selected: s == _sort,
                  autofocus: s == _sort,
                  debugLabel: 'sort-${s.name}',
                  onPressed: () {
                    closeSbLayers(ctx);
                    if (s == _sort) return;
                    setState(() {
                      _sort = s;
                      _backdropDone = false;
                    });
                    _remember();
                    SbToast.show(
                      '已按${s.label}排列',
                      icon: Icons.sort_rounded,
                      tone: SbTone.neutral,
                    );
                  },
                ),
            ],
          ),
        ],
      ),
    );
  }

  void _showBackdrop(VideoItem v) {
    if (_backdropDone) return;
    _backdropDone = true;
    if (!mounted || !_active) return;
    final f = FocusManager.instance.primaryFocus;
    // 焦点已经在某张卡片上时，背景由卡片自己设置
    if (f?.debugLabel?.startsWith('lib-card-') ?? false) return;
    final spec = privateBackdropOf(ref, v);
    if (spec != null) ref.read(stageBackdropProvider.notifier).show(spec);
  }

  void _maybeInitialFocus() {
    if (_initialFocusDone) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _initialFocusDone || !_active) return;
      if (_effectiveId == null || _segNodes[_effectiveId] == null) return;
      _initialFocusDone = true;
      if (sbPageHasNoFocus()) _focusSelectedSeg();
      _revealSelectedSeg();
    });
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final gutter = compact ? 48.0 : SbSize.gutter;
    final active = _active;
    final views = ref.watch(privateViewsProvider(_c));
    final list = views.valueOrNull;

    if (list == null) {
      _effectiveId = null;
      if (active) _shell?.setEntry(null);
      final failed = views.hasError && !views.isLoading;
      return _frame(
        compact: compact,
        gutter: gutter,
        seg: _segPlaceholder(failed ? '没有媒体库' : '正在加载媒体库'),
        summary: Text(failed ? '加载失败' : '正在加载', style: _summaryStyle),
        body: failed
            ? _state(
                key: 'lib-state-no-cats',
                icon: Icons.cloud_off_rounded,
                title: '没能加载媒体库',
                text: '无法连接“${_c.name}”，请检查服务器连接和账号权限。',
                label: '重试',
                onPressed: () => ref.invalidate(privateViewsProvider(_c)),
              )
            : LibraryGrid(
                feed: null,
                sort: LibrarySort.latest,
                categoryName: '',
                controller: _scroll,
              ),
      );
    }

    final names = <String, String>{
      if (list.any((i) => i.playable)) _rootId: '根目录',
      for (final v in list)
        if (!v.playable) v.id: v.title,
    };
    final ids = names.keys.toList();
    final effective = _viewId != null && names.containsKey(_viewId)
        ? _viewId!
        : ids.firstOrNull;
    _effectiveId = effective;
    for (final k in _segNodes.keys.toList()) {
      if (!names.containsKey(k)) _segNodes.remove(k)?.dispose();
    }

    if (effective == null) {
      if (active) _shell?.setEntry(null);
      return _frame(
        compact: compact,
        gutter: gutter,
        seg: _segPlaceholder('没有媒体库'),
        summary: Text('没有媒体库', style: _summaryStyle),
        body: _state(
          key: 'lib-state-no-cats',
          icon: Icons.video_library_outlined,
          title: '这个服务器没有可浏览的媒体库',
          text: '确认“${_c.name}”的账号能看到媒体库后再试一次。',
          label: '重试',
          onPressed: () => ref.invalidate(privateViewsProvider(_c)),
        ),
      );
    }

    final feeds = ref.watch(privateLibraryFeedsProvider);
    final parent = effective == _rootId ? null : effective;
    final feed = feeds.feed(_c, parent, _sort);
    final name = names[effective]!;
    final body = LibraryGrid(
      key: ValueKey('${_c.id}|$effective|${_sort.name}'),
      feed: feed,
      sort: LibrarySort.latest,
      categoryName: name,
      controller: _scroll,
      stateFocusNode: _stateNode,
      onUpFromTop: _focusSelectedSeg,
      onReload: _focusSelectedSeg,
      onItemsShown: _showBackdrop,
      errorText: (_) => '无法加载，请检查服务器连接和账号权限。',
      emptyText: '“$name”里还没有媒体，可以换个媒体库看看。',
    );

    final seg = Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _onSegFocus,
      child: SbSegmented<String>(
        options: ids,
        selected: effective,
        labelOf: (id) => names[id] ?? id,
        onSelected: _selectView,
        scrollable: true,
        debugLabelPrefix: 'lib-cat-',
        focusNodeOf: _segNode,
        onKeyEvent: (_, _, e) => _headKey(e),
      ),
    );
    if (active) {
      _maybeInitialFocus();
      _shell?.setEntry(_segNode(effective));
    }

    return _frame(
      compact: compact,
      gutter: gutter,
      seg: seg,
      summary: ListenableBuilder(
        listenable: feed,
        builder: (context, _) {
          final String text;
          if (feed.initialLoading) {
            text = '正在加载';
          } else if (feed.failed) {
            text = '加载失败';
          } else if (feed.empty) {
            text = '0 部';
          } else {
            final n = feed.total > 0 ? feed.total : feed.items.length;
            text = ['$n 部', if (_canSort) _sort.label].join('  ');
          }
          return Text(text, style: _summaryStyle);
        },
      ),
      body: body,
    );
  }

  Widget _frame({
    required bool compact,
    required double gutter,
    required Widget seg,
    required Widget summary,
    required Widget body,
  }) {
    final sort = _canSort
        ? Stack(
            key: _sortKey,
            clipBehavior: Clip.none,
            children: [
              SbRoundButton(
                icon: Icons.filter_list_rounded,
                tooltip: '排序',
                debugLabel: 'lib-filter',
                ensureVisible: false,
                onKeyEvent: (_, e) => _headKey(e),
                onPressed: _openSort,
              ),
              if (_sort != _sorts.first)
                const Positioned(
                  right: 4,
                  top: 4,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: SbColors.text,
                        shape: BoxShape.circle,
                        boxShadow: [
                          BoxShadow(color: Color(0x66000000), blurRadius: 6),
                        ],
                      ),
                      child: SizedBox(width: 12, height: 12),
                    ),
                  ),
                ),
            ],
          )
        : null;
    final Widget header;
    if (compact) {
      header = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 80,
            child: SbPageHeader(title: '片库', trailing: sort),
          ),
          const SizedBox(height: 14),
          Align(alignment: Alignment.centerLeft, child: seg),
        ],
      );
    } else {
      header = SizedBox(
        height: 80,
        child: LayoutBuilder(
          builder: (context, c) => SbPageHeader(
            title: '片库',
            trailing: SizedBox(
              width: (c.maxWidth - 200).clamp(0, double.infinity),
              child: Row(
                children: [
                  Expanded(
                    child: Align(alignment: Alignment.centerRight, child: seg),
                  ),
                  if (sort != null) ...[const SizedBox(width: 28), sort],
                ],
              ),
            ),
          ),
        ),
      );
    }
    return SbPageKeys(
      onMenu: () {
        if (!_canSort) return false;
        _openSort();
        return true;
      },
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(height: context.sbPageTop),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: header,
          ),
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 0),
            child: SizedBox(
              height: 34,
              child: Align(alignment: Alignment.centerLeft, child: summary),
            ),
          ),
          Expanded(child: body),
        ],
      ),
    );
  }

  Widget _segPlaceholder(String text) => ExcludeFocus(
    child: Glass(
      height: 68,
      radius: 34,
      padding: const EdgeInsets.symmetric(horizontal: 30),
      child: Center(
        widthFactor: 1,
        child: Text(
          text,
          style: SbText.label.copyWith(fontSize: 22, color: SbColors.text3),
        ),
      ),
    ),
  );

  Widget _state({
    required String key,
    required IconData icon,
    required String title,
    required String text,
    required String label,
    required VoidCallback onPressed,
  }) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(40, 100, 40, 60),
    child: LibraryStateView(
      key: ValueKey(key),
      icon: icon,
      tone: SbColors.bad,
      title: title,
      text: text,
      actions: [
        SbStateAction(
          label: label,
          icon: Icons.refresh_rounded,
          focusNode: _stateNode,
          debugLabel: 'lib-cats-retry',
          onPressed: onPressed,
        ),
      ],
    ),
  );
}

final _summaryStyle = SbText.sub.copyWith(fontSize: 24);
