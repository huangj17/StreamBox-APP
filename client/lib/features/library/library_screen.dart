import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/source_error_message.dart';
import '../../data/models/category.dart';
import '../../data/models/site.dart';
import '../../data/models/video_item.dart';
import '../../ui/backdrop.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/nav.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import 'library_data.dart';
import 'library_grid.dart';
import 'library_sheets.dart';
import '../../ui/page_keys.dart';

/// 片库（v3）：标题 + 分类分段控件（停留 400ms 切换）+ 片源 + 排序，下面是
/// 7 列海报网格，滚到底自动加载下一页。
///
/// 从首页「更多」进入时传 [initialCategory] 和 [site]（路由 extra 里的
/// `category` / `site`）：片库切到这个站点并选中这个分类。不传时恢复上次的
/// 选择，默认是首页站点的第一个分类（CMS 站点是「全部」）。
class LibraryScreen extends ConsumerStatefulWidget {
  const LibraryScreen({super.key, this.initialCategory, this.site});

  final Category? initialCategory;
  final Site? site;

  @override
  ConsumerState<LibraryScreen> createState() => _LibraryScreenState();
}

class _LibraryScreenState extends ConsumerState<LibraryScreen> {
  final _scroll = ScrollController();
  final _segNodes = <String, FocusNode>{};
  final _stateNode = FocusNode(debugLabel: 'lib-state-first');
  final _filterKey = GlobalKey();
  final _siteKey = GlobalKey();
  Listenable? _toTop;

  String? _siteKeySel;
  String? _catId;
  LibrarySort _sort = LibrarySort.latest;
  String? _year;
  bool _initialFocusDone = false;
  SbShellScope? _shell;
  bool _backdropDone = false;

  /// 本次构建算出来的当前分类（供按键处理用）
  String? _effectiveId;

  @override
  void initState() {
    super.initState();
    final mem = ref.read(librarySelectionProvider);
    _sort = mem.sort;
    _year = mem.year;
    if (widget.site != null || widget.initialCategory != null) {
      _siteKeySel = widget.site?.key ?? widget.initialCategory?.siteKey;
      _catId = widget.initialCategory?.id;
      _year = null;
    } else {
      _siteKeySel = mem.siteKey;
      _catId = mem.categoryId;
    }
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
    // 切走时旧页面还在淡出，也会收到带着新分区的外壳：只认片库的
    if (shell == null || shell.section == SbSection.library) _shell = shell;
  }

  @override
  void didUpdateWidget(LibraryScreen old) {
    super.didUpdateWidget(old);
    final c = widget.initialCategory;
    final s = widget.site;
    final changed =
        c?.id != old.initialCategory?.id ||
        c?.siteKey != old.initialCategory?.siteKey ||
        s?.key != old.site?.key;
    if (changed && (c != null || s != null)) {
      _siteKeySel = s?.key ?? c?.siteKey ?? _siteKeySel;
      _catId = c?.id;
      _year = null;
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

  void _onToTop() {
    if (_scroll.hasClients && _scroll.positions.length == 1) {
      _scroll.animateTo(0, duration: SbMotion.page, curve: SbMotion.expoOut);
    }
    _revealSelectedSeg();
  }

  void _remember() {
    ref.read(librarySelectionProvider.notifier).state = LibrarySelection(
      siteKey: _siteKeySel,
      categoryId: _catId,
      sort: _sort,
      year: _year,
    );
  }

  FocusNode _segNode(String id) =>
      _segNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'lib-cat:$id'));

  void _selectCategory(String id) {
    if (id == _effectiveId) return;
    setState(() => _catId = id);
    _remember();
  }

  void _retryCategories(Site site) {
    // 重试按钮会消失；把焦点先交还给仍然可用的分类。
    _focusSelectedSeg();
    if (ref.read(homeSitesProvider).any((s) => s.key == site.key)) {
      ref.invalidate(categoriesProvider);
    }
    ref.invalidate(libraryCategoriesProvider(site.key));
  }

