part of 'source_manage_page.dart';

/// 当前分组：片源数量、同步状态、操作按钮、仓库和站点列表。
/// 每个站点只有一个遥控器停留点。
class _SourceGroupContents extends ConsumerStatefulWidget {
  final SourceGroup? group;
  final bool checking;
  final VoidCallback onCheck;
  final VoidCallback onRemoved;

  const _SourceGroupContents({
    super.key,
    required this.group,
    required this.checking,
    required this.onCheck,
    required this.onRemoved,
  });

  @override
  ConsumerState<_SourceGroupContents> createState() =>
      _SourceGroupContentsState();
}

class _SourceGroupContentsState extends ConsumerState<_SourceGroupContents> {
  bool _showProblems = false;
  String? _error;
  final _filterFocus = FocusNode(debugLabel: 'source-problem-filter');
  final _updateFocus = FocusNode(debugLabel: 'source-update');
  final _detailsFocus = FocusNode(debugLabel: 'source-sync-details');

  @override
  void dispose() {
    _filterFocus.dispose();
    _updateFocus.dispose();
    _detailsFocus.dispose();
    super.dispose();
  }

  Future<void> _showSyncDetails(SourceGroup group) async {
    await showSbSheet<void>(
      context,
      width: setSheetWidth(context, 980),
      builder: (_) => _SourceSyncDetails(url: group.url),
    );
    if (mounted) {
      final current = ref.read(sourceLibraryProvider).groups[group.url];
      if (SourceStorage.isBuiltIn(group.url) || current?.error != null) {
        _detailsFocus.requestFocus();
      } else {
        _updateFocus.requestFocus();
      }
    }
  }

  Future<void> _remove(SourceGroup group) async {
    final origin = FocusManager.instance.primaryFocus;
    final confirmed = await showSetConfirm(
      context,
      title: '移除配置源？',
      lead: '移除「${group.name}」，其他配置仍包含的片源会保留。',
      confirmLabel: '确认移除',
      cancelLabel: '保留配置源',
      destructive: true,
    );
    if (!mounted) return;
    origin?.requestFocus();
    if (!confirmed) return;
    try {
      await ref.read(sourceLibraryProvider.notifier).remove(group.url);
      // 移除分组时这个组件可能已经被卸载
      widget.onRemoved();
    } catch (error) {
      if (mounted) setState(() => _error = '移除失败：$error');
    }
  }

