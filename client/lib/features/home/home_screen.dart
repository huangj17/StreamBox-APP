import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/source_error_message.dart';
import '../../data/models/category.dart';
import '../../data/models/site.dart';
import '../../data/models/video_item.dart';
import '../../data/models/watch_history.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart' show privateShelvesOf;
import '../../ui/backdrop.dart';
import '../../ui/design_canvas.dart';
import '../../ui/appearance.dart';
import '../../ui/focus.dart';
import '../../ui/launch.dart';
import '../../ui/layout.dart';
import '../../ui/nav.dart';
import '../../ui/page_keys.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../private_media/private_titles.dart';
import '../shared/title_actions.dart';
import '../source/home_source_picker.dart';
import '../source/providers/source_library_provider.dart';
import '../source/providers/source_provider.dart';
import 'providers/categories_provider.dart';
import 'widgets/home_feature.dart';
import 'widgets/home_shelf.dart';
import 'widgets/home_wheel.dart';

/// 首页（v3 液态玻璃）：焦点在哪部片子上，舞台就属于哪部片子。
///
/// - 顶部主推区显示焦点所在的片子，「播放 / 详情 / 收藏」作用于它；
/// - 下面的内容行按行对齐：上下键（和鼠标滚轮）一次翻一整行，当前行始终在
///   同一个位置，翻过去的行淡出；左右键在行里移动，只做最小滚动；
/// - 焦点进入内容行后，主推区的按钮收起，换成操作提示；回到第一行再按上键，
///   按钮弹回。
///
/// 手机和平板用同一套组件的紧凑布局：整页竖向滚动、行内手指横滑。
///
/// 正在使用私人服务器时传 [private]：同一套页面，内容换成这个账号的继续观看
/// 和各媒体库的最近添加，公共片源、站点和观看记录都不读。
class HomeScreen extends ConsumerStatefulWidget {
  const HomeScreen({super.key, this.private});

  final PrivateConnection? private;

  @override
  ConsumerState<HomeScreen> createState() => _HomeScreenState();
}

/// 首页的一行
class _Shelf {
  const _Shelf({
    required this.key,
    required this.title,
    this.note,
    this.wide = false,
    this.picker = false,
    required this.card,
    this.items,
    this.category,
    this.view,
  });

  final String key;
  final String title;
  final String? note;
  final bool wide;

  /// 「首页片源」行
  final bool picker;
  final Size card;
  final AsyncValue<List<HomeEntry>>? items;
  final Category? category;

  /// 私人服务器的媒体库（这一行是它的最近添加）
  final PrivateItem? view;

  /// 这一行有可以落焦点的东西（卡片、重试按钮、片源按钮）
  bool get live {
    if (picker) return true;
    final it = items;
    if (it == null) return false;
    if (it.hasError && !it.hasValue) return true;
    return it.valueOrNull?.isNotEmpty ?? false;
  }

  double get height => picker
      ? HomeShelfMetrics.titleHeight +
            HomeShelfMetrics.titleGap +
            SbSize.button +
            HomeShelfMetrics.bottom
      : HomeShelfMetrics.height(card.height);
}

class _HomeScreenState extends ConsumerState<HomeScreen> {
  static const _contKey = 'cont';
  static const _pickerKey = 'picker';
  static const _pickerShelf = _Shelf(
    key: _pickerKey,
    title: '片源',
    picker: true,
    card: Size.zero,
  );

  /// 内容行的起点（原型 `.shelves { top: 664px }`）
  static const _shelvesTop = 664.0;

  bool _restoring = true;

