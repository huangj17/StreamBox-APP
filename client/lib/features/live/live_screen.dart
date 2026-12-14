import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../data/live/xmltv.dart';
import '../../data/models/live_channel.dart';
import '../../ui/appearance.dart';
import '../../ui/backdrop.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/nav.dart';
import '../../ui/overlays.dart';
import '../../ui/page_keys.dart';
import '../../ui/root.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import 'live_catalog.dart';
import 'live_channel_panel.dart';
import 'live_guide.dart';
import 'live_player_screen.dart';
import 'live_widgets.dart';
import 'providers/live_catalog_provider.dart';
import 'providers/live_epg_provider.dart';
import 'providers/live_provider.dart';

/// 直播（一级页面，原型 `live`）：左侧频道栏（分组 + 频道），右侧预览焦点所在
/// 的台，OK 全屏观看。订阅管理是单独的推入页面。
///
/// - 背景跟着焦点走：停顿约 0.3 秒才切换，快速翻台时不会每一格都换背景
/// - 数字键：把焦点和预览移到那个台（按 OK 再全屏），返回键取消输入
/// - 频道键 / PageUp / PageDown：焦点上下移动一个台
/// - 菜单键：全屏观看 / 查看节目单（有节目单时）/ 直播设置 / 刷新频道列表
/// - 从播放器回来时焦点落在最后看的台上（换到别的分组时列表切回“全部”）
/// - 节目单（订阅头里有 x-tvg-url 时）：右侧显示正在播出和后面两档，频道行
///   显示正在播出的节目。在频道上按右进入节目单（预览先切到这个台），左右在
///   几档间移动，大标题跟着换；正在播出按 OK 全屏观看，后面的节目按 OK 预约 /
///   取消预约（带铃铛）；从第一档按左或按返回回到频道列表
/// - 竖屏的节目单从频道旁的按钮打开，上下选节目，返回落在对应频道

class LiveScreen extends ConsumerStatefulWidget {
  const LiveScreen({super.key});
  @override
  ConsumerState<LiveScreen> createState() => _LiveScreenState();
}

