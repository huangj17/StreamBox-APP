import 'package:flutter/widgets.dart';

import 'focus.dart';

/// 页面级菜单键 / 播放键：焦点所在的元素自己没处理（比如焦点不在片子上）时，
/// 根部沿焦点的祖先链找 [SbFocusTarget]，这里把整页登记成一个目标。
///
/// 片库：菜单键打开排序与筛选；我的：菜单键打开清空记录；首页主推区：播放键播放
/// 当前展示的片子。回调返回 false 表示没有可做的操作（根部回弹并提示）。
class SbPageKeys extends StatefulWidget {
  const SbPageKeys({super.key, this.onMenu, this.onPlay, required this.child});

  final bool Function()? onMenu;
  final bool Function()? onPlay;
  final Widget child;

  @override
  State<SbPageKeys> createState() => _SbPageKeysState();
}

class _SbPageKeysState extends State<SbPageKeys> implements SbFocusTarget {
  final _node = FocusNode(
    debugLabel: 'page-keys',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void initState() {
    super.initState();
    SbFocusRegistry.attach(_node, this);
  }

  @override
  void dispose() {
    SbFocusRegistry.detach(_node, this);
    _node.dispose();
    super.dispose();
  }

  @override
  void nudge(TraversalDirection direction) {}

  @override
  bool menu() => widget.onMenu?.call() ?? false;

  @override
  bool play() => widget.onPlay?.call() ?? false;

  @override
  Widget build(BuildContext context) => Focus(
    focusNode: _node,
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    child: widget.child,
  );
}

/// 当前路由里还没有任何焦点（刚推入 / 原来的焦点被移除）。
///
/// 导航切换分区时（[sbNavClaimsFocus]）返回 false：焦点马上会被放回导航，
/// 新页面不要在这时设自己的初始焦点（原型：切换后焦点仍留在导航上）。
bool sbPageHasNoFocus() {
  if (sbNavClaimsFocus) return false;
  final pf = FocusManager.instance.primaryFocus;
  return pf == null || pf is FocusScopeNode || !sbNodeAlive(pf);
}

/// 外壳在导航上切换分区、焦点还没回到导航的这一小段时间（通常两三帧，兜底 1.5 秒）。
/// 由 `SbNavController.keep` 设置，焦点回到导航或超时后清掉。
bool sbNavClaimsFocus = false;
