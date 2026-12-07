import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/source_error_message.dart';
import '../../core/network/url_policy.dart';
import '../../core/platform/platform_service.dart';
import '../../core/router/locations.dart';
import '../../data/lan/phone_input_server.dart';
import '../../data/local/source_storage.dart';
import '../../data/models/site.dart';
import '../../data/models/source_health.dart';
import '../../data/models/warehouse.dart';
import '../../data/private_media/runtime.dart';
import '../../data/sources/source_parser.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../../widgets/tv_focus.dart';
import '../home/providers/categories_provider.dart';
import '../settings/settings_kit.dart';
import '../shared/phone_input_sheet.dart';
import 'home_source_picker.dart';
import 'providers/source_library_provider.dart';
import 'providers/source_provider.dart';

part 'source_manage_widgets.dart';
part 'source_group_widgets.dart';
part 'source_sync_widgets.dart';

const _sourceLead = '配置目录决定首页和搜索里能看到哪些站点，几份配置里重复的片源已自动合并。';

/// 配置源管理（v3）。
///
/// - 设置 › 配置源的「公共片源」分页里以 [embedded] + [tabbed] 方式嵌入（外面
///   的设置窗口负责滚动和返回键，标题和私人服务器由分页栏负责）。
/// - `/source` 单独推入时自带深色玻璃窗口和返回按钮。
///
/// 从上到下：首页片源 / 添加配置 → 配置源分组标签 → 当前分组的操作、仓库、
/// 站点列表 → 异常片源筛选。每个站点只有一个遥控器停留点，OK 打开管理面板。
class SourceManagePage extends ConsumerStatefulWidget {
  final bool embedded;

  /// 放在设置 › 配置源的分页里：不画标题，也不再列私人服务器入口
  final bool tabbed;

  /// 进入内容区时请求这个节点：焦点会被转到当前分组标签上
  final FocusNode? entryFocusNode;

  const SourceManagePage({
    super.key,
    this.embedded = false,
    this.tabbed = false,
    this.entryFocusNode,
  });

  @override
  ConsumerState<SourceManagePage> createState() => _SourceManagePageState();
}

class _SourceManagePageState extends ConsumerState<SourceManagePage> {
  bool _loading = false;
  String? _selectedGroup;
  final _addFocus = FocusNode(debugLabel: 'add-source');
  final _groupFocus = FocusNode(debugLabel: 'source-entry');
  final _groupNodes = <String, FocusNode>{};
  final _catalogRetryFocus = FocusNode(debugLabel: 'source-catalog-retry');

  FocusNode get _entryFocus => widget.entryFocusNode ?? _groupFocus;

  void _requestGroupFocus() {
    (_groupNodes[_selectedGroup] ?? _addFocus).requestFocus();
  }

  void _routeEntryFocus() {
    if (_entryFocus.hasPrimaryFocus) _requestGroupFocus();
  }

  /// 用方向键从上面（首页片源、分页栏）走进分组标签：落在已选的分组上，
  /// 不落在离得最近的那一个上
  void _onGroupFocus(String url, bool focused) {
    if (!focused || url == _selectedGroup) return;
    final from = SbFocusMotion.recentFrom;
    if (from == null || _groupNodes.values.contains(from)) return;
    final target = _groupNodes[_selectedGroup];
    if (target != null && sbNodeAlive(target) && target.canRequestFocus) {
      target.requestFocus();
    }
  }

