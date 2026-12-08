import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/video_item.dart';
import '../../ui/appearance.dart';
import '../../ui/backdrop.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/layout.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../private_media/private_titles.dart';
import '../shared/title_actions.dart';
import 'library_data.dart';

/// 海报网格的排布（`.grid`：7 列 200×300，列距 40，行距 82，
/// padding 40 120 160）。电脑窗口更宽时列数增加；手机上按 180 宽排列数
/// （竖屏三列，列距 20、行距 30），卡片撑满宽度。
@immutable
class LibraryGridMetrics {
  const LibraryGridMetrics._({
    required this.cols,
    required this.cardW,
    required this.cardH,
    required this.left,
    required this.right,
    required this.gapX,
    required this.gapY,
  });

  factory LibraryGridMetrics.of(BuildContext context, double width) {
    final compact = context.design.compact;
    final gutter = compact ? 48.0 : SbSize.gutter;
    final gapX = compact ? 20.0 : 40.0;
    final gapY = compact ? 30.0 : 82.0;
    // 手机竖屏画布约 720 宽：按 180 算能排三列（卡片约 195×292），
    // 两列时海报太大、一屏只有两行多
    final w = compact ? 180.0 : SbSize.gridPosterW;
    final avail = width - gutter * 2;
    final cols = ((avail + gapX) / (w + gapX)).floor().clamp(2, 14);
    if (compact) {
      final cardW = (avail - gapX * (cols - 1)) / cols;
      return LibraryGridMetrics._(
        cols: cols,
        cardW: cardW,
        cardH: cardW * 1.5,
        left: gutter,
        right: gutter,
        gapX: gapX,
        gapY: gapY,
      );
    }
    final used = cols * w + (cols - 1) * gapX;
    return LibraryGridMetrics._(
      cols: cols,
      cardW: w,
      cardH: SbSize.gridPosterH,
      left: gutter,
      right: (width - gutter - used).clamp(0, double.infinity),
      gapX: gapX,
      gapY: gapY,
    );
  }

  final int cols;
  final double cardW;
  final double cardH;
  final double left;
  final double right;
  final double gapX;
  final double gapY;

  SliverGridDelegate get delegate => SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: cols,
    mainAxisSpacing: gapY,
    crossAxisSpacing: gapX,
    mainAxisExtent: cardH,
  );
}

/// 片库 / 分类页的海报网格：骨架（加载中）、出错、空、分页加载。
///
/// 卡片：OK → 详情，播放键 → 直接播放，长按 OK / 菜单键 → 快捷菜单；焦点在
/// 哪张卡片上，舞台背景就换成哪部。竖向只做最小滚动（上 40 / 下 120）。
class LibraryGrid extends ConsumerStatefulWidget {
  const LibraryGrid({
    super.key,
    required this.feed,
    required this.sort,
    required this.categoryName,
    this.controller,
    this.onUpFromTop,
    this.onReload,
    this.stateFocusNode,
    this.errorActions = const [],
    this.errorText,
    this.emptyText,
    this.emptyActions = const [],
    this.autofocusFirst = false,
    this.onItemsShown,
  });

  /// null：还不知道加载哪个分类（分类列表加载中），显示骨架
  final TitleFeed? feed;
  final LibrarySort sort;
  final String categoryName;
  final ScrollController? controller;

  /// 第一行按上键：返回 true 表示已经把焦点交给页面标题区
  final bool Function()? onUpFromTop;

  /// 重新加载前调用（焦点在要被替换的按钮上时先交还给标题区）
  final VoidCallback? onReload;

  /// 空 / 出错状态第一个按钮的焦点（从标题区按下键直接落在它上面）
  final FocusNode? stateFocusNode;

  /// 出错时「重试」后面的按钮（换片源）
  final List<SbStateAction> errorActions;

  /// 出错时的说明（失败原因）；不传时是通用的「加载失败」
  final String Function(Object error)? errorText;
  final String? emptyText;
  final List<SbStateAction> emptyActions;

  /// 第一页回来时把焦点放在第一张卡片上（当前页面还没有焦点时）
  final bool autofocusFirst;

  /// 某个分类第一次显示出片子（页面用来设置背景）
  final ValueChanged<VideoItem>? onItemsShown;

  @override
  ConsumerState<LibraryGrid> createState() => _LibraryGridState();
}

