import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/platform/platform_service.dart';
import '../../data/live/xmltv.dart';
import '../../data/models/live_channel.dart';
import '../../ui/appearance.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import '../player/engine/video_engine.dart';
import '../player/engine/video_engine_factory.dart';
import '../player/player_buffering.dart';
import '../player/playback_takeover.dart';
import 'live_catalog.dart';
import 'live_channel_panel.dart';
import 'live_choice_dialog.dart';
import 'live_guide.dart';
import 'live_playback_error.dart';
import 'live_widgets.dart';
import 'providers/live_epg_provider.dart';
import 'providers/live_provider.dart';

/// 退出直播播放器时交还给频道页的信息
class LivePlayerResult {
  const LivePlayerResult({
    required this.subscriptionIdentity,
    required this.channel,
    this.settings = false,
    this.failed = const {},
    this.played = const {},
  });

  final String subscriptionIdentity;
  final LiveChannel channel;

  /// 要打开直播设置（更换订阅）
  final bool settings;

  /// 这次试过全部线路仍然失败的台
  final Set<LiveChannel> failed;

  /// 这次正常播出过的台
  final Set<LiveChannel> played;
}

/// 全屏直播：盖在外壳（导航）上面，返回时回到频道页。
Route<LivePlayerResult> livePlayerRoute({
  required LiveSubscription subscription,
  required LiveChannel channel,
}) => PageRouteBuilder<LivePlayerResult>(
  settings: const RouteSettings(name: '/live/player'),
  transitionDuration: const Duration(milliseconds: 320),
  reverseTransitionDuration: const Duration(milliseconds: 220),
  pageBuilder: (_, _, _) =>
      LivePlayerScreen(subscription: subscription, channel: channel),
  transitionsBuilder: (context, animation, _, child) => FadeTransition(
    opacity: CurvedAnimation(parent: animation, curve: Curves.easeOut),
    child: child,
  ),
);

/// 直播播放器（原型 player 的 live 分支）。和点播共用播放引擎，换台、线路、
/// 生命周期和点播的续播、选集、拖动互不相干。
///
/// 遥控器：
/// - 上下键 / 频道键：换台（控件显示与否都一样，可以连续按）；数字键：按台号换台
/// - 控件隐藏时：左键或 OK 打开频道列表，右键唤出控件条（焦点在“频道”上）
/// - 菜单键：播放设置（频道 / 线路 / 直播设置）；播放键：暂停 / 继续
/// - 返回：关闭频道列表 → 取消台号输入 → 收起控件 → 回到频道页
///   （信息条不拦截：控件隐藏时直接退出）
///
/// 订阅有节目单时：顶栏显示正在播出的节目，信息条显示当前和下一个节目
/// （开始时间、节目名、进度），控件条的时间轴显示当前节目的起止时间和进度，
/// 频道列表的行显示正在播出的节目。
class LivePlayerScreen extends ConsumerStatefulWidget {
  const LivePlayerScreen({
    super.key,
    required this.subscription,
    required this.channel,
  });

  final LiveSubscription subscription;
  final LiveChannel channel;

  @override
  ConsumerState<LivePlayerScreen> createState() => _LivePlayerScreenState();
}

