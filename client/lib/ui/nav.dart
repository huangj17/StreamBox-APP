import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../widgets/tv_focus.dart';
import 'appearance.dart';
import 'focus.dart';
import 'glass.dart';
import 'page_keys.dart';
import 'tokens.dart';

/// 一级页面（分区）
enum SbSection {
  home('/', '首页', Icons.home_rounded),
  library('/library', '片库', Icons.grid_view_rounded),
  live('/live', '直播', Icons.live_tv_rounded),
  mine('/mine', '我的', Icons.person_rounded),
  search('/search', '搜索', Icons.search_rounded),
  settings('/settings', '设置', Icons.tune_rounded);

  const SbSection(this.path, this.label, this.icon);

  final String path;
  final String label;
  final IconData icon;

  /// 是否是导航里的文字标签（搜索、设置是图标）
  bool get isTab => index < 4;

  static SbSection? ofPath(String path) {
    for (final s in values) {
      if (s.path == path) return s;
    }
    return null;
  }
}

/// 导航的焦点节点。外壳用它把焦点放回当前分区（返回键「回到顶部」）。
class SbNavController {
  SbNavController() {
    for (final s in SbSection.values) {
      nodes[s] = FocusNode(debugLabel: 'nav-${s.name}');
    }
  }

  final Map<SbSection, FocusNode> nodes = {};
  final FocusNode mini = FocusNode(debugLabel: 'nav-mini');

  /// 焦点是否在导航上
  bool get hasFocus => mini.hasFocus || nodes.values.any((n) => n.hasFocus);

  _SbNavState? _state;

  /// 把焦点放到 [section] 的标签上（并展开导航）
  void focus(SbSection section) => _state?._focusSection(section);

  /// 从页面进入导航：展开并落在上次停留的标签（默认当前分区）
  void enter() => _state?._focusSection(_state!._mem ?? _state!.widget.current);

  /// 切换分区前调用：新页面推入时会短暂抢走焦点，这期间导航保持展开，
  /// 直到 [settle] / [focus] 把焦点放回导航（兜底 1.5 秒）。
  void keep() => _state?._keep();

  /// 切换分区、新页面推入后把焦点放回导航上的 [section]。等待期间用户又按了
  /// 键（慢电视上这段时间可能有半秒多）：已经移到导航的另一个标签就留在那里
  /// （接着停留切换），已经按下键进了页面也不拉回来。
  void settle(SbSection section) => _state?._settle(section);

  void dispose() {
    for (final n in nodes.values) {
      n.dispose();
    }
    mini.dispose();
  }
}

/// 顶部玻璃水滴（导航）。
///
/// 焦点不在导航上时收成一颗小水滴（显示当前分区名）；焦点进入时横向展开成
/// 四个标签 + 搜索 + 设置。展开 / 收起时宽度变化并带一点果冻形变。标签下面
/// 有一块液态透镜跟着焦点滑动，移动距离越远拉伸越多。
///
/// 在标签上停留 400ms（遥控器）就切换分区，焦点留在导航上；按 OK 立即切换。
class SbNav extends StatefulWidget {
  const SbNav({
    super.key,
    required this.controller,
    required this.current,
    required this.onSelect,
    this.onEnterPage,
  });

  final SbNavController controller;

  /// 导航上按下键时调用；返回 true 表示页面已经接住焦点
  final bool Function()? onEnterPage;
  final SbSection current;
  final ValueChanged<SbSection> onSelect;

  @override
  State<SbNav> createState() => _SbNavState();
}

class _SbNavState extends State<SbNav> with TickerProviderStateMixin {
  bool _open = false;
  SbSection? _focused;
  SbSection? _mem;
  Timer? _dwell;
  bool _pointer = false;
  bool _hold = false;
  Timer? _holdTimer;

  /// [_keep] 之后有没有按过键（见 [SbNavController.settle]）
  bool _keyDuringHold = false;
  final _tabKeys = {for (final s in SbSection.values) s: GlobalKey()};
  final _tabsKey = GlobalKey();

