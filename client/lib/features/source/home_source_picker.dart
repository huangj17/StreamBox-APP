import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/locations.dart';
import '../../data/models/site.dart';
import '../../data/models/source_health.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/controls.dart';
import '../../ui/focus.dart';
import '../../ui/overlays.dart';
import '../home/providers/categories_provider.dart';
import 'providers/source_library_provider.dart';
import 'providers/source_provider.dart';

/// 首页和设置共用。
///
/// 「管理私人连接」关闭浮层后跳到设置 › 配置源的私人服务器分页
/// （[privateSourcesLocation]）；本来就在配置源里时传 `manage: false` 不显示这一行。
/// 其他选择关闭浮层后焦点回到原入口。
Future<void> showHomeSourcePicker(
  BuildContext context, {
  bool manage = true,
}) async {
  final router = GoRouter.maybeOf(context);
  final origin = FocusManager.instance.primaryFocus;
  final owner = ModalRoute.of(context);
  ModalRoute<dynamic>? sheet;
  final manageChosen = await showSbSheet<bool>(
    context,
    width: 820,
    builder: (context) {
      sheet = ModalRoute.of(context);
      return _HomeSourceSheet(manage: manage);
    },
  );
  await sheet?.completed;
  if (manageChosen == true) {
    // 换到设置分区，焦点交给配置源分页栏，不再回原入口
    router?.go(privateSourcesLocation);
    return;
  }
  // 站点写入可能先重建底页，Navigator 不一定还记得原来的行。
  // 切换模式时旧入口可能已卸载；这时从新页面登记的入口接着操作。
  sbAfterFrame((_) {
    if (owner?.isCurrent == false) return;
    final focus = FocusManager.instance;
    focus.applyFocusChangesIfNeeded();
    final current = focus.primaryFocus;
    if (sbNodeAlive(current) && current is! FocusScopeNode) return;
    if (sbNodeAlive(origin) &&
        origin is! FocusScopeNode &&
        origin!.canRequestFocus) {
      origin.requestFocus();
    } else if (current is FocusScopeNode) {
      SbFocusEscape.tryNoFocus(current, TraversalDirection.down);
    }
    focus.applyFocusChangesIfNeeded();
  });
}

class _HomeSourceSheet extends ConsumerStatefulWidget {
  const _HomeSourceSheet({required this.manage});

  /// 显示「管理私人连接」
  final bool manage;

  @override
  ConsumerState<_HomeSourceSheet> createState() => _HomeSourceSheetState();
}

class _HomeSourceSheetState extends ConsumerState<_HomeSourceSheet> {
  bool _saving = false;
  bool _showPublic = false;
  bool _loadingPublic = false;

  Future<void> _select({Site? site, String? connectionId}) async {
    if (_saving) return;
    _saving = true;
    final store = ref.read(privateStoreProvider);
    final revision = ref.read(privateSourceRevisionProvider.notifier);
    final sheet = ModalRoute.of(context)!;
    try {
      if (site != null) {
        await ref.read(sourceLibraryProvider.notifier).selectHome(site);
      }
      await store.select(connectionId);
      // 只弹出发起这次写入的浮层。即使用户已按返回，仍同步成功落盘的选择。
      if (mounted && sheet.isCurrent) Navigator.pop(context);
      revision.state++;
    } catch (_) {
      if (mounted && sheet.isCurrent) {
        SbToast.show('片源切换失败，请重试', tone: SbTone.bad);
      }
    } finally {
      _saving = false;
    }
  }