  // ── 主推区 ──
  final _heroGroup = FocusNode(
    debugLabel: 'home-hero',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _playNode = FocusNode(debugLabel: 'home-play');
  final _infoNode = FocusNode(debugLabel: 'home-info');
  final _favNode = FocusNode(debugLabel: 'home-fav');
  final _pickerNode = FocusNode(debugLabel: 'home-source-picker');
  final _pickerWidgetKey = GlobalKey();
  String? _homeIdentity;
  late final _heroTarget = _HeroTarget(this);
  FocusNode? _heroMem;

  /// 用户聚焦过的片子（为空时用默认主推）
  HomeEntry? _featured;

  /// 本次构建实际展示的主推
  HomeEntry? _shown;

  /// 默认主推现在铺着的背景（[BackdropSpec.key]）
  String? _backdropKey;
  Timer? _featTimer;

  // ── 内容行 ──
  final _groups = <String, FocusNode>{};
  final _controllers = <String, ScrollController>{};
  final _rowKeys = <String, GlobalKey>{};
  final _rowMem = <String, FocusNode>{};
  List<_Shelf> _shelves = const [];

  /// 焦点所在的行；为空表示焦点在主推区（第一行在顶部）
  String? _curKey;

  /// 焦点在内容行里：主推区只做预览
  bool _browsing = false;

  /// 只按内容行扩大预加载范围，片源入口可能在所有占位行的末尾。
  static const _prefetch = 3;
  int _reach = _prefetch;

  /// 下行尚未就绪时保留一次移动，离开原焦点即取消。
  ({FocusNode origin, double? x})? _pendingDown;

  // 当前行没变、但它上面的行高度变了（比如继续观看整行被移除）时，
  // 直接跳到新位置，不做动画
  String? _lastCur;
  double _lastOffset = 0;
  int _jump = 0;

  // ── 继续观看移除 ──
  final _collapsing = <String, (int, WatchHistory)>{};
  final _dropped = <String>{};
  final _retrying = <String>{};

  // ── 滚轮 ──
  final _wheel = HomeWheelStepper();
  final _clock = Stopwatch()..start();
  final _hTargets = <String, double>{};
  Timer? _hTimer;

  final _compactScroll = ScrollController();
  final _loadingGroups = List.generate(
    3,
    (i) => FocusNode(canRequestFocus: false, skipTraversal: true),
  );
  SbShellScope? _shell;
  Listenable? _toTop;

  /// 主推区「播放」能不能自动拿焦点：主推区第一次出现时决定一次。从导航切过来、
  /// 或者加载期间用户已经按键去了导航，就不能（焦点留在导航上）
  bool? _heroAutofocus;

  @override
  void initState() {
    super.initState();
    SbFocusRegistry.attach(_heroGroup, _heroTarget);
    FocusManager.instance.addListener(_onFocusChanged);
    if (widget.private != null) {
      // 私人服务器不恢复、不启动公共片源
      _restoring = false;
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) => _restore());
    }
  }

  /// 私人首页放在目录栈底下：打开了剧集或文件夹时它不在前台，不能登记导航
  /// 入口、不能换舞台背景
  bool get _active =>
      widget.private == null || TickerMode.valuesOf(context).enabled;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shell = SbShellScope.maybeOf(context);
    if (!identical(shell?.toTop, _toTop)) {
      _toTop?.removeListener(_onToTop);
      _toTop = shell?.toTop;
      _toTop?.addListener(_onToTop);
    }
    // 从顶部导航按下键时落在主推区「播放」。切到别的分区时旧页面还在淡出，
    // 也会收到带着新分区的外壳：只认首页的，不然会占掉新分区的入口
    if (shell == null || shell.section == SbSection.home) {
      _shell = shell;
      if (_active) shell?.setEntry(_shown == null ? _pickerNode : _playNode);
    }
  }

  @override
  void deactivate() {
    // 同一路由内由公共首页换成私人首页时，新页面会立即登记自己的入口。
    // dispose 在帧末才执行，届时再清除就会覆盖新页面的登记。
    _shell?.setEntry(null);
    super.deactivate();
  }

  @override
  void dispose() {
    _toTop?.removeListener(_onToTop);
    FocusManager.instance.removeListener(_onFocusChanged);
    SbFocusRegistry.detach(_heroGroup, _heroTarget);
    _featTimer?.cancel();
    _hTimer?.cancel();
    _heroGroup.dispose();
    _playNode.dispose();
    _infoNode.dispose();
    _favNode.dispose();
    _pickerNode.dispose();
    for (final n in _groups.values) {
      n.dispose();
    }
    for (final c in _controllers.values) {
      c.dispose();
    }
    _compactScroll.dispose();
    for (final n in _loadingGroups) {
      n.dispose();
    }
    super.dispose();
  }

  /// 等片源从本地恢复完再决定显示什么，避免闪一下「没有片源」
  Future<void> _restore() async {
    if (!mounted) return;
    try {
      await ref.read(sourceLibraryProvider.notifier).restore();
    } catch (e) {
      debugPrint('首页恢复片源失败: $e');
    }
    if (mounted) setState(() => _restoring = false);
  }

  // ═══════════════ 焦点 ═══════════════

  FocusNode _groupOf(String key) => _groups.putIfAbsent(
    key,
    () => FocusNode(
      debugLabel: 'home-row:$key',
      canRequestFocus: false,
      skipTraversal: true,
    ),
  );

  ScrollController _controllerOf(String key) =>
      _controllers.putIfAbsent(key, ScrollController.new);

  GlobalKey _rowKeyOf(String key) =>
      _rowKeys.putIfAbsent(key, () => GlobalKey(debugLabel: 'home-row:$key'));

  String? get _focusedRow {
    for (final e in _groups.entries) {
      if (e.value.hasFocus) return e.key;
    }
    return null;
  }

  void _onFocusChanged() {
    if (!mounted) return;
    final pf = FocusManager.instance.primaryFocus;
    if (_pendingDown?.origin != pf) _pendingDown = null;
    if (pf == null) return;
    if (_heroGroup.hasFocus) {
      if (!identical(_heroMem, pf)) {
        _heroMem = pf;
        // 导航上按下键回到上次停留的主推按钮（原型 `heroMem`）
        _shell?.setEntry(pf);
      }
      if (_browsing || _curKey != null) {
        setState(() {
          _browsing = false;
          _curKey = null;
        });
      }
      final s = _shown;
      if (s != null) _showBackdrop(s.video);
      return;
    }
    final row = _focusedRow;
    if (row == null) return;
    _rowMem[row] = pf;
    if (!_browsing || _curKey != row) {
      setState(() {
        _browsing = true;
        _curKey = row;
        final index = _shelves.indexWhere((s) => s.key == row);
        if (index >= 0 && _shelves[index].items != null) {
          final contentIndex = _shelves
              .take(index)
              .where((s) => !s.picker)
              .length;
          _reach = math.max(_reach, contentIndex + _prefetch);
        }
      });
    }
  }

  /// 卡片得到焦点：背景马上跟过去，主推区稍等一下再换（快速移动时不每格都换）
  void _onEntryFocus(HomeEntry e) {
    _showBackdrop(e.video);
    _featTimer?.cancel();
    if (_featured?.key == e.key && _featured?.history == e.history) return;
    _featTimer = Timer(const Duration(milliseconds: 110), () {
      if (mounted) setState(() => _featured = e);
    });
  }

  void _showBackdrop(VideoItem v, {bool instant = false}) {
    if (!_active) return;
    ref
        .read(stageBackdropProvider.notifier)
        .show(_backdropOf(v), instant: instant);
  }

  BackdropSpec _backdropOf(VideoItem v) {
    final private = privateBackdropOf(ref, v);
    if (private != null) return private;
    final bd = v.backdrop?.trim() ?? '';
    final cover = v.cover.trim();
    final url = bd.isNotEmpty ? bd : (cover.isNotEmpty ? cover : null);
    return BackdropSpec(url: url, title: v.title, year: v.year);
  }

  /// 页面在屏幕上的范围（全局坐标）
  Rect _pageRect() {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return Rect.largest;
    return MatrixUtils.transformRect(
      box.getTransformTo(null),
      Offset.zero & box.size,
    );
  }

  /// 这一行里该落焦点的元素：记住的那张，否则横向离 [x]（默认当前焦点）最近的
  /// 那张，优先挑完整在屏幕里的。
  FocusNode? _targetIn(String key, {double? x}) {
    final g = _groups[key];
    if (g == null || g.context == null) return null;
    final nodes = g.traversalDescendants
        .where((n) => n.canRequestFocus && n.context != null)
        .toList();
    if (nodes.isEmpty) return null;
    if (x == null) {
      final m = _rowMem[key];
      if (m != null && nodes.contains(m)) return m;
    }
    final page = _pageRect();
    final pf = FocusManager.instance.primaryFocus;
    // 焦点丢了（比如重试按钮被换成了卡片）时从行首找
    final refX =
        x ??
        (pf == null || pf is FocusScopeNode ? page.left : pf.rect.center.dx);
    final visible = nodes
        .where(
          (n) => n.rect.left >= page.left - 1 && n.rect.right <= page.right + 1,
        )
        .toList();
    final pool = visible.isEmpty ? nodes : visible;
    return pool.reduce(
      (a, b) =>
          (a.rect.center.dx - refX).abs() <= (b.rect.center.dx - refX).abs()
          ? a
          : b,
    );
  }

  void _focusHero() {
    final m = _heroMem;
    final n = m != null && m.context != null && m.canRequestFocus
        ? m
        : _playNode;
    if (!sbNodeAlive(n)) {
      if (_shell != null) {
        _shell!.focusNav();
      } else {
        SbFocusRegistry.nudgePrimary(TraversalDirection.up);
      }
      return;
    }
    n.requestFocus();
  }

  /// 上下键（原型 `home.onMove`）：整行切换。返回 false 表示不归首页管。
  bool _moveRow(TraversalDirection d, {double? x}) {
    _pendingDown = null;
    final down = d == TraversalDirection.down;
    final inHero = _heroGroup.hasFocus;
    final row = inHero ? null : (x != null ? _curKey : _focusedRow);
    if (!inHero && row == null && x == null) return false;
    var i = row == null ? -1 : _shelves.indexWhere((s) => s.key == row);
    if (row == null && !down) return x != null;
    while (true) {
      i += down ? 1 : -1;
      if (i < 0) {
        _focusHero();
        return true;
      }
      if (i >= _shelves.length) {
        SbFocusRegistry.nudgePrimary(d);
        return true;
      }
      final s = _shelves[i];
      final t = s.live ? _targetIn(s.key, x: x) : null;
      if (t != null) {
        t.requestFocus();
        return true;
      }
      // 已确认空的分类在构建时已被移除。向下不能越过仍在等待的行；
      // 向上则始终允许退回已加载的内容或主推区。
      if (down) {
        final origin = FocusManager.instance.primaryFocus;
        if (origin != null && (inHero || _focusedRow != null)) {
          _pendingDown = (origin: origin, x: x);
        }
        return true;
      }
    }
  }

  void _resumeDown(Duration _) {
    final pending = _pendingDown;
    if (!mounted || pending == null) return;
    _pendingDown = null;
    if (!pending.origin.hasPrimaryFocus ||
        !_active ||
        sbNavClaimsFocus ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    // 数据刷新后再按原焦点定位下一行：中间可能有空行被移除。
    _moveRow(TraversalDirection.down, x: pending.x);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final d = SbKeys.direction(e.logicalKey);
    if (d != TraversalDirection.down) _pendingDown = null;
    if (d != TraversalDirection.up && d != TraversalDirection.down) {
      return KeyEventResult.ignored;
    }
    if (_heroGroup.hasFocus && d == TraversalDirection.up) {
      // 主推区再往上是导航（直接交给导航：翻回来的行还在动画里，按位置找
      // 可能会落到它们身上）
      final shell = SbShellScope.maybeOf(context);
      if (shell == null) return KeyEventResult.ignored;
      shell.nav.enter();
      return KeyEventResult.handled;
    }
    return _moveRow(d!) ? KeyEventResult.handled : KeyEventResult.ignored;
  }

  /// 返回键「回到顶部」：行回到第一行、行内回到开头，按钮弹回
  void _onToTop() {
    if (!mounted || !_active) return;
    _pendingDown = null;
    _featTimer?.cancel();
    setState(() {
      _curKey = null;
      _browsing = false;
      _rowMem.clear();
      _heroMem = _playNode;
    });
    _shell?.setEntry(_shown == null ? _pickerNode : _playNode);
    final reduce = context.sbReduceMotion;
    for (final c in [..._controllers.values, _compactScroll]) {
      if (!c.hasClients || c.offset == 0) continue;
      if (reduce) {
        c.jumpTo(0);
      } else {
        c.animateTo(0, duration: SbMotion.page, curve: SbMotion.expoOut);
      }
    }
  }

  /// 卡片被移走 / 整行重新加载后焦点丢了：放回当前行（或主推区）
  void _recoverFocus({String? prefer}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final route = ModalRoute.of(context);
      if (route != null && !route.isCurrent) return;
      if (sbNavClaimsFocus || (_shell?.nav.hasFocus ?? false)) return;
      final pf = FocusManager.instance.primaryFocus;
      if (pf != null && pf is! FocusScopeNode) return;
      for (final k in [?prefer, ?_curKey]) {
        final t = _targetIn(k);
        if (t != null) {
          t.requestFocus();
          return;
        }
      }
      final first = _shelves.where((s) => s.live).firstOrNull;
      final t = first == null ? null : _targetIn(first.key);
      t != null ? t.requestFocus() : _focusHero();
    });
  }

  // ═══════════════ 滚轮 ═══════════════

  Duration _now(Duration stamp) =>
      stamp == Duration.zero ? _clock.elapsed : stamp;

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      final s = e as PointerScrollEvent;
      var dx = s.scrollDelta.dx;
      var dy = s.scrollDelta.dy;
      if (HardwareKeyboard.instance.isShiftPressed && dx == 0) {
        dx = dy;
        dy = 0;
      }
      _onWheel(dx, dy, s.position, _now(s.timeStamp));
    });
  }

  void _onPanZoom(PointerPanZoomUpdateEvent e) {
    // 触控板：手指往上划 = 内容往下翻
    _onWheel(-e.panDelta.dx, -e.panDelta.dy, e.position, _now(e.timeStamp));
  }

  void _onWheel(double dx, double dy, Offset pos, Duration now) {
    // 卡片放大成整屏期间按键被锁住，滚轮也不翻行
    if (SbKeyLock.locked) return;
    if (dx.abs() > dy.abs()) {
      _hWheel(pos, dx);
      return;
    }
    final step = _wheel.feed(dy, now);
    if (step == 0) return;
    // 焦点跟着鼠标：落在新一行里横向离鼠标最近的那张
    _moveRow(
      step > 0 ? TraversalDirection.down : TraversalDirection.up,
      x: pos.dx,
    );
  }

  /// 鼠标所在的那一行（翻过去的行不算）
  String? _rowAt(Offset pos) {
    final cur = _curKey == null
        ? 0
        : math.max(0, _shelves.indexWhere((s) => s.key == _curKey));
    for (var i = cur; i < _shelves.length; i++) {
      final box = _rowKeys[_shelves[i].key]?.currentContext?.findRenderObject();
      if (box is! RenderBox || !box.hasSize) continue;
      final r = MatrixUtils.transformRect(
        box.getTransformTo(null),
        Offset.zero & box.size,
      );
      if (r.contains(pos)) return _shelves[i].key;
    }
    return null;
  }

  /// 一行里横向连续滚动（原型 `homeHWheel`）：滚鼠标所在的那一行，到头就停；
  /// 停下后焦点落到鼠标下的那张卡片。
  void _hWheel(Offset pos, double dx) {
    final key =
        _rowAt(pos) ??
        _curKey ??
        _shelves.where((s) => s.live).firstOrNull?.key;
    if (key == null) return;
    final c = _controllers[key];
    if (c == null || !c.hasClients) return;
    final p = c.position;
    final scale = context.design.scale;
    final from = _hTargets[key] ?? p.pixels;
    final to = (from + dx / scale).clamp(p.minScrollExtent, p.maxScrollExtent);
    _hTargets[key] = to;
    if ((to - p.pixels).abs() > .5) {
      if (context.sbReduceMotion) {
        p.jumpTo(to);
      } else {
        p.animateTo(
          to,
          duration: const Duration(milliseconds: 350),
          curve: Curves.easeOutCubic,
        );
      }
    }
    _hTimer?.cancel();
    _hTimer = Timer(const Duration(milliseconds: 380), () {
      _hTargets.remove(key);
      if (mounted) _focusUnderPointer(key, pos);
    });
  }

  void _focusUnderPointer(String key, Offset pos) {
    final g = _groups[key];
    if (g == null || g.context == null) return;
    for (final n in g.traversalDescendants) {
      if (n.canRequestFocus && n.rect.contains(pos)) {
        if (!n.hasPrimaryFocus) n.requestFocus();
        return;
      }
    }
    // 鼠标不在卡片上，而焦点被滚出了屏幕：落到离鼠标最近的那张
    final pf = FocusManager.instance.primaryFocus;
    if (pf == null || !g.hasFocus) return;
    final page = _pageRect();
    if (pf.rect.left >= page.left && pf.rect.right <= page.right) return;
    _targetIn(key, x: pos.dx)?.requestFocus();
  }

  // ═══════════════ 动作 ═══════════════

  Site? _siteOf(String key) {
    for (final s in ref.read(sitesProvider)) {
      if (s.key == key) return s;
    }
    return null;
  }

  void _openLibrary(Category category) {
    final site = _siteOf(category.siteKey);
    context.go('/library', extra: {'category': category, 'site': ?site});
  }

  /// 私人首页某一行的「查看全部」：片库选中这个媒体库（磁力索引的热门、
  /// 高分这几行还要选中对应的排序）
  void _openPrivateLibrary(PrivateItem view) {
    final shelf = _shelfOf(view);
    context.go(
      '/library',
      extra: {
        'privateView': shelf?.library ?? view.id,
        'privateSort': ?shelf?.sort?.name,
      },
    );
  }

  PrivateShelf? _shelfOf(PrivateItem view) {
    final c = widget.private;
    if (c == null) return null;
    return privateShelvesOf(c)?.where((s) => s.id == view.id).firstOrNull;
  }

  /// 这一行能不能「查看全部」（今日更新不能：片库里没有这个分类）
  bool _hasLibrary(PrivateItem view) {
    final c = widget.private;
    if (c == null || privateShelvesOf(c) == null) return true;
    return _shelfOf(view)?.library != null;
  }

  void _menu(HomeEntry e, BuildContext from) {
    // 记下按菜单键时的卡片：移除后焦点要从它挪到旁边那张
    final card = FocusManager.instance.primaryFocus;
    showTitleMenu(
      context,
      ref,
      e.video,
      from: from,
      onDropped: () => _drop(e.key, card),
    );
  }

  /// 从继续观看移除：卡片收起，焦点移到相邻的卡片（最后一部被移除时整行收起，
  /// 焦点去下一行）
  void _drop(String key, FocusNode? card) {
    if (!mounted) return;
    // 先把焦点从这张卡片上挪开（菜单正在收起，收起后焦点会回到这里）
    final g = _groups[_contKey];
    if (card != null &&
        card.context != null &&
        g != null &&
        g.descendants.contains(card)) {
      final next = _neighborOf(card, g) ?? _nextRowTarget(_contKey);
      next != null ? next.requestFocus() : _focusHero();
    }
    // 删除动作已使历史失效，收起动画要用屏幕上最后一次渲染的条目和位置。
    final cont = _shelves
        .where((s) => s.key == _contKey)
        .firstOrNull
        ?.items
        ?.valueOrNull;
    if (cont == null) return;
    final i = cont.indexWhere((e) => e.key == key);
    if (i < 0) return;
    setState(() => _collapsing[key] = (i, cont[i].history!));
  }

  /// 同一行里右边那张，没有就左边那张
  FocusNode? _neighborOf(FocusNode card, FocusNode group) {
    final from = card.rect;
    FocusNode? right, left;
    for (final n in group.traversalDescendants) {
      if (n == card || !n.canRequestFocus || n.context == null) continue;
      final r = n.rect;
      if (r.left > from.left) {
        if (right == null || r.left < right.rect.left) right = n;
      } else if (r.left < from.left) {
        if (left == null || r.left > left.rect.left) left = n;
      }
    }
    return right ?? left;
  }

  /// [key] 下面第一行能落焦点的地方
  FocusNode? _nextRowTarget(String key) {
    final idx = _shelves.indexWhere((s) => s.key == key);
    for (var j = idx + 1; j < _shelves.length; j++) {
      if (!_shelves[j].live) continue;
      final t = _targetIn(_shelves[j].key);
      if (t != null) return t;
    }
    return null;
  }

  void _collapsed(String key) {
    if (!mounted) return;
    setState(() {
      _collapsing.remove(key);
      _dropped.add(key);
    });
    _recoverFocus();
  }

  void _retry(Category c) {
    final key = (siteKey: c.siteKey, categoryId: c.id);
    _retrying.add(_catKey(c));
    ref.invalidate(categoryItemsProvider(key));
  }

  void _retryView(PrivateItem view) {
    final c = widget.private;
    if (c == null) return;
    _retrying.add(_viewKey(view));
    ref.invalidate(privateLatestProvider((connection: c, parent: view.id)));
  }

  static String _catKey(Category c) => 'cat:${c.siteKey}:${c.id}';
  static String _viewKey(PrivateItem v) => 'view:${v.id}';

  // ═══════════════ 数据 ═══════════════

  List<_Shelf> _arrangeShelves(
    List<_Shelf> rows,
    HomeEntry? shown,
    bool compact,
  ) {
    // 无主推或只有本地续看时，仍能在网络请求完成前切换片源。从入口按下
    // 等待首个分类时，等焦点移走再把入口放回页尾。
    final waitingFromPicker = _pendingDown?.origin == _pickerNode;
    if (!compact &&
        widget.private == null &&
        rows.firstOrNull?.key == _contKey &&
        (waitingFromPicker || !rows.skip(1).any((s) => s.live))) {
      return _shelves = [rows.first, _pickerShelf, ...rows.skip(1)];
    }
    final pickerFirst = shown == null || waitingFromPicker;
    return _shelves = [
      if (pickerFirst) _pickerShelf,
      ...rows,
      if (!pickerFirst) _pickerShelf,
    ];
  }

  /// 继续观看的条目（正在收起的条目在数据里没了也先留着，收完再去掉）
  List<HomeEntry> _contEntries(List<WatchHistory> hs) {
    _dropped.removeWhere(
      (k) => !hs.any((h) => h.storageKey == k) && !_collapsing.containsKey(k),
    );
    final list = [
      for (final h in hs)
        if (!_dropped.contains(h.storageKey))
          HomeEntry(VideoItem.fromHistory(h), h),
    ];
    for (final MapEntry(:key, value: (i, h)) in _collapsing.entries) {
      if (list.any((e) => e.key == key)) continue;
      list.insert(
        math.min(i, list.length),
        HomeEntry(VideoItem.fromHistory(h), h),
      );
    }
    return list;
  }

  // ═══════════════ 私人服务器 ═══════════════

  HomeEntry _privateEntry(PrivateConnection c, PrivateItem item) =>
      HomeEntry(privateVideo(c, item));

  /// 私人首页：主推区 + 继续观看 + 每个媒体库一行最近添加 + 片源行，和公共
  /// 首页同一套布局与按键。磁力索引按它自己的几行排（[privateShelvesOf]：今日
  /// 更新、各类最近更新、热门、高分），每一行和媒体库一样各自加载、各自重试。
  Widget _privateBody(PrivateConnection c, bool compact, bool active) {
    final views = ref.watch(privateViewsProvider(c));
    if (!views.hasValue) {
      if (views.hasError && !views.isLoading) {
        return _state(
          icon: Icons.cloud_off_rounded,
          title: '私人服务器没有连上',
          text: '无法加载媒体库，请检查服务器连接和账号权限',
          retry: true,
          onRetry: () => ref.invalidate(privateViewsProvider(c)),
        );
      }
      return _loading(compact);
    }
    final list = views.requireValue;
    final libraries = list.where((i) => !i.playable).toList();
    // WebDAV 根目录里直接放的视频
    final loose = list.where((i) => i.playable).toList();
    if (libraries.isEmpty && loose.isEmpty) {
      return _state(
        icon: Icons.video_library_outlined,
        title: '这个服务器没有可浏览的媒体库',
        text: '确认账号能看到媒体库，或者换一个片源',
        retry: true,
        onRetry: () => ref.invalidate(privateViewsProvider(c)),
      );
    }

    final cont = [
      for (final i in privateContinue(ref, c).items)
        HomeEntry(privateVideo(c, i), privateHistory(c, i)),
    ];
    final rows = <_Shelf>[
      if (cont.isNotEmpty)
        _Shelf(
          key: _contKey,
          title: FixedCategories.watchHistory.name,
          note: '${cont.length} 部',
          wide: true,
          card: HomeShelfMetrics.wide,
          items: AsyncValue.data(cont),
        ),
    ];
    final custom = privateShelvesOf(c);
    if (loose.isNotEmpty && custom == null) {
      rows.add(
        _Shelf(
          key: 'private-root',
          title: '根目录',
          card: rows.isEmpty
              ? HomeShelfMetrics.firstPoster
              : HomeShelfMetrics.poster,
          items: AsyncValue.data([for (final i in loose) _privateEntry(c, i)]),
        ),
      );
    }
    final rowViews = custom == null
        ? libraries
        : [
            for (final s in custom)
              PrivateItem(id: s.id, title: s.title, kind: MediaKind.folder),
          ];
    for (final view in rowViews) {
      final index = rows.length;
      final key = _viewKey(view);
      AsyncValue<List<HomeEntry>>? items;
      if (!compact && index <= _reach) {
        final raw = ref.watch(
          privateLatestProvider((connection: c, parent: view.id)),
        );
        // 加载出来是空的媒体库不显示
        if (raw.hasValue && !raw.isLoading && raw.value!.isEmpty) continue;
        items = raw.whenData((l) => [for (final i in l) _privateEntry(c, i)]);
        if (_retrying.contains(key) && !raw.isLoading) {
          _retrying.remove(key);
          if (raw.hasValue) _recoverFocus(prefer: key);
        }
      }
      rows.add(
        _Shelf(
          key: key,
          title: view.title,
          card: index == 0
              ? HomeShelfMetrics.firstPoster
              : HomeShelfMetrics.poster,
          items: items,
          view: view,
        ),
      );
    }
    _releaseRows(rows);

    // 主推：用户聚焦过的片子，否则继续观看的第一部，否则第一行的第一部
    HomeEntry? shown;
    final f = _featured;
    if (f != null) {
      if (f.history == null) {
        shown = f;
      } else {
        // 继续观看的进度会变：用这一次的条目
        shown = cont.where((e) => e.key == f.key).firstOrNull;
        if (shown == null) _featured = null;
      }
    }
    if (shown == null) {
      for (final r in rows) {
        shown = r.items?.valueOrNull?.firstOrNull;
        if (shown != null) break;
      }
    }

    final shelves = _arrangeShelves(rows, shown, compact);
    if (shown != null && active) _shell?.setEntry(_heroMem ?? _playNode);
    _syncBackdrop(shown);
    final feature = _feature(shown, compact: compact);
    return compact
        ? _compact(shelves, feature, (v) => HomeEntry(v))
        : _tv(shelves, feature);
  }

  // ═══════════════ 构建 ═══════════════

  @override
  Widget build(BuildContext context) {
    final d = context.design;
    // 横屏平板的画布也可能放得下 TV 版，但触屏仍需要能拖动的列表和轨道。
    final compact = d.mobile || d.compact || d.size.height < 1000;
    // 骨架和空状态都能从导航按下键进入片源选择；有主推时保留原来的播放入口。
    final active = _active;
    if (active) _shell?.setEntry(_pickerNode);
    if (_restoring) return _loading(compact);
    final private = widget.private;
    if (private != null) return _privateBody(private, compact, active);
    final sites = ref.watch(homeSitesProvider);
    if (_homeIdentity != sites.firstOrNull?.identity) {
      _homeIdentity = sites.firstOrNull?.identity;
      _reach = _prefetch;
      _pendingDown = null;
      _featTimer?.cancel();
      _featured = null;
      _shown = null;
      _backdropKey = null;
    }
    if (sites.isEmpty) {
      return ref.watch(sitesProvider).isEmpty ? _noSource() : _unavailable();
    }
    final categories = ref.watch(categoriesProvider);
    return categories.when(
      loading: () => _loading(compact),
      error: (e, _) => _state(
        icon: Icons.cloud_off_rounded,
        title: '首页没有加载出来',
        text: sourceErrorMessage(e),
        retry: true,
      ),
      data: (list) {
        final cats = list.where((c) => c.type == CategoryType.dynamic).toList();
        if (cats.isEmpty) {
          return _state(
            icon: Icons.video_library_outlined,
            title: '这个片源没有可浏览的分类',
            text: '换一个首页片源，或者到片源管理里重新检测',
            retry: true,
          );
        }
        final histories =
            ref.watch(watchHistoryProvider).valueOrNull ?? const [];
        final byVideo = {for (final h in histories) (h.siteKey, h.videoId): h};
        HomeEntry entry(VideoItem v) =>
            HomeEntry(v, byVideo[(v.siteKey, v.id)]);
        final cont = _contEntries(histories);
        final rows = _buildShelves(cats, cont, entry, watch: !compact);
        final shown = _resolveShown(cont, rows, entry);
        final shelves = _arrangeShelves(rows, shown, compact);
        if (shown != null) {
          _shell?.setEntry(_heroMem ?? _playNode);
        }
        _syncBackdrop(shown);
        final feature = _feature(shown, compact: compact);
        return compact
            ? _compact(shelves, feature, entry)
            : _tv(shelves, feature);
      },
    );
  }

  // ── 空 / 出错 ──

  Widget _stateFrame(Widget child) => Padding(
    padding: EdgeInsets.fromLTRB(
      SbSize.gutter,
      context.sbPageTop,
      SbSize.gutter,
      SbSize.safeY,
    ),
    child: Center(child: SingleChildScrollView(child: child)),
  );

  Widget _noSource() => _stateFrame(
    Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SbStateView(
          icon: Icons.video_library_outlined,
          title: '还没有启用的片源',
          text: '添加或启用公共站点，或切换到私人服务器',
          actions: [
            SbStateAction(
              label: '去添加片源',
              icon: Icons.add_rounded,
              debugLabel: 'home-add-source',
              onPressed: () => context.push('/source'),
            ),
            SbStateAction(
              label: '打开设置',
              icon: Icons.settings_outlined,
              onPressed: () => context.go('/settings'),
            ),
          ],
        ),
        const SizedBox(height: 28),
        _picker(showCurrent: false),
      ],
    ),
  );

  Widget _unavailable() => _state(
    icon: Icons.cloud_off_rounded,
    title: '当前启用的片源暂不可用',
    text: '可以重新检测，或者换一个首页片源',
    retry: true,
  );

  Widget _state({
    required IconData icon,
    required String title,
    String? text,
    bool retry = false,
    VoidCallback? onRetry,
  }) => _stateFrame(
    Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SbStateView(
          icon: icon,
          title: title,
          text: text,
          actions: [
            if (retry)
              SbStateAction(
                label: '重新检测',
                icon: Icons.refresh_rounded,
                debugLabel: 'home-recheck',
                onPressed:
                    onRetry ??
                    () {
                      ref.read(sourceHealthProvider.notifier).refreshAll();
                      ref.invalidate(categoriesProvider);
                    },
              ),
            SbStateAction(
              label: '管理片源',
              icon: Icons.tune_rounded,
              debugLabel: 'home-manage-source',
              onPressed: () => context.push('/source'),
            ),
          ],
        ),
        const SizedBox(height: 28),
        _picker(),
      ],
    ),
  );

  Widget _picker({bool showCurrent = true}) => IntrinsicWidth(
    child: HomeSourcePicker(
      key: _pickerWidgetKey,
      focusNode: _pickerNode,
      showCurrent: showCurrent,
    ),
  );

  // ── 主推区 ──

  Widget _feature(HomeEntry? shown, {required bool compact}) {
    final v = shown?.video;
    final private = widget.private;
    final bool fav;
    if (private != null) {
      fav = v != null && privateIsFavorite(ref, private, v.id);
    } else {
      final favs = ref.watch(favoritesProvider);
      fav =
          v != null &&
          favs.any((f) => f.videoId == v.id && f.siteKey == v.siteKey);
    }
    final siteName = private != null
        ? private.name
        : v == null
        ? null
        : _siteOf(v.siteKey)?.name;
    if (v != null) _heroAutofocus ??= sbPageMayAutofocus(context);
    final kicker = <String>[
      if (v != null && shown?.history != null && v.mediaType == null)
        '继续观看'
      else if ((v?.mediaType ?? '').trim().isNotEmpty)
        v!.mediaType!.trim(),
      if (siteName != null && siteName.trim().isNotEmpty) siteName.trim(),
    ];
    return Focus(
      focusNode: _heroGroup,
      canRequestFocus: false,
      skipTraversal: true,
      child: HomeFeature(
        video: v,
        history: shown?.history,
        kicker: kicker,
        favorite: fav,
        browsing: !compact && _browsing,
        hint: _curKey != _pickerKey,
        resumeHint: _curKey == _contKey,
        compact: compact,
        autofocus: !context.design.mobile && (_heroAutofocus ?? true),
        playNode: _playNode,
        infoNode: _infoNode,
        favNode: _favNode,
        onPlay: () {
          final s = _shown;
          if (s != null) playTitle(context, ref, s.video);
        },
        onInfo: () {
          final s = _shown;
          if (s != null) openTitle(context, ref, s.video);
        },
        onFavorite: () {
          final s = _shown;
          if (s != null) toggleFavorite(ref, s.video);
        },
        onMenu: (from) {
          final s = _shown;
          if (s == null) return;
          showTitleMenu(
            context,
            ref,
            s.video,
            from: from,
            onDropped: () => _drop(s.key, null),
          );
        },
      ),
    );
  }

  /// 本次展示的主推：用户聚焦过的片子，否则继续观看的第一部，否则推荐位
  HomeEntry? _resolveShown(
    List<HomeEntry> cont,
    List<_Shelf> shelves,
    HomeEntry Function(VideoItem) entry,
  ) {
    final f = _featured;
    if (f != null) {
      if (f.video.historyEpisodeIndex == null) return entry(f.video);
      // 继续观看卡片的视频本身也包含续播位置，不能复用上次聚焦时的快照。
      final current = cont.where((e) => e.key == f.key).firstOrNull;
      if (current != null) return current;
      _featured = null;
    }
    if (cont.isNotEmpty) return cont.first;
    final banner = ref.watch(bannerItemsProvider).valueOrNull ?? const [];
    if (banner.isNotEmpty) return entry(banner.first);
    for (final s in shelves) {
      final first = s.items?.valueOrNull?.firstOrNull;
      if (first != null) return first;
    }
    return null;
  }

  void _syncBackdrop(HomeEntry? shown) {
    _shown = shown;
    if (shown == null || _featured != null || !_active) return;
    // 按背景本身比较，不只看是哪部片子：私人服务器的继续观看先显示本机记录
    // （没有图），服务器的清单到了以后同一集才带上背景图
    final key = _backdropOf(shown.video).key;
    if (key == _backdropKey) return;
    final first = _backdropKey == null;
    _backdropKey = key;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _showBackdrop(shown.video, instant: first);
    });
  }

  // ── 行 ──

  /// [watch]：电视版在页面里监听各行数据（判断空行、能不能落焦点），只加载
  /// 当前行往下几行；手机版由各行自己懒加载。
  List<_Shelf> _buildShelves(
    List<Category> cats,
    List<HomeEntry> cont,
    HomeEntry Function(VideoItem) entry, {
    required bool watch,
  }) {
    final shelves = <_Shelf>[];
    if (cont.isNotEmpty) {
      shelves.add(
        _Shelf(
          key: _contKey,
          title: FixedCategories.watchHistory.name,
          note: '${cont.length} 部',
          wide: true,
          card: HomeShelfMetrics.wide,
          items: AsyncValue.data(cont),
        ),
      );
    }
    for (final c in cats) {
      final index = shelves.length;
      AsyncValue<List<HomeEntry>>? items;
      if (watch && index <= _reach) {
        final key = _catKey(c);
        final raw = ref.watch(
          categoryItemsProvider((siteKey: c.siteKey, categoryId: c.id)),
        );
        // 加载出来是空的行不显示
        if (raw.hasValue && !raw.isLoading && raw.value!.items.isEmpty) {
          continue;
        }
        items = raw.whenData((r) => r.items.map(entry).toList());
        if (_retrying.contains(key) && !raw.isLoading) {
          _retrying.remove(key);
          if (raw.hasValue) _recoverFocus(prefer: key);
        }
      }
      shelves.add(
        _Shelf(
          key: _catKey(c),
          title: c.name,
          card: index == 0
              ? HomeShelfMetrics.firstPoster
              : HomeShelfMetrics.poster,
          items: items,
          category: c,
        ),
      );
    }
    _releaseRows(shelves);
    return shelves;
  }

  /// 释放已经不存在的行
  void _releaseRows(List<_Shelf> shelves) {
    final keys = {_pickerKey, for (final s in shelves) s.key};
    for (final k in _groups.keys.where((k) => !keys.contains(k)).toList()) {
      final g = _groups.remove(k)!;
      WidgetsBinding.instance.addPostFrameCallback((_) => g.dispose());
      _rowMem.remove(k);
    }
    for (final k
        in _controllers.keys.where((k) => !keys.contains(k)).toList()) {
      final c = _controllers.remove(k)!;
      WidgetsBinding.instance.addPostFrameCallback((_) => c.dispose());
    }
    _rowKeys.removeWhere((k, _) => !keys.contains(k));
  }

  Widget _shelf(
    _Shelf s, {
    required bool compact,
    int cur = 0,
    int i = 0,
    AsyncValue<List<HomeEntry>>? items,
  }) {
    final c = s.category;
    final view = s.view;
    if (s.picker) {
      return _PickerShelf(
        group: _groupOf(s.key),
        button: _picker(),
        current: i == cur,
        past: i < cur,
        compact: compact,
      );
    }
    final cont = s.key == _contKey;
    return HomeShelf(
      title: s.title,
      note: s.note,
      group: _groupOf(s.key),
      controller: _controllerOf(s.key),
      cardSize: compact
          ? (s.wide
                ? HomeShelfMetrics.compactWide
                : HomeShelfMetrics.compactPoster)
          : s.card,
      wide: s.wide,
      items: items ?? s.items,
      current: compact || i == cur,
      past: !compact && i < cur,
      compact: compact,
      debugKey: s.key,
      collapsing: cont ? _collapsing.keys.toSet() : const {},
      onCollapsed: _collapsed,
      onEntryFocus: _onEntryFocus,
      // 带进度的条目 OK 从上次的位置续播；其他片子 OK 进详情
      onOpen: cont
          ? (e) => playTitle(context, ref, e.video)
          : (e) => openTitle(context, ref, e.video),
      onPlay: (e) => playTitle(context, ref, e.video),
      onMenu: _menu,
      onRetry: c != null
          ? () => _retry(c)
          : view != null
          ? () => _retryView(view)
          : null,
      onMore: c != null
          ? () => _openLibrary(c)
          : view != null && _hasLibrary(view)
          ? () => _openPrivateLibrary(view)
          : null,
      moreLabel: c?.name ?? view?.title,
    );
  }

  // ── 电视 / 电脑 ──

  Widget _tv(List<_Shelf> shelves, Widget feature) {
    var cur = _curKey == null ? 0 : shelves.indexWhere((s) => s.key == _curKey);
    if (cur < 0) cur = 0;
    if (_pendingDown != null) {
      WidgetsBinding.instance.addPostFrameCallback(_resumeDown);
    }
    var offset = 0.0;
    for (var i = 0; i < cur; i++) {
      offset += shelves[i].height;
    }
    if (_curKey == _lastCur && offset != _lastOffset) _jump++;
    _lastCur = _curKey;
    _lastOffset = offset;

    return _tvFrame(
      feature: feature,
      shelves: [
        for (var i = 0; i < shelves.length; i++)
          KeyedSubtree(
            key: _rowKeyOf(shelves[i].key),
            child: _shelf(shelves[i], compact: false, cur: cur, i: i),
          ),
      ],
      offset: offset,
    );
  }

  Widget _tvFrame({
    required Widget feature,
    required List<Widget> shelves,
    double offset = 0,
  }) {
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: _onPointerSignal,
        onPointerPanZoomUpdate: _onPanZoom,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Positioned(
              left: SbSize.gutter,
              top: 176,
              width: 820,
              child: feature,
            ),
            Positioned(
              left: 0,
              right: 0,
              top: _shelvesTop,
              child: TweenAnimationBuilder<double>(
                key: ValueKey(_jump),
                tween: Tween(end: -offset),
                duration: context.sbDur(const Duration(milliseconds: 450)),
                curve: SbMotion.expoOut,
                builder: (context, y, child) =>
                    Transform.translate(offset: Offset(0, y), child: child),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: shelves,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _loading(bool compact) {
    _shelves = const [];
    final rows = [
      for (var i = 0; i < 3; i++)
        HomeShelf(
          title: '',
          group: _loadingGroups[i],
          cardSize: compact
              ? HomeShelfMetrics.compactPoster
              : (i == 0
                    ? HomeShelfMetrics.firstPoster
                    : HomeShelfMetrics.poster),
          items: const AsyncValue.loading(),
          compact: compact,
        ),
    ];
    final feature = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _feature(null, compact: compact),
        _picker(showCurrent: false),
      ],
    );
    if (compact) {
      return ListView(
        physics: const NeverScrollableScrollPhysics(),
        padding: EdgeInsets.only(top: context.sbPageTop),
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 48),
            child: feature,
          ),
          const SizedBox(height: 36),
          ...rows,
        ],
      );
    }
    return _tvFrame(feature: feature, shelves: rows);
  }

  // ── 触屏 / 小画布 ──

  Widget _compact(
    List<_Shelf> shelves,
    Widget feature,
    HomeEntry Function(VideoItem) entry,
  ) {
    _pendingDown = null;
    // 整页竖向滚动，分类在滚到附近时才加载。
    return ListView.builder(
      controller: _compactScroll,
      padding: EdgeInsets.only(top: context.sbPageTop, bottom: 60),
      itemCount: 1 + shelves.length,
      itemBuilder: (context, i) {
        Widget reveal(Widget child) =>
            SbRevealOnFocus(padStart: 170, padEnd: 60, child: child);
        if (i == 0) {
          Widget hero = Padding(
            padding: const EdgeInsets.fromLTRB(48, 0, 48, 36),
            child: feature,
          );
          // 竖屏：背景图只是顶部一块横幅，主推放在横幅底部，内容行接在下面
          final banner = StageBackdrop.bannerHeight(context.design.size);
          if (banner != null) {
            hero = ConstrainedBox(
              constraints: BoxConstraints(
                minHeight: math.max(0, banner - context.sbPageTop),
              ),
              child: Align(alignment: Alignment.bottomLeft, child: hero),
            );
          }
          return reveal(hero);
        }
        final s = shelves[i - 1];
        final c = s.category;
        final view = s.view;
        final private = widget.private;
        if (view != null && private != null) {
          return Consumer(
            builder: (context, ref, _) {
              final raw = ref.watch(
                privateLatestProvider((connection: private, parent: view.id)),
              );
              if (raw.hasValue && !raw.isLoading && raw.value!.isEmpty) {
                return const SizedBox.shrink();
              }
              return reveal(
                _shelf(
                  s,
                  compact: true,
                  items: raw.whenData(
                    (l) => [for (final it in l) _privateEntry(private, it)],
                  ),
                ),
              );
            },
          );
        }
        if (c == null) return reveal(_shelf(s, compact: true));
        return Consumer(
          builder: (context, ref, _) {
            final raw = ref.watch(
              categoryItemsProvider((siteKey: c.siteKey, categoryId: c.id)),
            );
            if (raw.hasValue && !raw.isLoading && raw.value!.items.isEmpty) {
              return const SizedBox.shrink();
            }
            return reveal(
              _shelf(
                s,
                compact: true,
                items: raw.whenData((r) => r.items.map(entry).toList()),
              ),
            );
          },
        );
      },
    );
  }
}