class _LibraryGridState extends ConsumerState<LibraryGrid>
    with SingleTickerProviderStateMixin {
  late final AnimationController _enter = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 750),
    value: 1,
  );
  ScrollController? _own;
  TitleFeed? _feed;
  bool _hadItems = false;

  /// 每部片子一个焦点节点（按片子而不是位置），上下键直接在同一列里走：
  /// 不受方向遍历「原路返回」的影响，最后一行不满时落到最后一张。
  final _nodes = <String, FocusNode>{};

  /// 当前排好序的片子 key，和 [_nodes] 一起用来找上下一行的卡片
  List<String> _order = const [];

  ScrollController get _controller =>
      widget.controller ?? (_own ??= ScrollController());

  @override
  void initState() {
    super.initState();
    _attach(widget.feed);
  }

  @override
  void didUpdateWidget(LibraryGrid old) {
    super.didUpdateWidget(old);
    if (old.feed != widget.feed) {
      _attach(widget.feed);
    } else if (old.sort != widget.sort) {
      _resorted();
    }
  }

  /// 换了排序：片子整个换了顺序，滚回顶部重新播入场（原型 `libFill`）
  void _resorted() {
    final feed = _feed;
    if (feed == null || feed.items.isEmpty) return;
    if (!context.sbReduceMotion) _enter.forward(from: 0);
    // 构建中不能滚动（滚动通知会触发加载下一页）
    sbAfterFrame((_) {
      final c = _controller;
      if (mounted && c.hasClients && c.positions.length == 1) c.jumpTo(0);
    });
  }

  @override
  void dispose() {
    _feed?.removeListener(_onFeed);
    _enter.dispose();
    _own?.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  void _attach(TitleFeed? feed) {
    _feed?.removeListener(_onFeed);
    if (_nodes.isNotEmpty && !identical(_feed, feed)) {
      // 旧网格这一帧结束才卸载，节点等它卸载后再释放
      final old = List.of(_nodes.values);
      _nodes.clear();
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final n in old) {
          n.dispose();
        }
      });
    }
    _feed = feed;
    _hadItems = feed?.items.isNotEmpty ?? false;
    _enter.value = 1;
    if (feed == null) return;
    feed.addListener(_onFeed);
    // 新网格重新进入首屏失败的分类时再试；当前页只换排序则保留错误。
    if (!feed.started || feed.failed) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            identical(_feed, feed) &&
            (!feed.started || feed.failed)) {
          _load();
        }
      });
    } else if (_hadItems) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_feed, feed)) {
          widget.onItemsShown?.call(feed.items.first);
        }
      });
    }
  }

  void _onFeed() {
    if (!mounted) return;
    final feed = _feed!;
    if (!_hadItems && feed.items.isNotEmpty) {
      _hadItems = true;
      if (!context.sbReduceMotion) _enter.forward(from: 0);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(_feed, feed) && feed.items.isNotEmpty) {
          widget.onItemsShown?.call(feed.items.first);
        }
      });
    }
    if (feed.items.isEmpty) _hadItems = false;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) => _maybeFill());
  }

  void _load() {
    final feed = _feed;
    if (feed == null) return;
    feed.loadMore(ref);
  }

  /// 第一页撑不满一屏时（没有滚动就不会触发「滚到底」）继续加载
  void _maybeFill() {
    final feed = _feed;
    if (!mounted || feed == null) return;
    if (feed.loading || feed.error != null || !feed.hasMore) return;
    if (feed.items.isEmpty) return;
    final c = _controller;
    if (!c.hasClients || c.positions.length != 1) return;
    if (c.position.maxScrollExtent <= 0) _load();
  }

  bool _onScroll(ScrollNotification n) {
    if (n.metrics.axis == Axis.vertical && n.metrics.extentAfter < 800) {
      final feed = _feed;
      if (feed != null &&
          feed.hasMore &&
          !feed.loading &&
          feed.error == null &&
          feed.items.isNotEmpty) {
        _load();
      }
    }
    return false;
  }

  void _retry() {
    if (widget.onReload != null) {
      widget.onReload!();
    } else {
      FocusManager.instance.primaryFocus?.focusInDirection(
        TraversalDirection.up,
      );
    }
    _load();
  }

  FocusNode _nodeOf(String key) => _nodes.putIfAbsent(key, FocusNode.new);

  bool _focusAt(int index) {
    if (index < 0 || index >= _order.length) return false;
    final n = _nodes[_order[index]];
    if (!sbNodeAlive(n) || !n!.canRequestFocus) return false;
    n.requestFocus();
    return true;
  }

  /// 上下键：同一列的上一行 / 下一行；第一行按上交给 [LibraryGrid.onUpFromTop]，
  /// 最后一行按下交给默认遍历（底部的重试按钮）。
  KeyEventResult _cardKey(int i, int cols, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.arrowUp) {
      if (i < cols) {
        return (widget.onUpFromTop?.call() ?? false)
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      return _focusAt(i - cols)
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      final last = _order.length - 1;
      if (i ~/ cols >= last ~/ cols) return KeyEventResult.ignored;
      return _focusAt(math.min(i + cols, last))
          ? KeyEventResult.handled
          : KeyEventResult.ignored;
    }
    return KeyEventResult.ignored;
  }

  void _onCardFocus(VideoItem v, int index, int count, int cols) {
    ref
        .read(stageBackdropProvider.notifier)
        .show(
          privateBackdropOf(ref, v) ??
              BackdropSpec(
                url: v.cover.trim().isEmpty ? null : v.cover,
                title: v.title,
                year: v.year,
              ),
        );
    final feed = _feed;
    if (feed != null &&
        index >= count - cols * 2 &&
        feed.hasMore &&
        !feed.loading &&
        feed.error == null) {
      _load();
    }
  }

  static String _subtitle(VideoItem v) => [v.year, v.remarks]
      .whereType<String>()
      .map((s) => s.trim())
      .where((s) => s.isNotEmpty)
      .join('  ');

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, c) {
        final m = LibraryGridMetrics.of(context, c.maxWidth);
        final feed = _feed;
        if (feed == null || feed.initialLoading) return _skeleton(m);
        if (feed.failed) return _stateBox(_errorView());
        if (feed.empty) return _stateBox(_emptyView());
        return _grid(m, feed);
      },
    );
  }

  Widget _skeleton(LibraryGridMetrics m) => ExcludeFocus(
    child: GridView.builder(
      physics: const NeverScrollableScrollPhysics(),
      padding: EdgeInsets.fromLTRB(m.left, 40, m.right, 0),
      gridDelegate: m.delegate,
      itemCount: m.cols * 2,
      itemBuilder: (_, _) => SbSkeletonCard(width: m.cardW, height: m.cardH),
    ),
  );

  Widget _stateBox(Widget child) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(40, 100, 40, 60),
    child: child,
  );

  Widget _errorView() => LibraryStateView(
    key: const ValueKey('lib-state-error'),
    icon: Icons.cloud_off_rounded,
    tone: SbColors.bad,
    title: '没能加载“${widget.categoryName}”',
    text: widget.errorText != null && _feed?.error != null
        ? widget.errorText!(_feed!.error!)
        : '加载失败，请检查网络或片源状态',
    actions: [
      SbStateAction(
        label: '重试',
        icon: Icons.refresh_rounded,
        focusNode: widget.stateFocusNode,
        debugLabel: 'lib-retry',
        onPressed: _retry,
      ),
      ...widget.errorActions,
    ],
  );

  Widget _emptyView() {
    final actions = [
      for (var i = 0; i < widget.emptyActions.length; i++)
        i == 0
            ? SbStateAction(
                label: widget.emptyActions[i].label,
                icon: widget.emptyActions[i].icon,
                onPressed: widget.emptyActions[i].onPressed,
                debugLabel: widget.emptyActions[i].debugLabel,
                focusNode: widget.stateFocusNode,
              )
            : widget.emptyActions[i],
    ];
    return LibraryStateView(
      key: const ValueKey('lib-state-empty'),
      icon: Icons.grid_view_rounded,
      title: '这个分类暂时没有内容',
      text: widget.emptyText ?? '“${widget.categoryName}”里还没有片子，可以换个分类看看。',
      actions: actions,
    );
  }

  Widget _grid(LibraryGridMetrics m, TitleFeed feed) {
    final items = widget.sort.apply(List.of(feed.items));
    _order = [for (final v in items) _keyOf(v)];
    final index = <String, int>{
      for (var i = 0; i < _order.length; i++) _order[i]: i,
    };
    return NotificationListener<ScrollNotification>(
      onNotification: _onScroll,
      child: CustomScrollView(
        key: ValueKey(feed),
        controller: _controller,
        scrollCacheExtent: const ScrollCacheExtent.pixels(900),
        slivers: [
          SliverPadding(
            padding: EdgeInsets.fromLTRB(m.left, 40, m.right, 0),
            sliver: SliverGrid(
              gridDelegate: m.delegate,
              delegate: SliverChildBuilderDelegate(
                (context, i) => _card(items[i], i, items.length, m),
                childCount: items.length,
                findChildIndexCallback: (key) =>
                    key is ValueKey<String> ? index[key.value] : null,
              ),
            ),
          ),
          SliverToBoxAdapter(child: _footer(feed)),
        ],
      ),
    );
  }

  static String _keyOf(VideoItem v) => '${v.siteKey}|${v.id}';

  Widget _card(VideoItem v, int i, int count, LibraryGridMetrics m) {
    final key = _keyOf(v);
    final node = _nodeOf(key)..debugLabel = 'lib-card-$i';
    return KeyedSubtree(
      key: ValueKey<String>(key),
      child: _Entrance(
        animation: _enter,
        index: i,
        enabled: i < m.cols * 3,
        child: SbRevealOnFocus(
          padStart: 40,
          padEnd: 120,
          child: Builder(
            builder: (cardCtx) => SbPosterCard.poster(
              title: v.title,
              imageUrl: v.cover,
              image: privateArtworkOf(v),
              year: v.year,
              subtitle: _subtitle(v),
              width: m.cardW,
              height: m.cardH,
              titleSize: 22,
              focusNode: node,
              debugLabel: 'lib-card-$i',
              autofocus: widget.autofocusFirst && i == 0,
              onPressed: () => openTitle(context, ref, v),
              onPlay: () => playTitle(context, ref, v),
              onMenu: () => showTitleMenu(context, ref, v, from: cardCtx),
              onFocusChange: (f) {
                if (f) _onCardFocus(v, i, count, m.cols);
              },
              onKeyEvent: (_, e) => _cardKey(i, m.cols, e),
            ),
          ),
        ),
      ),
    );
  }

  Widget _footer(TitleFeed feed) {
    if (feed.loading) {
      return SizedBox(
        height: 160,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SizedBox(
                width: 26,
                height: 26,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: SbColors.text2,
                ),
              ),
              const SizedBox(width: 16),
              Text('正在加载更多', style: SbText.sub),
            ],
          ),
        ),
      );
    }
    if (feed.error != null) {
      return SizedBox(
        height: 200,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.cloud_off_rounded,
                size: 30,
                color: SbColors.text3,
              ),
              const SizedBox(width: 14),
              Text(
                '加载失败，请检查网络或片源状态',
                style: SbText.sub.copyWith(color: SbColors.text2),
              ),
              const SizedBox(width: 26),
              SbButton(
                label: '重试',
                icon: Icons.refresh_rounded,
                debugLabel: 'lib-more-retry',
                ensureVisible: false,
                onPressed: _retry,
              ),
            ],
          ),
        ),
      );
    }
    if (!feed.hasMore) {
      return SizedBox(
        height: 180,
        child: Center(
          child: Text('已经到底了  共 ${feed.items.length} 部', style: SbText.sub),
        ),
      );
    }
    return const SizedBox(height: 180);
  }
}

