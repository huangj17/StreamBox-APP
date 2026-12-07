import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../ui/appearance.dart';
import '../../ui/controls.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/tokens.dart';
import 'live_catalog.dart';
import 'live_guide.dart';
import 'live_widgets.dart';

/// 按键钩子：频道行和分组标签在处理 OK 之前先问一下（数字选台时 OK 立即换台）
typedef LiveKeyHook = KeyEventResult Function(FocusNode node, KeyEvent event);

/// 频道栏（`.lv-rail`）：分组分段 + 频道列表。直播页左侧和播放器里的频道
/// 面板共用。
///
/// - 上下键在列表里逐台移动（长列表懒加载，先滚动再聚焦），第一个台按上键、
///   或在任意台上按左键，回到分组标签。
/// - 分组标签停留 400ms 切换列表，按 OK 切换并进入列表；在标签上按下键进入
///   列表：正在看的台在这一组就落在它上面，否则落在组里第一个。
/// - 正在看的台：选中样式（暗底细白边）+ 红点；焦点：白底深色字。
/// - 有节目单时频道行显示正在播出的节目和进度（[programmeOf]）。
class LiveChannelRail extends StatefulWidget {
  const LiveChannelRail({
    super.key,
    required this.catalog,
    required this.current,
    required this.labelPrefix,
    required this.onActivate,
    this.initialGroup,
    this.failed = const {},
    this.header,
    this.trailing,
    this.trailingFocus,
    this.onFocusStation,
    this.onMenu,
    this.onPlay,
    this.onRight,
    this.onRightStation,
    this.onOpenGuide,
    this.programmeOf,
    this.keyHook,
    this.over = GlassOver.backdrop,
    this.padding = const EdgeInsets.fromLTRB(22, 26, 22, 0),
  });

  final LiveCatalog catalog;

  /// 正在看的台
  final int current;

  /// 焦点标签前缀：频道行 `<prefix>:channel:<i>`，分组 `<prefix>:group:<名称>`
  final String labelPrefix;
  final ValueChanged<int> onActivate;

  /// 初始分组（null 为全部）
  final String? initialGroup;

  /// 本次试过全部线路都失败的台（红色状态点）
  final Set<int> failed;

  /// 分组上面的标题（播放器面板）
  final Widget? header;

  /// 分组右边的按钮（直播页：直播设置）。嵌在频道栏的玻璃里，玻璃控件要传
  /// `over: GlassOver.glass`
  final Widget? trailing;

  /// [trailing] 的焦点：在它上面按下键也进入列表
  final FocusNode? trailingFocus;
  final ValueChanged<int>? onFocusStation;
  final ValueChanged<int>? onMenu;
  final ValueChanged<int>? onPlay;

  /// 在频道上按右键（播放器面板：收起）
  final VoidCallback? onRight;

  /// 在某个台上按右键，返回 true 表示处理了（直播页：进入节目单）。
  /// 先于 [onRight]。
  final bool Function(int station)? onRightStation;

  /// 单列频道页：频道名仍然直接播放，节目单是行末独立按钮。
  final ValueChanged<int>? onOpenGuide;

  /// 台正在播出的节目（没有节目单时为 null，行里显示分组 / 线路数）
  final LiveRowProgramme? Function(int station)? programmeOf;
  final LiveKeyHook? keyHook;

  /// 频道栏外框的玻璃身后是什么（直播页：舞台背景；播放器：视频）
  final GlassOver over;
  final EdgeInsets padding;

  @override
  State<LiveChannelRail> createState() => LiveChannelRailState();
}

class LiveChannelRailState extends State<LiveChannelRail> {
  final _list = GlobalKey<_ChannelListState>();
  final _groupNodes = <String?, FocusNode>{};
  late String? _group = widget.initialGroup;

  String? get group => _group;

  List<int> get _stations => widget.catalog.stationIndices(_group);

