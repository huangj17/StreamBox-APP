import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/voice_input.dart';
import '../../data/hot/hot_search_repository.dart';
import '../../data/models/category.dart';
import '../../data/models/video_item.dart';
import '../../ui/appearance.dart';
import '../../ui/backdrop.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/nav.dart';
import '../../ui/overlays.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../../widgets/tv_focus.dart';
import '../home/providers/categories_provider.dart';
import '../library/library_data.dart';
import '../../data/lan/phone_input_server.dart';
import '../shared/phone_input_sheet.dart';
import '../shared/title_actions.dart';
import 'pinyin_initials.dart';
import 'providers/search_provider.dart';

part 'search_keyboard.dart';
part 'search_widgets.dart';
part 'search_result_grid.dart';

/// 搜索（v3 液态玻璃，对应设计稿 `app.js` 的 `search`）。
///
/// 片源（CMS）只认中文片名，所以遥控器键盘输入的首字母只用来在本地联想
/// 片名（看过的、收藏的、搜过的、热搜、最近更新和首页 / 片库已经加载过的），
/// 选中联想词后才用中文片名去所有启用的站点搜索；联想不到时用「中文输入」
/// （系统输入法）。
///
/// - 左侧：输入框 + 6 列屏幕键盘（字母、数字、清空、删除、中文输入、手机输入）。电脑
///   键盘直接打字母 / 数字也能输入，退格键删除。
/// - 右侧：空闲时是大家都在搜（豆瓣热门，取不到时换成最近更新）和最近搜索；输入时是首字母联想；搜索后是关键词、
///   各站点进度和按片子合并的结果。
/// - 手机（窄屏或触屏设备）：系统键盘的输入框 + 结果网格。
class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key, this.initialKeyword, this.voiceRequest});

  /// 路由 extra 里带的关键词（`{'keyword': ...}`），进入后直接搜索
  final String? initialKeyword;

  /// 路由 extra 里的语音请求序号（`{'voice': n}`，一级页面按语音键时由
  /// `SbRoot` 带上）：每次变化都打开一次语音识别
  final int? voiceRequest;

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

/// 屏幕键盘上的键：36 个字母数字（6 列 × 6 行），下面是「清空 / 删除」和
/// 「中文输入」两行。
abstract final class _Keys {
  static const letters = 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789';
  static const clear = 36;
  static const delete = 37;
  static const ime = 38;
  static const phone = 39;
  static const count = 40;

  static String debug(int i) =>
      i < 36 ? letters[i] : const ['clear', 'delete', 'ime', 'phone'][i - 36];

  /// 方向键在键盘里的去处：>= 0 为键的下标；[bump] 回弹；[exitUp] 交给
  /// 导航；[exitRight] 进入右侧。任意两个键之间最多 10 步。
  static const bump = -1;
  static const exitUp = -2;
  static const exitRight = -3;

  static int move(int i, TraversalDirection d, {required int col}) {
    if (i < 36) {
      final r = i ~/ 6, c = i % 6;
      return switch (d) {
        TraversalDirection.left => c > 0 ? i - 1 : bump,
        TraversalDirection.right => c < 5 ? i + 1 : exitRight,
        TraversalDirection.up => r > 0 ? i - 6 : exitUp,
        TraversalDirection.down => r < 5 ? i + 6 : (c < 3 ? clear : delete),
      };
    }
    if (i == clear) {
      return switch (d) {
        TraversalDirection.left => bump,
        TraversalDirection.right => delete,
        TraversalDirection.up => 30 + (col < 3 ? col : 1),
        TraversalDirection.down => ime,
      };
    }
    if (i == delete) {
      return switch (d) {
        TraversalDirection.left => clear,
        TraversalDirection.right => exitRight,
        TraversalDirection.up => 30 + (col >= 3 ? col : 4),
        TraversalDirection.down => phone,
      };
    }
    if (i == ime) {
      return switch (d) {
        TraversalDirection.left => bump,
        TraversalDirection.right => phone,
        TraversalDirection.up => clear,
        TraversalDirection.down => bump,
      };
    }
    return switch (d) {
      TraversalDirection.left => ime,
      TraversalDirection.right => exitRight,
      TraversalDirection.up => delete,
      TraversalDirection.down => bump,
    };
  }
}

enum _Mode { idle, suggest, results }

/// 焦点节点还挂在界面上（节点由页面持有，组件移除后 `context` 仍指向已
/// 卸载的元素，只判断非空不够）
bool _isLive(FocusNode? n) => n?.context?.mounted ?? false;

/// 联想的候选片名和它的来源
class _Candidate {
  const _Candidate(this.title, this.source, this.video);
  final String title;

  /// 看过 / 收藏 / 搜过 / 热搜 / 更新 / 片单
  final String source;
  final VideoItem? video;
}

class _Suggestion {
  const _Suggestion(this.candidate, this.match, this.order);
  final _Candidate candidate;
  final InitialsMatch match;
  final int order;
  String get title => candidate.title;
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  /// 首字母最多 8 个（再多也联想不到了）
  static const _maxLetters = 8;

  /// 键盘输入的首字母
  String _q = '';

  /// 正在看结果的关键词（中文片名）
  String? _kw;

  /// 还在从键盘飞向输入框的字母个数（输入框里先隐藏它们）
  int _flying = 0;