  late final AnimationController _squash = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
  );

  @override
  void initState() {
    super.initState();
    widget.controller._state = this;
    FocusManager.instance.addListener(_sync);
    HardwareKeyboard.instance.addHandler(_onKey);
  }

  @override
  void didUpdateWidget(SbNav old) {
    super.didUpdateWidget(old);
    if (old.controller != widget.controller) {
      old.controller._state = null;
      widget.controller._state = this;
    }
    if (old.current != widget.current) _mem = widget.current;
  }

  @override
  void dispose() {
    if (widget.controller._state == this) widget.controller._state = null;
    FocusManager.instance.removeListener(_sync);
    HardwareKeyboard.instance.removeHandler(_onKey);
    _dwell?.cancel();
    if (_holdTimer?.isActive ?? false) sbNavClaimsFocus = false;
    _holdTimer?.cancel();
    _squash.dispose();
    super.dispose();
  }

  bool _onKey(KeyEvent e) {
    _pointer = false;
    if (_hold && e is KeyDownEvent) _keyDuringHold = true;
    return false;
  }

  void _sync() {
    if (!mounted) return;
    final c = widget.controller;
    SbSection? focused;
    for (final e in c.nodes.entries) {
      if (e.value.hasPrimaryFocus) focused = e.key;
    }
    if (c.mini.hasPrimaryFocus) {
      // 小水滴拿到焦点：展开，焦点交给上次停留的标签
      _setOpen(true);
      final target = _mem ?? widget.current;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        c.nodes[target]?.requestFocus();
      });
      return;
    }
    if (_hold && focused == null) return;
    // 焦点已经回到导航：新页面之后异步到的数据可以照常判断初始焦点
    if (focused != null) sbNavClaimsFocus = false;
    final open = focused != null;
    if (focused != _focused) {
      setState(() => _focused = focused);
      if (focused != null) {
        _mem = focused;
        _startDwell(focused);
      } else {
        _dwell?.cancel();
      }
    }
    _setOpen(open);
  }

  void _setOpen(bool open) {
    if (open == _open) return;
    setState(() => _open = open);
    if (!context.sbReduceMotion) _squash.forward(from: 0);
  }

  void _startDwell(SbSection s) {
    _dwell?.cancel();
    if (_pointer || s == widget.current) return;
    _dwell = Timer(const Duration(milliseconds: 400), () {
      if (!mounted || _pointer) return;
      if (widget.controller.nodes[s]?.hasPrimaryFocus != true) return;
      if (s != widget.current) widget.onSelect(s);
    });
  }

  void _keep() {
    _hold = true;
    _keyDuringHold = false;
    sbNavClaimsFocus = true;
    _holdTimer?.cancel();
    // 正常情况下外壳两帧后调 [_focusSection] 结束等待，这里只是兜底。低端电视
    // 和模拟器上一帧可能要好几百毫秒，给短了会在焦点放回导航之前就放手，
    // 新页面趁机抢走焦点、导航收起
    _holdTimer = Timer(const Duration(milliseconds: 1500), () {
      _hold = false;
      sbNavClaimsFocus = false;
      _sync();
    });
  }

  void _focusSection(SbSection s) {
    _hold = false;
    _holdTimer?.cancel();
    if (sbNavClaimsFocus) {
      // 焦点落到导航上时 [_sync] 会清掉；万一没放回去（节点还没挂上），
      // 过两帧也清掉，让页面能自己设初始焦点
      sbAfterFrame((_) => sbAfterFrame((_) => sbNavClaimsFocus = false));
    }
    _mem = s;
    _setOpen(true);
    final node = widget.controller.nodes[s];
    if (node == null) return;
    if (sbNodeAlive(node) && node.canRequestFocus) {
      node.requestFocus();
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) node.requestFocus();
      });
    }
  }

  void _settle(SbSection s) {
    final pressed = _keyDuringHold;
    _keyDuringHold = false;
    SbSection? on;
    for (final e in widget.controller.nodes.entries) {
      if (e.value.hasPrimaryFocus) on = e.key;
    }
    if (on == null && pressed) {
      final pf = FocusManager.instance.primaryFocus;
      if (pf != null && pf is! FocusScopeNode && sbNodeAlive(pf)) {
        // 用户已经按下键进了页面
        _hold = false;
        _holdTimer?.cancel();
        sbNavClaimsFocus = false;
        _sync();
        return;
      }
    }
    // 等待期间用户在导航上又移动了：留在用户移到的标签上；否则（停留切换、
    // 返回键回首页）落在新分区的标签上
    _focusSection(pressed ? (on ?? s) : s);
  }

  KeyEventResult _onNavKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (e.logicalKey == LogicalKeyboardKey.arrowDown &&
        (widget.onEnterPage?.call() ?? false)) {
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _activate(SbSection s) {
    _dwell?.cancel();
    widget.onSelect(s);
  }

  @override
  Widget build(BuildContext context) {
    final reduce = context.sbReduceMotion;
    return SbFocusRegion(
      name: 'nav',
      child: MouseRegion(
        onHover: (_) => _pointer = true,
        child: AnimatedBuilder(
          animation: _squash,
          builder: (context, child) {
            // 果冻形变：先压扁（展开）或拉长（收起），再回弹
            final v = _squash.value;
            double sx = 1, sy = 1;
            if (_squash.isAnimating && v > 0) {
              final peakY = _open ? .84 : 1.08;
              final peakX = _open ? 1.03 : .97;
              if (v < .235) {
                final k = Curves.easeOut.transform(v / .235);
                sy = 1 + (peakY - 1) * k;
                sx = 1 + (peakX - 1) * k;
              } else {
                final k = SbMotion.backOut.transform((v - .235) / .765);
                sy = peakY + (1 - peakY) * k;
                sx = peakX + (1 - peakX) * k;
              }
            }
            return Transform(
              alignment: Alignment.center,
              transform: Matrix4.diagonal3Values(sx, sy, 1),
              child: child,
            );
          },
          child: Glass(
            height: SbSize.navHeight,
            radius: SbSize.navHeight / 2,
            // 玻璃里的 Stack 默认贴顶对齐，内容（展开时高 60、收起时 48）
            // 要在 76 高的水滴里垂直居中（原型 `.orn { align-items: center }`）；
            // widthFactor: 1 让宽度仍跟着内容走，不撑满整行
            child: Center(
              widthFactor: 1,
              child: AnimatedSize(
                // 减少动态效果时也不能是 0：AnimatedSize 时长为 0 会在自己的
                // performLayout 里改尺寸，debug 下断言失败
                duration: reduce
                    ? const Duration(milliseconds: 1)
                    : const Duration(milliseconds: 340),
                curve: SbMotion.expoOut,
                alignment: Alignment.center,
                child: _open ? _full(context) : _mini(context),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _mini(BuildContext context) {
    return TvFocusable(
      focusNode: widget.controller.mini,
      debugLabel: 'nav-mini',
      ensureVisibleOnFocus: false,
      feedback: false,
      onActivate: () => _focusSection(_mem ?? widget.current),
      builder: (context, _) => _Enter(
        open: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 0, 30, 0),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const SbDrop(),
              const SizedBox(width: 14),
              Text(
                widget.current.label,
                style: SbText.label.copyWith(fontSize: 22),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _full(BuildContext context) {
    final tabs = SbSection.values.where((s) => s.isTab).toList();
    final focusedTab = _focused != null && _focused!.isTab ? _focused : null;
    final lensTarget =
        focusedTab ?? (widget.current.isTab ? widget.current : null);
    // 导航自己是一组（Tab 键顺序），方向键规则要和外面一致：左右只在这一行里走
    return FocusTraversalGroup(
      policy: SbTraversalPolicy(),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const _Enter(
              open: true,
              index: 0,
              child: Padding(
                padding: EdgeInsets.fromLTRB(4, 0, 10, 0),
                child: SbDrop(),
              ),
            ),
            _Enter(
              open: true,
              index: 1,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 6),
                child: SizedBox(
                  key: _tabsKey,
                  height: 60,
                  child: Stack(
                    clipBehavior: Clip.none,
                    children: [
                      _Lens(
                        tabsKey: _tabsKey,
                        targetKey: lensTarget == null
                            ? null
                            : _tabKeys[lensTarget],
                        lit: focusedTab != null,
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final s in tabs)
                            KeyedSubtree(
                              key: _tabKeys[s],
                              child: _Tab(
                                onKey: _onNavKey,
                                section: s,
                                node: widget.controller.nodes[s]!,
                                selected: s == widget.current,
                                focused: s == _focused,
                                onActivate: () => _activate(s),
                              ),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            _Enter(
              open: true,
              index: 2,
              child: Container(
                width: 1,
                height: 34,
                margin: const EdgeInsets.symmetric(horizontal: 10),
                color: const Color(0x2EFFFFFF),
              ),
            ),
            for (final (i, s) in [
              (3, SbSection.search),
              (4, SbSection.settings),
            ])
              _Enter(
                open: true,
                index: i,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 2),
                  child: _RoundTab(
                    onKey: _onNavKey,
                    section: s,
                    node: widget.controller.nodes[s]!,
                    here: s == widget.current,
                    onActivate: () => _activate(s),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// 展开 / 收起时内容依次淡入（stagger 15ms）
class _Enter extends StatelessWidget {
  const _Enter({required this.open, this.index = 0, required this.child});
  final bool open;
  final int index;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (context.sbReduceMotion) return child;
    final delay = 20 + index * 15;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: Duration(milliseconds: 260 + delay),
      builder: (context, v, child) {
        final total = 260 + delay;
        final t = SbMotion.expoOut.transform(
          ((v * total - delay) / 260).clamp(0.0, 1.0),
        );
        return Opacity(
          opacity: t,
          child: Transform.translate(
            offset: Offset((open ? -18 : 10) * (1 - t), 0),
            child: Transform.scale(scale: .88 + .12 * t, child: child),
          ),
        );
      },
      child: child,
    );
  }
}

class _Tab extends StatelessWidget {
  const _Tab({
    required this.onKey,
    required this.section,
    required this.node,
    required this.selected,
    required this.focused,
    required this.onActivate,
  });

  final KeyEventResult Function(FocusNode, KeyEvent) onKey;
  final SbSection section;
  final FocusNode node;
  final bool selected;
  final bool focused;
  final VoidCallback onActivate;

  @override
  Widget build(BuildContext context) {
    final dur = context.sbDur(SbMotion.fast);
    return TvFocusable(
      focusNode: node,
      debugLabel: 'nav-${section.name}',
      ensureVisibleOnFocus: false,
      onKeyEvent: onKey,
      onActivate: onActivate,
      builder: (context, f) => Semantics(
        button: true,
        selected: selected,
        label: section.label,
        child: Container(
          height: 60,
          decoration: selected && !f
              ? BoxDecoration(
                  color: const Color(0x1FFFFFFF),
                  borderRadius: BorderRadius.circular(30),
                  border: Border.all(
                    color: const Color(0x47FFFFFF),
                    width: 1.5,
                  ),
                )
              : null,
          // 高 60 的胶囊里：文字居中，当前分区的小圆点距胶囊底边 6（`.tab.sel::after`）
          child: Stack(
            alignment: Alignment.center,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 30),
                child: AnimatedDefaultTextStyle(
                  duration: dur,
                  style: DefaultTextStyle.of(context).style
                      .merge(SbText.label)
                      .copyWith(
                        fontSize: 23,
                        color: f
                            ? SbColors.ink
                            : (selected ? SbColors.text : SbColors.text2),
                      ),
                  child: Text(section.label),
                ),
              ),
              if (selected)
                Positioned(
                  bottom: 6,
                  child: _Dot(color: f ? SbColors.ink : SbColors.text),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Dot extends StatelessWidget {
  const _Dot({required this.color});
  final Color color;

  @override
  Widget build(BuildContext context) => Container(
    width: 6,
    height: 6,
    decoration: BoxDecoration(
      color: color.withValues(alpha: .9),
      shape: BoxShape.circle,
    ),
  );
}

class _RoundTab extends StatelessWidget {
  const _RoundTab({
    required this.onKey,
    required this.section,
    required this.node,
    required this.here,
    required this.onActivate,
  });

  final KeyEventResult Function(FocusNode, KeyEvent) onKey;
  final SbSection section;
  final FocusNode node;
  final bool here;
  final VoidCallback onActivate;

  @override
  Widget build(BuildContext context) {
    final dur = context.sbDur(SbMotion.fast);
    return TvFocusable(
      focusNode: node,
      debugLabel: 'nav-${section.name}',
      ensureVisibleOnFocus: false,
      onKeyEvent: onKey,
      onActivate: onActivate,
      builder: (context, f) => Semantics(
        button: true,
        selected: here,
        label: section.label,
        child: AnimatedScale(
          scale: f ? 1.04 : 1,
          duration: dur,
          curve: SbMotion.spring,
          child: AnimatedContainer(
            duration: dur,
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: f
                  ? const Color(0xF5FFFFFF)
                  : (here ? const Color(0x29FFFFFF) : const Color(0x00FFFFFF)),
              boxShadow: f
                  ? const [
                      BoxShadow(
                        color: Color(0x59000000),
                        offset: Offset(0, 10),
                        blurRadius: 26,
                      ),
                    ]
                  : null,
            ),
            child: Stack(
              alignment: Alignment.center,
              children: [
                Icon(
                  section.icon,
                  size: 28,
                  color: f
                      ? SbColors.ink
                      : (here ? SbColors.text : SbColors.text2),
                ),
                if (here)
                  Positioned(
                    bottom: 6,
                    child: _Dot(color: f ? SbColors.ink : SbColors.text),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 液态透镜：位移的同时被拉伸、压扁，再弹回
class _Lens extends StatefulWidget {
  const _Lens({
    required this.tabsKey,
    required this.targetKey,
    required this.lit,
  });
  final GlobalKey tabsKey;
  final GlobalKey? targetKey;
  final bool lit;

  @override
  State<_Lens> createState() => _LensState();
}

class _LensState extends State<_Lens> with TickerProviderStateMixin {
  late final AnimationController _move = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  late final AnimationController _wobble = AnimationController(
    vsync: this,
    duration: SbMotion.lensWobble,
  );
  Rect? _from;
  Rect? _to;
  double _stretch = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _measure(instant: true),
    );
  }

  @override
  void didUpdateWidget(_Lens old) {
    super.didUpdateWidget(old);
    if (old.targetKey != widget.targetKey) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    }
  }

  @override
  void dispose() {
    _move.dispose();
    _wobble.dispose();
    super.dispose();
  }

  void _measure({bool instant = false}) {
    if (!mounted) return;
    final key = widget.targetKey;
    if (key == null) {
      setState(() => _to = null);
      return;
    }
    final tabs = widget.tabsKey.currentContext?.findRenderObject();
    final tab = key.currentContext?.findRenderObject();
    if (tabs is! RenderBox || tab is! RenderBox || !tab.hasSize) return;
    final off = tab.localToGlobal(Offset.zero, ancestor: tabs);
    final r = off & tab.size;
    final current = _current();
    final reduce = context.sbReduceMotion;
    setState(() {
      _from = instant || reduce || current == null ? r : current;
      _to = r;
    });
    if (instant || reduce || current == null) {
      _move.value = 1;
      return;
    }
    final dist = (r.left - current.left).abs();
    _stretch = SbMotion.lensStretch(dist);
    _move.forward(from: 0);
    if (_stretch > 0) _wobble.forward(from: 0);
  }

  Rect? _current() {
    final a = _from, b = _to;
    if (a == null || b == null) return b;
    return Rect.lerp(a, b, SbMotion.expoOut.transform(_move.value));
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: Listenable.merge([_move, _wobble]),
      builder: (context, _) {
        final r = _current();
        if (r == null || _to == null) {
          return const SizedBox.shrink();
        }
        final (sx, sy) = _wobble.isAnimating
            ? SbMotion.lensScale(_wobble.value, _stretch)
            : (1.0, 1.0);
        return Positioned.fromRect(
          rect: r,
          child: Transform(
            alignment: Alignment.center,
            transform: Matrix4.diagonal3Values(sx, sy, 1),
            child: AnimatedContainer(
              duration: context.sbDur(SbMotion.fast),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(30),
                color: widget.lit
                    ? const Color(0xF5FFFFFF)
                    : const Color(0x33FFFFFF),
                boxShadow: [
                  BoxShadow(
                    color: widget.lit
                        ? const Color(0x59000000)
                        : const Color(0x33000000),
                    offset: Offset(0, widget.lit ? 10 : 8),
                    blurRadius: widget.lit ? 26 : 20,
                  ),
                ],
                border: Border(
                  top: BorderSide(
                    color: widget.lit ? Colors.white : const Color(0x80FFFFFF),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 播放水滴（品牌标识）
class SbDrop extends StatelessWidget {
  const SbDrop({super.key, this.size = 48});
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          center: Alignment(-.32, -.44),
          radius: .9,
          colors: [
            Color(0xFFFFFFFF),
            Color(0x8CFFFFFF),
            Color(0x1FFFFFFF),
            Color(0x0AFFFFFF),
          ],
          stops: [0, .18, .58, 1],
        ),
        boxShadow: [
          BoxShadow(
            color: Color(0x59000000),
            offset: Offset(0, 6),
            blurRadius: 18,
          ),
        ],
      ),
      child: Padding(
        padding: EdgeInsets.only(left: size * .06),
        child: Icon(
          Icons.play_arrow_rounded,
          size: size * .5,
          color: const Color(0xD10D1016),
        ),
      ),
    );
  }
}
