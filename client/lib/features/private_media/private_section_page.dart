part of 'private_section.dart';

class _CatalogPage extends ConsumerStatefulWidget {
  const _CatalogPage({
    required this.section,
    required this.folder,
    required this.active,
    required this.openFolder,
    required this.up,
  });
  final PrivateSection section;
  final PrivateItem? folder;
  final bool active;
  final void Function(PrivateItem, [FocusNode?]) openFolder;
  final VoidCallback up;

  @override
  ConsumerState<_CatalogPage> createState() => _CatalogPageState();
}

class _CatalogPageState extends ConsumerState<_CatalogPage> {
  final _entry = FocusNode(debugLabel: 'private-page-action');
  final _scroll = ScrollController();
  Listenable? _toTop;
  bool? _autofocus;
  bool _listening = false;
  late String _query = widget.section.initialKeyword?.trim() ?? '';

  PrivateConnection get _account => widget.section.connection;
  bool get _inSearch =>
      widget.folder == null && widget.section.path == '/search';

  @override
  void initState() {
    super.initState();
    if (widget.folder == null) {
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
    } else {
      // 这是用户刚按确认打开的新目录，旧焦点已经被排除；加载中也能立即返回。
      sbAfterFrame((_) {
        if (mounted && widget.active && _routeVisible(context)) {
          _entry.requestFocus();
        }
      });
    }
    if (_inSearch && widget.section.voiceRequest != null) _queueVoice();
  }

  @override
  void didUpdateWidget(_CatalogPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_inSearch &&
        oldWidget.section.initialKeyword != widget.section.initialKeyword) {
      _query = widget.section.initialKeyword?.trim() ?? '';
    }
    if (_inSearch &&
        widget.section.voiceRequest != null &&
        oldWidget.section.voiceRequest != widget.section.voiceRequest) {
      _queueVoice();
    }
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

  void _queueVoice() => sbAfterFrame((_) {
    if (mounted && widget.active && _routeVisible(context)) _voice();
  });

  Future<void> _voice() async {
    if (_listening) return;
    _listening = true;
    try {
      final voice = ref.read(voiceInputProvider);
      final available = await voice.available();
      if (!mounted || !widget.active || !_routeVisible(context)) return;
      if (!available) {
        SbToast.show('这台设备不支持语音识别，请选择「输入片名」', icon: Icons.mic_off_outlined);
        return;
      }
      final text = await voice.listen();
      if (mounted && widget.active && _routeVisible(context) && text != null) {
        _submit(text);
      }
    } finally {
      _listening = false;
    }
  }

  Future<void> _input() async {
    final text = await showSbSheet<String>(
      context,
      width: 760,
      builder: (_) => _KeywordSheet(initial: _query),
    );
    if (mounted && text != null) _submit(text);
  }

  void _submit(String text) {
    setState(() => _query = text.trim());
    _onTop();
    _entry.requestFocus();
  }