  void _selectSite(Site site) {
    setState(() {
      _siteKeySel = site.key;
      _catId = null;
    });
    _remember();
    // 换站点后分类会重建：焦点交还给新的已选分类
    WidgetsBinding.instance.addPostFrameCallback((_) => _focusSelectedSeg());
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

  /// 从导航或别处用方向键进入分类控件时，先落在已选的那一项上（不然停留
  /// 400ms 会误切分类）。鼠标悬停不受影响。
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

  /// 标题区按下键：空 / 出错状态时直接落在第一个按钮上（状态页卸载后
  /// `context` 不会清空，要用 [sbNodeAlive]，不然下键被吞掉）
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

  void _openFilter() {
    showLibraryFilterSheet(
      context,
      from: _filterKey.currentContext,
      sort: _sort,
      year: _year,
      onSort: (s) {
        setState(() => _sort = s);
        _remember();
      },
      onYear: (y) {
        setState(() => _year = y);
        _remember();
      },
    );
  }

  void _openSites(List<Site> sites, Site current) {
    showLibrarySiteSheet(
      context,
      from: _siteKey.currentContext,
      sites: sites,
      current: current.key,
      onSelected: _selectSite,
    );
  }

  void _goSettings() {
    final shell = SbShellScope.maybeOf(context);
    if (shell != null) {
      shell.select(SbSection.settings, keepNav: false);
    } else {
      context.go('/settings');
    }
  }

  void _showBackdrop(VideoItem v) {
    if (_backdropDone) return;
    _backdropDone = true;
    if (!mounted || !TickerMode.valuesOf(context).enabled) return;
    final f = FocusManager.instance.primaryFocus;
    // 焦点已经在某张卡片上时，背景由卡片自己设置
    if (f?.debugLabel?.startsWith('lib-card-') ?? false) return;
    ref
        .read(stageBackdropProvider.notifier)
        .show(
          BackdropSpec(
            url: v.cover.trim().isEmpty ? null : v.cover,
            title: v.title,
            year: v.year,
          ),
        );
  }

  void _maybeInitialFocus() {
    if (_initialFocusDone) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _initialFocusDone) return;
      if (_effectiveId == null || _segNodes[_effectiveId] == null) return;
      _initialFocusDone = true;
      if (sbPageHasNoFocus()) _focusSelectedSeg();
      _revealSelectedSeg();
    });
  }

  @override
  Widget build(BuildContext context) {
    final cache = ref.watch(libraryFeedCacheProvider);
    final allSites = ref.watch(sitesProvider);
    cache.syncSites(allSites);
    final sites = allSites.where((s) => s.isSupported).toList();
    final extra = widget.site;
    if (extra != null && !sites.any((s) => s.key == extra.key)) {
      sites.add(extra);
    }
    final home = ref.watch(homeSitesProvider);
    final site =
        sites.where((s) => s.key == _siteKeySel).firstOrNull ??
        sites.where((s) => home.any((h) => h.key == s.key)).firstOrNull ??
        sites.firstOrNull;

    final compact = context.design.compact;
    final gutter = compact ? 48.0 : SbSize.gutter;

    if (site == null) {
      _effectiveId = null;
      return _frame(
        compact: compact,
        gutter: gutter,
        seg: null,
        site: null,
        sites: sites,
        summary: '没有可用的站点',
        body: _noSites(),
      );
    }

    final catsAsync = ref.watch(libraryCategoriesProvider(site.key));
    final cats = <Category>[
      if (siteHasAll(site)) libraryAllCategory(site),
      ...?catsAsync.valueOrNull,
    ];
    final init = widget.initialCategory;
    if (init != null &&
        init.siteKey == site.key &&
        !cats.any((c) => c.id == init.id)) {
      cats.insert(siteHasAll(site) ? 1 : 0, init);
    }
    final names = {for (final c in cats) c.id: c.name};
    final ids = names.keys.toList();
    final partialError = catsAsync.hasError && siteHasAll(site);
    final catsLoading =
        catsAsync.isLoading && !catsAsync.hasValue && !partialError;

    String? effective;
    if (_catId != null && names.containsKey(_catId)) {
      effective = _catId;
    } else if (_catId != null && catsLoading) {
      effective = null; // 等分类回来，避免先加载一遍「全部」
    } else {
      effective = ids.firstOrNull;
    }
    _effectiveId = effective;
    // 不用的焦点节点释放掉
    for (final k in _segNodes.keys.toList()) {
      if (!names.containsKey(k)) _segNodes.remove(k)?.dispose();
    }

    Widget body;
    String summary;
    LibraryFeed? summaryFeed;
    if (effective == null && !catsLoading) {
      summary = '没有分类';
      body = _noCategories(site, sites);
    } else if (effective == null) {
      summary = '正在加载';
      body = LibraryGrid(
        feed: null,
        sort: _sort,
        categoryName: '',
        controller: _scroll,
      );
    } else {
      final feed = cache.feed(site, effective, year: _year);
      final name = names[effective]!;
      summary = '';
      body = LibraryGrid(
        key: ValueKey('${site.key}|$effective|$_year'),
        feed: feed,
        sort: _sort,
        categoryName: name,
        controller: _scroll,
        stateFocusNode: _stateNode,
        onUpFromTop: _focusSelectedSeg,
        onReload: _focusSelectedSeg,
        onItemsShown: _showBackdrop,
        // 原型：「{站点}  连接超时…」
        errorText: (e) =>
            '${site.name.isEmpty ? site.key : site.name}  ${sourceErrorMessage(e)}',
        errorActions: [
          if (sites.length > 1)
            SbStateAction(
              label: '换片源',
              icon: Icons.swap_horiz_rounded,
              debugLabel: 'lib-switch-site',
              onPressed: () => _openSites(sites, site),
            ),
        ],
        emptyText: effective == libraryAllId
            ? '“${site.name}”里还没有片子。可以换一个片源，或者去设置里管理站点。'
            : '“${site.name}”的“$name”里还没有片子。可以看看全部片子，或者去设置里管理站点。',
        emptyActions: [
          if (effective != libraryAllId && names.containsKey(libraryAllId))
            SbStateAction(
              label: '查看全部',
              icon: Icons.apps_rounded,
              debugLabel: 'lib-all',
              onPressed: () {
                _selectCategory(libraryAllId);
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _focusSelectedSeg(),
                );
              },
            ),
          SbStateAction(
            label: '管理站点',
            icon: Icons.tune_rounded,
            debugLabel: 'lib-goset',
            onPressed: _goSettings,
          ),
        ],
      );
      summaryFeed = feed;
    }

    // 分类列表回来之前不显示分段控件：选项增减会让已经聚焦的那一项换位置
    final seg = ids.isEmpty || catsLoading
        ? _segPlaceholder(catsLoading ? '正在加载分类' : '没有分类')
        : Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onFocusChange: _onSegFocus,
            child: SbSegmented<String>(
              options: ids,
              selected: effective ?? ids.first,
              labelOf: (id) => names[id] ?? id,
              onSelected: _selectCategory,
              scrollable: true,
              debugLabelPrefix: 'lib-cat-',
              focusNodeOf: _segNode,
              onKeyEvent: (_, _, e) => _headKey(e),
            ),
          );
    if (ids.isNotEmpty && !catsLoading) _maybeInitialFocus();
    // 从导航按下键时落在已选的分类上（分类还没回来时按位置找最近的）
    _shell?.setEntry(
      ids.isEmpty || catsLoading ? null : _segNode(effective ?? ids.first),
    );

    return _frame(
      compact: compact,
      gutter: gutter,
      seg: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(child: seg),
          if (partialError) ...[
            const SizedBox(width: 28),
            SbButton(
              label: catsAsync.isLoading ? '正在加载分类' : '分类加载失败，重试',
              icon: Icons.refresh_rounded,
              height: 68,
              debugLabel: 'lib-cats-retry',
              ensureVisible: false,
              onKeyEvent: (_, e) => _headKey(e),
              onPressed: catsAsync.isLoading
                  ? null
                  : () => _retryCategories(site),
            ),
          ],
        ],
      ),
      site: site,
      sites: sites,
      summary: summary,
      summaryFeed: summaryFeed,
      body: body,
    );
  }

  Widget _frame({
    required bool compact,
    required double gutter,
    required Widget? seg,
    required Site? site,
    required List<Site> sites,
    required String summary,
    LibraryFeed? summaryFeed,
    required Widget body,
  }) {
    final buttons = <Widget>[
      if (site != null && sites.length > 1)
        SbButton(
          key: _siteKey,
          label: site.name.isEmpty ? site.key : site.name,
          icon: Icons.dns_rounded,
          height: 68,
          debugLabel: 'lib-site',
          ensureVisible: false,
          onKeyEvent: (_, e) => _headKey(e),
          onPressed: () => _openSites(sites, site),
        ),
      if (site != null)
        _FilterButton(
          key: _filterKey,
          active: _sort != LibrarySort.latest || _year != null,
          onKeyEvent: (_, e) => _headKey(e),
          onPressed: _openFilter,
        ),
    ];
    final spaced = <Widget>[
      for (var i = 0; i < buttons.length; i++) ...[
        if (i > 0 || (!compact && seg != null)) const SizedBox(width: 28),
        buttons[i],
      ],
    ];
    final Widget header;
    if (compact) {
      header = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            height: 80,
            child: SbPageHeader(
              title: '片库',
              trailing: Row(mainAxisSize: MainAxisSize.min, children: spaced),
            ),
          ),
          if (seg != null) ...[
            const SizedBox(height: 14),
            Align(alignment: Alignment.centerLeft, child: seg),
          ],
        ],
      );
    } else {
      header = SizedBox(
        height: 80,
        child: LayoutBuilder(
          builder: (context, c) => SbPageHeader(
            title: '片库',
            trailing: SizedBox(
              // 标题「片库」约 140 宽，剩下的给分类、片源和排序
              width: (c.maxWidth - 200).clamp(0, double.infinity),
              child: Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: seg ?? const SizedBox.shrink(),
                    ),
                  ),
                  ...spaced,
                ],
              ),
            ),
          ),
        ),
      );
    }
    return SbPageKeys(
      onMenu: () {
        if (site == null) return false;
        _openFilter();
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
              child: Align(
                alignment: Alignment.centerLeft,
                child: summaryFeed != null
                    ? _Summary(feed: summaryFeed, sort: _sort, year: _year)
                    : Text(summary, style: _summaryStyle),
              ),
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

  Widget _noSites() => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(40, 100, 40, 60),
    child: LibraryStateView(
      key: const ValueKey('lib-state-no-sites'),
      icon: Icons.link_rounded,
      title: '还没有启用任何站点',
      text: '片库的内容来自配置源里的站点。启用至少一个站点后，这里就会有内容。',
      actions: [
        SbStateAction(
          label: '去设置启用站点',
          icon: Icons.tune_rounded,
          focusNode: _stateNode,
          debugLabel: 'lib-goset',
          onPressed: _goSettings,
        ),
      ],
    ),
  );

  Widget _noCategories(Site site, List<Site> sites) => SingleChildScrollView(
    padding: const EdgeInsets.fromLTRB(40, 100, 40, 60),
    child: LibraryStateView(
      key: const ValueKey('lib-state-no-cats'),
      icon: Icons.category_outlined,
      tone: SbColors.bad,
      title: '没能加载分类',
      text: '“${site.name}”没有返回分类。可以再试一次，或者换一个片源。',
      actions: [
        SbStateAction(
          label: '重试',
          icon: Icons.refresh_rounded,
          focusNode: _stateNode,
          debugLabel: 'lib-cats-retry',
          onPressed: () => _retryCategories(site),
        ),
        if (sites.length > 1)
          SbStateAction(
            label: '换片源',
            icon: Icons.swap_horiz_rounded,
            debugLabel: 'lib-switch-site',
            onPressed: () => _openSites(sites, site),
          ),
      ],
    ),
  );
}

