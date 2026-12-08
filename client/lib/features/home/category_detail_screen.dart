import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/network/source_error_message.dart';
import '../../data/models/category.dart';
import '../../data/models/site.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/layout.dart';
import '../../ui/tokens.dart';
import '../library/library_data.dart';
import '../library/library_grid.dart';
import '../library/library_sheets.dart';
import '../../ui/page_keys.dart';

/// 单个分类的全部片子（推入的页面，没有导航）：标题 + 排序与筛选 + 海报
/// 网格，滚到底自动加载下一页。和片库共用同一套网格、分页和失败重试。
///
/// 首页「更多」现在进入片库（选中这个分类）；这个页面保留给旧的 `/category`
/// 路由和外部入口。
class CategoryDetailScreen extends ConsumerStatefulWidget {
  final Category category;
  final Site site;

  const CategoryDetailScreen({
    super.key,
    required this.category,
    required this.site,
  });

  @override
  ConsumerState<CategoryDetailScreen> createState() =>
      _CategoryDetailScreenState();
}

class _CategoryDetailScreenState extends ConsumerState<CategoryDetailScreen> {
  final _filterNode = FocusNode(debugLabel: 'cat-filter');
  final _filterKey = GlobalKey();
  final _stateNode = FocusNode(debugLabel: 'cat-state-first');
  LibrarySort _sort = LibrarySort.latest;
  String? _year;

  @override
  void dispose() {
    _filterNode.dispose();
    _stateNode.dispose();
    super.dispose();
  }

  bool _focusFilter() {
    if (_filterNode.context == null) return false;
    _filterNode.requestFocus();
    return true;
  }

  void _openFilter() {
    showLibraryFilterSheet(
      context,
      from: _filterKey.currentContext,
      sort: _sort,
      year: _year,
      onSort: (s) => setState(() => _sort = s),
      onYear: (y) => setState(() => _year = y),
    );
  }

  KeyEventResult _filterKeyEvent(FocusNode _, KeyEvent e) {
    if ((e is KeyDownEvent || e is KeyRepeatEvent) &&
        e.logicalKey == LogicalKeyboardKey.arrowDown &&
        _stateNode.context != null &&
        _stateNode.canRequestFocus) {
      _stateNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final cache = ref.watch(libraryFeedCacheProvider);
    final feed = cache.feed(widget.site, widget.category.id, year: _year);
    final compact = context.design.compact;
    final gutter = compact ? 48.0 : SbSize.gutter;
    final siteName = widget.site.name.trim();

    return Scaffold(
      body: SbPageKeys(
        onMenu: () {
          _openFilter();
          return true;
        },
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(height: math.max(96, context.sbStatusBar + 24)),
            Padding(
              padding: EdgeInsets.symmetric(horizontal: gutter),
              child: SizedBox(
                height: 80,
                child: SbPageHeader(
                  title: widget.category.name,
                  note: siteName.isEmpty ? null : siteName,
                  trailing: SbRoundButton(
                    key: _filterKey,
                    icon: Icons.filter_list_rounded,
                    tooltip: '排序与筛选',
                    debugLabel: 'cat-filter',
                    focusNode: _filterNode,
                    ensureVisible: false,
                    onKeyEvent: _filterKeyEvent,
                    onPressed: _openFilter,
                  ),
                ),
              ),
            ),
            Padding(
              padding: EdgeInsets.fromLTRB(gutter, 6, gutter, 0),
              child: SizedBox(
                height: 34,
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: ListenableBuilder(
                    listenable: feed,
                    builder: (context, _) => Text(
                      _summary(feed),
                      style: SbText.sub.copyWith(fontSize: 24),
                    ),
                  ),
                ),
              ),
            ),
            Expanded(
              child: LibraryGrid(
                key: ValueKey(feed),
                feed: feed,
                sort: _sort,
                categoryName: widget.category.name,
                // 和片库一样：「{站点}  原因」
                errorText: (e) =>
                    '${siteName.isEmpty ? widget.site.key : siteName}  ${sourceErrorMessage(e)}',
                autofocusFirst: true,
                stateFocusNode: _stateNode,
                onUpFromTop: _focusFilter,
                onReload: _focusFilter,
                emptyActions: [
                  SbStateAction(
                    label: '返回',
                    icon: Icons.chevron_left_rounded,
                    debugLabel: 'cat-back',
                    onPressed: () => Navigator.of(context).maybePop(),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  String _summary(LibraryFeed f) {
    if (f.initialLoading) return '正在加载';
    if (f.failed) return '加载失败';
    if (f.empty) return '0 部';
    final n = f.total > 0 ? f.total : f.items.length;
    return ['共 $n 部', _sort.label, if (_year != null) '$_year 年'].join('  ');
  }
}