  @override
  void didUpdateWidget(LiveChannelRail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.catalog, widget.catalog) &&
        _group != null &&
        !widget.catalog.groups.contains(_group)) {
      _group = null;
    }
  }

  @override
  void dispose() {
    for (final node in _groupNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  FocusNode _groupNode(String? g) => _groupNodes.putIfAbsent(
    g,
    () => FocusNode(debugLabel: '${widget.labelPrefix}:group:${g ?? '全部'}'),
  );

  /// 焦点是否在这个频道栏里
  bool get hasFocus =>
      _groupNodes.values.any((n) => n.hasFocus) ||
      (_list.currentState?.hasFocus ?? false);

  /// 焦点是否在频道列表里
  bool get listHasFocus => _list.currentState?.hasFocus ?? false;

  /// 当前焦点所在的台（不在列表里时为 null）
  int? get focusedStation => _list.currentState?.focusedStation;

  void _selectGroup(String? g, {bool enter = false}) {
    if (g != _group) setState(() => _group = g);
    if (enter) {
      liveAfterFrame((_) {
        if (mounted) _list.currentState?.focusEntry();
      });
    }
  }

  /// 把焦点移到某个台（不在当前分组时切回“全部”）
  void focusStation(int station) {
    if (!_stations.contains(station)) {
      setState(() => _group = null);
    }
    liveAfterFrame((_) {
      if (!mounted) return;
      final index = _stations.indexOf(station);
      if (index >= 0) _list.currentState?.focusAt(index);
    });
  }

  /// 进入列表：上次停留的位置，或正在看的台，或组里第一个
  void focusList() => _list.currentState?.focusEntry();

  /// 回到分组标签（落在已选的那一项）
  void focusGroups() => _groupNode(_group).requestFocus();

  /// 换台键：焦点在列表里上下移动一个台（循环）
  void step(int direction) {
    final list = _list.currentState;
    if (list == null) return;
    final count = _stations.length;
    if (count == 0) return;
    final from = list.hasFocus ? list.index : list.entryIndex;
    list.focusAt((from + direction + count) % count);
  }

  KeyEventResult _groupKey(String? g, FocusNode node, KeyEvent event) {
    final hooked = widget.keyHook?.call(node, event);
    if (hooked != null && hooked != KeyEventResult.ignored) return hooked;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown) {
      if (event is! KeyUpEvent) focusList();
      return KeyEventResult.handled;
    }
    if (SbKeys.isOk(key) && event is KeyDownEvent) {
      _selectGroup(g, enter: true);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final groups = <String?>[null, ...widget.catalog.groups];
    final stations = _stations;
    Widget trailing = widget.trailing ?? const SizedBox.shrink();
    if (widget.trailing != null && widget.trailingFocus != null) {
      trailing = Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: (node, event) {
          if (event.logicalKey != LogicalKeyboardKey.arrowDown ||
              !widget.trailingFocus!.hasPrimaryFocus) {
            return KeyEventResult.ignored;
          }
          if (event is! KeyUpEvent) focusList();
          return KeyEventResult.handled;
        },
        child: trailing,
      );
    }
    return Glass(
      dark: true,
      radius: 44,
      over: widget.over,
      padding: widget.padding,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (widget.header != null) ...[
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 6),
              child: widget.header,
            ),
            const SizedBox(height: 18),
          ],
          Padding(
            padding: const EdgeInsets.only(left: 6),
            child: Row(
              children: [
                Flexible(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: SbSegmented<String?>(
                      options: groups,
                      selected: _group,
                      labelOf: (g) => g ?? '全部',
                      onSelected: _selectGroup,
                      height: 60,
                      fontSize: 22,
                      scrollable: true,
                      // 嵌在频道栏的玻璃里：不再取样、不加深底（流畅档下
                      // 再铺一层预模糊图会比外框亮一截）
                      over: GlassOver.glass,
                      focusNodeOf: _groupNode,
                      onKeyEvent: _groupKey,
                    ),
                  ),
                ),
                if (widget.trailing != null) ...[
                  const SizedBox(width: 12),
                  trailing,
                ],
              ],
            ),
          ),
          const SizedBox(height: 18),
          Expanded(
            child: _ChannelList(
              key: _list,
              catalog: widget.catalog,
              stations: stations,
              showGroup: _group == null,
              current: widget.current,
              failed: widget.failed,
              label: '${widget.labelPrefix}:channel',
              onActivate: widget.onActivate,
              onFocusStation: widget.onFocusStation,
              onMenu: widget.onMenu,
              onPlay: widget.onPlay,
              onUpEdge: focusGroups,
              onLeft: focusGroups,
              onRight: widget.onRight,
              onRightStation: widget.onRightStation,
              onOpenGuide: widget.onOpenGuide,
              programmeOf: widget.programmeOf,
              keyHook: widget.keyHook,
            ),
          ),
        ],
      ),
    );
  }
}