  Future<void> _play(PrivateItem item, [FocusNode? from]) async {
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
    try {
      await store.toggleFavorite(_account.id, item);
      if (!mounted) return;
      ref.read(_favoriteRevision(_account.id).notifier).state++;
      SbToast.show(
        liked ? '已取消收藏' : '已加入当前账号的收藏',
        icon: Icons.favorite_border_rounded,
      );
      _restore(origin);
    } catch (_) {
      if (mounted) {
        SbToast.show('收藏未保存，请重试', icon: Icons.error_outline, tone: SbTone.bad);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final path = widget.section.path;
    final folder = widget.folder;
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
    if (folder != null || path == '/library' || path == '/') {
      title = folder?.title ?? (path == '/' ? _account.name : '私人片库');
      if (folder != null) {
        action = '返回上一级';
        icon = Icons.arrow_back_rounded;
        activate = widget.up;
      } else if (path == '/') {
        action = '切换片源';
        icon = Icons.swap_horiz_rounded;
        activate = () => showHomeSourcePicker(context);
      } else {
        action = '管理服务器';
        icon = Icons.dns_outlined;
        activate = () => context.go(privateSourcesLocation);
      }
      if (folder == null && path == '/') _addContinue(slivers, preview: true);
      final request = _directory((connection: _account, key: folder?.id));
      slivers.addAll(
        _list(
          folder != null ? '目录内容' : '媒体库',
          ref.watch(request),
          retry: () => ref.invalidate(request),
          empty: '这个目录还没有媒体。',
        ),
      );
    } else if (path == '/mine') {
      ref.watch(_favoriteRevision(_account.id));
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
    } else if (path == '/search') {
      title = '搜索私人片库';
      action = '输入片名';
      icon = Icons.keyboard_alt_outlined;
      activate = _input;
      note = _account.kind == PrivateKind.webdav
          ? 'WebDAV 仅搜索根目录下的视频文件名，不搜索子目录。'
          : '仅搜索当前服务器中此账号可见的媒体。';
      if (_query.isNotEmpty) {
        final request = _search((connection: _account, key: _query));
        slivers.addAll(
          _list(
            '“$_query”的结果',
            ref.watch(request),
            empty: '没有找到匹配的媒体，试试其他片名。',
            retry: () => ref.invalidate(request),
          ),
        );
      }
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
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        if (!_inSearch || !SbKeys.isVoice(event.logicalKey)) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) _voice();
        return KeyEventResult.handled;
      },
      child: Padding(
        padding: EdgeInsets.fromLTRB(gutter, SbSize.pageTop, gutter, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(child: heading),
                const SizedBox(width: 20),
                button,
                if (_inSearch &&
                    (ref.watch(voiceAvailableProvider).valueOrNull ??
                        false)) ...[
                  const SizedBox(width: 16),
                  SbRoundButton(
                    icon: Icons.mic_rounded,
                    tooltip: '语音搜索',
                    onPressed: _voice,
                  ),
                ],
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
      ),
    );
  }

  void _addContinue(List<Widget> slivers, {bool preview = false}) {
    ref.watch(privateCatalogRevisionProvider(_account.id));
    final remote = _account.kind == PrivateKind.webdav
        ? null
        : ref.watch(_resume(_account));
    // 空清单也是一次成功同步：其他设备可能已看完。本机 checkpoint 仅用于
    // WebDAV 或未取得最新清单时的回退，不能与已同步的清单合并。
    final items = remote != null && !remote.isLoading && !remote.hasError
        ? remote.requireValue
        : _localContinue(ref.watch(privateStoreProvider).history(_account.id));
    slivers.addAll(
      _items(
        '继续观看',
        preview ? items.take(4).toList() : items,
        remote?.isLoading == true
            ? '正在同步服务器进度…'
            : remote?.hasError == true
            ? '未能同步服务器进度。'
            : '还没有看到一半的媒体。',
        direct: true,
        continuing: true,
      ),
    );
    if (preview && items.length > 4) {
      slivers.add(
        SliverToBoxAdapter(
          child: Align(
            alignment: Alignment.centerLeft,
            child: SbButton(
              label: '查看全部续看',
              icon: Icons.chevron_right_rounded,
              onPressed: () => context.go('/mine'),
            ),
          ),
        ),
      );
    }
    if (remote != null && remote.hasError && !remote.isLoading) {
      slivers.add(_retry('重试同步', () => ref.invalidate(_resume(_account))));
    }
  }

  List<Widget> _list(
    String label,
    AsyncValue<List<PrivateItem>> value, {
    required String empty,
    required VoidCallback retry,
  }) {
    if (value.hasError) {
      return [
        ..._items(label, const [], '无法加载，请检查服务器连接和账号权限。'),
        _retry('重试', retry),
      ];
    }
    return _items(
      label,
      value.valueOrNull ?? const [],
      value.isLoading ? '正在加载…' : empty,
    );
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
            onOpen: () => !item.playable
                ? widget.openFolder(item)
                : direct
                ? _play(item)
                : _details(item),
            onMenu: () => _details(
              item,
              resume: continuing || (direct && !_finished(item)),
            ),
            onPlay: item.playable ? () => _play(item) : null,
          );
        },
      ),
  ];
}
