part of 'private_section.dart';

/// 「剩 21 分钟」（没有时长或已经到片尾时为空）
String? _left(PrivateItem e) {
  if (e.duration <= Duration.zero) return null;
  final left = ((e.duration - e.position).inMilliseconds / 60000).ceil();
  return left > 0 ? '剩 $left 分钟' : null;
}

/// 打开目录时的「返回」按钮：只给鼠标和触屏用（遥控器用返回键，焦点不停在
/// 这里，电视上不显示）
class _BackChip extends StatelessWidget {
  const _BackChip({required this.onPressed});
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    if (PlatformService.isTv) return const SizedBox.shrink();
    return ExcludeFocus(
      child: SbRoundButton(
        icon: Icons.arrow_back_rounded,
        tooltip: '返回上一级',
        debugLabel: 'private-back',
        ensureVisible: false,
        onPressed: onPressed,
      ),
    );
  }
}

// ═══════════════ 文件夹 ═══════════════

/// 文件夹（WebDAV 目录、合集、服务器上的普通文件夹）：和公共的单分类页同一套，
/// 标题 + 海报网格，按名称排列，滚到底自动加载下一页。
///
/// 里面只有一部片子（一部电影一个目录）时不显示只有一张卡片的网格，这一层
/// 直接是那部片子的详情页，返回键回到原来的文件夹卡片。
class _FolderPage extends ConsumerStatefulWidget {
  const _FolderPage({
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
  ConsumerState<_FolderPage> createState() => _FolderPageState();
}

class _FolderPageState extends ConsumerState<_FolderPage> {
  final _scroll = ScrollController();
  late final _feed = PrivateLibraryFeed(
    connection: widget.section.connection,
    parent: widget.item.id,
    sort: PrivateSort.name,
  );
  bool _wasActive = false;

  /// 里面唯一的那部片子（不是子文件夹）：这一层显示它的详情页
  PrivateItem? _only;

  /// 第一页回来之前先不画网格：很快回来、又只有一部片子时，不会先闪一下网格
  /// 骨架再换成详情页。等太久才显示网格的加载状态。
  bool _settled = false;
  Timer? _settle;

  @override
  void initState() {
    super.initState();
    _feed.addListener(_onFeed);
    _settle = Timer(const Duration(milliseconds: 350), () {
      if (mounted && !_settled) setState(() => _settled = true);
    });
    sbAfterFrame((_) {
      if (mounted && !_feed.started) _feed.loadMore(ref);
    });
  }

  void _onFeed() {
    if (!mounted || _feed.loading || _only != null) return;
    final only = _single();
    if (_settled && only == null) return;
    _settle?.cancel();
    setState(() {
      _settled = true;
      _only = only;
    });
  }

  PrivateItem? _single() {
    if (_feed.items.length != 1 || _feed.hasMore) return null;
    final item = privateTitleOf(_feed.items.single)?.item;
    return item == null || item.kind == MediaKind.folder ? null : item;
  }

  @override
  void dispose() {
    _settle?.cancel();
    _feed.removeListener(_onFeed);
    _scroll.dispose();
    _feed.dispose();
    super.dispose();
  }

  void _showBackdrop(VideoItem v) {
    if (!mounted || !widget.active) return;
    // 焦点已经在某张卡片上时，背景由卡片自己设置
    final f = FocusManager.instance.primaryFocus;
    if (f?.debugLabel?.startsWith('lib-card-') ?? false) return;
    final spec = privateBackdropOf(ref, v);
    if (spec != null) ref.read(stageBackdropProvider.notifier).show(spec);
  }

  @override
  Widget build(BuildContext context) {
    final only = _only;
    if (only != null) {
      return _TitlePage(
        key: ValueKey(('series', only.id)),
        section: widget.section,
        item: only,
        active: widget.active,
        up: widget.up,
      );
    }
    if (!_settled) return const SizedBox.shrink();
    final compact = context.design.compact;
    final gutter = compact ? 48.0 : SbSize.gutter;
    final active = widget.active;
    final scope = SbShellScope.maybeOf(context);
    // 从导航按下键：按位置落在最近的卡片上
    if (active && scope?.section.path == widget.section.path) {
      scope?.setEntry(null);
    }
    if (active && !_wasActive && _feed.items.isNotEmpty) {
      final first = _feed.items.first;
      sbAfterFrame((_) => _showBackdrop(first));
    }
    _wasActive = active;
    final c = widget.section.connection;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: SbSize.pageTop),
        Padding(
          padding: EdgeInsets.symmetric(horizontal: gutter),
          child: SizedBox(
            height: 80,
            child: SbPageHeader(
              title: widget.item.title,
              note: c.name,
              trailing: _BackChip(onPressed: widget.up),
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
                listenable: _feed,
                builder: (context, _) => Text(
                  _feed.initialLoading
                      ? '正在加载'
                      : _feed.failed
                      ? '加载失败'
                      : '${_feed.total > 0 ? _feed.total : _feed.items.length} 部',
                  style: SbText.sub.copyWith(fontSize: 24),
                ),
              ),
            ),
          ),
        ),
        Expanded(
          child: LibraryGrid(
            feed: _feed,
            sort: LibrarySort.latest,
            categoryName: widget.item.title,
            controller: _scroll,
            autofocusFirst: active,
            onItemsShown: _showBackdrop,
            errorText: (_) => '无法加载，请检查服务器连接和账号权限。',
            emptyText: '“${widget.item.title}”里还没有媒体。',
          ),
        ),
      ],
    );
  }
}