class _LiveScreenState extends ConsumerState<LiveScreen>
    with SingleTickerProviderStateMixin {
  var _rail = GlobalKey<LiveChannelRailState>();
  final _entry = FocusNode(debugLabel: 'live:entry', skipTraversal: true);
  final _settingsButton = FocusNode(debugLabel: 'live:settings');
  final _stateFirst = FocusNode(debugLabel: 'live:stateAction');

  /// 节目单的几档（`live:epg:0` 是正在播出）
  final _slots = List.generate(3, (i) => FocusNode(debugLabel: 'live:epg:$i'));

  /// 焦点所在的那一档：大标题换成它（null = 正在播出）
  ({int index, EpgProgramme programme})? _peek;

  /// 节目进度每半分钟刷新一次
  Timer? _tick;
  late final LiveNumberInput _numbers = LiveNumberInput(onCommit: _jumpTo);
  late final AnimationController _static = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 600),
    value: 1,
  );
  SbShellScope? _shell;

  LiveCatalog? _catalog;
  LiveSubscription? _subscription;
  LiveChannel? _currentChannel;
  LivePlayerResult? _returned;

  /// 正在看（最后看）的台
  int _current = 0;

  /// 右侧预览的台
  int _preview = 0;
  Timer? _previewTimer;
  final _failed = <int>{};
  bool _playing = false;
  bool _editing = false;

  /// 从播放器进入直播设置：回来后继续播放
  bool _resume = false;

  /// 在设置里选了这个订阅：等它生效后再继续播放
  String? _resumeUrl;

  /// 频道列表出现时把焦点放到正在看的台上
  bool _focusPending = true;
  int? _refocus;

  @override
  void initState() {
    super.initState();
    liveAfterFrame((_) {
      if (!mounted) return;
      unawaited(ref.read(liveProvider.notifier).syncCatalog());
      final url = ref.read(liveProvider).selectedUrl;
      if (url != null) {
        unawaited(ref.read(liveProvider.notifier).refreshIfStale(url));
      }
    });
    _tick = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      ref.read(liveEpgProvider.notifier).refreshIfStale();
      if (ref.read(liveEpgProvider) == null) return;
      setState(() {});
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final shell = SbShellScope.maybeOf(context);
    // 切走时旧页面还在淡出，也会收到带着新分区的外壳：只认直播的
    if (shell != null && shell.section != SbSection.live) return;
    if (!identical(shell, _shell)) {
      _shell = shell;
      shell?.setEntry(_entry);
    }
  }

  @override
  void dispose() {
    _shell?.setEntry(null);
    _previewTimer?.cancel();
    _tick?.cancel();
    _numbers.dispose();
    _static.dispose();
    _entry.dispose();
    _settingsButton.dispose();
    _stateFirst.dispose();
    for (final node in _slots) {
      node.dispose();
    }
    super.dispose();
  }

  // ───────────────────────── 数据 ─────────────────────────

  LiveCatalog? _catalogFor(LiveSubscription? sub, LiveCatalog? catalog) {
    final old = _catalog;
    final sameSource = _subscription?.identity == sub?.identity;
    _subscription = sub;
    if (sameSource && identical(old, catalog)) return old;
    final focused = sameSource ? _rail.currentState?.focusedStation : null;
    final failed = sameSource && old != null && catalog != null
        ? catalog.matchStations(_failed.map(old.channelForStation))
        : <int>{};
    _previewTimer?.cancel();
    if (!sameSource) _currentChannel = null;
    _catalog = catalog;
    _failed
      ..clear()
      ..addAll(failed);
    _rail = GlobalKey<LiveChannelRailState>();
    _refocus = null;
    _focusPending = true;
    if (catalog != null && catalog.stations.isNotEmpty) {
      _numbers.width = liveNumberWidth(catalog.stations.length);
      final last =
          _currentChannel ??
          ref.read(liveStorageProvider).lastChannelDetails(sub!.url);
      final line = last == null ? 0 : catalog.matchLine(last) ?? 0;
      _currentChannel = catalog.channels[line];
      _current = catalog.stationForLine(line);
      _preview = _current;
      if (focused != null && old != null) {
        final line = catalog.matchLine(old.channelForStation(focused));
        if (line != null) _refocus = catalog.stationForLine(line);
      }
      liveAfterFrame((_) {
        if (mounted) _showBackdrop(instant: true);
      });
    }
    return catalog;
  }

  String _nameOf(LiveCatalog catalog, int station) =>
      catalog.channels[catalog.stations[station].lines.first].name;

  DateTime get _now => ref.read(liveClockProvider)();

  /// 这个台正在播出和后面两档（没有节目单时为 null）
  EpgNowNext? _guide(LiveCatalog catalog, int station) =>
      liveGuideFor(ref.read(liveEpgProvider), catalog, station, _now);

  /// 焦点在节目单上
  bool get _inEpg => _slots.any((n) => n.hasFocus);

  // ───────────────────────── 焦点 / 预览 ─────────────────────────

  /// 本页的路由是不是最上面的那个（播放器、设置页、浮层盖在上面时不抢焦点）
  bool get _onTop {
    final scope = FocusScope.of(context);
    final primary = FocusManager.instance.primaryFocus;
    // 焦点在本页里，或者还停在外面一层的路由作用域上（刚进入时）
    return primary == null ||
        scope.hasFocus ||
        scope.ancestors.contains(primary);
  }

  void _settleFocus() {
    if (!_focusPending || !mounted) return;
    final rail = _rail.currentState;
    // 播放器、设置页、浮层盖在上面：等回到本页（下一次构建）再放焦点
    if (rail == null || _playing || _editing || !_onTop) return;
    _focusPending = false;
    // 用户已经在导航上（或者刚在导航上切过来，焦点马上回导航）：不抢焦点
    if (sbNavClaimsFocus || (_shell?.nav.hasFocus ?? false)) return;
    final target = _refocus ?? _current;
    _refocus = null;
    if (rail.hasFocus && rail.focusedStation == target) return;
    rail.focusStation(target);
  }

  /// 从导航按下键进入本页
  void _enter() {
    final rail = _rail.currentState;
    if (rail != null) {
      rail.focusList();
    } else if (_stateFirst.context?.mounted ?? false) {
      _stateFirst.requestFocus();
    }
  }

  void _onFocusStation(int station) {
    _previewTimer?.cancel();
    if (station == _preview) return;
    // 停顿一下再切：连按方向键快速翻台时不会每一格都换背景、闪一下
    _previewTimer = Timer(
      const Duration(milliseconds: 280),
      () => _setPreview(station),
    );
  }

  void _setPreview(int station) {
    _previewTimer?.cancel();
    if (!mounted || station == _preview) return;
    setState(() => _preview = station);
    _showBackdrop();
    if (!context.sbReduceMotion) _static.forward(from: 0);
  }

  void _showBackdrop({bool instant = false}) {
    if (_catalog == null || _catalog!.stations.isEmpty) return;
    ref
        .read(stageBackdropProvider.notifier)
        .show(liveBackdropFor(_preview), instant: instant);
  }

  // ───────────────────────── 节目单 ─────────────────────────

  /// 进入节目单：预览先切到这个台，焦点落在正在播出那一档。这个台没有节目单
  /// 时原地回弹（返回 true：右边没有别的可去）。
  bool _enterEpg(int station) {
    final catalog = _catalog;
    if (catalog == null || !mounted) return false;
    if (_guide(catalog, station) == null) {
      SbFocusRegistry.nudgePrimary(TraversalDirection.right);
      return true;
    }
    _numbers.cancel();
    _previewTimer?.cancel();
    if (context.design.compact) {
      unawaited(_openCompactGuide(catalog, station));
      return true;
    }
    if (station != _preview) {
      setState(() => _preview = station);
      _showBackdrop(instant: true);
    }
    void focusFirst(int tries) => liveAfterFrame((_) {
      if (!mounted) return;
      if (sbNodeAlive(_slots[0])) {
        _slots[0].requestFocus();
      } else if (tries > 1) {
        focusFirst(tries - 1);
      }
    });
    focusFirst(3);
    return true;
  }

  int? _stationFor(String subscription, LiveChannel channel) {
    final catalog = _catalog;
    if (catalog == null || _subscription?.identity != subscription) return null;
    final line = catalog.matchLine(channel);
    return line == null ? null : catalog.stationForLine(line);
  }

  Future<void> _openCompactGuide(LiveCatalog catalog, int station) async {
    final subscription = _subscription!.identity;
    final channel = catalog.channelForStation(station);
    final watch = await showSbSheet<LiveChannel>(
      context,
      width: 680,
      builder: (_) => LiveCompactGuideSheet(
        subscription: subscription,
        channel: channel,
        onReserve: _toggleReservation,
      ),
    );
    // 移除浮层及可能同时到达的订阅更新先布局，再恢复对应频道（不是旧下标）。
    liveAfterFrame((_) {
      if (!mounted || _playing || _editing) return;
      final target = _stationFor(subscription, watch ?? channel);
      if (watch != null && target != null) {
        _watch(target);
      } else if (_rail.currentState case final rail?) {
        // 目录在浮层背后重建时留下的默认焦点不能再覆盖这次明确的返回目标。
        _focusPending = false;
        _refocus = null;
        rail.focusStation(target ?? _current);
      } else if (sbNodeAlive(_stateFirst)) {
        _stateFirst.requestFocus();
      }
    });
  }

  /// 回到频道列表：落在节目单所属的那个台上，大标题换回正在播出的节目
  void _leaveEpg() {
    if (_peek != null) setState(() => _peek = null);
    _rail.currentState?.focusStation(_preview);
  }

  KeyEventResult _slotKey(int index, int count, FocusNode node, KeyEvent e) {
    final hooked = _numberHook(node, e);
    if (hooked != KeyEventResult.ignored) return hooked;
    final key = e.logicalKey;
    final down = e is KeyDownEvent;
    final step = down || e is KeyRepeatEvent;
    if (key == LogicalKeyboardKey.arrowLeft) {
      if (index == 0) {
        if (down) _leaveEpg();
      } else if (step) {
        _slots[index - 1].requestFocus();
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowRight) {
      if (step) {
        if (index + 1 < count) {
          _slots[index + 1].requestFocus();
        } else {
          SbFocusRegistry.nudgePrimary(TraversalDirection.right);
        }
      }
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp ||
        key == LogicalKeyboardKey.arrowDown) {
      // 节目单只有一行：上下原地回弹
      if (step) {
        SbFocusRegistry.nudgePrimary(
          key == LogicalKeyboardKey.arrowUp
              ? TraversalDirection.up
              : TraversalDirection.down,
        );
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _toggleReservation(String channel, EpgProgramme programme) {
    final on = ref
        .read(liveReservationsProvider.notifier)
        .toggle(channel, programme);
    SbToast.show(
      on
          ? '已预约《${programme.title}》，${liveClockText(programme.start)} 开播前 1 分钟提醒'
          : '已取消预约《${programme.title}》',
      icon: on
          ? Icons.notifications_active_rounded
          : Icons.notifications_off_rounded,
      tone: on ? SbTone.ok : SbTone.neutral,
    );
  }

  // ───────────────────────── 按键 ─────────────────────────

  void _jumpTo(int number) {
    final catalog = _catalog;
    if (catalog == null || !mounted) return;
    final station = number - 1;
    if (station < 0 || station >= catalog.stations.length) {
      SbToast.show(
        '没有 ${'$number'.padLeft(_numbers.width, '0')} 频道',
        icon: Icons.tv_off_rounded,
        tone: SbTone.neutral,
      );
      return;
    }
    _rail.currentState?.focusStation(station);
    _setPreview(station);
  }

  KeyEventResult _pageKey(FocusNode node, KeyEvent event) {
    final catalog = _catalog;
    if (catalog == null || catalog.stations.isEmpty || _playing) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    final digit = SbKeys.digit(key);
    if (digit != null) {
      if (down) _numbers.type(digit);
      return KeyEventResult.handled;
    }
    if (_numbers.active) {
      // 正在输入台号：返回键先取消输入，OK 立即跳过去
      if (isLiveBackKey(key)) {
        if (down) _numbers.cancel();
        return KeyEventResult.handled;
      }
      if (SbKeys.isOk(key)) {
        if (down) _numbers.commit();
        return KeyEventResult.handled;
      }
    }
    if (SbKeys.isChannelUp(key) || SbKeys.isChannelDown(key)) {
      if (event is! KeyUpEvent) {
        _rail.currentState?.step(SbKeys.isChannelUp(key) ? -1 : 1);
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// 正在输入台号时，频道行上的 OK 是“立即跳台”，不是全屏观看
  KeyEventResult _numberHook(FocusNode node, KeyEvent event) {
    if (!SbKeys.isOk(event.logicalKey) || !_numbers.active) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _numbers.commit();
    return KeyEventResult.handled;
  }

  // ───────────────────────── 动作 ─────────────────────────

  Future<void> _watch(int station) async {
    final catalog = _catalog;
    final sub = _subscription;
    if (_playing || _editing || catalog == null || sub == null) return;
    if (station < 0 || station >= catalog.stations.length) return;
    _numbers.cancel();
    _previewTimer?.cancel();
    final channel = station == _current
        ? _currentChannel!
        : catalog.channelForStation(station);
    setState(() {
      _playing = true;
      _current = station;
      _currentChannel = channel;
      _preview = station;
    });
    final backdrop = ref.read(stageBackdropProvider.notifier);
    backdrop.setMode(BackdropMode.none);
    final result = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(livePlayerRoute(subscription: sub, channel: channel));
    if (!mounted) return;
    backdrop.setMode(SbRoot.modeFor('/live'));
    setState(() {
      _playing = false;
      _returned = result;
      _focusPending = true;
      _refocus = null;
    });
    if (result?.settings ?? false) {
      _resume = true;
      await _openSettings();
      return;
    }
    // 路由退出时焦点可能仍在播放器的作用域，等频道栏挂载后再恢复。
    liveAfterFrame((_) {
      if (mounted && !_editing && !_playing && _catalog != null) {
        _rail.currentState?.focusStation(_current);
      }
    });
  }

  Future<void> _openSettings() async {
    if (_editing) return;
    _numbers.cancel();
    setState(() => _editing = true);
    final chosen = await context.push<String>('/live/subscriptions');
    if (!mounted) return;
    setState(() {
      _editing = false;
      _resumeUrl = chosen;
    });
    final url = ref.read(liveProvider).selectedUrl;
    if (url != null) {
      unawaited(ref.read(liveProvider.notifier).refreshIfStale(url));
    }
  }

  Future<void> _menu(int station) async {
    final catalog = _catalog;
    final sub = _subscription;
    if (catalog == null || sub == null) return;
    final lines = catalog.stations[station].lines;
    final channel = catalog.channels[lines.first];
    final number = liveNumber(station, _numbers.width);
    final guide = _guide(catalog, station);
    int? currentStation() => _stationFor(sub.identity, channel);

    await showSbSheet<void>(
      context,
      width: 640,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SbSheetHeader(
            title: '$number  ${channel.name}',
            lead: guide != null
                ? '正在播出：${guide.now.title}'
                : [
                    channel.group,
                    if (lines.length > 1) '${lines.length} 条线路',
                  ].join(' · '),
          ),
          SbOptionList(
            children: [
              SbOptionRow(
                icon: Icons.play_arrow_rounded,
                title: '全屏观看',
                showCheck: false,
                autofocus: true,
                debugLabel: 'live:menu:watch',
                onPressed: () {
                  closeSbLayers(ctx);
                  if (currentStation() case final target?) _watch(target);
                },
              ),
              if (guide != null)
                SbOptionRow(
                  icon: Icons.view_list_rounded,
                  title: '查看节目单',
                  subtitle: '可以预约后面的节目',
                  showCheck: false,
                  debugLabel: 'live:menu:epg',
                  onPressed: () {
                    closeSbLayers(ctx);
                    if (currentStation() case final target?) _enterEpg(target);
                  },
                ),
              SbOptionRow(
                icon: Icons.tune_rounded,
                title: '直播设置',
                subtitle: '添加、切换或刷新直播订阅',
                showCheck: false,
                debugLabel: 'live:menu:settings',
                onPressed: () {
                  closeSbLayers(ctx);
                  _openSettings();
                },
              ),
              SbOptionRow(
                icon: Icons.refresh_rounded,
                title: '刷新频道列表',
                subtitle: ref.read(liveProvider).selected?.name,
                showCheck: false,
                debugLabel: 'live:menu:refresh',
                onPressed: () {
                  closeSbLayers(ctx);
                  final selected = ref.read(liveProvider).selected;
                  if (selected == null || selected.identity != sub.identity) {
                    return;
                  }
                  SbToast.show(
                    '正在刷新频道列表',
                    icon: Icons.refresh_rounded,
                    tone: SbTone.neutral,
                  );
                  unawaited(
                    ref.read(liveProvider.notifier).refresh(selected.url),
                  );
                },
              ),
            ],
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 22, 8, 0),
            child: Text('也可以直接按遥控器上的数字键，换到对应台号', style: SbText.sub),
          ),
        ],
      ),
    );
  }

  // ───────────────────────── 界面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(liveProvider);
    // 节目单到了、预约变了都要重画
    ref.watch(liveEpgProvider);
    ref.watch(liveReservationsProvider);
    ref.listen<LiveState>(liveProvider, (previous, next) {
      final url = next.selectedUrl;
      if (url == null || previous?.selectedUrl != url) return;
      final finished =
          previous!.loading.contains(url) && !next.loading.contains(url);
      if (finished && next.errors[url] != null && next.playlist != null) {
        SbToast.show(
          '频道列表刷新失败，继续使用缓存：${next.errors[url]}',
          icon: Icons.cloud_off_rounded,
          tone: SbTone.warn,
        );
      }
    });
    final url = state.selectedUrl;
    final loading =
        state.catalogLoading ||
        state.loading.contains(url) ||
        state.awaitingNewEndpoint;
    final catalog = _catalogFor(
      state.selected,
      ref.watch(liveViewingDirectoryProvider)?.catalog,
    );
    final ready = catalog != null && catalog.stations.isNotEmpty;
    // A provider update and a route pop can land in either order. Consume the
    // result against this build's selection, never against pre-push indices.
    final result = _returned;
    if (result != null) {
      if (result.subscriptionIdentity != state.selected?.identity ||
          (!ready && !loading)) {
        _returned = null;
      } else if (ready) {
        final line = catalog.matchLine(result.channel);
        if (line != null) {
          _currentChannel = catalog.channels[line];
          _preview = _current = catalog.stationForLine(line);
          liveAfterFrame((_) {
            if (mounted) _showBackdrop(instant: true);
          });
        }
        _refocus = _current;
        _failed
          ..removeAll(catalog.matchStations(result.played))
          ..addAll(catalog.matchStations(result.failed));
        _returned = null;
      }
    }
    final switching =
        _resumeUrl != null &&
        _resumeUrl != url &&
        state.subscriptions.any((s) => s.url == _resumeUrl);
    if (_resume && !_editing && !_playing && !switching) {
      if (ready) {
        _resume = false;
        _resumeUrl = null;
        liveAfterFrame((_) {
          if (mounted) _watch(_current);
        });
      } else if (!loading) {
        _resume = false;
        _resumeUrl = null;
      }
    }
    if (ready && _focusPending) {
      liveAfterFrame((_) => _settleFocus());
    }
    return BackButtonListener(
      // 返回键在节目单上：回到频道列表（播放器、设置页盖在上面时焦点不在这里）
      onBackButtonPressed: () async {
        if (!mounted || !_inEpg) return false;
        _leaveEpg();
        return true;
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _pageKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Focus(
              focusNode: _entry,
              onFocusChange: (focused) {
                if (focused) _enter();
              },
              child: const SizedBox.shrink(),
            ),
            if (ready)
              _channels(context, catalog, state)
            else
              _stateView(context, state, url, loading),
          ],
        ),
      ),
    );
  }

  Widget _channels(BuildContext context, LiveCatalog catalog, LiveState state) {
    final compact = context.design.compact;
    final side = compact ? 40.0 : SbSize.safeX;
    final station = _preview.clamp(0, catalog.stations.length - 1);
    final epg = ref.read(liveEpgProvider);
    final now = _now;
    final guide = liveGuideFor(epg, catalog, station, now);
    final peek = _peek;
    if (_inEpg) {
      if (compact || guide == null) {
        _rail.currentState?.focusStation(station);
      } else if (peek != null && peek.index > 0) {
        // OK 按下到松开之间也可能切档。焦点跟随原节目，移走时取消旧卡片的按压。
        final index = guide.slots.indexWhere(
          (p) => sameLiveProgramme(p, peek.programme),
        );
        if (index != peek.index) _slots[index < 0 ? 0 : index].requestFocus();
      }
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        // 换台时的一下“雪花”（`.static`）
        IgnorePointer(
          child: AnimatedBuilder(
            animation: _static,
            builder: (context, child) {
              final o = .9 * (1 - _static.value);
              if (o <= 0) return const SizedBox.shrink();
              return Opacity(opacity: o, child: child);
            },
            child: const DecoratedBox(
              decoration: BoxDecoration(
                gradient: RadialGradient(
                  radius: .9,
                  colors: [Color(0x1FFFFFFF), Color(0x99000000)],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          left: side,
          top: context.sbPageTop,
          bottom: compact ? 40 : 60,
          width: compact ? null : 590,
          right: compact ? side : null,
          child: LiveChannelRail(
            key: _rail,
            catalog: catalog,
            current: _current,
            failed: _failed,
            labelPrefix: 'live',
            trailing: SbRoundButton(
              icon: Icons.tune_rounded,
              size: 56,
              tooltip: '直播设置',
              over: GlassOver.glass,
              focusNode: _settingsButton,
              onPressed: _openSettings,
            ),
            trailingFocus: _settingsButton,
            onActivate: _watch,
            onPlay: _watch,
            onMenu: _menu,
            onFocusStation: _onFocusStation,
            onRightStation: compact ? null : _enterEpg,
            onOpenGuide: compact ? _enterEpg : null,
            programmeOf: epg == null
                ? null
                : (s) {
                    final g = liveGuideFor(epg, catalog, s, now);
                    return g == null
                        ? null
                        : (title: g.now.title, progress: g.now.progressAt(now));
                  },
            keyHook: _numberHook,
          ),
        ),
        if (!compact)
          Positioned(
            left: 750,
            right: SbSize.gutter,
            bottom: 80,
            child: _NowPanel(
              catalog: catalog,
              station: station,
              current: station == _current,
              subscription: state.selected?.name ?? '',
              guide: guide,
              peek: peek?.index,
              now: now,
              slots: guide == null
                  ? null
                  : _epgRow(catalog, station, guide, now),
            ),
          ),
        Positioned(
          right: side,
          top: context.sbPageTop,
          child: LiveNumberBadge(
            input: _numbers,
            nameOf: (n) => n >= 1 && n <= catalog.stations.length
                ? _nameOf(catalog, n - 1)
                : null,
          ),
        ),
      ],
    );
  }

  /// 节目单（`.epg`）：正在播出 + 后面两档
  Widget _epgRow(
    LiveCatalog catalog,
    int station,
    EpgNowNext guide,
    DateTime now,
  ) {
    final subscription = _subscription!.identity;
    final channel = catalog.channelForStation(station);
    final name = channel.name;
    final reservations = ref.read(liveReservationsProvider.notifier);
    final slots = guide.slots;
    void reserve(EpgProgramme displayed) {
      final latest = liveGuideSelection(
        ref,
        subscription,
        channel,
        displayed,
        airing: false,
      );
      if (latest == null) {
        // 开播临界点按 OK：只刷新节目单并回到当前档，不预约也不自动播放。
        setState(() => _peek = null);
        _slots.first.requestFocus();
        return;
      }
      _toggleReservation(latest.channel.name, latest.programme);
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < _slots.length; i++) ...[
          if (i > 0) const SizedBox(width: 12),
          Expanded(
            flex: i == 0 ? 3 : 2,
            child: i >= slots.length
                ? const SizedBox.shrink()
                : LiveEpgSlot(
                    programme: slots[i],
                    airing: i == 0,
                    progress: slots[i].progressAt(now),
                    reserved: i > 0 && reservations.has(name, slots[i].start),
                    focusNode: _slots[i],
                    onPressed: i == 0
                        ? () => _watch(station)
                        : () => reserve(slots[i]),
                    onPlay: () => _watch(station),
                    onFocusChange: (focused) {
                      if (!mounted) return;
                      if (focused) {
                        setState(() => _peek = (index: i, programme: slots[i]));
                      } else if (_peek?.index == i) {
                        setState(() => _peek = null);
                      }
                    },
                    onKeyEvent: (node, event) =>
                        _slotKey(i, slots.length, node, event),
                  ),
          ),
        ],
      ],
    );
  }

  Widget _stateView(
    BuildContext context,
    LiveState state,
    String? url,
    bool loading,
  ) {
    final empty = state.subscriptions.isEmpty;
    final error =
        state.catalogError ?? (url == null ? null : state.errors[url]);
    final side = context.design.compact ? 40.0 : SbSize.gutter;
    return Padding(
      padding: EdgeInsets.fromLTRB(side, context.sbPageTop, side, 60),
      child: SbStateView(
        icon: loading ? Icons.live_tv_rounded : Icons.tv_off_rounded,
        tone: !loading && error != null ? SbColors.bad : null,
        title: loading
            ? '正在准备直播'
            : empty
            ? '添加订阅，开始看电视'
            : '暂无可用频道',
        text: error ?? state.selected?.name ?? '在直播设置中添加 M3U 订阅',
        actions: [
          if (url != null && !loading)
            SbStateAction(
              label: '重试',
              icon: Icons.refresh_rounded,
              focusNode: _stateFirst,
              onPressed: () =>
                  unawaited(ref.read(liveProvider.notifier).refresh(url)),
            ),
          SbStateAction(
            label: '直播设置',
            icon: Icons.tune_rounded,
            focusNode: url != null && !loading ? null : _stateFirst,
            onPressed: _openSettings,
          ),
          if (url == null)
            SbStateAction(
              label: '更新直播配置',
              icon: Icons.sync_rounded,
              onPressed: () => unawaited(
                ref.read(liveProvider.notifier).syncCatalog(force: true),
              ),
            ),
        ],
      ),
    );
  }
}

/// 右侧：焦点所在的台（`.lv-now`）。有节目单时大标题是正在播出的节目
/// （焦点在节目单上时换成那一档），下面是节目单 [slots]；订阅里没有节目单
/// 时显示台名、分组和线路。
class _NowPanel extends StatelessWidget {
  const _NowPanel({
    required this.catalog,
    required this.station,
    required this.current,
    required this.subscription,
    required this.now,
    this.guide,
    this.peek,
    this.slots,
  });

  final LiveCatalog catalog;
  final int station;
  final bool current;
  final String subscription;
  final DateTime now;
  final EpgNowNext? guide;

  /// 焦点所在的那一档
  final int? peek;
  final Widget? slots;

  @override
  Widget build(BuildContext context) {
    final lines = catalog.stations[station].lines;
    final channel = catalog.channels[lines.first];
    final number = liveNumber(
      station,
      liveNumberWidth(catalog.stations.length),
    );
    final guide = this.guide;
    final meta = [
      if (current) '上次在看',
      if (lines.length > 1) '${lines.length} 条线路',
      if (subscription.isNotEmpty) subscription,
    ].join(' · ');
    final logo = channel.logo?.trim() ?? '';
    final dur = context.sbDur(const Duration(milliseconds: 300));
    final header = AnimatedSwitcher(
      duration: dur,
      switchInCurve: SbMotion.expoOut,
      switchOutCurve: Curves.easeIn,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.bottomLeft,
        children: [...previous, ?current],
      ),
      transitionBuilder: (child, animation) => FadeTransition(
        opacity: animation,
        child: SlideTransition(
          position: Tween(
            begin: const Offset(0, .06),
            end: Offset.zero,
          ).animate(animation),
          child: child,
        ),
      ),
      child: Column(
        key: ValueKey((station, guide != null)),
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (logo.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 24),
              child: SizedBox(
                width: 220,
                height: 88,
                child: CachedNetworkImage(
                  imageUrl: logo,
                  fit: BoxFit.contain,
                  alignment: Alignment.bottomLeft,
                  memCacheHeight: 176,
                  fadeInDuration: Duration.zero,
                  placeholder: (_, _) => const SizedBox.shrink(),
                  errorWidget: (_, _, _) => const SizedBox.shrink(),
                ),
              ),
            ),
          if (guide != null) ...[
            LiveTag(label: '$number  ${channel.name}'),
            const SizedBox(height: 18),
            _PeekTitle(
              programme:
                  guide.slots[(peek ?? 0).clamp(0, guide.slots.length - 1)],
              now: now,
            ),
          ] else ...[
            LiveTag(label: '$number  ${channel.group}'),
            const SizedBox(height: 18),
            SbFitTitle(channel.name, style: SbText.liveTitle, minSize: 60),
            const SizedBox(height: 10),
            if (meta.isNotEmpty)
              Text(
                meta,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.label.copyWith(
                  fontSize: 26,
                  fontWeight: FontWeight.w500,
                  color: SbColors.text2,
                ),
              ),
            // 触屏手机没有遥控器按键
            if (!context.design.mobile) ...[
              const SizedBox(height: 34),
              const SbKeyHints([
                ('OK', '全屏观看'),
                ('0–9', '输入台号'),
                ('菜单', '更多操作'),
              ]),
            ],
          ],
        ],
      ),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Align(alignment: Alignment.bottomLeft, child: header),
        // 节目单不放进切换动画：几档的焦点节点只能挂在一处
        if (slots != null) ...[
          const SizedBox(key: ValueKey('epg-gap'), height: 34),
          KeyedSubtree(key: const ValueKey('epg'), child: slots!),
        ],
      ],
    );
  }
}