class _LivePlayerScreenState extends ConsumerState<LivePlayerScreen>
    with WidgetsBindingObserver {
  final _root = FocusNode(debugLabel: 'livePlayer:root');
  // 失败面板
  final _retry = FocusNode(debugLabel: 'livePlayer:retry');
  final _errorNext = FocusNode(debugLabel: 'livePlayer:errorNext');
  final _errorChannels = FocusNode(debugLabel: 'livePlayer:channels');
  final _errorLine = FocusNode(debugLabel: 'livePlayer:line');
  final _switchSubscription = FocusNode(
    debugLabel: 'livePlayer:switchSubscription',
  );
  // 控件条
  final _playButton = FocusNode(debugLabel: 'livePlayer:playPause');
  final _channelButton = FocusNode(debugLabel: 'livePlayer:channels');
  final _lineButton = FocusNode(debugLabel: 'livePlayer:line');
  final _settingsButton = FocusNode(debugLabel: 'livePlayer:settings');
  final _panelKey = GlobalKey<LiveChannelRailState>();
  var _catalog = LiveCatalog([]);
  late LiveSubscription _subscription = widget.subscription;
  LivePlaylist? _playlist;
  late final LiveNumberInput _numbers = LiveNumberInput(onCommit: _jumpTo);
  final _selectedLines = <int, int>{};
  final _attemptedLines = <int>{};
  final _failedStations = <int>{};
  final _playedStations = <int>{};
  bool _automaticSwitch = false;

  /// 盖在播放器上的浮层（播放设置、线路）层数：打开期间不自动收起控件，
  /// 自动换线路、失败也不抢焦点
  int _layers = 0;

  /// 播放设置抽屉里的值（台名、线路）变了：抽屉跟着重画
  final _menuRevision = ValueNotifier<int>(0);

  /// 缓冲胶囊的文案：进入和换台时「正在切换到 02 电影频道」
  String _bufferNote = '';
  bool _started = false;

  /// 暂停（播放键 / 控件条左侧的圆钮）
  bool _paused = false;
  DateTime? _pausedAt;

  /// 屏幕中央闪一下播放 / 暂停图标
  int _flashSerial = 0;
  final _subscriptions = <StreamSubscription>[];
  VideoEngine? _engine;
  Widget? _surface;
  Timer? _timeout;
  Timer? _hideTimer;
  Timer? _infoTimer;
  Timer? _clockTimer;
  int _index = 0;
  int _generation = 0;
  bool _panel = false;
  bool _controls = false;
  bool _info = false;
  bool _loading = true;
  bool _failed = false;
  bool _allowExit = false;
  bool _foreground = true;
  bool _navShown = false;
  String _failureMessage = '';
  String _clock = '';

  LiveChannel get _channel => _catalog.channels[_index];
  int get _station => _catalog.stationForLine(_index);
  List<int> get _lines => _catalog.stations[_station].lines;
  int get _width => liveNumberWidth(_catalog.stations.length);
  String get _number => liveNumber(_station, _width);

  @override
  void initState() {
    super.initState();
    // 播放器没有导航：Toast 回到顶部正中。initState / dispose 在构建过程中，
    // 改 Toast 的位置要等这一帧结束（正在显示的 Toast 会跟着重建）
    _navShown = SbToast.navShown.value;
    liveAfterFrame((_) {
      if (mounted) SbToast.navShown.value = false;
    });
    WidgetsBinding.instance.addObserver(this);
    unawaited(WakelockPlus.enable());
    unawaited(PlatformService.setKeepScreenOn(true));
    if (PlatformService.isTv) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky),
      );
    }
    _tickClock();
    _clockTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      _tickClock();
      if (mounted) ref.read(liveEpgProvider.notifier).refreshIfStale();
    });
    ref.listenManual(
      liveProvider,
      (_, next) => _sync(next),
      fireImmediately: true,
    );
    // 电视上收到投屏：先停下这里
    ref.listenManual(playbackTakeoverProvider, (_, _) => _yieldToCast());
  }

  void _sync(LiveState state) {
    if (_allowExit) return;
    final selected = state.selected;
    if (selected == null || selected.identity != widget.subscription.identity) {
      // A replacement subscription owns its own history, even at the same URL.
      _exit();
      return;
    }
    final previous = _subscription;
    _subscription = selected;
    final playlist = state.playablePlaylist;
    if (playlist == null) {
      if (state.errors.containsKey(selected.url)) {
        _exit();
      } else if (_playlist != null) {
        // Keep only the channel identity while the new endpoint is loading.
        // Old opens, retries and position events must no longer affect history.
        _generation++;
        _timeout?.cancel();
        _hideTimer?.cancel();
        _infoTimer?.cancel();
        _numbers.cancel();
        unawaited(_releaseEngine());
        setState(() {
          _playlist = null;
          _surface = null;
          _panel = _controls = _info = false;
        });
        if (_layers > 0) closeSbLayers(context);
      }
      return;
    }
    if (identical(playlist, _playlist) && previous.url == selected.url) {
      if (previous.name != selected.name) {
        setState(() {});
        _menuRevision.value++;
      }
      return;
    }
    final next = LiveCatalog(liveViewingChannels(playlist.channels));
    if (next.channels.isEmpty) {
      _exit();
      return;
    }
    final old = _catalog;
    final last = old.channels.isEmpty ? widget.channel : _channel;
    final line = next.matchLine(last);
    final reconnect =
        _playlist == null ||
        line == null ||
        !_sameStream(next.channels[line], last);
    final rail = _panel ? _panelKey.currentState : null;
    final focused = rail?.focusedStation;
    final focusedChannel = focused == null
        ? null
        : rail!.widget.catalog.channelForStation(focused);
    final preferred = <int, int>{};
    for (final i in _selectedLines.values) {
      if (next.matchLine(old.channels[i]) case final n?) {
        preferred[next.stationForLine(n)] = n;
      }
    }
    final attempted = <int>{
      for (final i in _attemptedLines)
        if (next.matchLine(old.channels[i]) case final n?)
          if (_sameStream(old.channels[i], next.channels[n])) n,
    };
    final failed = next.matchStations(
      _failedStations.map(old.channelForStation),
    );
    final played = next.matchStations(
      _playedStations.map(old.channelForStation),
    );
    setState(() {
      _catalog = next;
      _playlist = playlist;
      _index = line ?? 0;
      _numbers.width = _width;
      _selectedLines
        ..clear()
        ..addAll(preferred);
      _attemptedLines
        ..clear()
        ..addAll(attempted);
      _failedStations
        ..clear()
        ..addAll(failed);
      _playedStations
        ..clear()
        ..addAll(played);
    });
    if (reconnect) {
      _play(_index);
    } else {
      _menuRevision.value++;
      // The stream and headers are unchanged: keep its engine and pending open.
      if (!_loading && !_failed && previous.url != selected.url) {
        _rememberPlayingChannel();
      }
    }
    if (focusedChannel != null) {
      final target = next.matchLine(focusedChannel);
      liveAfterFrame((_) {
        if (mounted && _panel && _layers == 0 && identical(next, _catalog)) {
          _panelKey.currentState?.focusStation(
            target == null ? _station : next.stationForLine(target),
          );
        }
      });
    }
  }

  bool _sameStream(LiveChannel a, LiveChannel b) =>
      a.url == b.url && mapEquals(a.headers, b.headers);

  void _rememberPlayingChannel() => unawaited(
    ref
        .read(liveProvider.notifier)
        .rememberPlayingChannel(_subscription, _channel),
  );

  void _tickClock() {
    final now = DateTime.now();
    final text =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    if (text == _clock) return;
    if (mounted && _clock.isNotEmpty) {
      setState(() => _clock = text);
    } else {
      _clock = text;
    }
  }

  // ───────────────────────── 播放 ─────────────────────────

  void _switchChannel(int direction) {
    final station =
        (_station + direction + _catalog.stations.length) %
        _catalog.stations.length;
    _playStation(station);
  }

  void _playStation(int station) =>
      _play(_selectedLines[station] ?? _catalog.stations[station].lines.first);

  /// 数字键输入完成
  void _jumpTo(int number) {
    final station = number - 1;
    if (station < 0 || station >= _catalog.stations.length) {
      SbToast.show(
        '没有 ${'$number'.padLeft(_width, '0')} 频道',
        icon: Icons.tv_off_rounded,
        tone: SbTone.neutral,
      );
      return;
    }
    if (station == _station && !_failed) {
      _showInfo();
      return;
    }
    if (_panel) _closePanel(refocus: false);
    _playStation(station);
  }

  Future<void> _releaseEngine() async {
    final old = _engine;
    _engine = null;
    final listeners = [..._subscriptions];
    _subscriptions.clear();
    for (final listener in listeners) {
      unawaited(listener.cancel());
    }
    if (old != null) {
      try {
        await old.dispose();
      } catch (error) {
        debugPrint('释放直播播放器失败: $error');
      }
    }
  }

  Future<void> _play(int index, {bool automatic = false}) async {
    if (_allowExit || _playlist == null) return;
    final generation = ++_generation;
    if (!automatic) _attemptedLines.clear();
    _timeout?.cancel();
    _hideTimer?.cancel();
    // Each attempt has its own engine and listeners. Slow/failed older channels
    // cannot publish a surface or error after a rapid remote channel switch.
    unawaited(_releaseEngine());
    final count = _catalog.channels.length;
    final next = (index + count) % count;
    final station = _catalog.stationForLine(next);
    // 进入和换台时说清楚换到哪个台；同一个台重连（重试、换线路）沿用原来的说法
    final note = !_started || station != _station
        ? '正在切换到 ${liveNumber(station, _width)} '
              '${_catalog.channels[next].name}'
        : '正在连接直播…';
    _started = true;
    setState(() {
      _index = next;
      _loading = true;
      _failed = false;
      _paused = false;
      // 进入和换台时不唤出控件，只在底部显示几秒频道信息条
      _controls = false;
      _surface = null;
      _automaticSwitch = automatic;
      if (!automatic) _bufferNote = note;
    });
    _menuRevision.value++;
    if (!automatic) _showInfo();
    _attemptedLines.add(_index);
    if (!automatic) _selectedLines[_station] = _index;
    if (!_panel && _layers == 0) _root.requestFocus();
    bool current() =>
        mounted && _foreground && !_allowExit && generation == _generation;
    final evidence = PlaybackProgressEvidence();
    var observing = false;
    void armTimeout() {
      _timeout?.cancel();
      _timeout = Timer(const Duration(seconds: 25), () {
        if (current()) _fail(TimeoutException('等待直播画面超时'));
      });
    }

    armTimeout();
    try {
      // Yield before creating an engine. Synchronous factory failures cannot
      // recursively exhaust a large list, and superseded attempts create none.
      await Future<void>.value();
      if (!current()) return;
      final engine = ref.read(videoEngineFactoryProvider)(
        hardwareDecode: ref.read(playerSettingsStorageProvider).hardwareDecode,
      );
      _engine = engine;
      _surface = engine.buildVideoView();
      _subscriptions.add(
        engine.errorStream.listen((error) {
          if (current()) {
            debugPrint('直播播放失败: $error');
            _fail(error);
          }
        }),
      );
      _subscriptions.add(
        engine.bufferingStream.listen((buffering) {
          // 暂停时画面本来就不走：不当成卡住，不去等超时换线路
          if (!current() || _failed || !buffering || _loading || _paused) {
            return;
          }
          observing = false;
          setState(() => _loading = true);
          armTimeout();
        }),
      );
      _subscriptions.add(
        engine.positionStream.listen((position) {
          if (!current() || _failed || !_loading) return;
          if (!observing) {
            evidence.arm(position);
            observing = true;
          }
          if (evidence.observe(position)) {
            _timeout?.cancel();
            setState(() => _loading = false);
            _selectedLines[_station] = _index;
            _failedStations.remove(_station);
            _playedStations.add(_station);
            _rememberPlayingChannel();
          }
        }),
      );
      setState(() {});
      await engine
          .open(_channel.url, headers: _channel.headers)
          .timeout(const Duration(seconds: 25));
    } catch (error) {
      if (current()) {
        debugPrint('打开直播失败: $error');
        _fail(error);
      }
    }
  }

  void _fail(Object error) {
    if (!mounted ||
        !_foreground ||
        _allowExit ||
        _playlist == null ||
        _failed) {
      return;
    }
    _timeout?.cancel();
    _hideTimer?.cancel();
    // Continue from the current line, wrapping once. A manual selection,
    // channel change or explicit retry begins a fresh attempt cycle.
    final lines = _lines;
    final current = lines.indexOf(_index);
    for (var offset = 1; offset < lines.length; offset++) {
      final next = lines[(current + offset) % lines.length];
      if (!_attemptedLines.contains(next)) {
        unawaited(_play(next, automatic: true));
        return;
      }
    }
    // No engine from an exhausted cycle can later publish a picture or launch
    // another attempt. Releasing it also stops a failed stream behind the UI.
    _generation++;
    unawaited(_releaseEngine());
    _infoTimer?.cancel();
    setState(() {
      _failed = true;
      _loading = false;
      _paused = false;
      _controls = false;
      _info = false;
      _surface = null;
      _failedStations.add(_station);
      _failureMessage =
          '${lines.length > 1 ? '已尝试全部 ${lines.length} 条线路。\n' : ''}'
          '${livePlaybackErrorMessage(error, _channel.url)}';
    });
    if (!_panel && _layers == 0) {
      liveAfterFrame((_) {
        if (mounted && _failed) _retry.requestFocus();
      });
    }
  }

  // ───────────────────────── 控件 / 信息条 ─────────────────────────

  void _showInfo() {
    _infoTimer?.cancel();
    if (_failed) return;
    setState(() => _info = true);
    _infoTimer = Timer(const Duration(milliseconds: 4500), () {
      if (mounted) setState(() => _info = false);
    });
  }

  /// 唤出控件条，5 秒没有操作后收起
  void _kickControls({FocusNode? focus}) {
    if (_failed) return;
    _infoTimer?.cancel();
    setState(() {
      _controls = true;
      _info = false;
    });
    if (focus != null) {
      liveAfterFrame((_) {
        if (mounted && _controls) focus.requestFocus();
      });
    }
    _scheduleHide();
  }

  /// 5 秒没有操作后收起控件；暂停时一直显示（原型 `kickUi`）
  void _scheduleHide() {
    _hideTimer?.cancel();
    if (_panel || _layers > 0 || _failed || _paused || !_controls) return;
    _hideTimer = Timer(const Duration(seconds: 5), () {
      if (!mounted || _panel || _layers > 0 || _failed || _paused) return;
      _hideControls();
    });
  }

  void _hideControls() {
    _hideTimer?.cancel();
    _infoTimer?.cancel();
    _root.requestFocus();
    setState(() {
      _controls = false;
      _info = false;
    });
  }

  void _showPanel() {
    _hideTimer?.cancel();
    _infoTimer?.cancel();
    setState(() {
      _panel = true;
      _controls = false;
      _info = false;
    });
    liveAfterFrame((_) {
      if (mounted && _panel) _panelKey.currentState?.focusList();
    });
  }

  void _closePanel({bool refocus = true}) {
    setState(() => _panel = false);
    if (!refocus) return;
    liveAfterFrame((_) {
      if (!mounted) return;
      (_failed ? _retry : _root).requestFocus();
    });
  }

  /// 线路抽屉。从播放设置进入时叠在它上面：返回键回到播放设置，选中一条
  /// 线路一次关掉整组。
  Future<void> _chooseLine({bool fromMenu = false}) async {
    final lines = [..._lines];
    final choices = [for (final i in lines) _catalog.channels[i]];
    final index = await _layer(
      () => showLiveChoice(
        context,
        title: '线路',
        note: _channel.name,
        labels: [for (var i = 0; i < lines.length; i++) '线路 ${i + 1}'],
        subtitles: [
          for (final choice in choices) Uri.tryParse(choice.url)?.host,
        ],
        selected: lines.indexOf(_index),
        tip: '当前线路连不上时会自动换到下一条',
      ),
      back: () => _failed ? _errorLine : _lineButton,
    );
    if (!mounted || index == null || _allowExit || _playlist == null) return;
    if (fromMenu) closeSbLayers(context);
    final line = _catalog.matchLine(choices[index]);
    if (line != null && _catalog.stationForLine(line) == _station) _play(line);
  }

  void _settings() => _exit(settings: true);

  /// 打开盖在播放器上的浮层。全部关上后焦点回到合适的位置：打开期间可能
  /// 自动换了线路、失败了或收起了控件，原来的焦点不一定还在。[back] 是
  /// 关上后优先回到的按钮（在当前显示的那一行里才用）。
  Future<T?> _layer<T>(
    Future<T?> Function() open, {
    FocusNode Function()? back,
  }) async {
    _hideTimer?.cancel();
    _layers++;
    try {
      return await open();
    } finally {
      _layers--;
      if (mounted && _layers == 0) _refocusAfterLayer(back?.call());
    }
  }

  List<FocusNode> get _dockRow => [
    _playButton,
    _channelButton,
    if (_lines.length > 1) _lineButton,
    _settingsButton,
  ];

  List<FocusNode> get _failureRow => [
    _retry,
    _errorNext,
    _errorChannels,
    if (_lines.length > 1) _errorLine,
    _switchSubscription,
  ];

  void _refocusAfterLayer(FocusNode? back) {
    liveAfterFrame((_) {
      if (!mounted || _layers > 0 || _allowExit || _playlist == null) return;
      FocusNode pick(List<FocusNode> row, FocusNode fallback) =>
          back != null && row.contains(back) ? back : fallback;
      if (_panel) {
        final rail = _panelKey.currentState;
        if (rail != null && !rail.hasFocus) rail.focusList();
      } else if (_failed) {
        if (!_failureRow.any((n) => n.hasPrimaryFocus)) {
          pick(_failureRow, _retry).requestFocus();
        }
      } else if (_controls) {
        if (!_dockRow.any((n) => n.hasPrimaryFocus)) {
          pick(_dockRow, _channelButton).requestFocus();
        }
        _scheduleHide();
      } else if (!_root.hasPrimaryFocus) {
        _root.requestFocus();
      }
    });
  }

  /// 播放设置（菜单键，原型 `player.act.menu` 的直播版）：频道、线路（多条
  /// 时）、直播设置。和点播一样，抽屉下面露出控件条。
  Future<void> _openMenu() async {
    if (_allowExit || _layers > 0) return;
    _numbers.cancel();
    _infoTimer?.cancel();
    if (!_panel && !_failed && !_controls) {
      setState(() {
        _controls = true;
        _info = false;
      });
    }
    await _layer(
      () => showSbDrawer<void>(
        context,
        builder: (ctx) => ValueListenableBuilder<int>(
          valueListenable: _menuRevision,
          builder: (ctx, _, _) => mounted ? _menu(ctx) : const SizedBox(),
        ),
      ),
    );
  }

  Widget _menu(BuildContext ctx) {
    Widget row(
      String id,
      IconData icon,
      String title,
      String value,
      VoidCallback onPressed, {
      String? subtitle,
    }) => SbOptionRow(
      key: ValueKey('live-menu-$id'),
      debugLabel: 'livePlayer:menu:$id',
      autofocus: id == 'channels',
      icon: icon,
      title: title,
      subtitle: subtitle,
      showCheck: false,
      trailing: _MenuValue(value),
      onPressed: onPressed,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbDrawerHeader(title: '播放设置'),
        SbOptionList(
          scroll: true,
          children: [
            row(
              'channels',
              Icons.live_tv_rounded,
              '频道',
              '$_number  ${_channel.name}',
              () {
                closeSbLayers(ctx);
                _showPanel();
              },
            ),
            if (_lines.length > 1)
              row(
                'line',
                Icons.alt_route_rounded,
                '线路',
                '线路 ${_lines.indexOf(_index) + 1}/${_lines.length}',
                () => _chooseLine(fromMenu: true),
              ),
            row(
              'settings',
              Icons.tune_rounded,
              '直播设置',
              _subscription.name,
              subtitle: '添加、切换或刷新直播订阅',
              () {
                closeSbLayers(ctx);
                _settings();
              },
            ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 18, 8, 0),
          child: Text('遥控器上的菜单键随时可以打开这里', style: SbText.sub),
        ),
      ],
    );
  }

  /// 暂停 / 继续（播放键、空格、控件条左侧的圆钮）。暂停太久，直播片段
  /// 已经滚出直播窗口：继续时重新连接，回到直播进度。
  /// 电视上收到投屏：断开直播、放掉播放器（解码器让给投屏播放页）。正在连接
  /// 的也停下。停在「暂停」，按 OK 重新连这个台。
  void _yieldToCast() {
    if (_failed || _playlist == null) return;
    _generation++;
    _timeout?.cancel();
    unawaited(_releaseEngine());
    setState(() {
      _loading = false;
      _paused = true;
      _pausedAt = ref.read(liveClockProvider)();
      _surface = null;
    });
  }

  void _togglePause() {
    final engine = _engine;
    if (_failed || _loading) return;
    if (engine == null) {
      // 投屏时放掉了播放器：重新连
      if (_paused) unawaited(_play(_index));
      return;
    }
    final now = ref.read(liveClockProvider)();
    if (_paused) {
      final since = _pausedAt;
      if (since != null && now.difference(since) > _resumeLimit) {
        _play(_index);
        return;
      }
      unawaited(engine.play().catchError((Object _) {}));
    } else {
      _pausedAt = now;
      unawaited(engine.pause().catchError((Object _) {}));
    }
    setState(() {
      _paused = !_paused;
      _flashSerial++;
    });
    // 暂停时控件一直显示；频道列表开着时不唤出（两者不同时出现）
    if (!_panel) _kickControls();
  }

  /// 暂停超过这么久，继续时重新连接直播
  static const _resumeLimit = Duration(seconds: 30);

  void _exit({bool settings = false}) {
    if (_allowExit) return;
    _numbers.cancel();
    _generation++;
    _timeout?.cancel();
    unawaited(_releaseEngine());
    final result = LivePlayerResult(
      subscriptionIdentity: widget.subscription.identity,
      channel: _catalog.channels.isEmpty ? widget.channel : _channel,
      settings: settings,
      failed: _failedStations.map(_catalog.channelForStation).toSet(),
      played: _playedStations.map(_catalog.channelForStation).toSet(),
    );
    setState(() {
      _allowExit = true;
      _surface = null;
    });
    liveAfterFrame((_) {
      if (!mounted) return;
      if (_layers > 0) closeSbLayers(context);
      if (ModalRoute.of(context)?.isCurrent ?? false) {
        Navigator.of(context).pop(result);
      }
    });
  }

  /// 返回键：关闭频道列表 → 取消台号输入 → 收起控件 → 回到频道页。
  /// 信息条不拦截：控件隐藏时直接退出（原型 `player.onBack`）。
  void _back() {
    if (_panel) {
      _closePanel();
      return;
    }
    if (_numbers.active) {
      _numbers.cancel();
      return;
    }
    if (!_failed && _controls) {
      _hideControls();
      return;
    }
    _exit();
  }

  /// 电脑键盘上的 M / P 当菜单键 / 播放键（和根部一样，按着修饰键时不算）
  static bool _desk(LogicalKeyboardKey key, LogicalKeyboardKey letter) {
    if (key != letter) return false;
    final kb = HardwareKeyboard.instance;
    return !kb.isMetaPressed && !kb.isControlPressed && !kb.isAltPressed;
  }

  static bool _isMenuKey(LogicalKeyboardKey key) =>
      SbKeys.isMenu(key) || _desk(key, LogicalKeyboardKey.keyM);

  /// 播放键；播放器里空格也是播放 / 暂停
  static bool _isPlayKey(LogicalKeyboardKey key) =>
      SbKeys.isPlayPause(key) ||
      key == LogicalKeyboardKey.space ||
      _desk(key, LogicalKeyboardKey.keyP);

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (_allowExit || _playlist == null) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    if (isLiveBackKey(key)) {
      if (down) _back();
      return KeyEventResult.handled;
    }
    if (_layers > 0) return KeyEventResult.ignored;
    // 菜单键：播放设置；播放键：暂停 / 继续。焦点上自己有菜单 / 播放动作的
    // （频道列表里的台：播放键换到这个台）先给它；遥控器键它已经处理过了，
    // 这里补上电脑键盘的 M / P
    if (_isMenuKey(key)) {
      if (down && !SbFocusRegistry.dispatch((t) => t.menu())) {
        unawaited(_openMenu());
      }
      return KeyEventResult.handled;
    }
    if (_isPlayKey(key)) {
      if (down && !SbFocusRegistry.dispatch((t) => t.play())) _togglePause();
      return KeyEventResult.handled;
    }
    final digit = SbKeys.digit(key);
    if (digit != null) {
      if (down) _numbers.type(digit);
      return KeyEventResult.handled;
    }
    if (SbKeys.isOk(key) && _numbers.active) {
      if (down) _numbers.commit();
      return KeyEventResult.handled;
    }
    final up =
        SbKeys.isChannelUp(key) ||
        (!_panel && key == LogicalKeyboardKey.arrowUp);
    final dn =
        SbKeys.isChannelDown(key) ||
        (!_panel && key == LogicalKeyboardKey.arrowDown);
    if (up || dn) {
      // 方向由「设置 › 播放 › 上键换台」决定：默认上键 / 频道 + 换到台号更小的
      // 上一个台；下键和频道 − 键总是反方向
      if (event is! KeyUpEvent) {
        final flip = ref.read(playerSettingsStorageProvider).liveUpNext
            ? -1
            : 1;
        _switchChannel((up ? -1 : 1) * flip);
      }
      return KeyEventResult.handled;
    }
    if (_panel) return KeyEventResult.ignored;
    final horizontal =
        key == LogicalKeyboardKey.arrowLeft ||
        key == LogicalKeyboardKey.arrowRight;
    if (_failed) {
      if (horizontal) {
        if (down) {
          _step(_failureRow, key == LogicalKeyboardKey.arrowRight ? 1 : -1);
        }
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (_root.hasPrimaryFocus) {
      // 控件隐藏：OK 和左键打开频道列表，右键唤出控件条
      if (SbKeys.isOk(key) || key == LogicalKeyboardKey.arrowLeft) {
        if (down) _showPanel();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.arrowRight) {
        if (down) _kickControls(focus: _channelButton);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (horizontal) {
      // 控件条只有一行：播放 / 暂停 ｜ 频道、线路、直播设置
      if (down) {
        _step(_dockRow, key == LogicalKeyboardKey.arrowRight ? 1 : -1);
        _scheduleHide();
      }
      return KeyEventResult.handled;
    }
    if (down) _scheduleHide();
    return KeyEventResult.ignored;
  }

  void _step(List<FocusNode> row, int direction) {
    final index = row.indexWhere((n) => n.hasPrimaryFocus);
    if (index < 0) {
      row.first.requestFocus();
      return;
    }
    final next = index + direction;
    if (next < 0 || next >= row.length) {
      SbFocusRegistry.nudgePrimary(
        direction > 0 ? TraversalDirection.right : TraversalDirection.left,
      );
      return;
    }
    row[next].requestFocus();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (!_foreground) {
        _foreground = true;
        _play(_index);
      }
    } else if (state == AppLifecycleState.paused) {
      _foreground = false;
      _generation++;
      _timeout?.cancel();
      _hideTimer?.cancel();
      unawaited(_engine?.pause().catchError((Object _) {}));
    }
  }

  @override
  void dispose() {
    _generation++;
    WidgetsBinding.instance.removeObserver(this);
    _timeout?.cancel();
    _hideTimer?.cancel();
    _infoTimer?.cancel();
    _clockTimer?.cancel();
    _numbers.dispose();
    unawaited(_releaseEngine());
    unawaited(WakelockPlus.disable());
    unawaited(PlatformService.setKeepScreenOn(false));
    if (PlatformService.isTv) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    final navShown = _navShown;
    liveAfterFrame((_) => SbToast.navShown.value = navShown);
    for (final node in [
      _root,
      _retry,
      _errorNext,
      _errorChannels,
      _errorLine,
      _switchSubscription,
      _playButton,
      _channelButton,
      _lineButton,
      _settingsButton,
    ]) {
      node.dispose();
    }
    _menuRevision.dispose();
    super.dispose();
  }

  // ───────────────────────── 界面 ─────────────────────────

  @override
  Widget build(BuildContext context) {
    if (_playlist == null) {
      return PopScope(
        canPop: _allowExit,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exit();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: SbStateView(
            icon: Icons.live_tv_rounded,
            title: '正在准备直播',
            actions: [SbStateAction(label: '返回频道列表', onPressed: _exit)],
          ),
        ),
      );
    }
    final design = context.design;
    final compact = design.compact;
    final size = design.size;
    final side = compact ? 40.0 : SbSize.safeX;
    final multiLine = _lines.length > 1;
    final lineLabel = '线路 ${_lines.indexOf(_index) + 1}/${_lines.length}';
    final epg = ref.watch(liveEpgProvider);
    final now = ref.read(liveClockProvider)();
    final guide = liveGuideFor(epg, _catalog, _station, now);
    final dockSide = compact
        ? side
        : ((size.width - 1600) / 2).clamp(side, double.infinity).toDouble();
    // 播放器里空格是播放 / 暂停，不当 OK
    return SbSpacePlays(
      child: PopScope(
        canPop: _allowExit,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Focus(
            focusNode: _root,
            autofocus: true,
            onKeyEvent: _key,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () {
                if (_panel) {
                  _closePanel();
                } else if (_controls) {
                  _hideControls();
                } else {
                  _kickControls();
                }
              },
              child: Stack(
                fit: StackFit.expand,
                children: [
                  ?_surface,
                  // 暂停时画面压暗（`.player.paused .pl-video`）
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _paused ? 1 : 0,
                      duration: const Duration(milliseconds: 300),
                      child: const ColoredBox(color: Color(0x4D000000)),
                    ),
                  ),
                  // 控件显示时上下压暗（`.pl-shade`）
                  IgnorePointer(
                    child: AnimatedOpacity(
                      opacity: _controls ? 1 : 0,
                      duration: const Duration(milliseconds: 400),
                      child: const _Shade(),
                    ),
                  ),
                  Positioned(
                    left: side,
                    right: side,
                    top: compact ? 40 : 60,
                    child: LiveFade(
                      visible: _controls,
                      offset: const Offset(0, -24),
                      child: _TopBar(
                        number: _number,
                        name: _channel.name,
                        group: guide?.now.title ?? _channel.group,
                        clock: _clock,
                        compact: compact,
                        onBack: _exit,
                      ),
                    ),
                  ),
                  Positioned(
                    left: side,
                    bottom: compact ? 40 : 60,
                    width: (size.width - side * 2).clamp(0, 1240).toDouble(),
                    child: LiveFade(
                      visible: _info && !_controls && !_failed && !_panel,
                      offset: const Offset(0, 30),
                      child: _InfoStrip(
                        number: _number,
                        name: _channel.name,
                        group: _channel.group,
                        guide: guide,
                        now: now,
                        detail: [
                          if (multiLine) lineLabel,
                          _subscription.name,
                        ].join(' · '),
                        compact: compact,
                        // 触屏手机没有遥控器按键
                        hints: !compact && !design.mobile,
                      ),
                    ),
                  ),
                  Positioned(
                    left: dockSide,
                    right: dockSide,
                    bottom: compact ? 40 : 60,
                    child: LiveFade(
                      visible: _controls && !_failed && !_panel,
                      offset: const Offset(0, 24),
                      child: _Dock(
                        compact: compact,
                        timeline: _LiveTimeline(
                          programme: guide?.now,
                          now: now,
                          compact: compact,
                        ),
                        leading: SbRoundButton(
                          icon: _paused
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                          size: 64,
                          tooltip: _paused ? '继续播放' : '暂停',
                          over: GlassOver.video,
                          focusNode: _playButton,
                          onPressed: _togglePause,
                        ),
                        children: [
                          SbButton(
                            label: '频道',
                            icon: Icons.live_tv_rounded,
                            height: 64,
                            over: GlassOver.video,
                            focusNode: _channelButton,
                            onPressed: _showPanel,
                          ),
                          if (multiLine)
                            SbButton(
                              label: lineLabel,
                              icon: Icons.alt_route_rounded,
                              height: 64,
                              over: GlassOver.video,
                              focusNode: _lineButton,
                              onPressed: () => unawaited(_chooseLine()),
                            ),
                          SbButton(
                            label: '直播设置',
                            icon: Icons.tune_rounded,
                            height: 64,
                            over: GlassOver.video,
                            focusNode: _settingsButton,
                            onPressed: _settings,
                          ),
                        ],
                      ),
                    ),
                  ),
                  // 暂停 / 继续时中央闪一下图标（`.pl-center`）
                  Center(
                    child: _LiveFlash(serial: _flashSerial, playing: !_paused),
                  ),
                  // 缓冲胶囊
                  Center(
                    child: LiveFade(
                      visible: _loading && !_failed,
                      duration: const Duration(milliseconds: 220),
                      child: Glass(
                        radius: 44,
                        over: GlassOver.video,
                        padding: const EdgeInsets.fromLTRB(28, 0, 40, 0),
                        // 高度给 Row：玻璃里的内容默认靠上
                        child: SizedBox(
                          height: 88,
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const LiveSpinner(),
                              const SizedBox(width: 20),
                              Flexible(
                                child: Text(
                                  _automaticSwitch ? '正在尝试备用线路…' : _bufferNote,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SbText.label.copyWith(fontSize: 26),
                                ),
                              ),
                              if (multiLine) ...[
                                const SizedBox(width: 16),
                                Text(
                                  lineLabel,
                                  style: SbText.sub.copyWith(
                                    color: SbColors.text2,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  // 失败面板
                  Center(
                    child: LiveFade(
                      visible: _failed,
                      offset: const Offset(0, 30),
                      duration: const Duration(milliseconds: 360),
                      child: ExcludeFocus(
                        excluding: _panel,
                        child: _FailurePanel(
                          width: (size.width - 64).clamp(0, 1040).toDouble(),
                          maxHeight: size.height - 48,
                          title: '${_channel.name} · ${_subscription.name}',
                          message: _failureMessage,
                          // 按钮嵌在面板的玻璃里：不再铺深色底
                          children: [
                            SbButton(
                              label: '重试',
                              icon: Icons.refresh_rounded,
                              primary: true,
                              over: GlassOver.glass,
                              focusNode: _retry,
                              onPressed: () => _play(_index),
                            ),
                            SbButton(
                              label: '下一频道',
                              icon: Icons.skip_next_rounded,
                              over: GlassOver.glass,
                              focusNode: _errorNext,
                              onPressed: () => _switchChannel(1),
                            ),
                            SbButton(
                              label: '频道列表',
                              icon: Icons.live_tv_rounded,
                              over: GlassOver.glass,
                              focusNode: _errorChannels,
                              onPressed: _showPanel,
                            ),
                            if (multiLine)
                              SbButton(
                                label: '更换线路',
                                icon: Icons.alt_route_rounded,
                                over: GlassOver.glass,
                                focusNode: _errorLine,
                                onPressed: () => unawaited(_chooseLine()),
                              ),
                            SbButton(
                              label: '更换订阅',
                              icon: Icons.video_library_outlined,
                              over: GlassOver.glass,
                              focusNode: _switchSubscription,
                              onPressed: _settings,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  // 频道列表（和直播页左侧的频道栏同一个组件）
                  Positioned(
                    left: compact ? 24 : SbSize.safeX,
                    top: compact ? 24 : 60,
                    bottom: compact ? 24 : 60,
                    width: compact ? size.width - 48 : 590,
                    child: LiveFade(
                      visible: _panel,
                      offset: const Offset(-60, 0),
                      duration: const Duration(milliseconds: 300),
                      child: LiveChannelRail(
                        key: _panelKey,
                        catalog: _catalog,
                        current: _station,
                        failed: _failedStations,
                        labelPrefix: 'livePlayer',
                        initialGroup: _channel.group,
                        over: GlassOver.video,
                        padding: const EdgeInsets.fromLTRB(22, 30, 22, 0),
                        header: _PanelHeader(catalog: _catalog),
                        onActivate: (station) {
                          _closePanel();
                          _playStation(station);
                        },
                        // 播放键在台上：换到这个台（直播页上是全屏观看）
                        onPlay: (station) {
                          _closePanel();
                          _playStation(station);
                        },
                        onRight: _closePanel,
                        programmeOf: epg == null
                            ? null
                            : (s) {
                                final g = liveGuideFor(epg, _catalog, s, now);
                                return g == null
                                    ? null
                                    : (
                                        title: g.now.title,
                                        progress: g.now.progressAt(now),
                                      );
                              },
                        keyHook: _numberHook,
                      ),
                    ),
                  ),
                  Positioned(
                    right: side,
                    top: compact ? 40 : 150,
                    child: LiveNumberBadge(
                      input: _numbers,
                      over: GlassOver.video,
                      nameOf: (n) => n >= 1 && n <= _catalog.stations.length
                          ? _catalog
                                .channels[_catalog.stations[n - 1].lines.first]
                                .name
                          : null,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 正在输入台号时，频道列表里的 OK 立即换台
  KeyEventResult _numberHook(FocusNode node, KeyEvent event) {
    if (!SbKeys.isOk(event.logicalKey) || !_numbers.active) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) _numbers.commit();
    return KeyEventResult.handled;
  }
}

class _Shade extends StatelessWidget {
  const _Shade();

  @override
  Widget build(BuildContext context) => const Stack(
    fit: StackFit.expand,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Color(0xA8000000), Color(0x00000000)],
            stops: [0, .4],
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x73000000), Color(0x00000000)],
            stops: [0, .22],
          ),
        ),
      ),
    ],
  );
}

/// 顶部（`.pl-top`）：返回（只给鼠标和触屏）、直播标识、台号台名、副标题
/// （正在播出的节目，没有节目单时是分组）、时钟
class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.number,
    required this.name,
    required this.group,
    required this.clock,
    required this.compact,
    required this.onBack,
  });

  final String number;
  final String name;

  /// 副标题：正在播出的节目或分组
  final String group;
  final String clock;
  final bool compact;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) => Row(
    children: [
      // 遥控器直接按返回键，不会因为多按一次上键误入角落
      ExcludeFocus(
        child: SbRoundButton(
          icon: Icons.chevron_left_rounded,
          size: 56,
          tooltip: '返回',
          over: GlassOver.video,
          onPressed: onBack,
        ),
      ),
      const SizedBox(width: 20),
      const LiveTag(label: '直播', pulse: true, over: GlassOver.video),
      const SizedBox(width: 20),
      Expanded(
        child: Row(
          children: [
            Flexible(
              child: Text(
                '$number  $name',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.h3.copyWith(
                  shadows: const [
                    Shadow(color: Color(0x80000000), blurRadius: 20),
                  ],
                ),
              ),
            ),
            if (!compact) ...[
              const SizedBox(width: 20),
              Flexible(
                child: Text(
                  group,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.sub.copyWith(color: SbColors.text2),
                ),
              ),
            ],
          ],
        ),
      ),
      const SizedBox(width: 20),
      Text(
        clock,
        style: SbText.label.copyWith(fontSize: 26, color: SbColors.text2),
      ),
    ],
  );
}

/// 频道信息条（`.pl-info`）：进入和换台时出现几秒，不可聚焦。按键提示只在
/// 这里出现，因为这时这些键一定生效。有节目单时显示当前和下一个节目
/// （开始时间、节目名、进度），没有时显示线路和订阅。
class _InfoStrip extends StatelessWidget {
  const _InfoStrip({
    required this.number,
    required this.name,
    required this.group,
    required this.detail,
    required this.compact,
    required this.hints,
    required this.now,
    this.guide,
  });

  final String number;
  final String name;
  final String group;
  final String detail;
  final bool compact;
  final DateTime now;
  final EpgNowNext? guide;

  /// 右侧的按键提示
  final bool hints;

  @override
  Widget build(BuildContext context) {
    final keys = SbText.sub.copyWith(color: SbColors.text2);
    final kbd = keys.copyWith(
      fontWeight: FontWeight.w700,
      color: SbColors.text,
    );
    return Glass(
      dark: true,
      radius: 46,
      over: GlassOver.video,
      padding: const EdgeInsets.fromLTRB(26, 0, 40, 0),
      // 高度给 Row：玻璃里的内容默认靠上
      child: SizedBox(
        height: 172,
        child: Row(
          children: [
            SizedBox(
              width: compact ? 104 : 132,
              child: FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  number,
                  style: TextStyle(
                    fontSize: compact ? 60 : 76,
                    fontWeight: FontWeight.w800,
                    letterSpacing: -1.5,
                    color: SbColors.text,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 30),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const SbDot(tone: SbDotTone.live, pulse: true),
                      const SizedBox(width: 14),
                      Flexible(
                        child: Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: SbText.h3.copyWith(fontSize: 32),
                        ),
                      ),
                      const SizedBox(width: 14),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0x1FFFFFFF),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          group,
                          maxLines: 1,
                          style: SbText.sub.copyWith(
                            fontWeight: FontWeight.w600,
                            color: SbColors.text2,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (guide case final guide?) ...[
                    _ProgrammeLine(
                      programme: guide.now,
                      progress: guide.now.progressAt(now),
                    ),
                    if (guide.next.isNotEmpty) ...[
                      const SizedBox(height: 10),
                      _ProgrammeLine(programme: guide.next.first),
                    ],
                  ] else
                    Text(
                      detail,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.label.copyWith(
                        fontWeight: FontWeight.w500,
                        color: SbColors.text2,
                      ),
                    ),
                ],
              ),
            ),
            if (hints) ...[
              const SizedBox(width: 30),
              Container(
                padding: const EdgeInsets.only(left: 30),
                decoration: const BoxDecoration(
                  border: Border(left: BorderSide(color: Color(0x24FFFFFF))),
                ),
                // 系统字体放大时整体缩小，不撑破 172 高的信息条
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  alignment: Alignment.centerLeft,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      for (final (k, t) in const [
                        ('↑↓', '换台'),
                        ('0–9', '台号'),
                        ('← / OK', '频道列表'),
                        ('→', '控制栏'),
                      ])
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 4),
                          child: Text.rich(
                            TextSpan(
                              children: [
                                TextSpan(text: '$k  ', style: kbd),
                                TextSpan(text: t),
                              ],
                            ),
                            style: keys,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// 信息条里的一个节目（`.pl-info .prog`）：开始时间、节目名；正在播出的带
/// 进度条，下一个节目颜色淡一些
class _ProgrammeLine extends StatelessWidget {
  const _ProgrammeLine({required this.programme, this.progress});

  final EpgProgramme programme;

  /// 正在播出的进度（下一个节目为 null）
  final double? progress;

  @override
  Widget build(BuildContext context) {
    final airing = progress != null;
    final style = SbText.label.copyWith(
      fontWeight: airing ? FontWeight.w600 : FontWeight.w500,
      color: airing ? SbColors.text : SbColors.text2,
    );
    return Row(
      children: [
        SizedBox(
          width: 72,
          child: Text(
            liveClockText(programme.start),
            maxLines: 1,
            style: style.copyWith(color: SbColors.text2),
          ),
        ),
        const SizedBox(width: 16),
        Flexible(
          child: Text(
            programme.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        if (progress case final value?) ...[
          const SizedBox(width: 16),
          SizedBox(
            width: 160,
            child: SbProgressBar(
              value: value,
              height: 5,
              track: const Color(0x33FFFFFF),
            ),
          ),
        ],
      ],
    );
  }
}

/// 控件条（`.pl-dock`）：上面是只读的时间轴，下面只有一行按钮——左边
/// 播放 / 暂停圆钮，右边一组（频道、线路、直播设置），左右在按钮间移动
class _Dock extends StatelessWidget {
  const _Dock({
    required this.compact,
    required this.timeline,
    required this.leading,
    required this.children,
  });
  final bool compact;
  final Widget timeline;
  final Widget leading;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    final row = compact
        ? Wrap(
            spacing: 14,
            runSpacing: 14,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [leading, ...children],
          )
        : Row(
            children: [
              leading,
              const Spacer(),
              for (var i = 0; i < children.length; i++) ...[
                if (i > 0) const SizedBox(width: 14),
                children[i],
              ],
            ],
          );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        timeline,
        SizedBox(height: compact ? 14 : 22),
        row,
      ],
    );
  }
}

/// 直播的时间轴（`.tl`，不可聚焦）：左边「直播中」；有节目单时显示正在
/// 播出的节目的开始 / 结束时间和进度，没有节目单时轨道铺满（在直播进度上）
class _LiveTimeline extends StatelessWidget {
  const _LiveTimeline({
    required this.now,
    required this.compact,
    this.programme,
  });

  final DateTime now;
  final bool compact;

  /// 正在播出的节目（没有节目单时为 null）
  final EpgProgramme? programme;

  @override
  Widget build(BuildContext context) {
    final p = programme;
    final style = SbText.label.copyWith(
      fontSize: compact ? 20 : null,
      color: SbColors.text2,
      fontFeatures: const [FontFeature.tabularFigures()],
    );
    return Glass(
      key: const ValueKey('live-timeline'),
      height: 64,
      radius: 32,
      over: GlassOver.video,
      padding: EdgeInsets.symmetric(horizontal: compact ? 24 : 34),
      child: Center(
        child: Row(
          children: [
            ConstrainedBox(
              constraints: BoxConstraints(minWidth: compact ? 76 : 108),
              child: Text('直播中', maxLines: 1, style: style),
            ),
            SizedBox(width: compact ? 14 : 26),
            if (p != null) ...[
              Text(liveClockText(p.start), maxLines: 1, style: style),
              const SizedBox(width: 18),
            ],
            Expanded(
              child: SbProgressBar(
                value: p?.progressAt(now) ?? 1,
                height: 8,
                track: const Color(0x2EFFFFFF),
              ),
            ),
            if (p != null) ...[
              const SizedBox(width: 18),
              Text(liveClockText(p.stop), maxLines: 1, style: style),
            ],
          ],
        ),
      ),
    );
  }
}

/// 暂停 / 继续时屏幕中央闪一下的图标（`.pl-center`）：弹出 → 停一下 →
/// 放大淡出
class _LiveFlash extends StatefulWidget {
  const _LiveFlash({required this.serial, required this.playing});

  /// 每次切换加一，触发一次动画
  final int serial;
  final bool playing;

  @override
  State<_LiveFlash> createState() => _LiveFlashState();
}

class _LiveFlashState extends State<_LiveFlash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
    value: 1,
  );

  @override
  void didUpdateWidget(covariant _LiveFlash old) {
    super.didUpdateWidget(old);
    if (old.serial != widget.serial) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = context.sbReduceMotion;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final ms = _c.value * 1000;
          if (ms >= 1000) return const SizedBox.shrink();
          final inT = SbMotion.backOut.transform((ms / 450).clamp(0.0, 1.0));
          final outT = Curves.easeIn.transform(
            ((ms - 550) / 450).clamp(0.0, 1.0),
          );
          final opacity = ms < 450 ? ms / 450 : 1 - outT;
          final scale = reduce
              ? 1.0
              : ms < 550
              ? .5 + .5 * inT
              : 1 + .25 * outT;
          return Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.scale(scale: scale, child: child),
          );
        },
        child: Glass(
          width: 150,
          height: 150,
          radius: 75,
          over: GlassOver.video,
          child: Center(
            child: Icon(
              widget.playing ? Icons.play_arrow_rounded : Icons.pause_rounded,
              size: 72,
              color: SbColors.text,
            ),
          ),
        ),
      ),
    );
  }
}

/// 播放设置里一行右侧的当前值：太长时省略，不挤掉标题
class _MenuValue extends StatelessWidget {
  const _MenuValue(this.value);
  final String value;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 300),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis),
        ),
        const SizedBox(width: 8),
        const Icon(Icons.chevron_right_rounded, size: 30),
      ],
    ),
  );
}