  void _focusActions() {
    if (_updateFocus.context != null) {
      _updateFocus.requestFocus();
    } else {
      _filterFocus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final library = ref.watch(sourceLibraryProvider);
    final health = ref.watch(sourceHealthProvider);
    final home = ref.watch(homeSitesProvider).firstOrNull;
    final canonical = {
      for (final site in library.allSites) site.identity: site,
    };
    final seen = <String>{};
    final group = widget.group;
    final sites = (group?.config?.sites ?? <Site>[])
        .where((site) => site.isVisible && seen.add(site.identity))
        .map((site) => canonical[site.identity] ?? site)
        .toList();
    final builtIn = group == null || SourceStorage.isBuiltIn(group.url);
    Future<void> refresh() =>
        ref.read(sourceLibraryProvider.notifier).refresh(group!.url);
    final problems = sites
        .where(
          (site) =>
              !site.isSupported ||
              health[site.api]?.status == SourceHealthStatus.unavailable,
        )
        .toList();
    final visible = _showProblems ? problems : sites;
    final androidOnly =
        !Site.supportsAndroidJar &&
        (group?.config?.sites.any(
              (site) => site.isJar && !site.isBuiltinSpider,
            ) ??
            false);
    final loading = group?.loading ?? false;
    final buttonHeight = compact ? SbSize.button : 60.0;

    final actions = <Widget>[
      if (group != null && (builtIn || group.error != null))
        SbButton(
          focusNode: _detailsFocus,
          label: builtIn ? '同步详情' : '错误详情',
          icon: Icons.info_outline_rounded,
          height: buttonHeight,
          over: GlassOver.content,
          onPressed: () => _showSyncDetails(group),
        ),
      if (!compact || sites.isNotEmpty)
        SbButton(
          debugLabel: 'source-action-检测全部',
          label: widget.checking ? '检测中…' : '检测全部',
          icon: Icons.network_check_rounded,
          height: buttonHeight,
          over: GlassOver.content,
          onPressed: widget.checking ? null : widget.onCheck,
        ),
      if (group != null)
        SbButton(
          key: const ValueKey('source-refresh'),
          focusNode: _updateFocus,
          label: loading
              ? '更新中…'
              : compact && group.needsInitialSync && group.error != null
              ? '重试更新'
              : builtIn
              ? (compact ? '更新片源' : '立即更新')
              : '更新配置',
          icon: Icons.sync_rounded,
          primary: group.needsInitialSync && group.error != null,
          height: buttonHeight,
          over: GlassOver.content,
          onPressed: loading ? null : refresh,
        ),
      if (!builtIn)
        SbButton(
          debugLabel: 'source-action-移除',
          label: '移除',
          icon: Icons.delete_outline_rounded,
          height: buttonHeight,
          over: GlassOver.content,
          onPressed: () => _remove(group),
        ),
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${sites.length} 个片源', style: SbText.rowTitle),
        const SizedBox(height: 6),
        Text(
          PlatformService.isMobile
              ? '点按启用或停用；长按设为首页片源、重新检测'
              : '按 OK 启用或停用；按菜单键（或长按 OK）设为首页片源、重新检测',
          style: SbText.sub.copyWith(color: SbColors.text3),
        ),
        if (builtIn && group != null) ...[
          const SizedBox(height: 8),
          _SourceSyncSummary(group: group),
        ],
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 20),
          Wrap(spacing: 16, runSpacing: 16, children: actions),
        ],
        if ((!builtIn && group.error != null) || _error != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(
              _error ?? group!.error!,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: SbText.sub.copyWith(color: SbColors.warn),
            ),
          ),
        if (group != null && group.warehouses.isNotEmpty) ...[
          const SizedBox(height: 24),
          _WarehousePicker(
            warehouses: group.warehouses,
            selectedUrl: group.warehouseUrl,
            loadingUrl: loading ? group.warehouseUrl : null,
            onSelect: (url) => ref
                .read(sourceLibraryProvider.notifier)
                .selectWarehouse(group.url, url),
          ),
        ],
        const SizedBox(height: 24),
        // 后台检测完成时保持站点顺序不变
        if (visible.isNotEmpty)
          SetGroup(
            children: [
              for (final site in visible)
                _SiteRow(
                  key: ValueKey(site.identity),
                  site: site,
                  origins: library
                      .originsFor(site.identity)
                      .map((g) => g.name)
                      .toList(),
                  health: health[site.api],
                  home: home?.identity == site.identity,
                  officiallyDisabled: library.isOfficiallyDisabled(
                    site.identity,
                  ),
                  onUpToActions: site == visible.first ? _focusActions : null,
                  onRestoreFallback: () {
                    if (mounted) _focusActions();
                  },
                ),
            ],
          ),
        // 第三方配置更新失败时只留报错；但本机跑不了它的插件时仍要说明，
        // 不然只看到「0 个片源」和一条报错，看不出真正原因
        if (visible.isEmpty &&
            (builtIn ||
                loading ||
                group.error == null ||
                group.warehouses.isNotEmpty ||
                androidOnly))
          Container(
            padding: EdgeInsets.symmetric(
              horizontal: 32,
              vertical: compact ? 32 : 40,
            ),
            decoration: BoxDecoration(
              color: SbColors.faint,
              borderRadius: BorderRadius.circular(30),
              border: Border.all(color: const Color(0x14FFFFFF)),
            ),
            child: Column(
              children: [
                Icon(
                  loading
                      ? Icons.hourglass_empty_rounded
                      : Icons.video_library_outlined,
                  size: 40,
                  color: SbColors.text3,
                ),
                const SizedBox(height: 14),
                Text(
                  loading
                      ? '正在加载片源…'
                      : _showProblems
                      ? '没有异常片源'
                      : group?.warehouses.isNotEmpty == true
                      ? '选择一个仓库，查看其中的片源'
                      : androidOnly
                      ? '此配置的片源仅支持 Android 手机和 Android TV'
                      : group?.needsInitialSync == true
                      ? compact
                            ? group?.error != null
                                  ? '官方片源暂未加载，请重试更新或添加配置源'
                                  : '更新官方片源后即可开始观看'
                            : '尚未获取官方片源，请选择「立即更新」'
                      : '这里还没有片源',
                  textAlign: TextAlign.center,
                  style: SbText.body,
                ),
                if (!loading && group == null)
                  Text(
                    '使用上方「添加 CMS / TVBox 配置」开始',
                    textAlign: TextAlign.center,
                    style: SbText.sub,
                  ),
              ],
            ),
          ),
        if (!compact || sites.isNotEmpty) ...[
          const SizedBox(height: 24),
          Align(
            alignment: Alignment.centerLeft,
            child: SbButton(
              focusNode: _filterFocus,
              label: _showProblems ? '显示全部片源' : '异常片源（${problems.length}）',
              icon: _showProblems
                  ? Icons.list_rounded
                  : Icons.report_gmailerrorred_rounded,
              primary: _showProblems,
              height: buttonHeight,
              over: GlassOver.content,
              onPressed: () => setState(() => _showProblems = !_showProblems),
            ),
          ),
        ],
      ],
    );
  }
}

