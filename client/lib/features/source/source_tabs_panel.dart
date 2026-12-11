import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/private_media/adapters.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import '../private_media/private_connection_editor.dart';
import '../settings/settings_kit.dart';
import 'source_manage_page.dart';

/// 「公共片源」分页的编号。私人连接编号是随机 base64url，不会为空。
const _publicTab = '';

/// 设置 › 配置源：分页栏 + 「新增配置源」。
///
/// - 第一个分页「公共片源」：全部 CMS 接口、TVBox 配置和 OuonnkiTV 片源列表
///   （[SourceManagePage]）。
/// - 每个私人服务器（WebDAV / Emby / Jellyfin）单独一个分页：使用、编辑、删除。
/// - 「新增配置源」先选类型，认证保存后切到新的分页。
///
/// 正在使用的配置源在分页上带一个小圆点。使用私人服务器时公共片源保持休眠
/// （不读取配置目录、不检测片源），这时「公共片源」分页只提供「切回公共片源」。
/// 直播源不在这里：设置 › 直播源和直播页的「直播设置」单独管理，不跟着点播片源切换。
///
/// 焦点：请求 [entryFocusNode] 会落在当前分页上；分页上停留 400ms 或按 OK 切换。
class SourceTabsPanel extends ConsumerStatefulWidget {
  const SourceTabsPanel({
    super.key,
    this.entryFocusNode,
    this.preferPrivate = false,
    this.createAdapter = createPrivateAdapter,
  });

  final FocusNode? entryFocusNode;

  /// 从「管理私人连接」跳过来：用着公共片源时先显示第一个私人服务器分页；
  /// 一个私人服务器都没有时，第一次进入落在「新增配置源」上。只在创建时读取。
  final bool preferPrivate;
  final PrivateLoginAdapterFactory createAdapter;

  @override
  ConsumerState<SourceTabsPanel> createState() => _SourceTabsPanelState();
}

class _SourceTabsPanelState extends ConsumerState<SourceTabsPanel> {
  /// 用户选的分页；null 时跟随正在使用的配置源
  String? _tab;

  /// 上一次实际显示的分页（入口焦点据此落位）
  String _shown = _publicTab;
  final _nodes = <String, FocusNode>{};
  final _addFocus = FocusNode(debugLabel: 'source-tab-add');
  final _ownEntry = FocusNode(debugLabel: 'source-tabs-entry');
  bool _busy = false;

  /// 下一次从入口进来落在「新增配置源」上（[SourceTabsPanel.preferPrivate]）
  bool _entryToAdd = false;

  FocusNode get _entry => widget.entryFocusNode ?? _ownEntry;

  FocusNode _node(String id) => _nodes.putIfAbsent(
    id,
    () => FocusNode(
      debugLabel: id == _publicTab ? 'source-tab-public' : 'source-tab-$id',
    ),
  );

  @override
  void initState() {
    super.initState();
    _entry.addListener(_routeEntry);
    if (widget.preferPrivate &&
        ref.read(activePrivateConnectionProvider) == null) {
      final first = ref.read(privateStoreProvider).connections.firstOrNull;
      if (first == null) {
        _entryToAdd = true;
      } else {
        _tab = first.id;
      }
    }
  }

