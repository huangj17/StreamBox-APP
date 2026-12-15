import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:go_router/go_router.dart';

import 'design_canvas.dart';
import 'focus.dart';
import 'nav.dart';
import 'overlays.dart';
import 'page_keys.dart';
import 'tokens.dart';

/// 一级页面外壳：顶部水滴导航 + 当前分区页面。
///
/// 返回键层级（浮层、详情页等由路由先处理）：
/// 1. 焦点不在导航上 → 回到页面顶部，焦点落在导航的当前分区上
/// 2. 不在首页 → 回首页（焦点留在导航上）
/// 3. 在首页 → 提示「再按一次返回键退出」，2.5 秒内再按一次退出
class SbShell extends StatefulWidget {
  const SbShell({super.key, required this.location, required this.child});

  /// 当前分区路径（`/`、`/library` …）
  final String location;
  final Widget child;

  @override
  State<SbShell> createState() => _SbShellState();
}

/// 外壳和分区都可能收到已经在分发中的返回键。BackButtonListener 在 dispose
/// 才注销，而 deactivate 后 mounted 仍为真，此时不能再用 context 查路由。
mixin SbTreeAttachment<T extends StatefulWidget> on State<T> {
  bool _attached = true;

  bool get attachedToTree => _attached && mounted;

  @override
  void deactivate() {
    _attached = false;
    super.deactivate();
  }

  @override
  void activate() {
    super.activate();
    _attached = true;
  }
}

class _SbShellState extends State<SbShell> with SbTreeAttachment {
  final _nav = SbNavController();
  final _toTop = _Signal();
  final _entry = <SbSection, FocusNode>{};
  DateTime? _exitArm;

  /// 页面区域自己的焦点作用域，见 [_PagesScopeNode]
  late final _pages = _PagesScopeNode(() => _nav.hasFocus);

  SbSection get _section => SbSection.ofPath(widget.location) ?? SbSection.home;

  @override
  void initState() {
    super.initState();
    SbToast.navShown.value = true;
  }

  @override
  void dispose() {
    SbToast.navShown.value = false;
    _nav.dispose();
    _toTop.dispose();
    _pages.dispose();
    super.dispose();
  }

  void _select(SbSection s, {bool keepNav = true}) {
    if (s == _section) {
      if (keepNav) _nav.focus(s);
      return;
    }
    if (keepNav) _nav.keep();
    context.go(s.path);
    if (keepNav) {
      // 新页面推入时会拿走焦点；等它完成后把焦点放回导航
      sbAfterFrame((_) {
        sbAfterFrame((_) {
          // 这两帧里又切到了别的分区：交给那一次收尾
          if (mounted && _section == s) _nav.settle(s);
        });
      });
    }
  }

  /// 导航上按下键：页面登记了入口就落在入口上，否则按位置找最近的
  bool _enterPage() {
    final node = _entry[_section];
    if (!sbNodeAlive(node) || !node!.canRequestFocus) {
      return false;
    }
    node.requestFocus();
    return true;
  }

