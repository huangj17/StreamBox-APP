import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

import '../../core/image/image_cache_manager.dart';
import '../../core/network/url_policy.dart';
import '../../core/platform/platform_service.dart';
import '../../data/cover/providers.dart';
import '../../data/danmaku/danmaku_api.dart' show DanmakuServer;
import '../../data/local/danmaku_settings.dart';
import '../../data/magnet/magnet_providers.dart';
import '../../data/magnet/magnet_settings.dart';
import '../../ui/appearance.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/nav.dart' show SbSection;
import '../../ui/overlays.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import '../live/live_subscriptions_screen.dart';
import '../magnet/magnet_format.dart';
import '../source/source_tabs_panel.dart';
import '../update/app_update_controller.dart';
import '../update/app_update_widgets.dart';
import 'settings_kit.dart';

part 'settings_panels.dart';

/// 设置（v3）：外壳里的一级页面。
///
/// 电视 / 电脑：深色玻璃大窗口（top 150、bottom 60、宽 1500、r52），左侧 400 宽
/// 的分区栏，右侧当前分区的内容。
/// - 焦点在分区上停留 400ms（或按 OK）就切换分区，焦点留在左栏。
/// - 左栏按右键进入内容（回到上次停留的位置）；内容里按左键走到头回到左栏。
/// - 返回键：内容 → 左栏当前分区 → 交给外壳（导航 → 首页）。
///
/// 手机（`context.design.compact`）：单列，分区列表 → 进入分区内容，返回键回到列表。
class SettingsScreen extends ConsumerStatefulWidget {
  const SettingsScreen({super.key, this.privateSources = false});

  /// 从「管理私人连接」「管理服务器」跳过来（`privateSourcesLocation`）：
  /// 直接打开配置源，焦点进到分页栏，落在私人服务器分页上
  final bool privateSources;

  @override
  ConsumerState<SettingsScreen> createState() => _SettingsScreenState();
}

enum _Section {
  source(
    '配置源',
    '公共片源，WebDAV、Emby、Jellyfin 服务器',
    Icons.link_rounded,
    Color(0xFF4B8DFF),
  ),
  // 直播源和点播片源分开管理：换点播片源不影响直播
  live('直播源', 'M3U 直播订阅，和点播片源分开', Icons.live_tv_rounded, Color(0xFFF2557A)),
  player(
    '播放',
    '硬件解码、默认播放速度',
    Icons.play_circle_outline_rounded,
    Color(0xFFFF7A59),
  ),
  look('外观', '玻璃材质、界面效果、动态效果', Icons.water_drop_outlined, Color(0xFF8A6BFF)),
  cover('封面补全', 'TMDB 与封面缓存', Icons.image_search_rounded, Color(0xFF2FB58A)),
  about('关于', '版本、应用更新与存储', Icons.info_outline_rounded, Color(0xFF7D8796));

  const _Section(this.label, this.summary, this.icon, this.color);

  final String label;

  /// 手机分区列表里的说明
  final String summary;
  final IconData icon;
  final Color color;
}

class _SettingsScreenState extends ConsumerState<SettingsScreen> {
  /// 当前分区（宽屏左栏选中的那一项）
  _Section _section = _Section.source;

  /// 手机：正在查看的分区；null 为分区列表
  _Section? _open;