  @override
  void didUpdateWidget(covariant SourceTabsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.entryFocusNode != widget.entryFocusNode) {
      (oldWidget.entryFocusNode ?? _ownEntry).removeListener(_routeEntry);
      _entry.addListener(_routeEntry);
    }
  }

  @override
  void dispose() {
    _entry.removeListener(_routeEntry);
    for (final node in _nodes.values) {
      node.dispose();
    }
    _addFocus.dispose();
    _ownEntry.dispose();
    super.dispose();
  }

  void _routeEntry() {
    if (!_entry.hasPrimaryFocus) return;
    if (_entryToAdd) {
      _entryToAdd = false;
      _addFocus.requestFocus();
    } else {
      _node(_shown).requestFocus();
    }
  }

  /// 从分页内容按上键回到分页栏：落在当前分页上，不落在离得最近的「新增」上
  void _onAddFocus(bool focused) {
    if (!focused || SbFocusMotion.recent != TraversalDirection.up) return;
    final from = SbFocusMotion.recentFrom;
    // 只管本面板里的内容（分页栏下面）；入口直接送过来的焦点不改
    if (from == null ||
        _nodes.values.contains(from) ||
        !from.ancestors.contains(_entry)) {
      return;
    }
    final tab = _node(_shown);
    if (sbNodeAlive(tab) && tab.canRequestFocus) tab.requestFocus();
  }

  void _focusShownTab() {
    sbAfterFrame((_) {
      if (!mounted) return;
      final node = _node(_shown);
      if (sbNodeAlive(node) && node.canRequestFocus) node.requestFocus();
    });
  }

  // ─────────────── 操作 ───────────────

  Future<void> _use(PrivateConnection? c) async {
    if (_busy) return;
    _busy = true;
    final store = ref.read(privateStoreProvider);
    final revision = ref.read(privateSourceRevisionProvider.notifier);
    try {
      await store.select(c?.id);
      revision.state++;
      if (!mounted) return;
      SbToast.show(c == null ? '已切回公共片源' : '已切换到「${c.name}」', tone: SbTone.ok);
      // 切回公共片源时休眠提示换成配置源管理，原来那一行已经卸载
      if (c == null) _focusShownTab();
    } catch (_) {
      if (mounted) SbToast.show('切换失败，请重试', tone: SbTone.bad);
    } finally {
      _busy = false;
    }
  }

  Future<void> _add() async {
    if (_busy) return;
    final kind = await showSbSheet<PrivateKind>(
      context,
      width: setSheetWidth(context, 780),
      builder: (_) => const _KindSheet(),
    );
    if (!mounted || kind == null || _busy) return;
    _busy = true;
    String? id;
    try {
      id = await showPrivateConnectionEditor(
        context,
        ref,
        kind: kind,
        title: '新增 ${privateKindLabel(kind)} 配置源',
        createAdapter: widget.createAdapter,
      );
    } finally {
      _busy = false;
    }
    if (!mounted || id == null) return;
    final saved = id;
    final name = ref
        .read(privateStoreProvider)
        .connections
        .where((c) => c.id == saved)
        .firstOrNull
        ?.name;
    setState(() {
      _tab = saved;
      _shown = saved;
    });
    _focusShownTab();
    SbToast.show(name == null ? '配置源已新增' : '已新增配置源「$name」', tone: SbTone.ok);
  }

  Future<void> _edit(PrivateConnection c) async {
    if (_busy) return;
    _busy = true;
    String? id;
    try {
      id = await showPrivateConnectionEditor(
        context,
        ref,
        old: c,
        createAdapter: widget.createAdapter,
      );
    } finally {
      _busy = false;
    }
    if (!mounted || id == null) return;
    // 换了服务器或账号：原分页被新编号替换
    final saved = id;
    if (saved != c.id) {
      setState(() {
        _tab = saved;
        _shown = saved;
      });
      _focusShownTab();
    }
    SbToast.show('连接已保存', tone: SbTone.ok);
  }

  Future<void> _remove(PrivateConnection c) async {
    if (_busy) return;
    final yes = await confirmRemovePrivateConnection(context, c);
    if (!yes || !mounted || _busy) return;
    _busy = true;
    final store = ref.read(privateStoreProvider);
    final revision = ref.read(privateSourceRevisionProvider.notifier);
    try {
      await store.remove(c.id);
      revision.state++;
      await _forgetSearches(c.id);
      if (!mounted) return;
      // 回到正在使用的配置源（删的就是它时回到公共片源）
      setState(() => _tab = null);
      _focusShownTab();
      SbToast.show('已删除配置源「${c.name}」', tone: SbTone.ok);
    } catch (_) {
      if (mounted) SbToast.show('无法删除配置源，请重试', tone: SbTone.bad);
    } finally {
      _busy = false;
    }
  }

  /// 连接删掉后它的搜索记录也删掉（连接编号不会复用；删不掉不影响删除连接）
  Future<void> _forgetSearches(String id) async {
    try {
      await ref.read(searchHistoryStorageProvider).clearAccount(id);
    } catch (_) {}
  }

  // ─────────────── 界面 ───────────────

  @override
  Widget build(BuildContext context) {
    ref.watch(privateSourceRevisionProvider);
    final connections = ref.watch(privateStoreProvider).connections;
    final active = ref.watch(activePrivateConnectionProvider);
    final byId = {for (final c in connections) c.id: c};
    final ids = [_publicTab, ...byId.keys];
    final requested = _tab;
    final tab = requested != null && ids.contains(requested)
        ? requested
        : active?.id ?? _publicTab;
    _shown = tab;

    // 删掉的连接：释放它的分页节点；焦点在上面时落回当前分页
    final gone = _nodes.keys.where((id) => !ids.contains(id)).toList();
    if (gone.isNotEmpty) {
      final hadFocus = gone.any((id) => _nodes[id]!.hasFocus);
      final nodes = [for (final id in gone) _nodes.remove(id)!];
      sbAfterFrame((_) {
        for (final n in nodes) {
          n.dispose();
        }
      });
      if (hadFocus) _focusShownTab();
    }

    final using = active?.id ?? _publicTab;
    final bar = Row(
      children: [
        Flexible(
          child: SbSegmented<String>(
            key: const ValueKey('source-tabs'),
            options: ids,
            selected: tab,
            onSelected: (id) => setState(() => _tab = id),
            labelOf: (id) =>
                id == _publicTab ? '公共片源' : _short(byId[id]?.name ?? ''),
            iconOf: (id) => id == _publicTab
                ? Icons.public_rounded
                : _kindIcon(byId[id]!.kind),
            markOf: (id) => id == using,
            scrollable: true,
            over: GlassOver.content,
            focusNodeOf: _node,
          ),
        ),
        const SizedBox(width: 16),
        SbButton(
          // 手机上分页栏更挤：按钮只留「新增」
          label: context.design.compact ? '新增' : '新增配置源',
          icon: Icons.add_rounded,
          height: 68,
          over: GlassOver.content,
          focusNode: _addFocus,
          onFocusChange: _onAddFocus,
          onPressed: _add,
        ),
      ],
    );

    final Widget content;
    if (tab == _publicTab) {
      content = active == null
          ? const SourceManagePage(embedded: true, tabbed: true)
          : _dormantPublic(active);
    } else {
      final c = byId[tab]!;
      content = _privateTab(c, active: c.id == active?.id);
    }

    return Focus(
      focusNode: _entry,
      skipTraversal: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SetHeader(title: '配置源', lead: '直播源在「直播源」里单独管理。'),
          bar,
          const SizedBox(height: 30),
          KeyedSubtree(key: ValueKey(('source-tab', tab)), child: content),
        ],
      ),
    );
  }

  /// 使用私人服务器时的「公共片源」分页：不加载公共目录，只能切回来
  Widget _dormantPublic(PrivateConnection active) => SetGroup(
    children: [
      SbSettingRow(
        debugLabel: 'source-public-use',
        leading: const SetIcon(
          icon: Icons.public_rounded,
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF6AA8FF), Color(0xFF7A5CFF)],
          ),
        ),
        title: '切回公共片源',
        subtitle: '正在使用「${active.name}」，切回后才能管理 CMS 和 TVBox',
        trailing: const Icon(Icons.chevron_right_rounded, size: 30),
        onPressed: () => _use(null),
      ),
    ],
  );

  Widget _privateTab(PrivateConnection c, {required bool active}) {
    final kind = privateKindLabel(c.kind);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 24),
          child: Text(
            '$kind · ${_account(c)} @ ${c.base.host}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: SbText.sub.copyWith(height: 1.5),
          ),
        ),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'source-private-use',
              leading: SetIcon(
                icon: active ? Icons.check_rounded : _kindIcon(c.kind),
                color: _kindColor(c.kind),
              ),
              title: active ? '正在使用' : '使用这个服务器',
              // 直播源单独管理：换点播片源不影响直播
              subtitle: active
                  ? '首页、片库和搜索都来自这个服务器，直播不受影响'
                  : '首页、片库和搜索改为这个服务器的内容，直播不受影响',
              trailing: active
                  ? null
                  : const Icon(Icons.chevron_right_rounded, size: 30),
              onPressed: active ? null : () => _use(c),
            ),
            SbSettingRow(
              debugLabel: 'source-private-edit',
              leading: const SetIcon(icon: Icons.edit_outlined),
              title: '编辑',
              subtitle: '修改名称、地址、账号或密码',
              trailing: const Icon(Icons.chevron_right_rounded, size: 30),
              onPressed: () => _edit(c),
            ),
            SbSettingRow(
              debugLabel: 'source-private-remove',
              leading: const SetIcon(
                icon: Icons.delete_outline_rounded,
                color: Color(0xFFE5484D),
              ),
              title: '删除',
              subtitle: '只删除本机的登录信息和记录，不影响服务器',
              trailing: const Icon(Icons.chevron_right_rounded, size: 30),
              onPressed: () => _remove(c),
            ),
          ],
        ),
      ],
    );
  }
}