  Future<bool> _onBack() async {
    if (!attachedToTree) return false;
    final route = ModalRoute.of(context);
    if (route != null && !route.isCurrent) return false;
    if (!_nav.hasFocus) {
      _toTop.fire();
      _nav.focus(_section);
      return true;
    }
    if (_section != SbSection.home) {
      _select(SbSection.home);
      return true;
    }
    final now = DateTime.now();
    if (_exitArm != null &&
        now.difference(_exitArm!) < const Duration(milliseconds: 2500)) {
      _exitArm = null;
      await SystemNavigator.pop();
      return true;
    }
    _exitArm = now;
    SbToast.show(
      '再按一次返回键退出 StreamBox',
      icon: Icons.chevron_left_rounded,
      tone: SbTone.neutral,
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    return BackButtonListener(
      onBackButtonPressed: _onBack,
      child: SbShellScope(
        section: _section,
        toTop: _toTop,
        nav: _nav,
        select: _select,
        entry: _entry,
        child: Stack(
          fit: StackFit.expand,
          children: [
            SbFocusEscape(
              onEscape: (d) {
                if (d != TraversalDirection.up) return false;
                _nav.enter();
                return true;
              },
              // 页面还没有焦点（启动时还在加载）：下键先试页面入口，其余都去导航
              onNoFocus: (d) {
                if (d == TraversalDirection.down && _enterPage()) return true;
                _nav.enter();
                return true;
              },
              child: FocusScope(node: _pages, child: widget.child),
            ),
            Positioned(
              top: SbSize.navTop + context.sbTopShift,
              left: 0,
              right: 0,
              child: Center(
                child: SbNav(
                  controller: _nav,
                  current: _section,
                  onSelect: _select,
                  onEnterPage: _enterPage,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Signal extends ChangeNotifier {
  void fire() => notifyListeners();
}

/// 一级页面可以从这里拿到：
/// - [toTop]：返回键「回到顶部」时触发，页面把滚动位置和行内位置复位
/// - [focusNav]：把焦点交给导航（页面最上面一行按上键时通常不需要，方向键
///   会自然走到导航）
/// - [select]：切换到别的分区
/// - [setEntry]：从导航按下键进入本页时的落点
class SbShellScope extends InheritedWidget {
  const SbShellScope({
    super.key,
    required this.section,
    required this.toTop,
    required this.nav,
    required this.select,
    required Map<SbSection, FocusNode> entry,
    required super.child,
  }) : _entry = entry;

  final SbSection section;
  final Listenable toTop;
  final SbNavController nav;
  final void Function(SbSection section, {bool keepNav}) select;

  final Map<SbSection, FocusNode> _entry;

  void focusNav() => nav.focus(section);

  /// 登记本页的入口：焦点在导航上按下键时落在这里（搜索页是键盘的 A，
  /// 设置页是当前分区）。页面销毁时传 null 注销。
  void setEntry(FocusNode? node) {
    if (node == null) {
      _entry.remove(section);
    } else {
      _entry[section] = node;
    }
  }

  /// 焦点放到本页登记的入口上（原来的落点已经不在了，比如返回时那张卡片
  /// 已经从列表里移走）。没有能用的入口时返回 false。
  bool focusEntry() {
    final node = _entry[section];
    if (!sbNodeAlive(node) || !node!.canRequestFocus) return false;
    node.requestFocus();
    return true;
  }

  static SbShellScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SbShellScope>();

  @override
  bool updateShouldNotify(SbShellScope old) =>
      old.section != section || old.toTop != toTop;
}

/// 页面第一次构建时调用一次（在 `didChangeDependencies` 里），把结果存下来：
/// 现在能不能用 autofocus 设默认焦点。焦点在导航上、或者刚在导航上切过来
/// （[sbNavClaimsFocus]）时不能——Flutter 的 autofocus 不管焦点在哪，只要本页
/// 还没有焦点就会生效，数据晚到、晚构建的控件会把导航上的焦点抢走。
/// 不要每次构建重新算：autofocus 从 false 变成 true 时 Flutter 会再执行一次。
bool sbPageMayAutofocus(BuildContext context) =>
    !sbNavClaimsFocus &&
    !(SbShellScope.maybeOf(context)?.nav.hasFocus ?? false);

/// 外壳里页面区域的焦点作用域。
///
/// 页面导航器（go_router 的嵌套 Navigator，关不掉 requestFocus）推入新页面、
/// 旧页面淡出结束时会对它所在的作用域调 `setFirstFocus` / `requestFocus()`。
/// 没有这一层，它们作用在外壳整个作用域上，焦点在导航上时也会被新页面抢走
/// （原型：切换后焦点仍留在导航上）。有了这一层：`setFirstFocus` 在焦点不在
/// 页面里时只记下「下次进页面落在哪」；不带参数的 `requestFocus()` 在焦点
/// 在导航上时忽略。焦点本来就在页面里时，新页面照常拿到焦点。
class _PagesScopeNode extends FocusScopeNode {
  _PagesScopeNode(this.navHasFocus) : super(debugLabel: 'shell-pages');

  final bool Function() navHasFocus;

  @override
  void requestFocus([FocusNode? node]) {
    if (node == null && navHasFocus()) return;
    super.requestFocus(node);
  }
}
