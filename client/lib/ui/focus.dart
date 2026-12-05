import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// 遥控器按键。真实遥控器的键和电脑键盘模拟键都在这里认。
abstract final class SbKeys {
  static bool isOk(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.select ||
      k == LogicalKeyboardKey.enter ||
      k == LogicalKeyboardKey.numpadEnter ||
      k == LogicalKeyboardKey.gameButtonA;

  static bool isBack(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.escape ||
      k == LogicalKeyboardKey.goBack ||
      k == LogicalKeyboardKey.browserBack ||
      k == LogicalKeyboardKey.gameButtonB;

  /// 焦点不在输入框时，根组件才把退格当作返回键。
  static bool isBackspace(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.backspace;

  /// 遥控器菜单键（电脑上在根部把 M 也当菜单键）
  static bool isMenu(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.contextMenu;

  /// 遥控器播放 / 暂停键（电脑上在根部把 P 也当播放键）
  static bool isPlayPause(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.mediaPlayPause ||
      k == LogicalKeyboardKey.mediaPlay ||
      k == LogicalKeyboardKey.mediaPause;

  /// 遥控器语音键 / 搜索键（Android KEYCODE_SEARCH、KEYCODE_ASSIST）
  static bool isVoice(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.browserSearch ||
      k == LogicalKeyboardKey.launchAssistant;

  static bool isChannelUp(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.channelUp || k == LogicalKeyboardKey.pageUp;

  static bool isChannelDown(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.channelDown || k == LogicalKeyboardKey.pageDown;

  static bool isNextTrack(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.mediaTrackNext ||
      k == LogicalKeyboardKey.bracketRight;

  static bool isPrevTrack(LogicalKeyboardKey k) =>
      k == LogicalKeyboardKey.mediaTrackPrevious ||
      k == LogicalKeyboardKey.bracketLeft;

  /// 数字键 0–9（主键盘、小键盘、遥控器数字键），返回数字，不是数字返回 null
  static int? digit(LogicalKeyboardKey k) {
    const top = [
      LogicalKeyboardKey.digit0,
      LogicalKeyboardKey.digit1,
      LogicalKeyboardKey.digit2,
      LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4,
      LogicalKeyboardKey.digit5,
      LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7,
      LogicalKeyboardKey.digit8,
      LogicalKeyboardKey.digit9,
    ];
    const pad = [
      LogicalKeyboardKey.numpad0,
      LogicalKeyboardKey.numpad1,
      LogicalKeyboardKey.numpad2,
      LogicalKeyboardKey.numpad3,
      LogicalKeyboardKey.numpad4,
      LogicalKeyboardKey.numpad5,
      LogicalKeyboardKey.numpad6,
      LogicalKeyboardKey.numpad7,
      LogicalKeyboardKey.numpad8,
      LogicalKeyboardKey.numpad9,
    ];
    final a = top.indexOf(k);
    if (a >= 0) return a;
    final b = pad.indexOf(k);
    return b >= 0 ? b : null;
  }

  static TraversalDirection? direction(LogicalKeyboardKey k) {
    if (k == LogicalKeyboardKey.arrowUp) return TraversalDirection.up;
    if (k == LogicalKeyboardKey.arrowDown) return TraversalDirection.down;
    if (k == LogicalKeyboardKey.arrowLeft) return TraversalDirection.left;
    if (k == LogicalKeyboardKey.arrowRight) return TraversalDirection.right;
    return null;
  }
}

/// 空格：播放器外当 OK 用，播放器里是播放 / 暂停（设计稿「按键」）。
///
/// 点播和直播播放器用 [SbSpacePlays] 包住自己；只要有播放器开着（包括它上面的
/// 抽屉、浮层），空格就不再当 OK，留给播放器自己的按键处理。
abstract final class SbSpaceKey {
  static int _players = 0;

  /// 现在空格能不能当 OK
  static bool get isOk => _players == 0;
}

/// 标记一个播放器：它在的时候空格是播放 / 暂停，不是 OK。
class SbSpacePlays extends StatefulWidget {
  const SbSpacePlays({super.key, required this.child});

  final Widget child;

  @override
  State<SbSpacePlays> createState() => _SbSpacePlaysState();
}

class _SbSpacePlaysState extends State<SbSpacePlays> {
  @override
  void initState() {
    super.initState();
    SbSpaceKey._players++;
  }

  @override
  void dispose() {
    if (SbSpaceKey._players > 0) SbSpaceKey._players--;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// 可聚焦元素对根部的回应：边界回弹、菜单键、播放键。
///
/// [TvFocusable] 把自己登记在 FocusNode 上，根部的按键处理沿着焦点的祖先链
/// 找到最近的一个来响应。
abstract class SbFocusTarget {
  /// 到达边界：元素朝该方向轻推后弹回
  void nudge(TraversalDirection direction);

  /// 菜单键。返回 false 表示这里没有菜单，继续往上找。
  bool menu();

  /// 播放键。返回 false 表示这里不能播放，继续往上找。
  bool play();
}

final Expando<SbFocusTarget> _targets = Expando<SbFocusTarget>('sb-focus');

abstract final class SbFocusRegistry {
  static void attach(FocusNode node, SbFocusTarget target) =>
      _targets[node] = target;

  static void detach(FocusNode node, SbFocusTarget target) {
    if (identical(_targets[node], target)) _targets[node] = null;
  }

  static SbFocusTarget? targetOf(FocusNode? node) =>
      node == null ? null : _targets[node];

  /// 从当前焦点往上找第一个满足 [test] 的目标
  static bool dispatch(bool Function(SbFocusTarget t) test) {
    FocusNode? n = FocusManager.instance.primaryFocus;
    while (n != null) {
      final t = _targets[n];
      if (t != null && test(t)) return true;
      n = n.parent;
    }
    return false;
  }

  static void nudgePrimary(TraversalDirection d) {
    FocusNode? n = FocusManager.instance.primaryFocus;
    while (n != null) {
      final t = _targets[n];
      if (t != null) {
        t.nudge(d);
        return;
      }
      n = n.parent;
    }
  }
}

/// 方向键移动焦点；移动不了时让当前元素回弹，而不是毫无反应。
class SbDirectionalFocusAction extends DirectionalFocusAction {
  SbDirectionalFocusAction() : super();

  @override
  void invoke(DirectionalFocusIntent intent) {
    final node = FocusManager.instance.primaryFocus;
    SbFocusMotion._record(intent.direction, node);
    if (node == null) return;
    sbResyncScopeRecord(node);
    // 页面里还没有焦点（还在加载）：不然按键毫无反应，交给外壳放到导航上
    if (node is FocusScopeNode &&
        SbFocusEscape.tryNoFocus(node, intent.direction)) {
      return;
    }
    final moved = node.focusInDirection(intent.direction);
    if (!moved) SbFocusRegistry.nudgePrimary(intent.direction);
  }
}

/// 方向键移动以「作用域记录的当前焦点」（`nearestScope.focusedChild`）为起点。
/// 外壳里切换分区时，新页面路由的 `setFirstFocus` 会把页面作用域记成所有
/// 上层作用域的当前焦点，哪怕真正的焦点还在导航上——这时按左键会从整页的
/// 中心算起，跳到最左边的「首页」。移动前发现记录和真正的焦点对不上就重新
/// 登记：对已经有焦点的节点 `requestFocus` 会同步改回记录，不会触发焦点变化。
void sbResyncScopeRecord(FocusNode node) {
  if (node is FocusScopeNode || !node.hasPrimaryFocus) return;
  final scope = node.nearestScope;
  if (scope == null || identical(scope.focusedChild, node)) return;
  node.requestFocus();
}

/// 焦点区域标记：侧栏、面板、浮层等。左右键只在同一行里移动，只有跨进另一个
/// 区域时才允许上下错开一点（比如从设置侧栏进入内容区）。
class SbFocusRegion extends StatelessWidget {
  const SbFocusRegion({super.key, required this.name, required this.child});

  final String name;
  final Widget child;

  static const _prefix = 'sb-region:';

  static String? of(FocusNode node) {
    for (final a in node.ancestors) {
      final l = a.debugLabel;
      if (l != null && l.startsWith(_prefix)) return l;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) => Focus(
    debugLabel: '$_prefix$name',
    canRequestFocus: false,
    skipTraversal: true,
    child: child,
  );
}

/// StreamBox 的焦点遍历规则（对应原型 `pickFrom`）：
///
/// - 左右只在同一行里走，不会斜着跳到下一行；跨区域（[SbFocusRegion]）时
///   允许上下错开不超过 140。
/// - 上下沿用 Flutter 的方向遍历（先找同一列，再找最近的）。
class SbTraversalPolicy extends ReadingOrderTraversalPolicy {
  SbTraversalPolicy({super.requestFocusCallback});

  // super.inDirection 在 _move 里按方向调用
  @override
  // ignore: must_call_super
  bool inDirection(FocusNode currentNode, TraversalDirection direction) {
    if (_move(currentNode, direction)) return true;
    // 当前作用域里这个方向没有可去的地方：交给外层（一级页面最上面按上键进导航）
    return SbFocusEscape.tryEscape(currentNode, direction);
  }

  /// 导航这一行不接受上下错开的横向移动（不管是进还是出）
  static const _rowLocked = {'nav'};

  bool _move(FocusNode currentNode, TraversalDirection direction) {
    if (direction == TraversalDirection.up ||
        direction == TraversalDirection.down) {
      return super.inDirection(currentNode, direction);
    }
    final scope = currentNode.nearestScope;
    final focused = scope?.focusedChild;
    if (scope == null || focused == null) {
      return super.inDirection(currentNode, direction);
    }
    final a = focused.rect;
    final region = SbFocusRegion.of(focused);
    final right = direction == TraversalDirection.right;
    FocusNode? best;
    var bestScore = double.infinity;
    for (final n in scope.traversalDescendants) {
      if (identical(n, focused) || !n.canRequestFocus) continue;
      if (n.ancestors.contains(focused) || focused.ancestors.contains(n)) {
        continue;
      }
      final b = n.rect;
      if (b.isEmpty) continue;
      double main;
      if (right) {
        if (b.center.dx <= a.center.dx + 2 || b.left < a.left + 4) continue;
        main = b.left - a.right;
      } else {
        if (b.center.dx >= a.center.dx - 2 || b.right > a.right - 4) continue;
        main = a.left - b.right;
      }
      final gap = math.max(
        0.0,
        math.max(a.top, b.top) - math.min(a.bottom, b.bottom),
      );
      if (gap > 0) {
        final other = SbFocusRegion.of(n);
        if (gap > 140 || other == null || other == region) continue;
        if (_rowLocked.contains(other) || _rowLocked.contains(region)) {
          continue;
        }
      }
      final score =
          math.max(0.0, main) +
          gap * 5 +
          (b.center.dy - a.center.dy).abs() * .2;
      if (score < bestScore) {
        bestScore = score;
        best = n;
      }
    }
    if (best == null) return false;
    if (best is FocusScopeNode && best.focusedChild != null) {
      best = best.focusedChild!;
    }
    // 横向移动是自己做的：清掉上下移动的历史，否则「下、左、上」会斜着跳回原来那一列
    invalidateScopeData(scope);
    requestFocusCallback(
      best,
      alignmentPolicy: right
          ? ScrollPositionAlignmentPolicy.keepVisibleAtEnd
          : ScrollPositionAlignmentPolicy.keepVisibleAtStart,
    );
    return true;
  }
}

/// 焦点出口：包在一级页面外面。页面里某个方向已经走到头时（最上面一行按上键），
/// 由 [onEscape] 把焦点交给页面外的导航。浮层、详情页不在它下面，不受影响。
class SbFocusEscape extends InheritedWidget {
  const SbFocusEscape({
    super.key,
    required this.onEscape,
    this.onNoFocus,
    required super.child,
  });

  /// 返回 true 表示已经处理（焦点已移走）
  final bool Function(TraversalDirection direction) onEscape;

  /// 页面里还没有真正的焦点（焦点停在页面的路由作用域上，比如启动时首页还在
  /// 加载、页面里没有能拿焦点的东西）时按了方向键。返回 true 表示已经处理。
  final bool Function(TraversalDirection direction)? onNoFocus;

  static bool tryEscape(FocusNode node, TraversalDirection direction) {
    final ctx = node.context;
    if (ctx == null || !ctx.mounted) return false;
    final w = ctx.getInheritedWidgetOfExactType<SbFocusEscape>();
    return w?.onEscape(direction) ?? false;
  }

  /// [scope] 是当前停着焦点的作用域（页面里没有真正的焦点）
  static bool tryNoFocus(FocusScopeNode scope, TraversalDirection direction) {
    final ctx = scope.context;
    if (ctx == null || !ctx.mounted) return false;
    final w = ctx.getInheritedWidgetOfExactType<SbFocusEscape>();
    return w?.onNoFocus?.call(direction) ?? false;
  }

  @override
  bool updateShouldNotify(SbFocusEscape old) => false;
}

/// 最近一次方向键移动（卡片据此沿进入方向倾斜）
abstract final class SbFocusMotion {
  static TraversalDirection? _dir;
  static FocusNode? _from;
  static final Stopwatch _since = Stopwatch();

  static void _record(TraversalDirection d, FocusNode? from) {
    _dir = d;
    _from = from;
    _since
      ..reset()
      ..start();
  }

  static bool get _fresh => _dir != null && _since.elapsedMilliseconds <= 150;

  /// 刚刚（150ms 内）由方向键移动焦点时的方向；鼠标、程序聚焦时为 null
  static TraversalDirection? get recent => _fresh ? _dir : null;

  /// 刚刚由方向键移动焦点时，焦点原来所在的节点
  static FocusNode? get recentFrom => _fresh ? _from : null;
}

/// 节点还挂在树上、能拿到位置。
///
/// 节点由页面持有时，组件卸载后 `node.context` 不会变成 null（指向已卸载的
/// 元素），直接取 `rect` 会抛异常；所以要看 `context.mounted`。
bool sbNodeAlive(FocusNode? node) {
  if (node == null) return false;
  final ctx = node.context;
  return ctx != null && ctx.mounted && node.parent != null;
}

/// 鼠标带来的焦点（原型 `focus(el, { pointer: true })`）：
/// - 焦点跟着鼠标走，但只在鼠标**真的移动**时；内容在静止的指针下面滚过
///   （滚轮翻排、方向键滚动行）不会把焦点抢走
/// - 鼠标聚焦的那一帧里 [active] 为真，最小滚动（`SbRevealOnFocus`）不跟随
abstract final class SbPointerFocus {
  static bool _tracking = false;
  static int _moves = 0;
  static bool _active = false;

  /// 当前这次焦点变化来自鼠标（悬停或点击）
  static bool get active => _active;

  /// 鼠标进入可聚焦元素时调用：[onMoved] 只在这次进入是鼠标移动造成时执行。
  ///
  /// 鼠标追踪器在派发指针事件之前先发进入事件，内容在指针下移动时它也会在
  /// 帧末补发进入事件。所以等这次事件派发完（微任务）再看有没有真的移动。
  static void enter(VoidCallback onMoved) {
    _track();
    final before = _moves;
    scheduleMicrotask(() {
      if (_moves != before) onMoved();
    });
  }

  /// 马上要用鼠标移动焦点：这一帧里的焦点变化不触发最小滚动
  static void mark() {
    if (_active) return;
    _active = true;
    SchedulerBinding.instance
      ..addPostFrameCallback((_) => _active = false)
      ..ensureVisualUpdate();
  }

  static void _track() {
    if (_tracking) return;
    _tracking = true;
    GestureBinding.instance.pointerRouter.addGlobalRoute((e) {
      if (e is PointerHoverEvent || e is PointerMoveEvent) _moves++;
    });
  }
}

/// 按键、定时器、异步回调里安排的「下一帧再做」（通常是移焦点）：界面没有动画时
/// 不会自己出新帧，只用 `addPostFrameCallback` 会一直等到下一次按键才执行。
void sbAfterFrame(void Function(Duration) callback) {
  WidgetsBinding.instance
    ..addPostFrameCallback(callback)
    ..ensureVisualUpdate();
}

/// 构建过程中改值时推迟到这一帧结束再通知（外壳、根部在 initState / 路由回调
/// 里改它，正好有监听者在构建时直接通知会报 setState() called during build）
class SbFrameSafeNotifier<T> extends ValueNotifier<T> {
  SbFrameSafeNotifier(super.value);

  bool _pending = false;

  @override
  void notifyListeners() {
    if (SchedulerBinding.instance.schedulerPhase !=
        SchedulerPhase.persistentCallbacks) {
      super.notifyListeners();
      return;
    }
    if (_pending) return;
    _pending = true;
    sbAfterFrame((_) {
      _pending = false;
      super.notifyListeners();
    });
  }
}