  final _pageNode = FocusNode(
    debugLabel: 'search-page',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _bodyNode = FocusNode(
    debugLabel: 'search-body',
    canRequestFocus: false,
    skipTraversal: true,
  );
  final _keyNodes = List.generate(
    _Keys.count,
    (i) => FocusNode(debugLabel: 'search-key-${_Keys.debug(i)}'),
  );
  final _kwNode = FocusNode(debugLabel: 'search-kw');
  final _stateNode = FocusNode(debugLabel: 'search-state-action');
  final _statePhoneNode = FocusNode(debugLabel: 'search-state-phone');
  final _recentClearNode = FocusNode(debugLabel: 'search-recent-clear');
  final _hotNodes = <String, FocusNode>{};
  final _sugNodes = <String, FocusNode>{};
  final _recentNodes = <String, FocusNode>{};
  final _gridKey = GlobalKey<_SearchResultGridState>();
  final _flyKey = GlobalKey<_FlyLayerState>();
  final _stackKey = GlobalKey();
  final _caretKey = GlobalKey();
  final _idleScroll = ScrollController();
  final _text = TextEditingController();
  final _textNode = FocusNode(debugLabel: 'search-text');

  int _kbdMem = 0;
  int _kbdCol = 0;
  String? _memHot;
  String? _memSug;

  SbShellScope? _entryScope;
  Listenable? _toTop;
  late final SearchInputMemory _memory;

  _Mode get _mode => _kw != null
      ? _Mode.results
      : _q.isNotEmpty
      ? _Mode.suggest
      : _Mode.idle;

  /// 手机布局：窄屏，或者触屏设备（横屏手机的画布只有 700 多高，放不下
  /// 屏幕键盘，而且系统输入法更好用）
  bool get _compact {
    final d = context.design;
    return d.compact || d.mobile;
  }

  bool get _isCurrent => ModalRoute.of(context)?.isCurrent ?? true;

  @override
  void initState() {
    super.initState();
    _memory = ref.read(searchInputMemoryProvider);
    if (widget.initialKeyword?.trim().isNotEmpty != true &&
        widget.voiceRequest == null) {
      _restore();
    }
    _memory.owner = this;
    _scheduleInitialSearch(widget.initialKeyword);
    if (widget.voiceRequest != null) _scheduleVoice();
  }

  /// 记下现在的首字母和关键词（每次构建都写，便宜；只有最新的搜索页写）
  void _remember() {
    if (!identical(_memory.owner, this)) return;
    _memory
      ..letters = _q
      ..keyword = _kw;
  }

  /// 切到别的分区再回来：恢复上次的首字母和关键词。关键词重新搜一遍
  /// （结果不跨页面保留），但不移动焦点：从导航停留切过来时焦点要留在导航上。
  void _restore() {
    _q = _memory.letters;
    final kw = _memory.keyword;
    if (kw == null) return;
    _kw = kw;
    _text.text = kw;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _kw == kw) ref.read(searchProvider.notifier).search(kw);
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shell = SbShellScope.maybeOf(context);
    if (shell?.toTop != _toTop) {
      _toTop?.removeListener(_onToTop);
      _toTop = shell?.toTop?..addListener(_onToTop);
    }
    // 从导航按下键进入时落在键盘上（上次停留的键，默认 A）
    if (shell != null && shell.section == SbSection.search) {
      _entryScope = shell;
      shell.setEntry(_keyNodes[_kbdMem]);
    }
  }

  @override
  void didUpdateWidget(SearchScreen old) {
    super.didUpdateWidget(old);
    if (widget.initialKeyword?.trim() != old.initialKeyword?.trim()) {
      _scheduleInitialSearch(widget.initialKeyword);
    }
    if (widget.voiceRequest != null &&
        widget.voiceRequest != old.voiceRequest) {
      _scheduleVoice();
    }
  }

  void _scheduleVoice() => WidgetsBinding.instance.addPostFrameCallback((_) {
    if (mounted) unawaited(_listenVoice());
  });

  bool _listening = false;

  /// 语音搜索：系统语音识别听到片名后直接搜索所有站点
  Future<void> _listenVoice() async {
    if (_listening) return;
    final voice = ref.read(voiceInputProvider);
    if (!await voice.available()) {
      SbToast.show(
        '这台设备没有语音识别，可以用中文输入或手机输入',
        icon: Icons.mic_off_outlined,
        tone: SbTone.neutral,
      );
      return;
    }
    _listening = true;
    try {
      final text = await voice.listen();
      if (mounted && text != null) _runSearch(text);
    } finally {
      _listening = false;
    }
  }