final _summaryStyle = SbText.sub.copyWith(fontSize: 24);

/// 「2345 部  最近更新」/「正在加载」/「加载失败」（`.lib-sum`）
class _Summary extends StatelessWidget {
  const _Summary({required this.feed, required this.sort, this.year});

  final LibraryFeed feed;
  final LibrarySort sort;
  final String? year;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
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
        text = ['$n 部', sort.label, if (year != null) '$year 年'].join('  ');
      }
      return Text(text, style: _summaryStyle);
    },
  );
}

/// 排序与筛选按钮（`lib-filter`）：用了非默认排序或年份时右上角带一个小圆点
class _FilterButton extends StatelessWidget {
  const _FilterButton({
    super.key,
    required this.active,
    required this.onPressed,
    this.onKeyEvent,
  });

  final bool active;
  final VoidCallback onPressed;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;

  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      SbRoundButton(
        icon: Icons.filter_list_rounded,
        tooltip: '排序与筛选',
        debugLabel: 'lib-filter',
        ensureVisible: false,
        onKeyEvent: onKeyEvent,
        onPressed: onPressed,
      ),
      if (active)
        const Positioned(
          right: 4,
          top: 4,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: SbColors.text,
                shape: BoxShape.circle,
                boxShadow: [BoxShadow(color: Color(0x66000000), blurRadius: 6)],
              ),
              child: SizedBox(width: 12, height: 12),
            ),
          ),
        ),
    ],
  );
}