/// 频道行高 96，行间距 6
const _rowHeight = 96.0;
const _rowGap = 6.0;
const _padTop = 6.0;

class _ChannelList extends StatefulWidget {
  const _ChannelList({
    super.key,
    required this.catalog,
    required this.stations,
    required this.showGroup,
    required this.current,
    required this.failed,
    required this.label,
    required this.onActivate,
    required this.onUpEdge,
    required this.onLeft,
    this.onFocusStation,
    this.onMenu,
    this.onPlay,
    this.onRight,
    this.onRightStation,
    this.onOpenGuide,
    this.programmeOf,
    this.keyHook,
  });

  final LiveCatalog catalog;
  final List<int> stations;
  final bool showGroup;
  final int current;
  final Set<int> failed;
  final String label;
  final ValueChanged<int> onActivate;
  final VoidCallback onUpEdge;
  final VoidCallback onLeft;
  final ValueChanged<int>? onFocusStation;
  final ValueChanged<int>? onMenu;
  final ValueChanged<int>? onPlay;
  final VoidCallback? onRight;
  final bool Function(int station)? onRightStation;
  final ValueChanged<int>? onOpenGuide;
  final LiveRowProgramme? Function(int station)? programmeOf;
  final LiveKeyHook? keyHook;

  @override
  State<_ChannelList> createState() => _ChannelListState();
}

class _ChannelListState extends State<_ChannelList> {
  final _scroll = ScrollController();
  final _nodes = <int, FocusNode>{};
  final _guideNodes = <int, FocusNode>{};
  int _index = 0;

  /// 在这一组里停留过的位置（切换分组后清空）
  int? _memory;

  int get index => _index;

  // 竖屏行同时显示频道、当前节目和进度；系统字号放大时滚动步长也要随行高调整。
  double get _height => widget.onOpenGuide == null
      ? _rowHeight
      : math.max(
          _rowHeight,
          MediaQuery.textScalerOf(context).scale(_rowHeight),
        );
  double get _extent => _height + _rowGap;

  bool get hasFocus => focusedStation != null;

  int? get focusedStation {
    for (final e in [..._nodes.entries, ..._guideNodes.entries]) {
      if (e.value.hasFocus && e.key < widget.stations.length) {
        return widget.stations[e.key];
      }
    }
    return null;
  }

  /// 进入列表时的落点
  int get entryIndex {
    final count = widget.stations.length;
    if (count == 0) return 0;
    if (_memory != null && _memory! < count) return _memory!;
    final current = widget.stations.indexOf(widget.current);
    return current < 0 ? 0 : current;
  }

  @override
  void initState() {
    super.initState();
    final i = entryIndex;
    _index = i;
    // 初次显示时让正在看的台出现在列表里
    liveAfterFrame((_) {
      if (mounted) _reveal(i, jump: true);
    });
  }