  @override
  void initState() {
    super.initState();
    _entryFocus.addListener(_routeEntryFocus);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) ref.read(sourceLibraryProvider.notifier).restore();
    });
  }

  @override
  void didUpdateWidget(covariant SourceManagePage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryFocusNode != widget.entryFocusNode) {
      (oldWidget.entryFocusNode ?? _groupFocus).removeListener(
        _routeEntryFocus,
      );
      _entryFocus.addListener(_routeEntryFocus);
    }
  }

  @override
  void dispose() {
    _entryFocus.removeListener(_routeEntryFocus);
    for (final node in _groupNodes.values) {
      node.dispose();
    }
    _catalogRetryFocus.dispose();
    _addFocus.dispose();
    _groupFocus.dispose();
    super.dispose();
  }

  void _toast(String message, {bool error = false}) {
    if (!mounted) return;
    SbToast.show(
      message,
      icon: error ? Icons.error_outline_rounded : Icons.check_rounded,
      tone: error ? SbTone.bad : SbTone.ok,
    );
  }

  /// 添加配置源：电视上先弹二维码（手机粘贴地址，电视自动收到），也可以
  /// 改用电视输入；手机上直接输入。
  Future<void> _openAddSourceDialog() async {
    String? url;
    if (!DesignMetrics.of(context).mobile) {
      final phone = await showPhoneInputSheet(
        context,
        kind: PhoneInputKind.source,
        fallbackTitle: '在电视上输入地址',
        fallbackSubtitle: '用遥控器或键盘输入，也可以粘贴',
      );
      if (!mounted) return;
      if (phone == null) {
        _addFocus.requestFocus();
        return;
      }
      url = phone.text;
    }
    if (url == null) {
      url = await showSbSheet<String>(
        context,
        width: setSheetWidth(context, 860),
        builder: (_) => const _AddSourceSheet(),
      );
      url = url?.trim();
    }
    if (mounted) _addFocus.requestFocus();
    if (!mounted || url == null || url.isEmpty) return;
    try {
      if (SourceParser.isCmsApiUrl(url)) {
        UrlPolicy.requireCmsApiUrl(url);
      } else {
        if (UrlPolicy.isRetiredBridgeUrl(url)) {
          throw const FormatException(
            '旧 JAR Bridge 已停用，请在 Android 上导入原始 TVBox 配置',
          );
        }
        UrlPolicy.requireConfigUrl(url);
      }
      setState(() => _loading = true);
      await ref.read(sourceLibraryProvider.notifier).add(url);
      if (!mounted) return;
      final group = ref.read(sourceLibraryProvider).groups[url];
      setState(() => _selectedGroup = url);
      // 加载失败的分组会在重试按钮旁显示原因，这里不再重复提示
      if (group?.error == null) {
        final library = ref.read(sourceLibraryProvider);
        final imported =
            group?.config?.sites
                .where((s) => s.isVisible)
                .map((s) => s.identity)
                .toSet() ??
            <String>{};
        final shared = imported
            .where((id) => library.originsFor(id).length > 1)
            .length;
        _toast('配置源已添加 · ${imported.length - shared} 个新增 · $shared 个重复已合并');
      }
    } catch (error) {
      _toast('添加失败：${sourceErrorMessage(error)}', error: true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(sourceLibraryProvider);
    final health = ref.watch(sourceHealthProvider);
    final checking = health.values.any((h) => h.isPending);
    final groups = library.groups.values.toList();
    final previousSelection = _selectedGroup;
    final selected = library.groups[_selectedGroup] ?? groups.firstOrNull;
    _selectedGroup = selected?.url;
    final removedUrls = _groupNodes.keys
        .where((url) => !library.groups.containsKey(url))
        .toList();
    final removedFocus = removedUrls.any((url) => _groupNodes[url]!.hasFocus);
    final lostSelection =
        previousSelection != null &&
        !library.groups.containsKey(previousSelection);
    final fallback =
        removedFocus ||
        (lostSelection &&
            _entryFocus.hasFocus &&
            !_addFocus.hasFocus &&
            !_groupNodes.entries.any(
              (entry) =>
                  library.groups.containsKey(entry.key) && entry.value.hasFocus,
            )) ||
        (_catalogRetryFocus.hasFocus && library.catalogStatus?.error == null);
    for (final url in removedUrls) {
      final node = _groupNodes.remove(url)!;
      WidgetsBinding.instance.addPostFrameCallback((_) => node.dispose());
    }
    for (final group in groups) {
      _groupNodes.putIfAbsent(
        group.url,
        () => FocusNode(debugLabel: 'source-action-${group.name}'),
      );
    }
    if (fallback) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _requestGroupFocus();
      });
    }
    final home = ref.watch(homeSitesProvider).firstOrNull;
    final catalogError = library.catalogStatus;
    final showCatalogError =
        catalogError?.error != null &&
        !groups.any((group) => SourceStorage.isBuiltIn(group.url));

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.tabbed)
          Padding(
            padding: const EdgeInsets.only(bottom: 24),
            child: Text(_sourceLead, style: SbText.sub.copyWith(height: 1.5)),
          )
        else if (widget.embedded)
          const SetHeader(title: '配置源', lead: _sourceLead)
        else
          Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Text(_sourceLead, style: SbText.body.copyWith(height: 1.5)),
          ),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'source-home',
              leading: const SetIcon(
                icon: Icons.home_rounded,
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [Color(0xFF6AA8FF), Color(0xFF7A5CFF)],
                ),
              ),
              title: '首页片源',
              subtitle: '${library.activeSites.length} 个片源已启用 · 搜索汇总所有已启用片源',
              trailing: SbValueTrailing(home?.name ?? '暂无可用片源'),
              // 设置里的配置源本身就能管理私人服务器
              onPressed: () =>
                  showHomeSourcePicker(context, manage: !widget.embedded),
            ),
            SbSettingRow(
              focusNode: _addFocus,
              leading: const SetIcon(icon: Icons.add_rounded),
              title: _loading ? '正在添加…' : '添加 CMS / TVBox 配置',
              subtitle: '支持 CMS 接口、TVBox 配置和 OuonnkiTV 片源列表',
              disabled: _loading,
              trailing: const Icon(Icons.chevron_right_rounded, size: 30),
              onPressed: _loading ? null : _openAddSourceDialog,
            ),
          ],
        ),
        if (showCatalogError) ...[
          const SizedBox(height: 24),
          Text(
            '配置目录：${catalogError!.error}',
            style: SbText.sub.copyWith(color: SbColors.warn),
          ),
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: SbButton(
              label: catalogError.loading ? '正在更新目录…' : '重试配置目录',
              icon: Icons.sync_rounded,
              height: 60,
              over: GlassOver.content,
              focusNode: _catalogRetryFocus,
              onPressed: catalogError.loading
                  ? null
                  : () => ref
                        .read(sourceLibraryProvider.notifier)
                        .refresh(SourceStorage.officialUrl),
            ),
          ),
        ],
        if (groups.isNotEmpty) ...[
          const SetGroupTitle('配置源分组'),
          // 不懒加载：屏幕外的分组也要能用方向键走到
          SbRevealOnFocus(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              clipBehavior: Clip.none,
              padding: const EdgeInsets.symmetric(vertical: 6),
              child: Row(
                children: [
                  for (var index = 0; index < groups.length; index++) ...[
                    if (index > 0) const SizedBox(width: 14),
                    SbChip(
                      key: ValueKey(groups[index].url),
                      label: groups[index].name,
                      icon: Icons.folder_outlined,
                      on: selected?.url == groups[index].url,
                      trailing: selected?.url == groups[index].url
                          ? const Icon(Icons.check_rounded, size: 24)
                          : null,
                      over: GlassOver.content,
                      focusNode: _groupNodes[groups[index].url],
                      onFocusChange: (focused) =>
                          _onGroupFocus(groups[index].url, focused),
                      onPressed: () => setState(() {
                        _selectedGroup = groups[index].url;
                      }),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
        const SizedBox(height: 24),
        _SourceGroupContents(
          key: ValueKey(selected?.url),
          group: selected,
          checking: checking,
          onCheck: () => ref.read(sourceHealthProvider.notifier).refreshAll(),
          onRemoved: () {
            if (!mounted) return;
            setState(() => _selectedGroup = null);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _requestGroupFocus();
            });
          },
        ),
        if (!widget.tabbed) ...[
          const SetGroupTitle('私人媒体'),
          SbSettingRow(
            title: '管理私人服务器',
            subtitle: '添加 WebDAV、Emby 或 Jellyfin；选中后各页面切换到该账号',
            leading: const SetIcon(icon: Icons.dns_outlined),
            trailing: const Icon(Icons.chevron_right_rounded),
            onPressed: () => context.go(privateSourcesLocation),
          ),
        ],
      ],
    );

    final content = widget.embedded ? body : _standalone(context, body);
    return Focus(
      focusNode: _entryFocus,
      skipTraversal: true,
      autofocus: !widget.embedded && PlatformService.needsFocusSystem,
      child: content,
    );
  }

  /// `/source` 单独打开：深色玻璃窗口（手机为单列整页）
  Widget _standalone(BuildContext context, Widget body) {
    final header = Row(
      children: [
        SbRoundButton(
          icon: Icons.arrow_back_rounded,
          size: 56,
          tooltip: '返回',
          debugLabel: 'source-back',
          over: context.design.compact ? GlassOver.backdrop : GlassOver.content,
          onPressed: () => Navigator.maybePop(context),
        ),
        const SizedBox(width: 20),
        Expanded(
          child: Text(
            '配置源管理',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.h1,
          ),
        ),
      ],
    );
    if (context.design.compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(40, 60, 40, 0),
            child: header,
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(40, 28, 40, 80),
              child: body,
            ),
          ),
        ],
      );
    }
    final size = context.design.size;
    final width = math.min(1500.0, size.width - 2 * SbSize.safeX);
    return Stack(
      children: [
        Positioned(
          top: 60,
          bottom: 60,
          left: (size.width - width) / 2,
          width: width,
          // 玻璃只做背景（切换界面效果时玻璃内部会重建，内容不受影响）
          child: Stack(
            fit: StackFit.expand,
            children: [
              const Glass(dark: true, radius: 52),
              ClipRRect(
                borderRadius: BorderRadius.circular(52),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(44, 40, 56, 0),
                      child: Row(
                        children: [
                          Expanded(child: header),
                          const SbKeyHints([('OK', '管理'), ('返回', '上一级')]),
                        ],
                      ),
                    ),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.fromLTRB(56, 28, 56, 120),
                        child: body,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
