part of 'private_section.dart';

class _CatalogPage extends ConsumerStatefulWidget {
  const _CatalogPage({
    required this.section,
    required this.active,
    required this.openFolder,
  });
  final PrivateSection section;
  final bool active;
  final void Function(PrivateItem, [FocusNode?]) openFolder;

  @override
  ConsumerState<_CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends ConsumerState<_CatalogPage> {
  final _entry = FocusNode(debugLabel: 'private-page-action');
  final _scroll = ScrollController();
  Listenable? _toTop;
  bool? _autofocus;

  PrivateConnection get _account => widget.section.connection;

  @override
  void initState() {
    super.initState();
    sbAfterFrame((_) {
      if (mounted && widget.active && _routeVisible(context)) {
        // 清除前一个公共片源的舞台图；私源的名称、片名不会送入封面解析器。
        ref
            .read(stageBackdropProvider.notifier)
            .show(
              const BackdropSpec(
                title: '',
                seed: 'private-media',
                lookup: false,
              ),
              instant: true,
            );
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _autofocus ??= sbPageMayAutofocus(context);
    final toTop = SbShellScope.maybeOf(context)?.toTop;
    if (toTop != _toTop) {
      _toTop?.removeListener(_onTop);
      _toTop = toTop?..addListener(_onTop);
    }
  }

  void _onTop() {
    if (widget.active && _scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _toTop?.removeListener(_onTop);
    _scroll.dispose();
    _entry.dispose();
    super.dispose();
  }

  Future<void> _play(PrivateItem item, [FocusNode? from]) async {
    if (PrivatePlayerScreen.showing) return;
    final origin = from ?? FocusManager.instance.primaryFocus;
    await context.push(
      '/private-player',
      extra: (connection: _account, item: item),
    );
    if (!mounted) return;
    _restore(origin);
  }

  void _restore(FocusNode? origin) {
    sbAfterFrame((_) {
      if (!mounted || !widget.active || !_routeVisible(context)) return;
      final current = FocusManager.instance.primaryFocus;
      // 期间用户已移到导航或另一张卡片：保持其主动选择。
      if (sbNodeAlive(current) && current is! FocusScopeNode) return;
      (sbNodeAlive(origin) && origin!.canRequestFocus ? origin : _entry)
          .requestFocus();
    });
  }

  Future<void> _details(PrivateItem item, {bool resume = false}) async {
    final origin = FocusManager.instance.primaryFocus;
    final store = ref.read(privateStoreProvider);
    final liked = store.favorites(_account.id).any((x) => x.id == item.id);
    ModalRoute<dynamic>? sheet;
    final action = await showSbSheet<_ItemAction>(
      context,
      width: 700,
      builder: (ctx) {
        sheet = ModalRoute.of(ctx);
        return _ItemSheet(
          connection: _account,
          item: item,
          liked: liked,
          resume: resume,
        );
      },
    );
    // pop 的 Future 在退场动画开始时就完成。等浮层释放焦点后才能删除触发卡片、
    // 进入下一级或推播放器，否则路由会尝试把焦点交给已卸载的卡片。
    await sheet?.completed;
    if (!mounted || action == null) return;
    if (action == _ItemAction.open) {
      if (item.playable) {
        await _play(item, origin);
      } else {
        widget.openFolder(item, origin);
      }
      return;
    }
    final saved = await togglePrivateFavorite(ref, _account, item);
    if (mounted && saved != null) _restore(origin);
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.section.path;
    final scope = SbShellScope.maybeOf(context);
    if (widget.active && scope?.section.path == path) scope?.setEntry(_entry);
    final compact = context.design.compact;
    final gutter = compact ? 40.0 : SbSize.safeX;
    String title;
    String action;
    IconData icon;
    VoidCallback activate;
    String? note;
    final slivers = <Widget>[];
    if (path == '/mine') {
      ref.watch(privateFavoriteRevisionProvider(_account.id));
      title = '我的媒体';
      action = '管理服务器';
      icon = Icons.dns_outlined;
      activate = () => context.go(privateSourcesLocation);
      _addContinue(slivers);
      final store = ref.watch(privateStoreProvider);
      slivers.addAll(
        _items('我的收藏', store.favorites(_account.id), '收藏的媒体会出现在这里。'),
      );
      slivers.addAll(
        _items('播放记录', store.history(_account.id), '还没有播放记录。', direct: true),
      );
    } else {
      title = '私人直播';
      note = '当前私人服务器暂不支持直播。';
      action = '切换片源';
      icon = Icons.swap_horiz_rounded;
      activate = () => showHomeSourcePicker(context);
    }
    final button = SbButton(
      label: action,
      icon: icon,
      focusNode: _entry,
      autofocus: widget.active && _autofocus!,
      onPressed: activate,
      onKeyEvent: (_, event) {
        if (scope != null &&
            event.logicalKey == LogicalKeyboardKey.arrowUp &&
            (event is KeyDownEvent || event is KeyRepeatEvent)) {
          scope.focusNav();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    );
    final heading = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          title == _account.name ? '私人服务器' : _account.name,
          style: SbText.meta,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        Text(
          title,
          style: compact ? SbText.h1 : SbText.pageTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(gutter, SbSize.pageTop, gutter, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(child: heading),
              const SizedBox(width: 20),
              button,
            ],
          ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 18),
              child: Text(note, style: SbText.body),
            ),
          const SizedBox(height: 22),
          Expanded(
            child: CustomScrollView(
              controller: _scroll,
              slivers: [
                ...slivers,
                const SliverToBoxAdapter(child: SizedBox(height: 90)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _addContinue(List<Widget> slivers) {
    final cont = privateContinue(ref, _account);
    slivers.addAll(
      _items(
        '继续观看',
        cont.items,
        cont.loading
            ? '正在同步服务器进度…'
            : cont.failed
            ? '未能同步服务器进度。'
            : '还没有看到一半的媒体。',
        direct: true,
        continuing: true,
      ),
    );
    if (cont.failed) {
      slivers.add(
        _retry('重试同步', () => ref.invalidate(privateResumeProvider(_account))),
      );
    }
  }

  Widget _retry(String label, VoidCallback retry) => SliverToBoxAdapter(
    child: Align(
      alignment: Alignment.centerLeft,
      child: SbButton(
        label: label,
        icon: Icons.refresh_rounded,
        onPressed: () {
          _entry.requestFocus();
          retry();
        },
      ),
    ),
  );

  List<Widget> _items(
    String label,
    List<PrivateItem> items,
    String empty, {
    bool direct = false,
    bool continuing = false,
  }) => [
    SliverToBoxAdapter(
      key: ValueKey(('section', label)),
      child: Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 18),
        child: Text(label, style: SbText.h3),
      ),
    ),
    if (items.isEmpty)
      SliverToBoxAdapter(
        key: ValueKey(('empty', label)),
        child: Text(empty, style: SbText.body),
      )
    else
      SliverGrid.builder(
        key: ValueKey(('items', label)),
        gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 510,
          mainAxisExtent: 146,
          crossAxisSpacing: 20,
          mainAxisSpacing: 16,
        ),
        itemCount: items.length,
        itemBuilder: (_, i) {
          final item = items[i];
          return _ItemTile(
            key: ValueKey(item.id),
            connection: _account,
            item: item,
            continuing: continuing,
            // 继续观看、播放记录直接播放；其他打开下一层（目录或详情页）
            onOpen: () =>
                direct && item.playable ? _play(item) : widget.openFolder(item),
            onMenu: () => _details(
              item,
              resume: continuing || (direct && !item.isFinished()),
            ),
            onPlay: item.playable ? () => _play(item) : null,
          );
        },
      ),
  ];
}