/// 站点行（`.set-row`）：彩色字母图标、站点名、健康状态和测速，右侧是启用开关。
/// OK 直接启用 / 停用（原型 `srcToggle`）；菜单键或长按 OK 打开管理面板
/// （设为首页、启用 / 停用、重新检测）。
class _SiteRow extends ConsumerStatefulWidget {
  final Site site;
  final SourceHealth? health;
  final bool home;
  final bool officiallyDisabled;
  final List<String> origins;
  final VoidCallback? onUpToActions;
  final VoidCallback onRestoreFallback;

  const _SiteRow({
    super.key,
    required this.site,
    required this.health,
    required this.home,
    this.officiallyDisabled = false,
    this.origins = const [],
    required this.onRestoreFallback,
    this.onUpToActions,
  });

  @override
  ConsumerState<_SiteRow> createState() => _SiteRowState();
}

class _SiteRowState extends ConsumerState<_SiteRow> {
  bool _toggling = false;
  late final _focus = FocusNode(debugLabel: 'source-row-${widget.site.key}');

  @override
  void didUpdateWidget(covariant _SiteRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_focus.hasFocus) return;
    // 后台更新后行的位置可能变了但焦点没变：等布局完成，只在离开可视区时滚动
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_focus.hasFocus) return;
      final scrollable = Scrollable.maybeOf(context);
      final row = context.findRenderObject();
      final viewport = scrollable?.context.findRenderObject();
      if (scrollable == null || row is! RenderBox || viewport is! RenderBox) {
        return;
      }
      final top = row.localToGlobal(Offset.zero, ancestor: viewport).dy;
      if (top >= 0 && top + row.size.height <= viewport.size.height) return;
      scrollable.position.ensureVisible(
        row,
        alignment: 0.5,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOutCubic,
      );
    });
  }

  @override
  void deactivate() {
    if (_focus.hasFocus) {
      final fallback = widget.onRestoreFallback;
      WidgetsBinding.instance.addPostFrameCallback((_) => fallback());
    }
    super.deactivate();
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// OK：直接启用 / 停用。不能启用的片源原地回弹并说明原因
  Future<void> _toggle() async {
    final site = widget.site;
    if (!site.isSupported || widget.officiallyDisabled) {
      SbFocusRegistry.nudgePrimary(TraversalDirection.right);
      SbToast.show(
        widget.officiallyDisabled ? '该片源已由官方停用' : '这个片源的接口格式暂不支持，不能启用',
        icon: Icons.info_outline_rounded,
        tone: SbTone.neutral,
      );
      return;
    }
    if (_toggling) return;
    _toggling = true;
    try {
      await ref
          .read(sourceLibraryProvider.notifier)
          .setEnabled(site, !site.isEnabled);
    } catch (error) {
      SbToast.show(
        '操作失败：$error',
        icon: Icons.error_outline_rounded,
        tone: SbTone.bad,
      );
    } finally {
      _toggling = false;
    }
  }

  Future<void> _manage() async {
    final fallback = widget.onRestoreFallback;
    final identity = widget.site.identity;
    await showSbSheet<void>(
      context,
      width: setSheetWidth(context, 820),
      builder: (_) => _SiteActionsSheet(identity: identity),
    );
    if (mounted) {
      _focus.requestFocus();
    } else {
      fallback();
    }
  }

  @override
  Widget build(BuildContext context) {
    final site = widget.site;
    final status = !site.isSupported
        ? const _StatusLabel('暂不兼容', tone: SbDotTone.warn)
        : site.isBuiltinSpider
        ? const _StatusLabel('内置插件')
        : site.isJar
        ? const _StatusLabel('Android 本机插件')
        : SourceHealthBadge(
            widget.health ?? SourceHealth.unverified(message: '尚未检测'),
            speed: true,
          );
    return SbSettingRow(
      focusNode: _focus,
      leading: widget.home
          ? const SetIcon(
              icon: Icons.home_rounded,
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [Color(0xFF6AA8FF), Color(0xFF7A5CFF)],
              ),
            )
          : SetIcon(
              letter: _siteLetter(site),
              color: site.isSupported
                  ? _siteColor(site)
                  : const Color(0x33FFFFFF),
            ),
      title: site.name,
      subtitleWidget: Wrap(
        spacing: 16,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          status,
          if (widget.home) const Text('首页使用中'),
          if (widget.origins.length > 1)
            Text('来自 ${widget.origins.length} 份配置 · 重复已合并'),
        ],
      ),
      trailing: widget.officiallyDisabled
          ? const SbValueTrailing('官方已停用')
          : !site.isSupported
          ? const SbValueTrailing('不能启用')
          : SbSwitch(value: site.isEnabled),
      onPressed: _toggle,
      onMenu: _manage,
      onKeyEvent: (_, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.arrowUp &&
            widget.onUpToActions != null) {
          widget.onUpToActions!();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    );
  }
}