/// 片库的空 / 出错状态。
///
/// 第一个按钮的 autofocus 在状态页第一次出现时用 [sbPageMayAutofocus] 判断一次：
/// 导航停留切到片库时焦点留在导航上，晚到的失败页、空页不能把它抢走。从标题区
/// 按下键进入由页面自己处理（片库的 `_headKey`）。
class LibraryStateView extends StatefulWidget {
  const LibraryStateView({
    super.key,
    required this.icon,
    required this.title,
    this.tone,
    this.text,
    this.actions = const [],
  });

  final IconData icon;
  final Color? tone;
  final String title;
  final String? text;
  final List<SbStateAction> actions;

  @override
  State<LibraryStateView> createState() => _LibraryStateViewState();
}

class _LibraryStateViewState extends State<LibraryStateView> {
  bool? _autofocus;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _autofocus ??= sbPageMayAutofocus(context);
  }

  @override
  Widget build(BuildContext context) => SbStateView(
    icon: widget.icon,
    tone: widget.tone,
    title: widget.title,
    text: widget.text,
    actions: [
      for (final a in widget.actions)
        SbStateAction(
          label: a.label,
          icon: a.icon,
          onPressed: a.onPressed,
          focusNode: a.focusNode,
          debugLabel: a.debugLabel,
          autofocus: _autofocus! && a.autofocus,
        ),
    ],
  );
}

/// 换分类、换排序后卡片依次上浮、放大、淡入（原型 `libFill` 的 stagger）
class _Entrance extends StatelessWidget {
  const _Entrance({
    required this.animation,
    required this.index,
    required this.enabled,
    required this.child,
  });

  final AnimationController animation;
  final int index;
  final bool enabled;
  final Widget child;

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: animation,
    builder: (context, child) {
      var t = 1.0;
      if (enabled && animation.isAnimating) {
        final ms = animation.value * 750;
        final delay = (index * 15).clamp(0, 400).toDouble();
        t = SbMotion.expoOut.transform(((ms - delay) / 350).clamp(0.0, 1.0));
      }
      return Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 40 * (1 - t)),
          child: Transform.scale(scale: .9 + .1 * t, child: child),
        ),
      );
    },
    child: child,
  );
}