  Future<void> _browsePublic() async {
    if (_saving) return;
    // 展开后「下」应该进入刚插入的站点，而不是沿之前的方向键历史跳回账号。
    FocusTraversalGroup.maybeOf(
      context,
    )?.invalidateScopeData(FocusScope.of(context));
    setState(() => _showPublic = !_showPublic);
    if (!_showPublic || _loadingPublic) return;
    setState(() => _loadingPublic = true);
    try {
      await ref.read(sourceLibraryProvider.notifier).restore();
    } catch (_) {
      if (mounted) SbToast.show('公共站点未能加载，可切回公共模式后重试', tone: SbTone.bad);
    } finally {
      if (mounted) setState(() => _loadingPublic = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(privateSourceRevisionProvider);
    final connections = ref.watch(privateStoreProvider).connections;
    final active = ref.watch(activePrivateConnectionProvider);
    // 更换私人账号不需要初始化公共站点或启动健康检测。
    final showSites = active == null || _showPublic;
    final sites = showSites ? ref.watch(sitesProvider) : const <Site>[];
    final health = sites.isEmpty
        ? const <String, SourceHealth>{}
        : ref.watch(sourceHealthProvider);
    final current = active == null && sites.isNotEmpty
        ? ref.watch(homeSitesProvider).firstOrNull
        : null;
    bool available(Site s) =>
        health[s.api]?.status != SourceHealthStatus.unavailable;
    final first = sites.where(available).firstOrNull;
    return Column(
      key: const ValueKey('home-source-sheet'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(
          title: '切换片源',
          lead: '公共模式按所选站点推荐，搜索汇总已启用的可搜索站点。私人模式只浏览和搜索所选账号的媒体。',
        ),
        SbOptionList(
          scroll: true,
          children: [
            if (active != null || first == null)
              SbOptionRow(
                key: const ValueKey('public'),
                title: '公共片源',
                subtitle: active != null ? '切回公共模式' : '暂无可用的公共站点',
                icon: Icons.public_rounded,
                selected: active == null,
                autofocus: active == null,
                debugLabel: 'home-source-public',
                onPressed: () => _select(),
              ),
            if (active != null)
              SbOptionRow(
                key: const ValueKey('browse-public'),
                title: _showPublic ? '收起公共站点' : '选择公共站点',
                subtitle: !_showPublic || sites.isNotEmpty
                    ? null
                    : _loadingPublic
                    ? '正在加载…'
                    : '没有已启用的公共站点',
                icon: Icons.list_rounded,
                debugLabel: 'home-source-browse-public',
                onPressed: _browsePublic,
              ),
            for (final site in sites)
              SbOptionRow(
                key: ValueKey(('public', site.identity)),
                title: site.name,
                subtitle: available(site) ? '公共站点' : '当前不可用',
                icon: Icons.public_rounded,
                selected: current?.identity == site.identity,
                autofocus:
                    active == null &&
                    (current ?? first)?.identity == site.identity,
                disabled: !available(site),
                debugLabel: 'home-source-${site.key}',
                onPressed: available(site) ? () => _select(site: site) : null,
              ),
            for (final c in connections)
              SbOptionRow(
                key: ValueKey(('private', c.id)),
                title: c.name,
                subtitle:
                    '${_kindName(c.kind)} · ${_accountName(c)} · ${c.base.host}',
                icon: Icons.dns_outlined,
                selected: active?.id == c.id,
                autofocus: active?.id == c.id,
                debugLabel: 'home-source-private-${c.id}',
                onPressed: () => _select(connectionId: c.id),
              ),
            if (widget.manage)
              SbOptionRow(
                key: const ValueKey('manage-private'),
                title: '管理私人连接',
                icon: Icons.settings_outlined,
                debugLabel: 'home-source-manage-private',
                onPressed: () {
                  if (!_saving) Navigator.pop(context, true);
                },
              ),
          ],
        ),
      ],
    );
  }
}

String _kindName(PrivateKind kind) => switch (kind) {
  PrivateKind.webdav => 'WebDAV',
  PrivateKind.jellyfin => 'Jellyfin',
  PrivateKind.emby => 'Emby',
  PrivateKind.magnet => '磁力索引',
};

String _accountName(PrivateConnection c) => c.kind == PrivateKind.magnet
    ? '无需账号'
    : c.username.isNotEmpty
    ? c.username
    : c.userId.isNotEmpty
    ? c.userId
    : '匿名账号';

class HomeSourcePicker extends ConsumerWidget {
  const HomeSourcePicker({super.key, this.focusNode, this.showCurrent = true});

  final FocusNode? focusNode;
  final bool showCurrent;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    String label = '切换片源';
    if (showCurrent) {
      final active = ref.watch(activePrivateConnectionProvider);
      if (active != null) {
        label = '私人片源：${active.name} · ${_accountName(active)}';
      } else {
        final selected = ref.watch(homeSitesProvider).firstOrNull;
        if (selected != null) label = '首页片源：${selected.name}';
      }
    }
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: SbButton(
          icon: Icons.swap_horiz_rounded,
          label: label,
          debugLabel: 'home-source-picker',
          focusNode: focusNode,
          height: 60,
          onPressed: () => showHomeSourcePicker(context),
        ),
      ),
    );
  }
}