/// 「新增配置源」：选择私人服务器类型
class _KindSheet extends StatelessWidget {
  const _KindSheet();

  static const _all = [
    PrivateKind.emby,
    PrivateKind.jellyfin,
    PrivateKind.webdav,
    PrivateKind.magnet,
  ];

  @override
  Widget build(BuildContext context) {
    final kinds = privateKindsOnThisDevice();
    final order = [
      for (final k in _all)
        if (kinds.contains(k)) k,
    ];
    return Column(
      key: const ValueKey('source-kind-sheet'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(
          title: '新增配置源',
          lead: '登录信息只保存在本机。CMS 和 TVBox 请在「公共片源」里添加。',
        ),
        SbOptionList(
          scroll: true,
          children: [
            for (final kind in order)
              SbOptionRow(
                title: privateKindLabel(kind),
                subtitle: switch (kind) {
                  PrivateKind.emby ||
                  PrivateKind.jellyfin => '海报墙、分季剧集，进度同步到服务器',
                  PrivateKind.webdav => 'NAS、网盘，按文件夹浏览',
                  PrivateKind.magnet => '影视索引站，磁力边下边播（仅电脑）',
                },
                icon: _kindIcon(kind),
                autofocus: kind == order.first,
                showCheck: false,
                debugLabel: 'source-kind-${kind.name}',
                onPressed: () => Navigator.pop(context, kind),
              ),
          ],
        ),
      ],
    );
  }
}

IconData _kindIcon(PrivateKind kind) => switch (kind) {
  PrivateKind.webdav => Icons.folder_shared_outlined,
  PrivateKind.jellyfin || PrivateKind.emby => Icons.dns_outlined,
  PrivateKind.magnet => Icons.travel_explore_rounded,
};

Color _kindColor(PrivateKind kind) => switch (kind) {
  PrivateKind.webdav => const Color(0xFF4B8DFF),
  PrivateKind.jellyfin => const Color(0xFF8A6BFF),
  PrivateKind.emby => const Color(0xFF2FB58A),
  PrivateKind.magnet => const Color(0xFFE0913A),
};

String _account(PrivateConnection c) => c.kind == PrivateKind.magnet
    ? '无需账号'
    : c.username.isNotEmpty
    ? c.username
    : c.userId.isNotEmpty
    ? c.userId
    : '匿名账号';

/// 分页上的名称太长时截断（完整名称在分页内容里）
String _short(String name) {
  final chars = name.characters;
  return chars.length > 14 ? '${chars.take(13)}…' : name;
}