/// 节目单的大标题和说明：焦点换到另一档时淡入（`epgPeek`）
class _PeekTitle extends StatelessWidget {
  const _PeekTitle({required this.programme, required this.now});

  final EpgProgramme programme;
  final DateTime now;

  @override
  Widget build(BuildContext context) => AnimatedSwitcher(
    duration: context.sbDur(const Duration(milliseconds: 220)),
    switchInCurve: SbMotion.expoOut,
    switchOutCurve: Curves.easeIn,
    layoutBuilder: (current, previous) => Stack(
      alignment: Alignment.bottomLeft,
      children: [...previous, ?current],
    ),
    transitionBuilder: (child, animation) => FadeTransition(
      opacity: animation,
      child: SlideTransition(
        position: Tween(
          begin: const Offset(0, .08),
          end: Offset.zero,
        ).animate(animation),
        child: child,
      ),
    ),
    child: Column(
      key: ValueKey(programme.start),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SbFitTitle(programme.title, style: SbText.liveTitle, minSize: 60),
        const SizedBox(height: 10),
        Text(
          liveProgrammeInfo(programme, now),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: SbText.label.copyWith(
            fontSize: 26,
            fontWeight: FontWeight.w500,
            color: SbColors.text2,
          ),
        ),
      ],
    ),
  );
}