  late final Map<_Section, FocusNode> _side = {
    for (final s in _Section.values)
      s: FocusNode(debugLabel: 'settings-nav-${s.name}'),
  };
  final _content = FocusNode(
    debugLabel: 'settings-content',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _sourceEntry = FocusNode(debugLabel: 'source-entry');
  final _scrolls = <_Section, ScrollController>{};

  /// 内容区里上次停留的位置（切换分区时清掉，和原型 `F.mem.set` 一致）
  FocusNode? _mem;
  Timer? _dwell;

  /// 最近一次是鼠标在左栏上移动：鼠标悬停带来的焦点不触发停留切换
  bool _pointer = false;
  bool _inContent = false;
  SbShellScope? _shell;

  /// 配置源先显示私人服务器分页（只对跳过来后的第一次有效，换了分区就作废）
  bool _preferPrivate = false;

  bool get _compact => context.design.compact;
  _Section get _shown => _compact ? (_open ?? _section) : _section;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_onFocusChange);
    HardwareKeyboard.instance.addHandler(_onHardwareKey);
    if (widget.privateSources) {
      _section = _Section.source;
      _open = _Section.source;
      _preferPrivate = true;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_autofocusDecided) {
      _autofocusDecided = true;
      _mayAutofocus = sbPageMayAutofocus(context);
      // 跳过来的：焦点不落在左栏，直接进配置源的分页栏
      if (widget.privateSources) {
        _mayAutofocus = false;
        if (PlatformService.needsFocusSystem) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _shown == _Section.source) _enterContent();
          });
        }
      }
    }
    final shell = SbShellScope.maybeOf(context);
    // 切到别的分区时外壳会先带着新分区重建一次：只认设置分区的外壳
    if (shell != null && shell.section == SbSection.settings) {
      if (!identical(shell, _shell)) {
        _shell?.toTop.removeListener(_toTop);
        shell.toTop.addListener(_toTop);
      }
      _shell = shell;
      _registerEntry();
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_onFocusChange);
    HardwareKeyboard.instance.removeHandler(_onHardwareKey);
    _dwell?.cancel();
    _shell?.toTop.removeListener(_toTop);
    _shell?.setEntry(null);
    for (final n in _side.values) {
      n.dispose();
    }
    for (final c in _scrolls.values) {
      c.dispose();
    }
    _content.dispose();
    _sourceEntry.dispose();
    super.dispose();
  }

  // ─────────────── 焦点 ───────────────

  bool _onHardwareKey(KeyEvent event) {
    _pointer = false;
    return false;
  }

  bool _isInContent(FocusNode? node) =>
      node != null && node != _content && node.ancestors.contains(_content);

  void _onFocusChange() {
    final p = FocusManager.instance.primaryFocus;
    final inside = _isInContent(p);
    if (inside) _mem = p;
    if (inside != _inContent && mounted) setState(() => _inContent = inside);
  }

  /// 从导航按下键时落在当前分区上（手机打开某个分区后按位置找最近的）
  void _registerEntry() {
    final shell = _shell;
    if (shell == null) return;
    shell.setEntry(_compact && _open != null ? null : _side[_section]);
  }

  void _toTop() {
    final c = _scrolls[_shown];
    if (c != null && c.hasClients) c.jumpTo(0);
  }

  ScrollController _scrollOf(_Section s) =>
      _scrolls.putIfAbsent(s, ScrollController.new);

  void _onSideFocus(_Section s, bool focused) {
    _dwell?.cancel();
    if (!focused || _compact || _pointer || s == _section) return;
    _dwell = Timer(const Duration(milliseconds: 400), () {
      if (mounted && _side[s]!.hasPrimaryFocus) _select(s);
    });
  }

  void _select(_Section s) {
    _dwell?.cancel();
    if (s != _section) {
      setState(() {
        _section = s;
        _mem = null;
        _preferPrivate = false;
      });
    }
    _registerEntry();
  }

  /// 进入内容区：回到上次停留的位置，否则落在第一项（配置源落在当前分页）
  void _enterContent() {
    final mem = _mem;
    if (mem != null &&
        mem.context != null &&
        mem.canRequestFocus &&
        _isInContent(mem)) {
      mem.requestFocus();
      return;
    }
    if (_shown == _Section.source && _sourceEntry.context != null) {
      _sourceEntry.requestFocus();
      return;
    }
    final first = _firstContentNode();
    if (first != null) {
      first.requestFocus();
    } else {
      SbFocusRegistry.nudgePrimary(TraversalDirection.right);
    }
  }

  FocusNode? _firstContentNode() {
    final nodes = _content.traversalDescendants
        .where((n) => n.context != null && !n.rect.isEmpty)
        .toList();
    if (nodes.isEmpty) return null;
    nodes.sort((a, b) {
      final dy = a.rect.top - b.rect.top;
      if (dy.abs() > 2) return dy.sign.toInt();
      return a.rect.left.compareTo(b.rect.left);
    });
    return nodes.first;
  }

  /// 同一行里左边还有可去的项（分组标签、按钮行）
  bool _hasLeftNeighbour(FocusNode current) {
    final a = current.rect;
    for (final n in _content.traversalDescendants) {
      if (identical(n, current) || n.context == null) continue;
      if (n.ancestors.contains(current) || current.ancestors.contains(n)) {
        continue;
      }
      final b = n.rect;
      if (b.isEmpty) continue;
      if (b.center.dx >= a.center.dx - 2 || b.right > a.right - 4) continue;
      final overlap = math.min(a.bottom, b.bottom) - math.max(a.top, b.top);
      if (overlap > 4) return true;
    }
    return false;
  }

  void _focusSide() => _side[_section]!.requestFocus();

  KeyEventResult _sideKey(_Section s, FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowRight) {
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      if (s != _section) {
        _select(s);
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _enterContent();
        });
      } else {
        _enterContent();
      }
      return KeyEventResult.handled;
    }
    // 左栏最下面按下键原地回弹，不要斜着掉进内容区
    if (key == LogicalKeyboardKey.arrowDown && s == _Section.values.last) {
      SbFocusRegistry.nudgePrimary(TraversalDirection.down);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  KeyEventResult _contentKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (SbKeys.isBack(key)) {
      return _handleBack() ? KeyEventResult.handled : KeyEventResult.ignored;
    }
    if (key == LogicalKeyboardKey.arrowLeft && !_compact) {
      final p = FocusManager.instance.primaryFocus;
      if (p == null || _hasLeftNeighbour(p)) return KeyEventResult.ignored;
      _focusSide();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 本页是不是最上面的页面（没有浮层、详情页盖在上面）
  bool _isTopmost() {
    BuildContext? ctx = context;
    for (var i = 0; i < 8 && ctx != null; i++) {
      final route = ModalRoute.of(ctx);
      if (route == null) return true;
      if (!route.isCurrent) return false;
      final nav = route.navigator;
      if (nav == null || !nav.mounted) return true;
      ctx = nav.context;
    }
    return true;
  }

  /// 返回键：内容 → 左栏；手机分区内容 → 分区列表。没处理返回 false（交给外壳）。
  bool _handleBack() {
    if (!mounted || !_isTopmost()) return false;
    if (_compact) {
      if (_open == null) return false;
      _closeSection();
      return true;
    }
    if (_isInContent(FocusManager.instance.primaryFocus)) {
      _focusSide();
      return true;
    }
    return false;
  }

  // ─────────────── 手机 ───────────────

  void _openSection(_Section s) {
    setState(() {
      _open = s;
      _section = s;
      _mem = null;
    });
    _registerEntry();
    // 触屏手机不主动移焦点（否则一进分区就有一项被点亮）
    if (!PlatformService.needsFocusSystem) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _open == s) _enterContent();
    });
  }

  void _closeSection() {
    final s = _open ?? _section;
    setState(() {
      _open = null;
      _preferPrivate = false;
    });
    _registerEntry();
    if (!PlatformService.needsFocusSystem) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _side[s]!.requestFocus();
    });
  }

  // ─────────────── 界面 ───────────────

  @override
  Widget build(BuildContext context) {
    final compact = _compact;
    Widget page = PopScope(
      canPop: compact ? _open == null : !_inContent,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _handleBack();
      },
      child: compact ? _buildCompact(context) : _buildWide(context),
    );
    if (Router.maybeOf(context)?.backButtonDispatcher != null) {
      page = BackButtonListener(
        onBackButtonPressed: () async => _handleBack(),
        child: page,
      );
    }
    return page;
  }

  bool get _autofocus => !PlatformService.isMobile && _mayAutofocus;

  /// 从导航切过来时不自动拿焦点（焦点留在导航上，按下键才进来）
  bool _mayAutofocus = true;
  bool _autofocusDecided = false;

  Widget _buildWide(BuildContext context) {
    final size = context.design.size;
    final width = math.min(1500.0, size.width - 2 * SbSize.safeX);
    return Stack(
      children: [
        Positioned(
          top: context.sbPageTop,
          bottom: 60,
          left: (size.width - width) / 2,
          width: width,
          // 玻璃只做背景，内容放在它上面：切换「界面效果」时玻璃内部会重建，
          // 内容不在玻璃里面，焦点和滚动位置都不受影响
          child: Stack(
            fit: StackFit.expand,
            children: [
              const Glass(dark: true, radius: 52),
              ClipRRect(
                borderRadius: BorderRadius.circular(52),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(width: 400, child: _sidePanel()),
                    Expanded(child: _contentPane()),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _sidePanel() {
    return Container(
      padding: const EdgeInsets.fromLTRB(22, 36, 22, 36),
      decoration: const BoxDecoration(
        color: Color(0x0AFFFFFF),
        border: Border(right: BorderSide(color: Color(0x14FFFFFF))),
      ),
      child: SbFocusRegion(
        name: 'settings-side',
        child: MouseRegion(
          onHover: (_) => _pointer = true,
          child: SingleChildScrollView(
            clipBehavior: Clip.none,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(18, 6, 18, 26),
                  child: Text('设置', style: SbText.h1),
                ),
                for (final s in _Section.values)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 6),
                    child: _SideItem(
                      section: s,
                      selected: s == _section,
                      focusNode: _side[s]!,
                      autofocus: _autofocus && s == _section,
                      onPressed: () => _select(s),
                      onFocusChange: (f) => _onSideFocus(s, f),
                      onKeyEvent: (n, e) => _sideKey(s, n, e),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _contentPane() {
    final shown = _shown;
    return Focus(
      focusNode: _content,
      onKeyEvent: _contentKey,
      child: SbFocusRegion(
        name: 'settings-main',
        child: AnimatedSwitcher(
          duration: context.sbDur(const Duration(milliseconds: 250)),
          reverseDuration: context.sbDur(const Duration(milliseconds: 100)),
          layoutBuilder: (current, previous) =>
              Stack(fit: StackFit.expand, children: [...previous, ?current]),
          transitionBuilder: (child, animation) {
            final incoming = child.key == ValueKey(shown);
            return AnimatedBuilder(
              animation: animation,
              builder: (context, c) {
                final v = animation.value;
                final t = incoming ? SbMotion.expoOut.transform(v) : v;
                return Opacity(
                  opacity: v.clamp(0.0, 1.0),
                  child: Transform.translate(
                    offset: Offset(0, incoming ? 20 * (1 - t) : -14 * (1 - t)),
                    child: c,
                  ),
                );
              },
              // 正在淡出的旧分区不能再被方向键选中
              child: ExcludeFocus(excluding: !incoming, child: child),
            );
          },
          child: KeyedSubtree(
            key: ValueKey(shown),
            child: SingleChildScrollView(
              controller: _scrollOf(shown),
              padding: const EdgeInsets.fromLTRB(56, 44, 56, 120),
              child: _panel(shown),
            ),
          ),
        ),
      ),
    );
  }

  Widget _panel(_Section s) => switch (s) {
    _Section.source => SourceTabsPanel(
      entryFocusNode: _sourceEntry,
      preferPrivate: _preferPrivate,
    ),
    _Section.live => const LiveSourcesPanel(embedded: true),
    _Section.player => const _PlayerPanel(),
    _Section.look => const _LookPanel(),
    _Section.cover => const _CoverPanel(),
    _Section.about => const _AboutPanel(),
  };

  Widget _buildCompact(BuildContext context) {
    final open = _open;
    if (open == null) {
      return SingleChildScrollView(
        padding: EdgeInsets.fromLTRB(40, context.sbPageTop, 40, 80),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('设置', style: SbText.pageTitle),
            const SizedBox(height: 28),
            SetGroup(
              children: [
                for (final s in _Section.values)
                  SbSettingRow(
                    focusNode: _side[s],
                    autofocus: _autofocus && s == _section,
                    leading: SetIcon(icon: s.icon, color: s.color, size: 44),
                    title: s.label,
                    subtitle: s.summary,
                    trailing: const Icon(Icons.chevron_right_rounded),
                    onPressed: () => _openSection(s),
                  ),
              ],
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: EdgeInsets.fromLTRB(40, context.sbPageTop, 40, 0),
          child: Row(
            children: [
              SbRoundButton(
                icon: Icons.arrow_back_rounded,
                size: 56,
                tooltip: '返回设置',
                debugLabel: 'settings-back',
                onPressed: _closeSection,
              ),
              const SizedBox(width: 18),
              Text('设置', style: SbText.meta),
            ],
          ),
        ),
        Expanded(
          child: Focus(
            focusNode: _content,
            onKeyEvent: _contentKey,
            child: SingleChildScrollView(
              key: ValueKey(open),
              controller: _scrollOf(open),
              padding: const EdgeInsets.fromLTRB(40, 28, 40, 80),
              child: _panel(open),
            ),
          ),
        ),
      ],
    );
  }
}

/// 左栏分区（`.side-item`）：76 高、r24，彩色图标块 + 名称。
/// 聚焦 = 亮白底深色字并放大 1.03；选中 = 暗底细白边 + 小圆点。
class _SideItem extends StatelessWidget {
  const _SideItem({
    required this.section,
    required this.selected,
    required this.focusNode,
    required this.onPressed,
    required this.onFocusChange,
    required this.onKeyEvent,
    this.autofocus = false,
  });

  final _Section section;
  final bool selected;
  final FocusNode focusNode;
  final bool autofocus;
  final VoidCallback onPressed;
  final ValueChanged<bool> onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent) onKeyEvent;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      selected: selected,
      child: SbFocusRow(
        focusNode: focusNode,
        autofocus: autofocus,
        height: 76,
        minHeight: 76,
        radius: 24,
        scale: 1.03,
        padding: const EdgeInsets.symmetric(horizontal: 22),
        selected: selected,
        ensureVisible: false,
        onPressed: onPressed,
        onFocusChange: onFocusChange,
        onKeyEvent: onKeyEvent,
        builder: (context, focused) => Row(
          children: [
            SetIcon(icon: section.icon, color: section.color, size: 44),
            const SizedBox(width: 18),
            Expanded(
              child: Text(
                section.label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.label.copyWith(
                  color: focused
                      ? SbColors.ink
                      : selected
                      ? SbColors.text
                      : SbColors.text2,
                ),
              ),
            ),
            if (selected)
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: focused ? SbColors.ink : SbColors.text,
                  shape: BoxShape.circle,
                ),
              ),
          ],
        ),
      ),
    );
  }
}