/// 站点管理面板：设为首页、启用 / 停用、重新检测。
class _SiteActionsSheet extends ConsumerStatefulWidget {
  final String identity;
  const _SiteActionsSheet({required this.identity});

  @override
  ConsumerState<_SiteActionsSheet> createState() => _SiteActionsSheetState();
}

class _SiteActionsSheetState extends ConsumerState<_SiteActionsSheet> {
  bool _saving = false;
  String? _error;

  Future<void> _save(Future<void> Function() action) async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await action();
    } catch (error) {
      if (mounted) setState(() => _error = '操作失败：$error');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    // A pageless sheet can outlive the public page that opened it.
    final library = ref.watch(activePrivateConnectionProvider) == null
        ? ref.watch(sourceLibraryProvider)
        : null;
    final site = library?.allSites
        .where((site) => site.identity == widget.identity)
        .firstOrNull;
    if (library == null || site == null) {
      return Column(
        key: const ValueKey('source-site-sheet'),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (library == null)
            const SbSheetHeader(title: '已切换到私人片源', lead: '返回后可管理私人服务器。')
          else
            const SbSheetHeader(title: '片源已移除', lead: '这个片源已不在任何配置里。'),
          SbButton(
            label: '返回',
            autofocus: ModalRoute.isCurrentOf(context) == true,
            expand: true,
            over: GlassOver.content,
            debugLabel: 'source-action-返回',
            onPressed: () => Navigator.pop(context),
          ),
        ],
      );
    }
    final health = ref.watch(sourceHealthProvider)[site.api];
    final home =
        ref.watch(homeSitesProvider).firstOrNull?.identity == site.identity;
    final controller = ref.read(sourceLibraryProvider.notifier);
    final officiallyDisabled = library.isOfficiallyDisabled(site.identity);
    final canUse =
        site.isSupported &&
        !officiallyDisabled &&
        health?.status != SourceHealthStatus.unavailable;
    final canToggle = site.isSupported && !officiallyDisabled && !_saving;
    final canCheck =
        !site.isJar && site.isSupported && !(health?.isPending ?? false);
    return Column(
      key: const ValueKey('source-site-sheet'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(
          title: site.name,
          lead: officiallyDisabled
              ? '该片源已由官方停用，后续配置恢复后可继续使用'
              : !site.isSupported
              ? '该接口格式或协议暂不支持'
              : site.isBuiltinSpider
              ? '由应用内置插件运行，所有设备可用'
              : site.isJar
              ? '由当前 Android 设备运行，选择内容时加载插件'
              : health == null
              ? '尚未检测，可以先检测片源是否可用'
              : [health.message, ?sourceSpeedText(health)].join(' · '),
        ),
        SbOptionList(
          children: [
            SbOptionRow(
              icon: Icons.home_outlined,
              title: home ? '首页使用中' : '设为首页片源',
              subtitle: '首页展示一个片源，搜索汇总所有已启用片源',
              selected: home,
              // 已是首页片源时第一行不可用，焦点放到「停用 / 启用」上
              autofocus: !home,
              disabled: !canUse || home || _saving,
              debugLabel: 'source-action-设为首页片源',
              onPressed: !canUse || home || _saving
                  ? null
                  : () => _save(() => controller.selectHome(site)),
            ),
            SbOptionRow(
              icon: site.isEnabled
                  ? Icons.toggle_on_outlined
                  : Icons.toggle_off_outlined,
              title: officiallyDisabled
                  ? '官方已停用'
                  : !site.isSupported
                  ? '暂不支持启用'
                  : site.isEnabled
                  ? '停用此片源'
                  : '启用此片源',
              subtitle: site.isEnabled ? '当前已启用，参与搜索' : '当前已停用，不参与搜索',
              showCheck: false,
              autofocus: home,
              disabled: !canToggle,
              debugLabel: 'source-action-启停',
              onPressed: canToggle
                  ? () => _save(
                      () => controller.setEnabled(site, !site.isEnabled),
                    )
                  : null,
            ),
            SbOptionRow(
              icon: Icons.network_check_rounded,
              title: health?.status == SourceHealthStatus.queued
                  ? '等待检测'
                  : health?.status == SourceHealthStatus.checking
                  ? '检测中…'
                  : '重新检测',
              showCheck: false,
              disabled: !canCheck,
              debugLabel: 'source-action-重新检测',
              trailing: health == null || site.isJar || !site.isSupported
                  ? null
                  : SourceHealthBadge(health),
              onPressed: canCheck
                  ? () => ref.read(sourceHealthProvider.notifier).refreshUrls([
                      site.api,
                    ])
                  : null,
            ),
          ],
        ),
        const SizedBox(height: 22),
        Text(
          '配置来源：${library.originsFor(site.identity).map((g) => g.name).join('、')}',
          style: SbText.sub.copyWith(color: SbColors.text2),
        ),
        if (_error != null) ...[
          const SizedBox(height: 10),
          Text(_error!, style: SbText.sub.copyWith(color: SbColors.bad)),
        ],
        const SizedBox(height: 24),
        Align(
          alignment: Alignment.centerRight,
          child: SbButton(
            label: '完成',
            icon: Icons.check_rounded,
            over: GlassOver.content,
            debugLabel: 'source-action-完成',
            onPressed: () => Navigator.pop(context),
          ),
        ),
      ],
    );
  }
}