/// 主推区的播放键：焦点在顶部按钮上按播放键，播放当前展示的片子
class _HeroTarget implements SbFocusTarget {
  _HeroTarget(this.state);
  final _HomeScreenState state;

  @override
  void nudge(TraversalDirection direction) {}

  @override
  bool menu() => false;

  @override
  bool play() {
    final s = state._shown;
    if (s == null || !state.mounted) return false;
    playTitle(state.context, state.ref, s.video);
    return true;
  }
}

/// 「首页片源」行：首页内容来自哪个片源，可以在这里换
class _PickerShelf extends StatelessWidget {
  const _PickerShelf({
    required this.group,
    required this.button,
    required this.current,
    required this.past,
    required this.compact,
  });

  final FocusNode group;
  final Widget button;
  final bool current;
  final bool past;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final pad = compact ? 48.0 : SbSize.gutter;
    return Focus(
      focusNode: group,
      canRequestFocus: false,
      skipTraversal: true,
      child: IgnorePointer(
        ignoring: past,
        child: AnimatedOpacity(
          opacity: past ? 0 : 1,
          duration: context.sbDur(const Duration(milliseconds: 300)),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                height: HomeShelfMetrics.titleHeight,
                child: Padding(
                  padding: EdgeInsets.only(left: pad),
                  child: AnimatedOpacity(
                    opacity: current ? 1 : .6,
                    duration: context.sbDur(const Duration(milliseconds: 250)),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.baseline,
                      textBaseline: TextBaseline.alphabetic,
                      children: [
                        Text('片源', style: SbText.rowTitle),
                        const SizedBox(width: 14),
                        Flexible(
                          child: Text(
                            '切换公共站点或私人服务器账号',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SbText.sub,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: HomeShelfMetrics.titleGap),
              SizedBox(
                height: SbSize.button,
                child: Padding(
                  // 片源按钮自带 16 的左右留白
                  padding: EdgeInsets.only(left: pad - 16),
                  child: Align(alignment: Alignment.centerLeft, child: button),
                ),
              ),
              const SizedBox(height: HomeShelfMetrics.bottom),
            ],
          ),
        ),
      ),
    );
  }
}