  void _scheduleInitialSearch(String? keyword) {
    final kw = keyword?.trim();
    if (kw == null || kw.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _runSearch(kw);
    });
  }

  @override
  void dispose() {
    _remember();
    _entryScope?.setEntry(null);
    _toTop?.removeListener(_onToTop);
    for (final n in [
      _pageNode,
      _bodyNode,
      ..._keyNodes,
      _kwNode,
      _stateNode,
      _statePhoneNode,
      _recentClearNode,
      ..._hotNodes.values,
      ..._sugNodes.values,
      ..._recentNodes.values,
      _textNode,
    ]) {
      n.dispose();
    }
    _idleScroll.dispose();
    _text.dispose();
    super.dispose();
  }

  void _onToTop() {
    _gridKey.currentState?.scrollToTop();
    if (_idleScroll.hasClients) _idleScroll.jumpTo(0);
  }

  // ───────────────────────── 输入 ─────────────────────────

  /// 输入一个首字母（屏幕键盘或电脑键盘）
  void _type(String ch) {
    if (_kw != null) {
      // 看结果时再按字母：开始新的一次输入
      _kw = null;
      _q = '';
      _flying = 0;
      ref.read(searchProvider.notifier).clear();
    }
    if (_q.length >= _maxLetters) {
      setState(() {});
      SbFocusRegistry.nudgePrimary(TraversalDirection.right);
      return;
    }
    final key = _Keys.letters.indexOf(ch);
    final fly = key >= 0 && !context.sbReduceMotion && !_compact;
    _keepFocus();
    setState(() {
      _q += ch;
      if (fly) _flying++;
    });
    if (fly) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _launch(ch, key));
    }
  }

  /// 删除：看结果时先退回到联想（保留刚才的首字母），再逐个删字母
  void _delete() {
    if (_kw != null) {
      _keepFocus();
      setState(() => _kw = null);
      ref.read(searchProvider.notifier).clear();
      return;
    }
    if (_q.isEmpty) {
      SbFocusRegistry.nudgePrimary(TraversalDirection.left);
      return;
    }
    _keepFocus();
    setState(() {
      _q = _q.substring(0, _q.length - 1);
      _flying = math.min(_flying, _q.length);
    });
  }

  void _clearInput() {
    if (_q.isEmpty && _kw == null) {
      SbFocusRegistry.nudgePrimary(TraversalDirection.left);
      return;
    }
    _keepFocus();
    setState(() {
      _q = '';
      _kw = null;
      _flying = 0;
    });
    ref.read(searchProvider.notifier).clear();
  }

  /// 用中文片名去所有启用的站点搜索；焦点落在结果区顶部的关键词上
  void _runSearch(String keyword) {
    final kw = keyword.trim();
    if (kw.isEmpty) return;
    setState(() => _kw = kw);
    if (_text.text != kw) _text.text = kw;
    ref.read(searchProvider.notifier).search(kw);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isCurrent || _kw != kw) return;
      if (_compact) {
        if (_textNode.hasFocus) _textNode.unfocus();
      } else {
        _kwNode.requestFocus();
      }
    });
  }

  /// 关键词上按 OK：清除关键词，回到键盘
  void _clearKeyword() {
    setState(() => _kw = null);
    ref.read(searchProvider.notifier).clear();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _isCurrent) _focusKbd();
    });
  }

  /// 电脑键盘：字母、数字直接输入，退格删除（屏幕键盘之外的捷径）
  KeyEventResult _pageKey(FocusNode node, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final k = e.logicalKey;
    if (SbKeys.isVoice(k)) {
      if (e is KeyDownEvent) unawaited(_listenVoice());
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.backspace) {
      if (_q.isEmpty && _kw == null) return KeyEventResult.ignored;
      _delete();
      return KeyEventResult.handled;
    }
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final hw = HardwareKeyboard.instance;
    if (hw.isMetaPressed || hw.isControlPressed || hw.isAltPressed) {
      return KeyEventResult.ignored;
    }
    final ch = _charOf(k);
    if (ch == null) return KeyEventResult.ignored;
    _type(ch);
    return KeyEventResult.handled;
  }

  static String? _charOf(LogicalKeyboardKey k) {
    final digit = SbKeys.digit(k);
    if (digit != null) return '$digit';
    final label = k.keyLabel;
    if (label.length != 1) return null;
    final c = label.toUpperCase();
    return _Keys.letters.contains(c) ? c : null;
  }

  Future<void> _openIme({BuildContext? from}) async {
    final keyword = await showSbSheet<String>(
      context,
      from: from,
      width: 800,
      builder: (_) => _ImeSheet(initial: _kw ?? ''),
    );
    if (!mounted || keyword == null) return;
    _runSearch(keyword);
  }

  /// 手机输入：扫码后在手机上输入片名，提交后直接搜索；也可以改用中文输入
  Future<void> _openPhone({BuildContext? from}) async {
    final r = await showPhoneInputSheet(
      context,
      kind: PhoneInputKind.search,
      from: from,
      fallbackTitle: '改用中文输入',
      fallbackSubtitle: '电视上弹出系统输入法',
    );
    if (!mounted || r == null) return;
    if (r.fallback) {
      await _openIme(from: from != null && from.mounted ? from : null);
    } else {
      _runSearch(r.text!);
    }
  }

  // ───────────────────────── 焦点 ─────────────────────────

  void _focusKbd() => _keyNodes[_kbdMem].requestFocus();

  FocusNode? _attached(FocusNode? n) =>
      n != null && _isLive(n) && n.canRequestFocus ? n : null;

  /// 右侧内容的第一项（结果：关键词；联想：第一条；空闲：第一条更新 / 记录）
  bool _focusFirstBody() {
    final FocusNode? target = switch (_mode) {
      _Mode.results => _attached(_kwNode),
      _Mode.suggest =>
        _firstAttached(_sugNodes.values) ?? _attached(_stateNode),
      _Mode.idle => _firstAttached([
        ..._hotNodes.values,
        ..._recentNodes.values,
        _recentClearNode,
      ]),
    };
    target?.requestFocus();
    return target != null;
  }

  FocusNode? _firstAttached(Iterable<FocusNode> nodes) {
    FocusNode? best;
    for (final n in nodes) {
      if (_attached(n) == null) continue;
      if (best == null) {
        best = n;
        continue;
      }
      final a = n.rect, b = best.rect;
      if (a.top < b.top - 1 ||
          ((a.top - b.top).abs() <= 1 && a.left < b.left)) {
        best = n;
      }
    }
    return best;
  }

  /// 右侧内容要重建时：原来的焦点在右侧、重建后不见了，就落到新内容的第一项
  void _keepFocus() {
    final before = FocusManager.instance.primaryFocus;
    final inBody = _bodyNode.hasFocus;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isCurrent || _compact) return;
      final now = FocusManager.instance.primaryFocus;
      final lost =
          now == null ||
          now is FocusScopeNode ||
          inBody && before != null && !_isLive(before);
      if (!lost) return;
      if (!_focusFirstBody()) _focusKbd();
    });
  }

  /// 从键盘最右列按右：结果落在上次的卡片（默认第一张），联想落在第一条，
  /// 空闲时先按行对齐，对不上时落到最近更新的第一条
  bool _enterBody(FocusNode from) {
    switch (_mode) {
      case _Mode.results:
        final grid = _gridKey.currentState;
        if (grid != null && grid.hasItems) {
          grid.focusCurrent();
          return true;
        }
        final target = _attached(_stateNode) ?? _attached(_kwNode);
        target?.requestFocus();
        return target != null;
      case _Mode.suggest:
        final target =
            _attached(_sugNodes[_memSug]) ??
            _firstAttached(_sugNodes.values) ??
            _attached(_stateNode);
        target?.requestFocus();
        return target != null;
      case _Mode.idle:
        if (from.focusInDirection(TraversalDirection.right)) return true;
        final target =
            _attached(_hotNodes[_memHot]) ??
            _firstAttached([
              ..._hotNodes.values,
              ..._recentNodes.values,
              _recentClearNode,
            ]);
        target?.requestFocus();
        return target != null;
    }
  }

  /// 关键词上按下键：进入结果（上次的卡片，默认第一张）或状态按钮
  void _enterResults() {
    final grid = _gridKey.currentState;
    if (grid != null && grid.hasItems) {
      grid.focusCurrent();
    } else if (_attached(_stateNode) != null) {
      _stateNode.requestFocus();
    } else {
      SbFocusRegistry.nudgePrimary(TraversalDirection.down);
    }
  }

  KeyEventResult _keyMove(int i, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final d = SbKeys.direction(e.logicalKey);
    if (d == null) return KeyEventResult.ignored;
    final to = _Keys.move(i, d, col: _kbdCol);
    final node = _keyNodes[i];
    if (to >= 0) {
      _keyNodes[to].requestFocus();
    } else if (to == _Keys.exitUp) {
      if (!SbFocusEscape.tryEscape(node, d)) {
        SbFocusRegistry.nudgePrimary(d);
      }
    } else if (to == _Keys.exitRight) {
      if (!_enterBody(node)) SbFocusRegistry.nudgePrimary(d);
    } else {
      SbFocusRegistry.nudgePrimary(d);
    }
    return KeyEventResult.handled;
  }

  void _onKeyFocus(int i, bool focused) {
    if (!focused) return;
    _kbdMem = i;
    if (i < 36) _kbdCol = i % 6;
    _entryScope?.setEntry(_keyNodes[i]);
  }

  /// 右侧（热搜、联想、结果）：上下走到头时原地回弹（往上回到导航），不会
  /// 斜着掉进左边的键盘；左键回到键盘（键盘只从左键进入）。
  KeyEventResult _bodyKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final d = SbKeys.direction(e.logicalKey);
    final cur = FocusManager.instance.primaryFocus;
    if (d == null || cur == null) return KeyEventResult.ignored;
    switch (d) {
      case TraversalDirection.right:
        return KeyEventResult.ignored;
      case TraversalDirection.left:
        if (!cur.focusInDirection(d)) _focusKbd();
        return KeyEventResult.handled;
      case TraversalDirection.up:
      case TraversalDirection.down:
        if (d == TraversalDirection.down && _kwNode.hasPrimaryFocus) {
          _enterResults();
          return KeyEventResult.handled;
        }
        final target = _pickVertical(cur, d == TraversalDirection.up);
        if (target != null) {
          target.requestFocus();
        } else if (d != TraversalDirection.up ||
            !SbFocusEscape.tryEscape(cur, d)) {
          SbFocusRegistry.nudgePrimary(d);
        }
        return KeyEventResult.handled;
    }
  }

  /// 右侧里上 / 下最近的一项（只在右侧里找）
  FocusNode? _pickVertical(FocusNode from, bool up) {
    final a = from.rect;
    FocusNode? best;
    var bestScore = double.infinity;
    for (final n in _bodyNode.traversalDescendants) {
      if (identical(n, from) || n is FocusScopeNode) continue;
      if (!n.canRequestFocus || !_isLive(n)) continue;
      if (n.ancestors.contains(from) || from.ancestors.contains(n)) continue;
      final b = n.rect;
      if (b.isEmpty) continue;
      final dy = up ? a.top - b.bottom : b.top - a.bottom;
      if (dy < -4) continue;
      final dx = math.max(
        0.0,
        math.max(a.left, b.left) - math.min(a.right, b.right),
      );
      // 整行宽的条目对齐左边（下到一排标签时落在第一个），其他对齐中心
      final wide = a.width > b.width * 2;
      final align = wide
          ? (b.left - a.left).abs()
          : (b.center.dx - a.center.dx).abs();
      final score = math.max(0.0, dy) + dx * 3 + align * .1;
      if (score < bestScore) {
        bestScore = score;
        best = n;
      }
    }
    return best;
  }

  // ─────────────────────── 字母飞进输入框 ───────────────────────

  void _launch(String ch, int key) {
    void landed() {
      if (mounted && _flying > 0) setState(() => _flying--);
    }

    final stack = _stackKey.currentContext?.findRenderObject();
    final keyBox = _keyNodes[key].context?.findRenderObject();
    final caret = _caretKey.currentContext?.findRenderObject();
    final fly = _flyKey.currentState;
    if (stack is! RenderBox ||
        keyBox is! RenderBox ||
        caret is! RenderBox ||
        fly == null ||
        !keyBox.attached ||
        !caret.attached) {
      landed();
      return;
    }
    final style = _SearchField.queryStyle;
    final tp = TextPainter(
      text: TextSpan(text: ch, style: style),
      textDirection: TextDirection.ltr,
      textScaler: MediaQuery.textScalerOf(context),
    )..layout();
    final size = tp.size;
    tp.dispose();
    final k = keyBox.localToGlobal(Offset.zero, ancestor: stack);
    final c = caret.localToGlobal(Offset.zero, ancestor: stack);
    final from = Offset(
      k.dx + keyBox.size.width / 2 - size.width / 2,
      k.dy + 8,
    );
    final to = Offset(
      c.dx - size.width - 4,
      c.dy + caret.size.height / 2 - size.height / 2,
    );
    fly.launch(ch, from, to, style, landed);
  }

  // ───────────────────────── 动作 ─────────────────────────

  void _showBackdrop(VideoItem? video, String title) {
    final url = video?.cover;
    ref
        .read(stageBackdropProvider.notifier)
        .show(
          BackdropSpec(
            url: url == null || url.isEmpty ? null : url,
            title: video?.title ?? title,
            year: video?.year,
          ),
        );
  }

  static int _siteCount(VideoItem v) =>
      v.sources.isEmpty ? 1 : v.sources.map((s) => s.siteKey).toSet().length;

  static VideoItem _single(VideoItem v) =>
      v.sources.length == 1 ? v.sources.first : v;

  /// OK：聚合结果进聚合详情，单一站点进详情
  Future<void> _openResult(VideoItem video) async {
    if (_siteCount(video) > 1) {
      await context.push('/aggregate-detail', extra: video);
    } else {
      await openTitle(context, ref, _single(video));
    }
  }

  /// 播放键：单一站点直接播放；聚合结果先进聚合详情选站点
  Future<void> _playResult(VideoItem video) async {
    if (_siteCount(video) > 1) {
      await context.push('/aggregate-detail', extra: video);
    } else {
      await playTitle(context, ref, _single(video));
    }
  }

  /// 菜单键 / 长按 OK：单一站点是片子的快捷菜单；多个站点合并的结果「播放」
  /// 和「查看详情」都进聚合详情选站点，收藏记在已收藏的那个站点（没有就是
  /// 排第一的站点）上
  Future<void> _resultMenu(VideoItem video, BuildContext from) {
    if (_siteCount(video) <= 1) {
      return showTitleMenu(context, ref, _single(video), from: from);
    }
    final sources = video.sources.isEmpty ? [video] : video.sources;
    final favs = _safe(() => ref.read(favoriteStorageProvider));
    final faved = sources
        .where((v) => favs?.isFavorited(v.id, v.siteKey) ?? false)
        .firstOrNull;
    final meta = [
      video.mediaType ?? video.category,
      video.year,
      '${_siteCount(video)} 个站点',
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join('  ');
    return showSbQuickMenu(
      context,
      from: from,
      title: video.title,
      meta: meta,
      imageUrl: video.cover,
      year: video.year,
      items: [
        SbMenuItem(
          icon: Icons.play_arrow_rounded,
          filled: true,
          title: '播放',
          subtitle: '在详情里选择站点',
          debugLabel: 'menu-play',
          onSelected: () => _playResult(video),
        ),
        SbMenuItem(
          icon: Icons.info_outline_rounded,
          title: '查看详情',
          debugLabel: 'menu-info',
          onSelected: () => _openResult(video),
        ),
        SbMenuItem(
          icon: faved != null
              ? Icons.favorite_rounded
              : Icons.favorite_border_rounded,
          filled: faved != null,
          title: faved != null ? '取消收藏' : '加入收藏',
          debugLabel: 'menu-fav',
          onSelected: () => toggleFavorite(ref, faved ?? sources.first),
        ),
      ],
    );
  }

  Future<void> _removeRecent(String keyword) async {
    final index = ref.read(searchHistoryProvider).indexOf(keyword);
    try {
      await ref.read(searchHistoryStorageProvider).remove(keyword);
    } catch (_) {
      SbToast.show('没能删除这条记录，请重试', icon: Icons.error_outline, tone: SbTone.bad);
      return;
    }
    if (!mounted) return;
    ref.invalidate(searchHistoryProvider);
    // 焦点落在原来位置上的下一条记录（删的是最后一条时落在「清空记录」）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isCurrent || _compact) return;
      final rest = ref.read(searchHistoryProvider);
      final next = rest.isEmpty || index < 0
          ? null
          : _recentNodes[rest[math.min(index, rest.length - 1)]];
      final target = _attached(next) ?? _attached(_recentClearNode);
      if (target != null) {
        target.requestFocus();
      } else if (!_focusFirstBody()) {
        _focusKbd();
      }
    });
    SbToast.show(
      '已删除这条搜索记录',
      icon: Icons.delete_outline_rounded,
      tone: SbTone.neutral,
    );
  }

  Future<void> _clearRecent() async {
    final count = ref.read(searchHistoryProvider).length;
    if (count == 0) return;
    final ok = await showSbConfirm(
      context,
      title: '清空搜索记录？',
      lead: '共 $count 条记录，清空后不能恢复。',
      confirmLabel: '清空',
      destructive: true,
    );
    if (!ok || !mounted) return;
    try {
      await ref.read(searchHistoryStorageProvider).clearAll();
    } catch (_) {
      SbToast.show('没能清空，请重试', icon: Icons.error_outline, tone: SbTone.bad);
      return;
    }
    if (!mounted) return;
    ref.invalidate(searchHistoryProvider);
    SbToast.show(
      '已清空搜索记录',
      icon: Icons.delete_sweep_outlined,
      tone: SbTone.neutral,
    );
    // 记录那一节没了：焦点落到右侧第一项（设计稿 searchFill）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_isCurrent || _compact) return;
      if (!_focusFirstBody()) _focusKbd();
    });
  }

  Future<void> _recentMenu(String keyword) {
    return showSbSheet<void>(
      context,
      width: 640,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SbSheetHeader(title: keyword),
          SbOptionList(
            children: [
              SbOptionRow(
                autofocus: true,
                icon: Icons.search_rounded,
                title: '搜索所有站点',
                debugLabel: 'search-recent-run',
                onPressed: () {
                  closeSbLayers(ctx);
                  _runSearch(keyword);
                },
              ),
              SbOptionRow(
                icon: Icons.delete_outline_rounded,
                title: '删除这条记录',
                debugLabel: 'search-recent-remove',
                onPressed: () {
                  closeSbLayers(ctx);
                  _removeRecent(keyword);
                },
              ),
              SbOptionRow(
                icon: Icons.delete_sweep_outlined,
                title: '清空全部记录',
                debugLabel: 'search-recent-clear-all',
                onPressed: () {
                  closeSbLayers(ctx);
                  _clearRecent();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  // ───────────────────────── 数据 ─────────────────────────

  T? _safe<T>(T Function() read) {
    try {
      return read();
    } catch (_) {
      return null;
    }
  }

  /// 「片单」候选最多取这么多（片名的首字母有缓存，上限 2000 条）
  static const _maxLoaded = 600;

  /// 这次输入用的候选（回到空闲 / 看结果时清掉，下次输入重新收集）
  List<_Candidate>? _poolMemo;
  Object? _poolInputs;

  /// 已经加载过的片单：首页各行和片库缓存里的片子。只读已经存在的数据，
  /// 不会为了联想去加载（`ref.exists`）。
  Iterable<VideoItem> _loadedTitles() sync* {
    if (ref.exists(categoriesProvider)) {
      final cats = ref.read(categoriesProvider).valueOrNull ?? const [];
      for (final c in cats) {
        if (c.type != CategoryType.dynamic) continue;
        final row = categoryItemsProvider((
          siteKey: c.siteKey,
          categoryId: c.id,
        ));
        if (!ref.exists(row)) continue;
        yield* ref.read(row).valueOrNull?.items ?? const <VideoItem>[];
      }
    }
    if (ref.exists(libraryFeedCacheProvider)) {
      for (final f in ref.read(libraryFeedCacheProvider).feeds) {
        yield* f.items;
      }
    }
  }

  /// 联想候选：看过的、收藏的、搜过的、热搜、最近更新和已经加载过的片单
  /// （按这个优先级去重）。一次输入里只收集一次，按键时只做首字母匹配。
  List<_Candidate> _pool(
    List<String> history,
    List<HotTitle> hot,
    List<VideoItem> latest,
  ) {
    final inputs = (history, hot, latest);
    final memo = _poolMemo;
    if (memo != null && _poolInputs == inputs) return memo;
    final seen = <String>{};
    final out = <_Candidate>[];
    void add(String title, String source, VideoItem? video) {
      final t = title.trim();
      if (t.isEmpty || !seen.add(t)) return;
      out.add(_Candidate(t, source, video));
    }

    final watched =
        _safe(() => ref.read(historyStorageProvider).getAllUnfiltered()) ??
        const [];
    for (final h in watched) {
      add(h.title, '看过', VideoItem.fromHistory(h));
    }
    final favorites =
        _safe(() => ref.read(favoriteStorageProvider).getAll()) ?? const [];
    for (final f in favorites) {
      add(f.title, '收藏', VideoItem.fromFavorite(f));
    }
    for (final k in history) {
      add(k, '搜过', null);
    }
    for (final h in hot) {
      add(h.title, '热搜', null);
    }
    for (final v in latest) {
      add(v.title, '更新', v);
    }
    final before = out.length;
    for (final v in _loadedTitles()) {
      if (out.length - before >= _maxLoaded) break;
      add(v.title, '片单', v);
    }
    _poolInputs = inputs;
    return _poolMemo = out;
  }

  List<_Suggestion> _suggest(
    List<String> history,
    List<HotTitle> hot,
    List<VideoItem> latest,
  ) {
    final pool = _pool(history, hot, latest);
    final hits = <_Suggestion>[];
    for (var i = 0; i < pool.length; i++) {
      final m = TitleInitials.of(pool[i].title).match(_q);
      if (m != null) hits.add(_Suggestion(pool[i], m, i));
    }
    // 从开头命中的在前，其次按来源（看过 > 收藏 > 搜过 > 热搜 > 更新 > 片单）
    hits.sort((a, b) {
      if (a.match.atStart != b.match.atStart) return a.match.atStart ? -1 : 1;
      return a.order.compareTo(b.order);
    });
    return hits.take(6).toList();
  }

  FocusNode _nodeIn(Map<String, FocusNode> map, String key, String label) =>
      map.putIfAbsent(key, () => FocusNode(debugLabel: label));

  /// 清掉已经不在界面上的节点
  void _prune(Map<String, FocusNode> map, Set<String> keep) {
    final stale = [
      for (final e in map.entries)
        if (!keep.contains(e.key)) e.key,
    ];
    if (stale.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final k in stale) {
        final n = map[k];
        if (n == null || _isLive(n)) continue;
        map.remove(k);
        n.dispose();
      }
    });
  }

  // ───────────────────────── 界面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    final compact = _compact;
    final history = ref.watch(searchHistoryProvider);
    final latest = ref.watch(latestUpdatesProvider);
    final hot = ref.watch(hotSearchProvider);
    final results = ref.watch(searchProvider);
    final progress = ref.watch(searchProgressProvider);
    final sites = ref.watch(searchSiteStatusProvider);
    final latestItems = latest.valueOrNull ?? const <VideoItem>[];
    if (_mode != _Mode.suggest) _poolMemo = null;
    _remember();

    final Widget body = switch (compact
        ? (_kw != null ? _Mode.results : _Mode.idle)
        : _mode) {
      _Mode.results => _buildResults(results, progress, sites, compact),
      _Mode.suggest => _buildSuggest(
        _suggest(history, hot.valueOrNull ?? const [], latestItems),
      ),
      _Mode.idle => _buildIdle(history, hot, latest, compact),
    };

    return Material(
      type: MaterialType.transparency,
      child: Focus(
        focusNode: _pageNode,
        onKeyEvent: compact ? null : _pageKey,
        child: compact ? _buildCompact(body) : _buildTv(body),
      ),
    );
  }

  Widget _buildTv(Widget body) {
    final hidden = _kw == null ? math.min(_flying, _q.length) : 0;
    return Stack(
      key: _stackKey,
      fit: StackFit.expand,
      children: [
        Positioned(
          left: SbSize.safeX,
          top: SbSize.pageTop,
          width: 600,
          child: SbFocusRegion(
            name: 'search-kbd',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                _SearchField(
                  text: _kw ?? _q,
                  keyword: _kw != null,
                  hidden: hidden,
                  caretKey: _caretKey,
                  onTap: () => _openIme(),
                ),
                const SizedBox(height: 22),
                _SearchKeyboard(
                  nodes: _keyNodes,
                  onKey: (i) {
                    if (i < 36) {
                      _type(_Keys.letters[i]);
                    } else if (i == _Keys.clear) {
                      _clearInput();
                    } else if (i == _Keys.delete) {
                      _delete();
                    } else if (i == _Keys.ime) {
                      _openIme(from: _keyNodes[i].context);
                    } else {
                      _openPhone(from: _keyNodes[i].context);
                    }
                  },
                  onMove: _keyMove,
                  onFocus: _onKeyFocus,
                  autofocusFirst:
                      widget.initialKeyword?.trim().isNotEmpty != true,
                ),
                const SizedBox(height: 22),
                _KeyboardTip(
                  voice: ref.watch(voiceAvailableProvider).valueOrNull ?? false,
                ),
              ],
            ),
          ),
        ),
        Positioned(
          left: 740,
          top: 130,
          right: 0,
          bottom: 0,
          child: SbFocusRegion(
            name: 'search-body',
            child: Focus(
              focusNode: _bodyNode,
              onKeyEvent: _bodyKey,
              child: _Rise(
                trigger: switch (_mode) {
                  _Mode.results => 'r|$_kw',
                  _Mode.suggest => 's|$_q',
                  _Mode.idle => 'i',
                },
                child: body,
              ),
            ),
          ),
        ),
        Positioned.fill(child: _FlyLayer(key: _flyKey)),
      ],
    );
  }

  Widget _buildCompact(Widget body) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(40, SbSize.pageTop, 40, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _CompactField(
            controller: _text,
            node: _textNode,
            onSubmit: _runSearch,
            onClear: () {
              _text.clear();
              if (_kw != null) {
                setState(() => _kw = null);
                ref.read(searchProvider.notifier).clear();
              }
              _textNode.requestFocus();
            },
          ),
          const SizedBox(height: 28),
          Expanded(child: body),
        ],
      ),
    );
  }

  // 空闲：大家都在搜（豆瓣热门，取不到时换成最近更新）+ 最近搜索
  Widget _buildIdle(
    List<String> history,
    AsyncValue<List<HotTitle>> hot,
    AsyncValue<List<VideoItem>> latest,
    bool compact,
  ) {
    final hotTitles = (hot.valueOrNull ?? const <HotTitle>[]).take(5).toList();
    final useHot = hot.isLoading || hotTitles.isNotEmpty;
    final items = useHot
        ? const <VideoItem>[]
        : (latest.valueOrNull ?? const <VideoItem>[]).take(5).toList();
    final hotKeys = <String>{};
    final rows = <Widget>[];
    for (var i = 0; i < hotTitles.length; i++) {
      final h = hotTitles[i];
      final key = 'hot|${h.title}';
      hotKeys.add(key);
      final node = _nodeIn(_hotNodes, key, 'search-hot-$i');
      final meta = h.rate == null ? h.kind : '${h.kind}  ${h.rate}';
      rows.add(
        _HotRow(
          node: node,
          lead: (focused) => Text(
            '${i + 1}',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: focused ? SbColors.ink2 : SbColors.text3,
            ),
          ),
          title: h.title,
          trailing: (focused) => Text(
            meta,
            maxLines: 1,
            style: TextStyle(
              fontSize: 24,
              fontWeight: FontWeight.w500,
              color: focused ? SbColors.ink2 : SbColors.text2,
            ),
          ),
          onPressed: () => _runSearch(h.title),
          onPlay: () => _runSearch(h.title),
          onFocus: () {
            _memHot = key;
            _showBackdrop(null, h.title);
          },
        ),
      );
    }
    for (var i = 0; i < items.length; i++) {
      final v = items[i];
      final key = '${v.siteKey}|${v.id}';
      hotKeys.add(key);
      final node = _nodeIn(_hotNodes, key, 'search-hot-$i');
      final meta = [v.remarks, v.mediaType ?? v.category, v.year]
          .whereType<String>()
          .map((s) => s.trim())
          .firstWhere((s) => s.isNotEmpty, orElse: () => '');
      rows.add(
        _HotRow(
          node: node,
          lead: (focused) => Text(
            '${i + 1}',
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w700,
              color: focused ? SbColors.ink2 : SbColors.text3,
            ),
          ),
          title: v.title,
          trailing: (focused) => meta.isEmpty
              ? const SizedBox.shrink()
              : Text(
                  meta,
                  maxLines: 1,
                  style: TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w500,
                    color: focused ? SbColors.ink2 : SbColors.text2,
                  ),
                ),
          onPressed: () => openTitle(context, ref, v),
          onPlay: () => playTitle(context, ref, v),
          onMenu: () => showTitleMenu(context, ref, v),
          onFocus: () {
            _memHot = key;
            _showBackdrop(v, v.title);
          },
        ),
      );
    }
    _prune(_hotNodes, hotKeys);
    _prune(_recentNodes, history.toSet());

    final listTitle = useHot ? '大家都在搜' : '最近更新';
    final sections = <Widget>[];
    if ((useHot ? hot.isLoading : latest.isLoading) && rows.isEmpty) {
      sections.add(
        _Section(
          title: listTitle,
          child: Column(
            children: [
              for (var i = 0; i < 5; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                const _SkeletonRow(),
              ],
            ],
          ),
        ),
      );
    } else if (rows.isNotEmpty) {
      sections.add(
        _Section(
          title: listTitle,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (var i = 0; i < rows.length; i++) ...[
                if (i > 0) const SizedBox(height: 6),
                rows[i],
              ],
            ],
          ),
        ),
      );
    }
    if (history.isNotEmpty) {
      sections.add(
        _Section(
          title: '最近搜索',
          note: compact ? null : '菜单键可以删除单条记录',
          child: Wrap(
            spacing: 16,
            runSpacing: 16,
            children: [
              for (final kw in history)
                SbChip(
                  key: ValueKey('recent-$kw'),
                  label: kw,
                  focusNode: _nodeIn(_recentNodes, kw, 'search-recent-$kw'),
                  onPressed: () => _runSearch(kw),
                  onMenu: () => _recentMenu(kw),
                ),
              SbChip(
                label: '清空记录',
                icon: Icons.delete_sweep_outlined,
                focusNode: _recentClearNode,
                onPressed: _clearRecent,
              ),
            ],
          ),
        ),
      );
    }
    if (sections.isEmpty) {
      return _TopState(
        padding: compact
            ? const EdgeInsets.only(top: 40)
            : const EdgeInsets.fromLTRB(40, 200, 96, 0),
        child: SbStateView(
          icon: compact ? Icons.search_rounded : Icons.keyboard_rounded,
          title: compact ? '输入片名搜索所有站点' : '按首字母找片',
          text: compact
              ? '搜索过的片名会出现在这里。'
              : '用左边的键盘输入片名的拼音首字母，比如「星海来信」输入 XHLX；'
                    '也可以用「中文输入」直接输入完整片名。',
        ),
      );
    }
    return SingleChildScrollView(
      controller: _idleScroll,
      clipBehavior: Clip.none,
      padding: compact
          ? const EdgeInsets.only(bottom: 80)
          : const EdgeInsets.fromLTRB(40, 20, 96, 80),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (var i = 0; i < sections.length; i++) ...[
            if (i > 0) const SizedBox(height: 40),
            sections[i],
          ],
        ],
      ),
    );
  }

  // 输入中：首字母联想
  Widget _buildSuggest(List<_Suggestion> list) {
    _prune(_sugNodes, {for (final s in list) s.title});
    if (list.isEmpty) {
      return _TopState(
        padding: const EdgeInsets.fromLTRB(40, 200, 96, 0),
        child: SbStateView(
          icon: Icons.keyboard_rounded,
          title: '没有联想到“$_q”',
          text:
              '联想只覆盖看过的、收藏的、搜过的、热搜里的和已经加载过的片名。'
              '可以用中文输入或手机输入完整片名，再去所有站点搜索。',
          actions: [
            SbStateAction(
              label: '中文输入',
              icon: Icons.keyboard_alt_outlined,
              focusNode: _stateNode,
              autofocus: false,
              onPressed: () => _openIme(from: _stateNode.context),
            ),
            SbStateAction(
              label: '手机输入',
              icon: Icons.phone_iphone_rounded,
              focusNode: _statePhoneNode,
              autofocus: false,
              onPressed: () => _openPhone(from: _statePhoneNode.context),
            ),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(40, 20, 96, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _Section(
            title: '联想',
            note: '选中后按片名搜索所有站点',
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < list.length; i++) ...[
                  if (i > 0) const SizedBox(height: 6),
                  _sugRow(list[i]),
                ],
              ],
            ),
          ),
          const Padding(
            padding: EdgeInsets.fromLTRB(26, 22, 26, 0),
            child: Text(
              '没有想找的？用键盘下方的「中文输入」或「手机输入」',
              style: TextStyle(fontSize: 22, color: SbColors.text3),
            ),
          ),
        ],
      ),
    );
  }

  Widget _sugRow(_Suggestion s) {
    final w = s.match.window();
    final video = s.candidate.video;
    return _HotRow(
      node: _nodeIn(_sugNodes, s.title, 'search-sug-${s.title}'),
      lead: (focused) => Icon(
        Icons.search_rounded,
        size: 28,
        color: focused ? SbColors.ink2 : SbColors.text3,
      ),
      title: s.title,
      trailing: (focused) {
        final dim = focused ? SbColors.ink2 : SbColors.text3;
        return Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text.rich(
              TextSpan(
                children: [
                  TextSpan(text: w.before),
                  TextSpan(
                    text: w.hit,
                    style: TextStyle(
                      color: focused ? SbColors.ink : SbColors.text,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  TextSpan(text: w.after),
                ],
              ),
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w600,
                letterSpacing: 1.9,
                color: dim,
              ),
            ),
            const SizedBox(width: 16),
            Text(
              s.candidate.source,
              style: TextStyle(
                fontSize: 24,
                fontWeight: FontWeight.w500,
                color: focused ? SbColors.ink2 : SbColors.text2,
              ),
            ),
          ],
        );
      },
      onPressed: () => _runSearch(s.title),
      // 有对应的片子（看过、收藏、更新、片单）：播放键直接播，菜单键快捷菜单
      onPlay: video == null ? null : () => playTitle(context, ref, video),
      onMenu: video == null ? null : () => showTitleMenu(context, ref, video),
      onFocus: () {
        _memSug = s.title;
        _showBackdrop(video, s.title);
      },
    );
  }

  // 搜索后：关键词、站点进度、结果
  Widget _buildResults(
    AsyncValue<List<VideoItem>> results,
    ({int completed, int total}) progress,
    List<SearchSiteStatus> sites,
    bool compact,
  ) {
    final kw = _kw!;
    final loading = results.isLoading;
    final items = loading
        ? const <VideoItem>[]
        : results.valueOrNull ?? const <VideoItem>[];
    final pending = loading || progress.completed < progress.total;
    final completed = sites.isEmpty
        ? progress.completed
        : sites.where((s) => s.finished).length;
    final total = sites.isEmpty ? progress.total : sites.length;
    final allFailed =
        sites.isNotEmpty &&
        sites.every(
          (s) =>
              s.state == SearchSiteState.failed ||
              s.state == SearchSiteState.timeout,
        );

    Widget state(
      IconData icon,
      String title,
      String text,
      String action,
      IconData actionIcon,
      VoidCallback onPressed, {
      Color? tone,
    }) => _TopState(
      padding: compact
          ? const EdgeInsets.only(top: 20)
          : const EdgeInsets.fromLTRB(40, 50, 96, 0),
      child: SbStateView(
        icon: icon,
        tone: tone,
        title: title,
        text: text,
        actions: [
          SbStateAction(
            label: action,
            icon: actionIcon,
            focusNode: _stateNode,
            autofocus: false,
            onPressed: onPressed,
          ),
        ],
      ),
    );

    void retry() => _runSearch(kw);
    final Widget content;
    if (results.hasError && !loading) {
      content = state(
        Icons.wifi_off_rounded,
        '暂时无法完成搜索',
        '检查网络后重试，或者换个片名。',
        '重试',
        Icons.refresh_rounded,
        retry,
        tone: SbColors.bad,
      );
    } else if (items.isNotEmpty) {
      content = LayoutBuilder(
        builder: (context, c) {
          const gap = 40.0;
          final padding = compact
              ? const EdgeInsets.fromLTRB(0, 30, 0, 120)
              : const EdgeInsets.fromLTRB(40, 30, 96, 160);
          final width = c.maxWidth - padding.horizontal;
          final columns = compact
              ? math.max(2, ((width + 24) / (SbSize.gridPosterW + 24)).floor())
              : math.max(
                  1,
                  ((width + gap) / (SbSize.gridPosterW + gap)).floor(),
                );
          final colGap = compact ? 24.0 : gap;
          final cardW = compact
              ? (width - colGap * (columns - 1)) / columns
              : SbSize.gridPosterW;
          // 卡片固定 200 宽：多出来的宽度留在右边
          final used = columns * cardW + (columns - 1) * colGap;
          final grid = padding.copyWith(
            right: math.max(0.0, c.maxWidth - padding.left - used),
          );
          return _SearchResultGrid(
            key: _gridKey,
            items: items,
            query: kw,
            columns: columns,
            cardWidth: cardW,
            cardHeight: cardW * 1.5,
            colGap: colGap,
            rowGap: compact ? 40 : 82,
            padding: grid,
            badgeOf: (v) => '${_siteCount(v)} 个站点',
            onOpen: _openResult,
            onPlay: _playResult,
            onMenu: _resultMenu,
            onFocused: (v) => _showBackdrop(v, v.title),
            onTop: () =>
                compact ? _textNode.requestFocus() : _kwNode.requestFocus(),
          );
        },
      );
    } else if (pending) {
      content = _SkeletonGrid(compact: compact);
    } else if (total == 0) {
      content = state(
        Icons.dns_outlined,
        '没有可以搜索的站点',
        '没有启用的站点，可以在设置里打开。',
        '去设置',
        Icons.tune_rounded,
        () => context.go('/settings'),
      );
    } else if (allFailed) {
      content = state(
        Icons.cloud_off_rounded,
        '站点都没有响应',
        '这次搜索的 $total 个站点都超时或出错了，稍后再试一次。',
        '重试',
        Icons.refresh_rounded,
        retry,
        tone: SbColors.bad,
      );
    } else {
      content = state(
        Icons.search_off_rounded,
        '没有找到“$kw”',
        '站点里没有这个片名。换个叫法，或者用中文输入、手机输入完整片名。',
        '中文输入',
        Icons.keyboard_alt_outlined,
        () => _openIme(from: _stateNode.context),
      );
    }

    final siteLine = _SiteLine(
      sites: sites,
      completed: completed,
      total: total,
      pending: pending,
    );
    if (compact) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          siteLine,
          const SizedBox(height: 12),
          Expanded(child: content),
        ],
      );
    }
    return Stack(
      children: [
        Positioned(
          left: 40,
          right: 96,
          top: 20,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _KeywordChip(
                keyword: kw,
                node: _kwNode,
                onPressed: _clearKeyword,
              ),
              const SizedBox(height: 18),
              siteLine,
            ],
          ),
        ),
        Positioned(left: 0, right: 0, top: 150, bottom: 0, child: content),
      ],
    );
  }
}