  @override
  void didUpdateWidget(_ChannelList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!listEquals(oldWidget.stations, widget.stations)) {
      _memory = null;
      _index = entryIndex;
      liveAfterFrame((_) {
        if (!mounted || !_scroll.hasClients) return;
        _scroll.jumpTo(0);
        _reveal(_index, jump: true);
      });
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final node in [..._nodes.values, ..._guideNodes.values]) {
      node.dispose();
    }
    super.dispose();
  }

  void focusEntry() => focusAt(entryIndex);

  /// 最小滚动：焦点行留在上 10 / 下 20 的边距以内（原型 data-padt / padb）
  void _reveal(int index, {bool jump = false}) {
    if (!_scroll.hasClients) return;
    final p = _scroll.position;
    final top = _padTop + index * _extent;
    final bottom = top + _height;
    double? target;
    if (top < p.pixels + 10) {
      target = top - 10;
    } else if (bottom > p.pixels + p.viewportDimension - 20) {
      target = bottom - p.viewportDimension + 20;
    }
    if (target == null) return;
    target = target.clamp(p.minScrollExtent, p.maxScrollExtent);
    if ((target - p.pixels).abs() < .5) return;
    if (jump ||
        context.sbReduceMotion ||
        (target - p.pixels).abs() > p.viewportDimension) {
      _scroll.jumpTo(target);
    } else {
      _scroll.animateTo(
        target,
        duration: const Duration(milliseconds: 240),
        curve: SbMotion.expoOut,
      );
    }
  }

  void focusAt(int index) {
    final count = widget.stations.length;
    if (!mounted || count == 0) return;
    final target = index.clamp(0, count - 1);
    _index = target;
    final node = _nodes[target];
    if (_attached(node)) {
      _reveal(target);
      node!.requestFocus();
      return;
    }
    // 还没构建出来的行（数字键跳台）：直接滚过去，下一帧构建出来再聚焦。
    // 不用动画：滚动途中原来的焦点行会被回收，焦点就丢了。
    _reveal(target, jump: true);
    setState(() {});
    _focusLater(target, 3);
  }

  /// 行还在树上（滚出去回收的行，节点留着旧的 context）
  static bool _attached(FocusNode? node) => node?.context?.mounted ?? false;

  void _focusLater(int target, int tries) {
    liveAfterFrame((_) {
      if (!mounted || _index != target) return;
      final node = _nodes[target];
      if (_attached(node)) {
        node!.requestFocus();
      } else if (tries > 1) {
        _focusLater(target, tries - 1);
        WidgetsBinding.instance.scheduleFrame();
      }
    });
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final down = event is KeyDownEvent || event is KeyRepeatEvent;
    if (key == LogicalKeyboardKey.arrowUp) {
      if (down) {
        if (_index <= 0) {
          widget.onUpEdge();
        } else {
          focusAt(_index - 1);
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      if (down) {
        if (_index >= widget.stations.length - 1) {
          SbFocusRegistry.nudgePrimary(TraversalDirection.down);
        } else {
          focusAt(_index + 1);
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (event is KeyDownEvent) {
        if (_guideNodes[_index]?.hasFocus ?? false) {
          focusAt(_index);
        } else {
          widget.onLeft();
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight &&
        widget.onRightStation != null &&
        event is KeyDownEvent &&
        _index < widget.stations.length &&
        widget.onRightStation!(widget.stations[_index])) {
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight && widget.onRight != null) {
      if (event is KeyDownEvent) widget.onRight!();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final width = liveNumberWidth(widget.catalog.stations.length);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _key,
      child: ListView.builder(
        controller: _scroll,
        padding: const EdgeInsets.only(top: _padTop, bottom: 40),
        itemCount: widget.stations.length,
        itemExtent: _extent,
        itemBuilder: (context, index) {
          final station = widget.stations[index];
          final programme = widget.programmeOf?.call(station);
          void focused() {
            _index = index;
            _memory = index;
            widget.onFocusStation?.call(station);
          }

          final row = LiveChannelRow(
            catalog: widget.catalog,
            station: station,
            numberWidth: width,
            height: _height,
            showGroup: widget.showGroup,
            current: station == widget.current,
            failed: widget.failed.contains(station),
            programme: programme,
            focusNode: _nodes.putIfAbsent(
              index,
              () => FocusNode(debugLabel: '${widget.label}:$index'),
            ),
            onFocus: focused,
            onPressed: () => widget.onActivate(station),
            onMenu: widget.onMenu == null
                ? null
                : () => widget.onMenu!(station),
            onPlay: widget.onPlay == null
                ? null
                : () => widget.onPlay!(station),
            keyHook: widget.keyHook,
          );
          final showGuide = widget.onOpenGuide != null && programme != null;
          if (!showGuide && (_guideNodes[index]?.hasFocus ?? false)) {
            liveAfterFrame((_) {
              if (mounted && _index == index) focusAt(index);
            });
          }
          return Align(
            alignment: Alignment.topCenter,
            child: Row(
              children: [
                Expanded(child: row),
                if (showGuide) ...[
                  const SizedBox(width: 14),
                  SbButton(
                    label: '节目单',
                    height: 88,
                    over: GlassOver.glass,
                    ensureVisible: false,
                    focusNode: _guideNodes.putIfAbsent(
                      index,
                      () =>
                          FocusNode(debugLabel: '${widget.label}:$index:guide'),
                    ),
                    onFocusChange: (hasFocus) {
                      if (hasFocus) focused();
                    },
                    onPressed: () => widget.onOpenGuide!(station),
                  ),
                ],
              ],
            ),
          );
        },
      ),
    );
  }
}

/// 频道行（`.ch`）：台号、台名、分组 / 线路数（有节目单时换成正在播出的
/// 节目和进度）、状态点
class LiveChannelRow extends StatelessWidget {
  const LiveChannelRow({
    super.key,
    required this.catalog,
    required this.station,
    required this.numberWidth,
    required this.focusNode,
    required this.onPressed,
    this.height = _rowHeight,
    this.showGroup = true,
    this.current = false,
    this.failed = false,
    this.programme,
    this.onFocus,
    this.onMenu,
    this.onPlay,
    this.keyHook,
  });

  final LiveCatalog catalog;
  final int station;
  final int numberWidth;
  final FocusNode focusNode;
  final VoidCallback onPressed;
  final double height;
  final bool showGroup;
  final bool current;
  final bool failed;
  final LiveRowProgramme? programme;
  final VoidCallback? onFocus;
  final VoidCallback? onMenu;
  final VoidCallback? onPlay;
  final LiveKeyHook? keyHook;

  @override
  Widget build(BuildContext context) {
    final lines = catalog.stations[station].lines;
    final channel = catalog.channels[lines.first];
    final sub = [
      if (showGroup) channel.group,
      if (lines.length > 1) '${lines.length} 条线路',
    ].join(' · ');
    return SbFocusRow(
      focusNode: focusNode,
      height: height,
      radius: 26,
      scale: 1.03,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      selected: current,
      ensureVisible: false,
      onPressed: onPressed,
      onMenu: onMenu,
      onPlay: onPlay,
      onKeyEvent: keyHook,
      onFocusChange: (focused) {
        if (focused) onFocus?.call();
      },
      builder: (context, focused) => Row(
        children: [
          SizedBox(
            // 22 号粗体数字在 macOS 的系统字体里每位约 16px，按 15px 算会把
            // 「001」挤成两行只露出「00」
            width: math.max(44, numberWidth * 17.0),
            child: Text(
              liveNumber(station, numberWidth),
              maxLines: 1,
              softWrap: false,
              style: SbText.sub.copyWith(
                fontWeight: FontWeight.w700,
                color: focused
                    ? SbColors.ink2
                    : current
                    ? SbColors.text
                    : SbColors.text3,
              ),
            ),
          ),
          const SizedBox(width: 18),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  channel.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.label.copyWith(
                    fontWeight: FontWeight.w700,
                    color: focused ? SbColors.ink : SbColors.text,
                  ),
                ),
                if (programme != null) ...[
                  const SizedBox(height: 6),
                  LiveRowProgrammeLine(programme: programme!, focused: focused),
                ] else if (sub.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    sub,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: SbText.sub.copyWith(
                      color: focused ? SbColors.ink2 : SbColors.text2,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (current || failed) ...[
            const SizedBox(width: 14),
            SbDot(tone: current ? SbDotTone.live : SbDotTone.bad),
          ],
        ],
      ),
    );
  }
}