/// 失败面板（`.pl-panel`）
class _FailurePanel extends StatelessWidget {
  const _FailurePanel({
    required this.width,
    required this.maxHeight,
    required this.title,
    required this.message,
    required this.children,
  });

  final double width;
  final double maxHeight;
  final String title;
  final String message;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: maxHeight),
    child: Glass(
      width: width,
      dark: true,
      radius: 52,
      over: GlassOver.video,
      child: SingleChildScrollView(
        clipBehavior: Clip.none,
        padding: const EdgeInsets.fromLTRB(48, 52, 48, 48),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: const BoxDecoration(
                shape: BoxShape.circle,
                color: Color(0x2EFF453A),
              ),
              child: const Icon(
                Icons.wifi_off_rounded,
                size: 42,
                color: SbColors.bad,
              ),
            ),
            const SizedBox(height: 22),
            Text('该频道暂时无法播放', textAlign: TextAlign.center, style: SbText.h1),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: SbText.label.copyWith(fontSize: 25),
            ),
            const SizedBox(height: 8),
            Text(
              message,
              textAlign: TextAlign.center,
              style: SbText.body.copyWith(fontSize: 25, height: 1.55),
            ),
            const SizedBox(height: 40),
            Wrap(
              spacing: 18,
              runSpacing: 18,
              alignment: WrapAlignment.center,
              children: children,
            ),
          ],
        ),
      ),
    ),
  );
}

/// 播放器里频道面板的标题：「频道  共 30 个」
class _PanelHeader extends StatelessWidget {
  const _PanelHeader({required this.catalog});
  final LiveCatalog catalog;

  @override
  Widget build(BuildContext context) => Text.rich(
    TextSpan(
      text: '频道',
      children: [
        TextSpan(
          text: '  共 ${catalog.stations.length} 个',
          style: SbText.sub.copyWith(fontWeight: FontWeight.w500),
        ),
      ],
    ),
    style: SbText.h2.copyWith(fontSize: 32),
  );
}
