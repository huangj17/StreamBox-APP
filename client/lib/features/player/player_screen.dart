import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'package:window_manager/window_manager.dart';
import '../../core/network/url_policy.dart';
import '../../core/platform/network_speed_monitor.dart';
import '../../core/platform/platform_service.dart';
import '../../data/danmaku/danmaku_api.dart';
import '../../data/local/danmaku_settings.dart';
import '../../data/local/history_storage.dart';
import '../../data/local/player_settings_storage.dart';
import '../../data/models/episode.dart';
import '../../data/models/playback_resume.dart';
import '../../data/models/site.dart';
import '../../data/models/watch_history.dart';
import '../../ui/appearance.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../../widgets/resolvable_cover.dart';
import '../../widgets/tv_focus.dart';
import '../detail/providers/aggregate_detail_provider.dart';
import '../detail/providers/cross_site_provider.dart';
import '../detail/widgets/detail_widgets.dart';
import '../detail/widgets/source_sheet.dart';
import '../home/providers/categories_provider.dart';
import '../source/providers/source_playback_provider.dart';
import 'danmaku/danmaku_controller.dart';
import 'danmaku/danmaku_layer.dart';
import 'danmaku/danmaku_panel.dart';
import 'engine/video_engine.dart';
import 'engine/video_engine_factory.dart';
import '../cast/cast_control_screen.dart';
import 'player_buffering.dart';
import 'player_cast_queue.dart';
import 'playback_takeover.dart';
import 'player_seek_bar.dart';
import 'playback_error.dart';
part 'player_widgets.dart';
part 'player_controls.dart';
part 'player_panels.dart';

@immutable
class _LoadingUiState {
  final bool buffering;

  /// 起播 / 换线 / 恢复后播放时钟还没开始推进
  final bool recovering;

  /// 本次打开已经确认出过画面；之前的等待（含续播 seek）都算「正在连接」
  final bool started;
  final int waitingSeconds;
  final int? appRxBytesPerSecond;

  /// 本次缓冲的原因（「正在切换到 线路 2」「正在跳过片头」），没有时按状态显示
  final String? note;

  const _LoadingUiState({
    this.buffering = true,
    this.recovering = true,
    this.started = false,
    this.waitingSeconds = 0,
    this.appRxBytesPerSecond,
    this.note,
  });

  bool get visible => buffering || recovering;

  @override
  bool operator ==(Object other) =>
      other is _LoadingUiState &&
      other.buffering == buffering &&
      other.recovering == recovering &&
      other.started == started &&
      other.waitingSeconds == waitingSeconds &&
      other.appRxBytesPerSecond == appRxBytesPerSecond &&
      other.note == note;

  @override
  int get hashCode => Object.hash(
    buffering,
    recovering,
    started,
    waitingSeconds,
    appRxBytesPerSecond,
    note,
  );
}

/// 片头提示只在前 85 秒出现，跳过后落在 90 秒
const _introEnd = Duration(seconds: 85);
const _introSkipTo = Duration(seconds: 90);

/// 片尾最后 15 秒显示下一集倒计时
const _outroCountdown = Duration(seconds: 15);

/// 控件闲置多久自动隐藏
const _autoHideDelay = Duration(seconds: 5);

/// 抽屉里选中一项后先打勾，过这么久再关上（原型 `pickRoute` 的 160ms）
const _pickCloseDelay = Duration(milliseconds: 160);

/// 失败面板的「换个片源」：本站没有别的线路时去别的站点找同一集
enum _OtherSite { idle, searching, found, none }

/// 全屏播放页（点播）。
///
/// 遥控器（设计稿 design/streambox-v3 README「点播播放器」）：
/// - 控件隐藏时：OK / 上下只唤出控件（焦点回到时间轴），左右是预览式快进。
/// - 时间轴上：左右预览（10 → 30 → 60 秒逐级加速），松手 0.65 秒后或按 OK
///   才真正跳转；上下离开时间轴取消预览；OK 播放 / 暂停。
/// - 「跳过片头」「下一集」卡片出现时接过焦点；焦点在时间轴或卡片上（或控件
///   隐藏）时 OK 执行卡片。
/// - 返回：关闭抽屉 → 取消预览 → 取消自动下一集 → 收起控件 → 退出（保存进度）。
/// - 播放键、上一集 / 下一集键（键盘 `[` `]`）、菜单键（播放设置）随时可用。
class PlayerScreen extends ConsumerStatefulWidget {
  final String videoId;
  final Site site;
  final String videoTitle;
  final String cover;
  final List<List<Episode>> episodeGroups;
  final List<String> sourceNames;
  final int initialGroupIndex;
  final int initialEpisodeIndex;
  final int initialPositionMs;
  final String? category;

  /// 跨站找同一集用的查找（详情页传过来，和详情页共用结果；不传时按片名自己找）
  final CrossSiteQuery? crossSite;

  const PlayerScreen({
    super.key,
    required this.videoId,
    required this.site,
    required this.videoTitle,
    required this.cover,
    required this.episodeGroups,
    required this.sourceNames,
    this.initialGroupIndex = 0,
    this.initialEpisodeIndex = 0,
    this.initialPositionMs = 0,
    this.category,
    this.crossSite,
  });

  @override
  ConsumerState<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends ConsumerState<PlayerScreen>
    with WindowListener, WidgetsBindingObserver {
  late final VideoEngine _engine;
  late final Widget _videoSurface;
  late HistoryStorage _historyStorage;
  late final Timer _historyTimer;
  WatchHistory? _lastHistory;
  late PlayerSettingsStorage _playerSettings;

  late int _groupIndex;
  late int _episodeIndex;
  int? _previousPlayableIndex;
  int? _nextPlayableIndex;

  // 正在播的站点和剧集（播放中可以换到别的站点）
  late Site _site;
  late String _videoId;
  late List<List<Episode>> _groups;
  late List<String> _sourceNames;
  String? _category;

  /// 播放中换到的其他站点（返回详情页时带回去）
  ResolvedVideoSource? _switchedTo;

  // 跨站换源
  late final CrossSiteQuery _query;
  CrossSiteNotifier? _cross;
  final _failedSources = <String>{};
  _OtherSite _other = _OtherSite.idle;
  CrossSitePick? _otherPick;
  bool _otherWanted = false;
  int _otherSerial = 0;

  /// 抽屉选中后正在等着关上（这期间不再响应别的选项）
  bool _drawerClosing = false;
  DateTime? _sourceAttemptStarted;
  bool _sourceOutcomeRecorded = false;

  bool _controlsVisible = true;
  bool _isFullscreen = false;
  Timer? _hideTimer;

  /// 打开着的抽屉层数（抽屉是盖在播放器上面的路由）
  int _layers = 0;

  /// 抽屉内容跟着播放器状态刷新（抽屉是独立路由，不随播放页重建）
  final _layerRevision = ValueNotifier<int>(0);

  final _rootFocusNode = FocusNode(debugLabel: 'playerRoot');
  final _progressFocusNode = FocusNode(debugLabel: 'playerProgress');
  final _backFocusNode = FocusNode(debugLabel: 'playerBack');
  final _skipFocusNode = FocusNode(debugLabel: 'playerSkip');
  final _nextFocusNode = FocusNode(debugLabel: 'playerNext');
  final Map<String, FocusNode> _actionNodes = {};
  final Map<String, FocusNode> _errorNodes = {};
  final Map<String, FocusNode> _endNodes = {};
  String _lastAction = 'playPause';

  // 预览式快进
  Duration? _seekPreview;
  LogicalKeyboardKey? _seekKey;
  bool _seekForward = true;
  int _seekRepeatCount = 0;
  Timer? _commitTimer;

  bool _allowExit = false;

  // 片头 / 片尾
  bool _started = false; // 本次打开已经确认出画面
  bool _skipDone = false;
  bool _skipOn = false;
  bool _nextOn = false;
  bool _nextCancelled = false;
  bool _ended = false;
  bool _autoAdvancing = false;
  bool _userPaused = false;

  // 投屏接管：停在这里，加载中的这一集打开后也不自己播，按播放才继续。
  // [_castRelease]：电视上收到投屏，原生播放器也放掉（把解码器让出去）。
  bool _castHold = false, _castRelease = false;

  // 中央播放 / 暂停提示、音量提示
  int _flashSerial = 0;
  bool _flashPlaying = true;
  bool _volumeShown = false;
  Timer? _volumeTimer;

  /// 线路切换成功（出画面）后再提示，避免切过去又失败
  String? _pendingSwitchToast;

  void _update(VoidCallback fn) => setState(fn);

  FocusNode _actionNode(String id) =>
      _actionNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'player:$id'));
  FocusNode _errorNode(String id) => _errorNodes.putIfAbsent(
    id,
    () => FocusNode(debugLabel: 'playerError:$id'),
  );
  FocusNode _endNode(String id) =>
      _endNodes.putIfAbsent(id, () => FocusNode(debugLabel: 'playerEnded:$id'));

  bool get _multiEpisode => _groups[_groupIndex].length > 1;
  bool get _multiSource =>
      _groups.where((group) => group.isNotEmpty).length > 1;

  /// 「线路」入口：本站有多条线路，或者能去别的站点找
  bool get _canSwitchSource => _multiSource || (_cross?.canSearch ?? false);

  String get _identity => '${_site.key}:$_videoId';

  /// 控件行从左到右的按钮
  List<String> get _actionIds => [
    'playPause',
    'rewind',
    'forward',
    if (_hasPrev) 'previous',
    if (_hasNext) 'next',
    if (_multiEpisode) 'episodes',
    'speed',
    if (_canSwitchSource) 'sources',
    if (_qualities.length > 1) 'quality',
    if (_subtitles.isNotEmpty) 'subtitles',
    if (_danmaku.available) 'danmaku',
    'settings',
    if (!PlatformService.isTv) 'cast',
    if (!PlatformService.isTv) 'fullscreen',
  ];

  // 播放器状态
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  Duration _buffered = Duration.zero; // 已缓冲到的位置
  bool _buffering = true;
  bool _playing = false;
  bool _seeking = false; // 拖动进度条时暂停位置更新
  final _progressState = ValueNotifier(const PlaybackProgressState());
  final _loadingState = ValueNotifier(const _LoadingUiState());
  final _bufferMetrics = PlaybackBufferMetrics();
  String? _bufferNote;

  // 视频画质（HLS 多码率切换）
  List<VideoQuality> _qualities = [];
  VideoQuality _currentQuality = const VideoQuality.auto();

  // 片源内嵌字幕（只有 media_kit 能选轨；没有字幕时不显示入口）
  List<SubtitleChoice> _subtitles = const [];
  SubtitleChoice? _subtitle = const SubtitleChoice.auto();
  StreamSubscription<List<SubtitleChoice>>? _subtitlesSub;
  StreamSubscription<SubtitleChoice?>? _currentSubtitleSub;

  // 片源里的多条音轨（国语 / 粤语……；只有一条时为空，不显示入口）
  List<AudioChoice> _audios = const [];
  AudioChoice? _audio;
  StreamSubscription<List<AudioChoice>>? _audiosSub;
  StreamSubscription<AudioChoice?>? _currentAudioSub;

  // 弹幕（设置里填了弹幕服务器才有入口）
  late final DanmakuController _danmaku;
  final _danmakuClock = DanmakuClock();

  // 流订阅
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<bool>? _bufSub;
  StreamSubscription<Duration>? _bufferedSub;
  StreamSubscription<bool>? _playSub;
  StreamSubscription<String>? _errSub;
  StreamSubscription<List<VideoQuality>>? _qualitiesSub;
  StreamSubscription<VideoQuality>? _currentQualitySub;

  // 播放失败信息（非空时显示失败面板）
  String? _error;
  Timer? _errorTimer; // 延迟显示错误，避免瞬态错误闪烁
  Timer? _stuckTimer; // 卡死超时：没有观察到播放时钟推进 → 自动报错可重试
  final _progressEvidence = PlaybackProgressEvidence();
  String _stuckMessage = '加载超时（30 秒未取到首帧），请尝试切换线路';

  // 加载 / 卡顿状态显示
  final _speedMonitor = NetworkSpeedMonitor();
  StreamSubscription<int?>? _speedSub;
  int? _speedBps; // 当前下载速度（byte/s）
  DateTime? _buffStartAt; // 最近一次进入缓冲的时间戳
  Timer? _buffTickTimer; // 每秒刷新"已加载 Ns"显示

  // 音量（0.0 ~ 1.0）
  double _volume = 1.0;
  // 倍速
  double _playbackSpeed = 1.0;

  // 续播：_resumePositionMs > 0 时，duration 确定后自动 seek
  int _resumePositionMs = 0;
  bool _resumeSeekRequested = false;
  bool _openingEpisode = false;
  int _playRequestId = 0;
  // 插件可能仍在解析新一集；open 之前引擎发来的事件属于上一个媒体。
  bool _engineHasCurrentMedia = false;

  // ── 计算属性 ──

  Episode get _current => _groups[_groupIndex][_episodeIndex];

  bool get _hasPrev => _previousPlayableIndex != null;
  bool get _hasNext => _nextPlayableIndex != null;
  Episode? get _nextEpisode =>
      _hasNext ? _groups[_groupIndex][_nextPlayableIndex!] : null;

  // 只在打开剧集时查一次，进度刷新和遥控器导航不重复解析播放地址。
  int? _findPlayableInDirection(int step) {
    final episodes = _groups[_groupIndex];
    for (
      var i = _episodeIndex + step;
      i >= 0 && i < episodes.length;
      i += step
    ) {
      if (canPlayEpisode(_site, episodes[i])) return i;
    }
    return null;
  }

  String _groupName(int i) =>
      _sourceNames.length > i ? _sourceNames[i] : '线路 ${i + 1}';

  String get _sourceName => _groupName(_groupIndex);

  // ── 生命周期 ──

  @override
  void initState() {
    super.initState();
    _groupIndex = widget.initialGroupIndex;
    _episodeIndex = widget.initialEpisodeIndex;
    _site = widget.site;
    _videoId = widget.videoId;
    _groups = widget.episodeGroups;
    _sourceNames = widget.sourceNames;
    _category = widget.category;
    _query =
        widget.crossSite ??
        CrossSiteQuery(
          siteKey: widget.site.key,
          videoId: widget.videoId,
          title: widget.videoTitle,
          category: widget.category,
          site: widget.site,
        );
    try {
      // 详情页在下面时和它共用一份；只是保持住，失败或打开线路抽屉时才去找
      ref.listenManual(crossSiteProvider(_query), (_, _) {});
      _cross = ref.read(crossSiteProvider(_query).notifier);
    } catch (error) {
      debugPrint('跨站换源不可用: $error');
    }
    _historyStorage = ref.read(historyStorageProvider);
    WidgetsBinding.instance.addObserver(this);
    _historyTimer = Timer.periodic(
      const Duration(seconds: 10),
      (_) => _saveHistory(),
    );
    _playerSettings = ref.read(playerSettingsStorageProvider);
    _danmaku = DanmakuController(
      settings: ref.read(danmakuSettingsProvider),
      api: ref.read(danmakuApiProvider),
    )..addListener(_onDanmaku);
    ref.listenManual(danmakuApiProvider, (_, api) => _danmaku.api = api);
    // 电视上收到投屏：先停下这里，原生播放器也放掉
    ref.listenManual(
      playbackTakeoverProvider,
      (_, _) => _holdForCast(release: true),
    );

    _engine = ref.read(videoEngineFactoryProvider)(
      hardwareDecode: _playerSettings.hardwareDecode,
    );
    _videoSurface = RepaintBoundary(child: _engine.buildVideoView());

    // 应用默认倍速
    _playbackSpeed = _playerSettings.defaultSpeed;
    if (_playbackSpeed != 1.0) {
      _engine.setRate(_playbackSpeed);
    }

    _resumePositionMs = widget.initialPositionMs;

    _posSub = _engine.positionStream.listen((p) {
      if (!mounted || !_engineHasCurrentMedia || _seeking || _castHold) return;
      // 续播定位发出前，播放器从零起步的时钟不代表本次的有效进度。
      if (_resumePositionMs > 0 && !_resumeSeekRequested) return;
      _position = p;
      _danmakuClock.update(position: p);
      if (_resumeSeekRequested &&
          (p.inMilliseconds - _resumePositionMs).abs() <= 1000) {
        _resumePositionMs = 0;
        _resumeSeekRequested = false;
      }
      _publishProgressState();
      _observePlaybackProgress(p);
      _checkAutoAdvance();
    });
    _durSub = _engine.durationStream.listen((d) {
      if (!mounted || !_engineHasCurrentMedia) return;
      _duration = d;
      _publishProgressState();
      // duration 只表示元数据已加载，不能据此认定首帧已渲染。
      _tryResumePosition();
      _checkAutoAdvance();
    });
    _bufSub = _engine.bufferingStream.listen((b) {
      if (!mounted || !_engineHasCurrentMedia) return;
      _setBuffering(b);
    });
    _bufferedSub = _engine.bufferedStream.listen((b) {
      if (!mounted || !_engineHasCurrentMedia) return;
      _buffered = b;
      _publishProgressState();
    });
    _playSub = _engine.playingStream.listen((p) {
      if (!mounted || !_engineHasCurrentMedia) return;
      // 投屏期间打开完的那一集不播
      if (p && _castHold) {
        _parkEngine();
        return;
      }
      setState(() => _playing = p);
      _syncDanmakuClock();
      if (p) {
        _userPaused = false;
        _scheduleHide();
      } else {
        _showControls();
      }
      _checkAutoAdvance();
      // playing=true 可能早于首帧，首帧确认统一由 position 连续推进完成。
    });
    _qualitiesSub = _engine.qualitiesStream.listen((list) {
      if (!mounted) return;
      final isFirstDiscovery = _qualities.isEmpty && list.length > 1;
      setState(() => _qualities = list);
      _layerRevision.value++;
      if (isFirstDiscovery) {
        SbToast.show(
          '这条线路支持多画质切换（最高 ${_qualityLabel(list.first)}）',
          icon: Icons.hd_outlined,
          tone: SbTone.neutral,
        );
      }
    });
    _currentQualitySub = _engine.currentQualityStream.listen((q) {
      if (!mounted) return;
      setState(() => _currentQuality = q);
      _layerRevision.value++;
    });
    _subtitlesSub = _engine.subtitlesStream.listen((list) {
      if (!mounted) return;
      setState(() => _subtitles = list);
      _layerRevision.value++;
    });
    _currentSubtitleSub = _engine.currentSubtitleStream.listen((s) {
      if (!mounted) return;
      setState(() => _subtitle = s);
      _layerRevision.value++;
    });
    if (_engine case final AudioTrackControl audio) {
      _audiosSub = audio.audioTracksStream.listen((list) {
        if (!mounted) return;
        setState(() => _audios = list);
        _layerRevision.value++;
      });
      _currentAudioSub = audio.currentAudioStream.listen((a) {
        if (!mounted) return;
        setState(() => _audio = a);
        _layerRevision.value++;
      });
    }

    _errSub = _engine.errorStream.listen((err) {
      if (!mounted || !_engineHasCurrentMedia || _castHold || err.isEmpty) {
        return;
      }
      // 自动尝试下一线路（仅多线路时触发）
      if (_groups.length > 1) {
        for (
          var nextGroup = _groupIndex + 1;
          nextGroup < _groups.length;
          nextGroup++
        ) {
          if (_switchSourceGroup(nextGroup, automatic: true)) return;
        }
      }
      // 延迟显示错误：给底层 1.5s 自恢复；若 position 继续推进，
      // _confirmPlaybackProgress 会清除瞬态错误。
      final errorMsg = err.isNotEmpty ? err : '播放失败';
      if (_playing) {
        _armStuckTimer(
          expectedPosition: _position,
          timeout: const Duration(seconds: 15),
          message: errorMsg,
        );
      }
      _errorTimer?.cancel();
      _errorTimer = Timer(const Duration(milliseconds: 1500), () {
        if (mounted && (_progressEvidence.isArmed || !_playing)) {
          _setError(errorMsg);
        }
      });
    });

    // Android 的 TrafficStats 是应用级下行，仅在实际缓冲时采样；高频结果只
    // 刷新 loading 层，不触发整页重建。
    _speedSub = _speedMonitor.stream.listen((bps) {
      if (!mounted || !_buffering) return;
      _speedBps = bps;
      _publishLoadingState();
    });

    _buffStartAt = DateTime.now();
    // 首集地址可能同步校验失败；等页面挂载好再记录片源结果并聚焦失败面板。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _playCurrentEpisode();
      _scheduleHide();
      if (_error == null) _progressFocusNode.requestFocus();
    });

    // 播放期间保持屏幕常亮：酷开等 Android TV ROM 屏保触发后会杀掉前台 App
    WakelockPlus.enable();
    unawaited(PlatformService.setKeepScreenOn(true));

    // TV：隐藏系统导航栏进入沉浸式全屏
    if (PlatformService.isTv) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }

    // 桌面：监听窗口全屏状态变化（macOS 绿色按钮 / Windows 最大化等）
    if (_isDesktopPlatform) {
      windowManager.addListener(this);
      windowManager.isFullScreen().then((v) {
        if (mounted) setState(() => _isFullscreen = v);
      });
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _saveHistory();
    }
  }

  @override
  void deactivate() {
    // 在 ref 还可用时刷新首页「继续观看」行
    _saveHistory();
    ref.invalidate(watchHistoryProvider);
    super.deactivate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _historyTimer.cancel();
    _playRequestId++;
    _logBufferMetrics();
    WakelockPlus.disable();
    unawaited(PlatformService.setKeepScreenOn(false));
    _hideTimer?.cancel();
    _commitTimer?.cancel();
    _volumeTimer?.cancel();
    _errorTimer?.cancel();
    _stuckTimer?.cancel();
    _buffTickTimer?.cancel();
    _posSub?.cancel();
    _durSub?.cancel();
    _bufSub?.cancel();
    _bufferedSub?.cancel();
    _playSub?.cancel();
    _errSub?.cancel();
    _qualitiesSub?.cancel();
    _currentQualitySub?.cancel();
    _subtitlesSub?.cancel();
    _currentSubtitleSub?.cancel();
    _audiosSub?.cancel();
    _currentAudioSub?.cancel();
    _danmaku
      ..removeListener(_onDanmaku)
      ..dispose();
    _danmakuClock.dispose();
    _speedSub?.cancel();
    _speedMonitor.dispose();
    _engine.dispose();
    _progressState.dispose();
    _loadingState.dispose();
    _layerRevision.dispose();
    _rootFocusNode.dispose();
    _progressFocusNode.dispose();
    _backFocusNode.dispose();
    _skipFocusNode.dispose();
    _nextFocusNode.dispose();
    for (final node in [
      ..._actionNodes.values,
      ..._errorNodes.values,
      ..._endNodes.values,
    ]) {
      node.dispose();
    }
    if (_isDesktopPlatform) windowManager.removeListener(this);
    if (PlatformService.isTv) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    // 移动端：若处于全屏状态（横屏），退出时恢复竖屏 + 系统 UI
    if (PlatformService.isMobile && _isFullscreen) {
      SystemChrome.setPreferredOrientations([
        DeviceOrientation.portraitUp,
        DeviceOrientation.portraitDown,
      ]);
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  // ── 平台检测 ──

  bool get _isDesktopPlatform =>
      defaultTargetPlatform == TargetPlatform.macOS ||
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux;

  // ── WindowListener（桌面端全屏状态同步） ──

  @override
  void onWindowEnterFullScreen() {
    if (mounted) setState(() => _isFullscreen = true);
  }

  @override
  void onWindowLeaveFullScreen() {
    if (mounted) setState(() => _isFullscreen = false);
  }

  // ── 全屏切换 ──

  Future<void> _toggleFullscreen() async {
    if (_isDesktopPlatform) {
      await windowManager.setFullScreen(!_isFullscreen);
    } else if (PlatformService.isMobile) {
      // 移动端：在竖屏与横屏之间切换；全屏时隐藏状态栏 / 导航栏
      if (_isFullscreen) {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      } else {
        await SystemChrome.setPreferredOrientations([
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
        await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      }
      if (mounted) setState(() => _isFullscreen = !_isFullscreen);
    }
    _showControls();
  }

  // ── 播放控制 ──

  void _publishProgressState() {
    final next = PlaybackProgressState(
      position: _position,
      duration: _duration,
      buffered: _buffered,
    );
    if (next != _progressState.value) _progressState.value = next;
    if (!_buffering) {
      _bufferMetrics.observeBufferAhead(next.bufferAhead);
    } else {
      _publishLoadingState();
    }
    _updateCues();
  }

  void _publishLoadingState() {
    final next = _LoadingUiState(
      buffering: _buffering,
      // 时钟一开始推进就撤掉提示，免得盖在已经出来的画面上；
      // 卡死检测仍等连续推进确认（_confirmPlaybackProgress）。
      recovering: _progressEvidence.isArmed && !_progressEvidence.hasMoved,
      started: _started,
      waitingSeconds: _bufferingSeconds(),
      appRxBytesPerSecond: _speedBps,
      note: _bufferNote,
    );
    if (next != _loadingState.value) _loadingState.value = next;
  }

  void _setBuffering(bool value, {bool restartIndicators = false}) {
    final changed = _buffering != value;
    _buffering = value;
    _syncDanmakuClock();
    final now = DateTime.now();
    if (changed) _bufferMetrics.onBufferingChanged(value, now);

    if (value) {
      _hideTimer?.cancel();
      if (restartIndicators) {
        _buffStartAt = now;
        _speedBps = null;
      } else {
        _buffStartAt ??= now;
      }
      if (changed || restartIndicators || _buffTickTimer == null) {
        _speedMonitor.start();
      }
      _buffTickTimer ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted && _buffering) _publishLoadingState();
      });
    } else {
      _buffStartAt = null;
      _speedBps = null;
      _buffTickTimer?.cancel();
      _buffTickTimer = null;
      _speedMonitor.stop();
      if (!_progressEvidence.isArmed) _bufferNote = null;
    }
    _publishLoadingState();
    if (!value) {
      _scheduleHide();
      _checkAutoAdvance();
    }
  }

  /// position 首次到达预期位置只作为基线；随后播放时钟继续推进，才算首帧
  /// 真正输出。这样续播 seek 的瞬时位置跳变不会提前关闭卡死检测。
  void _observePlaybackProgress(Duration position) {
    if (_progressEvidence.observe(position)) {
      _confirmPlaybackProgress();
    } else {
      _publishLoadingState();
    }
  }

  void _confirmPlaybackProgress() {
    _recordSourceOutcome(true);
    // 有些引擎的首次回报已偏离 seek 目标超过 1 秒。既然已在目标附近连续
    // 推进，后续换源、退场和存盘都应使用实际时钟。
    _resumePositionMs = 0;
    _resumeSeekRequested = false;
    _progressEvidence.disarm();
    _stuckTimer?.cancel();
    _stuckTimer = null;
    _bufferNote = null;
    _started = true;
    _publishLoadingState();
    _bufferMetrics.markFirstFrame(DateTime.now());
    _errorTimer?.cancel();
    if (_error != null && mounted) {
      setState(() => _error = null);
      _showControls(focusTimeline: true);
    }
    final toast = _pendingSwitchToast;
    if (toast != null) {
      _pendingSwitchToast = null;
      SbToast.show(toast, icon: Icons.alt_route_rounded);
    }
    _updateCues();
    _scheduleHide();
  }

  void _expectRecoveryAt(Duration position) {
    _progressEvidence.expect(position);
  }

  /// 启动「播放时钟未推进」兜底。duration/playing 只能证明元数据或播放意图，
  /// 不能证明首帧已经渲染。
  void _armStuckTimer({
    Duration expectedPosition = Duration.zero,
    Duration timeout = const Duration(seconds: 30),
    String message = '加载超时（30 秒未取到首帧），请尝试切换线路',
  }) {
    _stuckTimer?.cancel();
    _progressEvidence.arm(expectedPosition);
    _stuckMessage = message;
    _publishLoadingState();
    _stuckTimer = Timer(timeout, () {
      if (!mounted) return;
      if (_progressEvidence.isArmed && _error == null) {
        _setError(_stuckMessage);
      }
    });
  }

  void _disarmStuckTimer() {
    _stuckTimer?.cancel();
    _stuckTimer = null;
    _progressEvidence.disarm();
    _publishLoadingState();
  }

  Future<void> _playCurrentEpisode() async {
    final requestId = ++_playRequestId;
    _lastHistory = null;
    _castHold = _castRelease = false;
    final hadMedia = _engineHasCurrentMedia;
    _engineHasCurrentMedia = false;
    _previousPlayableIndex = _findPlayableInDirection(-1);
    _nextPlayableIndex = _findPlayableInDirection(1);
    _clearSeekState();
    _seeking = false;
    final episode = _current;
    var url = episode.url;
    var headers = episode.headers;
    _openingEpisode = true;
    _resumeSeekRequested = false;
    _sourceAttemptStarted = DateTime.now();
    _sourceOutcomeRecorded = false;
    _started = false;
    _autoAdvancing = false;
    _logBufferMetrics();
    _bufferMetrics.reset(DateTime.now());
    _errorTimer?.cancel();
    _otherSerial++;
    setState(() {
      _position = Duration.zero;
      _duration = Duration.zero;
      _buffered = Duration.zero;
      _buffering = true;
      _error = null;
      _other = _OtherSite.idle;
      _otherPick = null;
      _otherWanted = false;
      _ended = false;
      _qualities = [];
      _currentQuality = const VideoQuality.auto();
      _subtitles = const [];
      _subtitle = const SubtitleChoice.auto();
      _audios = const [];
      _audio = null;
    });
    _layerRevision.value++;
    _danmakuClock.update(position: Duration.zero, playing: false);
    unawaited(_danmaku.load(_danmakuQuery));
    _publishProgressState();
    _setBuffering(true, restartIndicators: true);
    _armStuckTimer();
    try {
      if (!canPlayEpisode(_site, episode)) {
        throw const FormatException('当前剧集没有可播放的地址');
      }
      if (_site.isJar) {
        if (hadMedia) {
          // 解析有延迟，也可能失败；等待期间不能继续播上一个视频。
          try {
            await _engine.pause();
          } catch (error) {
            debugPrint('暂停上一播放请求失败: $error');
          }
          if (!mounted || requestId != _playRequestId) return;
        }
        final result = await ref
            .read(cmsApiProvider)
            .resolvePlayUrl(
              site: _site,
              flag: episode.sourceFlag,
              rawUrl: episode.url,
            );
        if (!mounted || requestId != _playRequestId) return;
        url = result.url;
        headers = result.headers;
      }
      url = UrlPolicy.requirePlaybackUrl(url).toString();
      _engineHasCurrentMedia = true;
      await _engine.open(url, headers: headers);
      if (!mounted || requestId != _playRequestId) return;
      if (_castHold) _parkEngine();
      _openingEpisode = false;
      _tryResumePosition();
    } catch (error) {
      if (!mounted || requestId != _playRequestId) return;
      _engineHasCurrentMedia = false;
      _openingEpisode = false;
      _disarmStuckTimer();
      _setBuffering(false);
      _setError('播放地址解析失败：$error');
    }
  }

  void _tryResumePosition() {
    if (_openingEpisode ||
        _resumePositionMs <= 0 ||
        _resumeSeekRequested ||
        _duration <= Duration.zero) {
      return;
    }
    _resumePositionMs = _resumePositionMs.clamp(0, _duration.inMilliseconds);
    _resumeSeekRequested = true;
    final target = Duration(milliseconds: _resumePositionMs);
    _expectRecoveryAt(target);
    _engine.seek(target);
  }

  void _logBufferMetrics() {
    if (!kDebugMode || !_bufferMetrics.hasSession) return;
    debugPrint('播放缓存指标: ${_bufferMetrics.snapshot(DateTime.now())}');
  }

  /// [saveHistory] 为 false：不把正在放的这一集写进历史（投屏回来时，投屏
  /// 已经写好了电视上放到的那一集）
  void _switchEpisode(
    int groupIndex,
    int episodeIndex, {
    bool saveHistory = true,
  }) {
    final hadFocus = _focusedActionId();
    if (saveHistory) _saveHistory();
    _resumePositionMs = 0;
    _resumeSeekRequested = false;
    _pendingSwitchToast = null;
    _bufferNote = null;
    setState(() {
      _groupIndex = groupIndex;
      _episodeIndex = episodeIndex;
      _skipDone = false;
      _nextCancelled = false;
      _userPaused = false;
    });
    _layerRevision.value++;
    _playCurrentEpisode();
    _showControls();
    // 换到第一集 / 最后一集后「上一集」「下一集」按钮会消失，焦点不能跟着丢
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layers > 0 || _error != null || _ended) return;
      final lost =
          (hadFocus != null && !_actionIds.contains(hadFocus)) ||
          !_focusOnPlayerControl;
      if (lost && _controlsVisible) _progressFocusNode.requestFocus();
    });
  }

  /// 焦点在播放器自己的某个控件（时间轴、按钮、卡片）上
  bool get _focusOnPlayerControl {
    final p = FocusManager.instance.primaryFocus;
    if (p == null || p.context == null) return false;
    if (p == _progressFocusNode ||
        p == _backFocusNode ||
        (p == _skipFocusNode && _skipOn) ||
        (p == _nextFocusNode && _nextOn)) {
      return true;
    }
    return _actionIds.any((id) => _actionNodes[id] == p);
  }

  PlaybackResume get _playbackResume {
    final positionMs = _resumePositionMs > 0
        ? _resumePositionMs
        : _position.inMilliseconds;
    final switched = _switchedTo;
    // 换到了别的站点：详情页要跟着换过去，带上站点
    if (switched != null) {
      return SourceSwitchResume(
        source: switched,
        episodeName: _current.name,
        groupIndex: _groupIndex,
        episodeIndex: _episodeIndex,
        positionMs: positionMs,
      );
    }
    return PlaybackResume(
      episodeName: _current.name,
      groupIndex: _groupIndex,
      episodeIndex: _episodeIndex,
      positionMs: positionMs,
    );
  }

  bool _switchSourceGroup(int groupIndex, {bool automatic = false}) {
    final episodeIndex = matchingEpisodeIndex(
      _groups[groupIndex],
      _current.name,
      playable: (ep) => canPlayEpisode(_site, ep),
    );
    if (episodeIndex == null) {
      if (!automatic) {
        SbToast.show(
          '该线路没有可匹配的「${_current.name}」，已保留当前线路',
          icon: Icons.info_outline_rounded,
          tone: SbTone.warn,
        );
      }
      return false;
    }
    final positionMs = _playbackResume.positionMs;
    _saveHistory();
    if (automatic) _recordSourceOutcome(false);
    _resumePositionMs = positionMs;
    _resumeSeekRequested = false;
    setState(() {
      _groupIndex = groupIndex;
      _episodeIndex = episodeIndex;
      _error = null;
    });
    _bufferNote = '正在切换到 ${_groupName(groupIndex)}';
    _pendingSwitchToast = automatic
        ? '已自动换到 ${_groupName(groupIndex)}，进度已保留'
        : '已切换到 ${_groupName(groupIndex)}，进度已保留';
    _playCurrentEpisode();
    if (!automatic) _showControls();
    return true;
  }

  void _seekTo(Duration position) {
    _resumePositionMs = 0;
    _resumeSeekRequested = false;
    _position = position;
    if (_playing) _buffered = position;
    _publishProgressState();
    // 跳到片尾可能直接打开下一集；此时当前请求到这里就结束了。
    if (_checkAutoAdvance()) return;
    if (_playing && !_ended) {
      _armStuckTimer(
        expectedPosition: position,
        timeout: const Duration(seconds: 20),
        message: '跳转后恢复播放超时，请重试或切换线路',
      );
    }
    _engine.seek(position);
  }

  Future<void> _selectQuality(VideoQuality quality) async {
    if (quality == _currentQuality) return;
    if (_playing) {
      _buffered = _position;
      _publishProgressState();
      _armStuckTimer(
        expectedPosition: _position,
        timeout: const Duration(seconds: 20),
        message: '切换画质后恢复播放超时，请重试或切换线路',
      );
    }
    setState(() => _currentQuality = quality);
    _layerRevision.value++;
    try {
      await _engine.setQuality(quality);
    } catch (error) {
      if (!mounted) return;
      _disarmStuckTimer();
      _setError('切换画质失败：$error');
    }
  }

  /// 弹幕跟着片子走：缓冲、暂停时停住，倍速时一起快
  void _syncDanmakuClock() => _danmakuClock.update(
    playing: _playing && !_buffering,
    rate: _playbackSpeed,
  );

  /// 这一集的弹幕：剧名 + 集数（单集按电影找）
  DanmakuQuery get _danmakuQuery => DanmakuQuery(
    title: DanmakuQuery.cleanTitle(widget.videoTitle),
    episode: _multiEpisode ? DanmakuQuery.episodeOf(_current.name) : null,
  );

  void _onDanmaku() {
    if (!mounted) return;
    setState(() {});
    _layerRevision.value++;
  }

  void _setSpeed(double speed) {
    setState(() => _playbackSpeed = speed);
    _layerRevision.value++;
    _engine.setRate(speed);
    _syncDanmakuClock();
    SbToast.show(
      '播放速度 ${_speedLabel(speed)}',
      icon: Icons.speed_rounded,
      tone: SbTone.neutral,
    );
  }

  void _setVolume(double value, {bool indicator = false}) {
    setState(() => _volume = value.clamp(0.0, 1.0));
    _layerRevision.value++;
    _engine.setVolume(_volume);
    if (!indicator) return;
    _volumeTimer?.cancel();
    if (!_volumeShown) setState(() => _volumeShown = true);
    _volumeTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _volumeShown = false);
    });
  }

  // ── 失败 / 播完 ──

  void _setError(String message) {
    // 原始错误只进日志，面板上换成人话（playbackErrorReason）
    debugPrint('播放失败（${_site.name} · $_sourceName）: $message');
    _recordSourceOutcome(false);
    _failedSources.add(_identity);
    _hideTimer?.cancel();
    _commitTimer?.cancel();
    setState(() {
      _error = message;
      _clearSeekState();
      _seeking = false;
      _controlsVisible = false;
    });
    _updateCues();
    // 本站没有别的线路有这一集：去别的站点找（按需，失败时才找）
    if (_alternativeGroup == null) _lookForOtherSite();
    _focusPanelSoon();
  }

  /// 失败后去别的站点找同一集。找到后主按钮变成「换到 某站」；用户已经按了
  /// 主按钮（[_otherWanted]）就直接换过去；找不到退回「重试 / 返回」。
  Future<void> _lookForOtherSite() async {
    final cross = _cross;
    if (cross == null || !cross.mounted || !cross.canSearch) return;
    final serial = ++_otherSerial;
    setState(() {
      _other = _OtherSite.searching;
      _otherPick = null;
    });
    CrossSitePick? pick;
    try {
      pick = await cross.findEpisode(
        _current.name,
        exclude: {..._failedSources, _identity},
      );
    } catch (error) {
      debugPrint('跨站查找失败: $error');
    }
    if (!mounted || serial != _otherSerial || _error == null) return;
    if (pick == null) {
      final hadFocus = _errorNode('sources').hasFocus;
      final wanted = _otherWanted;
      setState(() {
        _other = _OtherSite.none;
        _otherWanted = false;
      });
      if (hadFocus) _focusSoon(_errorNode('retry'));
      if (wanted) {
        SbToast.show(
          '其他片源里也没找到「${_current.name}」',
          icon: Icons.info_outline_rounded,
          tone: SbTone.warn,
        );
      }
      return;
    }
    setState(() {
      _other = _OtherSite.found;
      _otherPick = pick;
    });
    if (_otherWanted) _switchSite(pick);
  }

  /// 失败面板主按钮：换到找到的站点；还在找时记下，找到后自动换
  void _pressOtherSite() {
    final pick = _otherPick;
    if (_other == _OtherSite.found && pick != null) {
      _switchSite(pick);
    } else if (_other == _OtherSite.searching) {
      setState(() => _otherWanted = true);
      SbToast.show(
        '正在其他片源里找「${_current.name}」，找到后自动换过去',
        icon: Icons.manage_search_rounded,
        tone: SbTone.neutral,
      );
    }
  }

  /// 换到别的站点的同一集，进度保留
  void _switchSite(CrossSitePick pick) {
    final source = pick.source;
    final at = pick.at;
    final positionMs = _playbackResume.positionMs;
    _saveHistory();
    _resumePositionMs = positionMs;
    _resumeSeekRequested = false;
    setState(() {
      _site = source.site;
      _videoId = source.detail.vodId;
      _groups = source.detail.episodeGroups;
      _sourceNames = source.detail.sourceNames;
      _category = source.detail.vodClass;
      _groupIndex = at.groupIndex;
      _episodeIndex = at.episodeIndex;
      // 换回打开播放器时的站点就不用让详情页跟着换
      _switchedTo = source.identity == '${widget.site.key}:${widget.videoId}'
          ? null
          : source;
      _error = null;
    });
    _bufferNote = '正在切换到 ${source.site.name}';
    _pendingSwitchToast = '已换到 ${source.site.name}，进度已保留';
    _playCurrentEpisode();
    _showControls(focusTimeline: true);
  }

  /// 失败面板里可以换到的线路：当前线路之后（再从头）第一个有这一集的
  int? get _alternativeGroup {
    final n = _groups.length;
    for (var step = 1; step < n; step++) {
      final g = (_groupIndex + step) % n;
      if (_groups[g].isEmpty) continue;
      final ep = matchingEpisodeIndex(
        _groups[g],
        _current.name,
        playable: (e) => canPlayEpisode(_site, e),
      );
      if (ep != null) return g;
    }
    return null;
  }

  /// 失败面板的主按钮能不能换源：本站另一条线路，或者别的站点（正在找 / 找到了）
  bool get _errorCanSwitch =>
      _alternativeGroup != null ||
      _other == _OtherSite.searching ||
      _other == _OtherSite.found;

  List<String> get _errorIds => [
    if (_errorCanSwitch) 'sources',
    'retry',
    'back',
  ];

  List<String> get _endIds => [if (_hasNext) 'next', 'replay', 'back'];

  void _retry() {
    // 重试从刚才的位置接着放
    final positionMs = _playbackResume.positionMs;
    if (positionMs > 0) {
      _resumePositionMs = positionMs;
      _resumeSeekRequested = false;
    }
    _bufferNote = '正在重新连接 $_sourceName';
    _playCurrentEpisode();
    _showControls(focusTimeline: true);
  }

  void _setEnded() {
    if (_ended) return;
    _hideTimer?.cancel();
    _disarmStuckTimer();
    setState(() {
      _ended = true;
      _controlsVisible = false;
      _clearSeekState();
    });
    _updateCues();
    _focusPanelSoon();
  }

  void _replay() {
    setState(() {
      _ended = false;
      _skipDone = false;
      _nextCancelled = false;
      _autoAdvancing = false;
      _userPaused = false;
    });
    _castHold = _castRelease = false;
    _seekTo(Duration.zero);
    _engine.play();
    _showControls(focusTimeline: true);
  }

  void _focusPanelSoon() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layers > 0) return;
      if (_error != null) {
        _errorNode(_errorIds.first).requestFocus();
      } else if (_ended) {
        _endNode(_endIds.first).requestFocus();
      }
    });
  }

  void _recordSourceOutcome(bool succeeded) {
    if (_sourceOutcomeRecorded || _sourceAttemptStarted == null) return;
    _sourceOutcomeRecorded = true;
    ref
        .read(sourcePlaybackProvider.notifier)
        .record(
          _site,
          succeeded: succeeded,
          startupMs: succeeded
              ? DateTime.now().difference(_sourceAttemptStarted!).inMilliseconds
              : null,
        );
  }

  Future<void> _selectSubtitle(SubtitleChoice? s) async {
    final request = _playRequestId;
    try {
      await _engine.setSubtitle(s);
      if (!mounted || request != _playRequestId) return;
      SbToast.show(
        s == null ? '字幕已关闭' : '字幕 ${s.label}',
        icon: Icons.closed_caption_outlined,
        tone: SbTone.neutral,
      );
    } catch (error) {
      if (!mounted || request != _playRequestId) return;
      debugPrint('切换字幕失败: $error');
      SbToast.show('切换字幕失败，请重试', icon: Icons.info_outline, tone: SbTone.warn);
    }
  }

  Future<void> _selectAudio(AudioChoice a) async {
    final engine = _engine;
    if (engine is! AudioTrackControl) return;
    final request = _playRequestId;
    setState(() => _audio = a);
    try {
      await (engine as AudioTrackControl).setAudioTrack(a);
      if (!mounted || request != _playRequestId) return;
      SbToast.show(
        '音轨 ${a.label}',
        icon: Icons.multitrack_audio_rounded,
        tone: SbTone.neutral,
      );
    } catch (error) {
      if (!mounted || request != _playRequestId) return;
      debugPrint('切换音轨失败: $error');
      SbToast.show('切换音轨失败，请重试', icon: Icons.info_outline, tone: SbTone.warn);
    }
  }

  // ── 跳过片头 / 下一集 ──

  bool get _skipWanted {
    // 设置 › 播放 › 跳过片头
    if (!_playerSettings.skipIntro) return false;
    if (_skipDone || !_started || _error != null || _ended) return false;
    // 太短的视频（预告、花絮）没有片头
    if (_duration < const Duration(minutes: 5)) return false;
    return _position < _introEnd;
  }

  bool get _nextWanted {
    // 设置 › 播放 › 自动播放下一集：关掉后不出倒计时卡片，播完显示播完面板
    if (!_playerSettings.autoNext) return false;
    if (!_hasNext || _nextCancelled || !_started) return false;
    if (_error != null || _ended) return false;
    if (_duration < const Duration(minutes: 1)) return false;
    return _duration - _position <= _outroCountdown;
  }

  void _updateCues() {
    if (!mounted) return;
    final skip = _skipWanted;
    final next = _nextWanted;
    if (skip != _skipOn || next != _nextOn) {
      final hadSkip = _skipOn;
      final hadNext = _nextOn;
      setState(() {
        _skipOn = skip;
        _nextOn = next;
      });
      if (hadSkip && !skip) _releaseCueFocus(_skipFocusNode);
      if (hadNext && !next) _releaseCueFocus(_nextFocusNode);
      if (next && !hadNext) {
        _cueTakeFocus(_nextFocusNode);
      } else if (skip && !hadSkip) {
        _cueTakeFocus(_skipFocusNode);
      }
    }
  }

  /// 卡片出现时接过焦点（焦点在时间轴或控件隐藏时），让人一眼看出 OK 会做
  /// 什么；正在预览快进、开着抽屉或用户已经移到下面的按钮时不抢。
  void _cueTakeFocus(FocusNode node) {
    if (_layers > 0 || _seekPreview != null) return;
    if (_error != null || _ended) return;
    final take =
        !_controlsVisible ||
        _progressFocusNode.hasFocus ||
        _skipFocusNode.hasFocus ||
        _nextFocusNode.hasFocus ||
        _rootFocusNode.hasPrimaryFocus;
    if (!take) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layers > 0 || _seekPreview != null) return;
      if (node == _skipFocusNode ? _skipOn : _nextOn) node.requestFocus();
    });
  }

  void _releaseCueFocus(FocusNode node) {
    if (!node.hasFocus) return;
    if (_controlsVisible) {
      _progressFocusNode.requestFocus();
    } else {
      _rootFocusNode.requestFocus();
    }
  }

  void _runCue() {
    if (_nextOn) {
      _playNext();
    } else if (_skipOn) {
      _skipIntro();
    }
  }

  void _skipIntro() {
    setState(() => _skipDone = true);
    _updateCues();
    if (_duration <= _introSkipTo) return;
    _bufferNote = '正在跳过片头';
    _seekTo(_introSkipTo);
  }

  void _cancelAutoNext() {
    setState(() => _nextCancelled = true);
    _updateCues();
    SbToast.show(
      '已取消自动播放下一集',
      icon: Icons.playlist_remove_rounded,
      tone: SbTone.neutral,
    );
  }

  /// 播到头时处理连播或显示播完面板；返回 true 表示已切集，不再操作旧视频。
  bool _checkAutoAdvance() {
    if (!mounted || _castHold || _autoAdvancing || _ended || _error != null) {
      return false;
    }
    if (!_started || _duration <= Duration.zero) return false;
    final left = _duration - _position;
    final completed =
        left <= const Duration(milliseconds: 400) ||
        (!_playing &&
            !_userPaused &&
            !_buffering &&
            left <= const Duration(seconds: 3));
    if (!completed) return false;
    if (_nextOn) {
      _autoAdvancing = true;
      _playNext();
      return true;
    }
    _setEnded();
    return false;
  }

  void _playNext() => _stepEpisode(1);

  void _stepEpisode(int delta) {
    final target = delta > 0 ? _nextPlayableIndex : _previousPlayableIndex;
    if (target == null) {
      final count = _groups[_groupIndex].length;
      _showControls();
      SbToast.show(
        count <= 1
            ? '这部影片没有其他集'
            : delta > 0 && _episodeIndex < count - 1
            ? '后面没有可播放的剧集'
            : delta < 0 && _episodeIndex > 0
            ? '前面没有可播放的剧集'
            : delta > 0
            ? '已经是最后一集'
            : '已经是第一集',
        icon: Icons.format_list_bulleted_rounded,
        tone: SbTone.neutral,
      );
      return;
    }
    _switchEpisode(_groupIndex, target);
    SbToast.show(
      _current.name,
      icon: Icons.playlist_play_rounded,
      tone: SbTone.neutral,
    );
  }

  // ── 控件显隐 ──

  void _focusSoon(FocusNode node) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _layers > 0) return;
      if (node.context != null && node.canRequestFocus) node.requestFocus();
    });
  }

  /// 唤出控件。从隐藏状态唤出、且 [focusTimeline] 时焦点回到时间轴。
  void _showControls({bool focusTimeline = false}) {
    if (_error != null || _ended) return;
    final wasHidden = !_controlsVisible;
    if (wasHidden) setState(() => _controlsVisible = true);
    if (focusTimeline &&
        (wasHidden ||
            _rootFocusNode.hasPrimaryFocus ||
            FocusManager.instance.primaryFocus == null)) {
      _focusSoon(_progressFocusNode);
    }
    _scheduleHide();
  }

  void _toggleControls() {
    if (_layers > 0 || _error != null || _ended || _seekPreview != null) {
      return;
    }
    if (_controlsVisible) {
      _hideControls();
    } else {
      _showControls();
    }
  }

  bool get _focusInControls {
    if (_progressFocusNode.hasFocus || _backFocusNode.hasFocus) return true;
    return _actionNodes.values.any((n) => n.hasFocus);
  }

  void _hideControls() {
    if (_layers > 0 || _seekPreview != null || _error != null || _ended) {
      return;
    }
    _hideTimer?.cancel();
    final moveFocus = _focusInControls;
    if (_controlsVisible) setState(() => _controlsVisible = false);
    // 卡片上的焦点保留（隐藏控件时卡片仍在）
    if (moveFocus || FocusManager.instance.primaryFocus == null) {
      _rootFocusNode.requestFocus();
    }
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    if (!_playing ||
        _buffering ||
        _progressEvidence.isArmed ||
        _layers > 0 ||
        _seekPreview != null ||
        _error != null ||
        _ended) {
      return;
    }
    _hideTimer = Timer(_autoHideDelay, () {
      if (mounted) _hideControls();
    });
  }

  void _onMouseExit(PointerExitEvent _) => _scheduleHide();

  void _onPointerSignal(PointerSignalEvent event) {
    if (_layers > 0) return;
    if (event is PointerScrollEvent) {
      final delta = event.scrollDelta.dy > 0 ? -0.05 : 0.05;
      _setVolume(_volume + delta, indicator: true);
      _showControls();
    }
  }

  void _togglePlay() {
    if (!_engineHasCurrentMedia || _error != null || _ended) return;
    final willPlay = !_playing;
    _userPaused = !willPlay;
    if (willPlay && _castHold && !_started) {
      // 投屏可能接管了尚未起播的剧集，回到本机后重新确认播放时钟。
      _armStuckTimer(
        expectedPosition: Duration(milliseconds: _playbackResume.positionMs),
      );
    }
    if (willPlay) _castHold = _castRelease = false;
    _engine.playOrPause();
    setState(() {
      _flashPlaying = willPlay;
      _flashSerial++;
    });
    _showControls();
  }

  // ── 预览式快进 ──

  void _clearSeekState() {
    _commitTimer?.cancel();
    _seekPreview = null;
    _seekKey = null;
    _seekRepeatCount = 0;
  }

  /// 按住时只移动预览点和气泡，步长 10 → 30 → 60 秒逐级加速；松手 0.65 秒
  /// 后或按 OK 才真正跳转。
  void _previewSeek(
    bool forward,
    LogicalKeyboardKey key, {
    bool repeat = false,
  }) {
    if (_duration <= Duration.zero || _error != null || _ended) return;
    // 取消预览后忽略仍然按住的方向键重复事件，直到下一次重新按下。
    if (repeat && _seekKey != key) return;
    if (!repeat || forward != _seekForward) _seekRepeatCount = 0;
    _seekKey = key;
    _seekForward = forward;
    final step = playerSeekStep(_seekRepeatCount++);
    final target =
        ((_seekPreview ?? _position).inMilliseconds +
                (forward ? step : -step) * 1000)
            .clamp(0, math.max(0, _duration.inMilliseconds - 1000))
            .toInt();
    _commitTimer?.cancel();
    _hideTimer?.cancel();
    final wasHidden = !_controlsVisible;
    setState(() {
      _controlsVisible = true;
      _seekPreview = Duration(milliseconds: target);
    });
    final inRow = _focusedActionId() != null;
    if (!_progressFocusNode.hasFocus && (!inRow || wasHidden)) {
      _progressFocusNode.requestFocus();
      _focusSoon(_progressFocusNode);
    }
  }

  void _scheduleCommit() {
    _commitTimer?.cancel();
    if (_seekPreview == null) return;
    _commitTimer = Timer(playerSeekCommitDelay, _commitSeek);
  }

  void _commitSeek() {
    final target = _seekPreview;
    setState(() {
      _clearSeekState();
      _seeking = false;
    });
    if (target != null && (target - _position).abs() > Duration.zero) {
      // 往回跳出片尾倒计时范围时，重新允许自动下一集
      if (_duration - target > _outroCountdown) _nextCancelled = false;
      _bufferNote = '正在缓冲';
      _seekTo(target);
    }
    _scheduleHide();
  }

  void _cancelSeek() {
    if (_seekPreview == null && _seekKey == null) return;
    setState(() {
      _clearSeekState();
      _seeking = false;
    });
    _scheduleHide();
  }

  // ── 抽屉 ──

  /// 打开右侧抽屉（抽屉是盖在播放器上面的路由，返回键关闭）。
  Future<void> _openDrawer(WidgetBuilder builder) async {
    if (!mounted) return;
    _cancelSeek();
    _hideTimer?.cancel();
    setState(() {
      _layers++;
      if (_error == null && !_ended) _controlsVisible = true;
    });
    try {
      await showSbDrawer<void>(
        context,
        builder: (ctx) => ValueListenableBuilder<int>(
          valueListenable: _layerRevision,
          builder: (ctx, _, _) => mounted ? builder(ctx) : const SizedBox(),
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _layers--);
        if (_layers == 0) {
          _drawerClosing = false;
          _scheduleHide();
          // 抽屉关上后焦点回到打开它的按钮；控件隐藏时打开的回到时间轴
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _layers > 0) return;
            final primary = FocusManager.instance.primaryFocus;
            if (_error != null || _ended) {
              if (primary == null || primary.context == null) {
                _focusPanelSoon();
              }
              return;
            }
            if (!_focusOnPlayerControl && _controlsVisible) {
              _progressFocusNode.requestFocus();
            }
          });
        }
      }
    }
  }

  void _exitPlayer() {
    _hideTimer?.cancel();
    setState(() => _allowExit = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && context.canPop()) context.pop(_playbackResume);
    });
  }

  /// 返回键：取消预览 → 取消自动下一集 → 收起控件 → 退出
  void _handleBack() {
    if (_seekPreview != null) {
      _cancelSeek();
    } else if (_nextOn) {
      _cancelAutoNext();
    } else if (_error != null || _ended) {
      _exitPlayer();
    } else if (_controlsVisible) {
      _hideControls();
    } else if (_isFullscreen && !PlatformService.isTv) {
      _toggleFullscreen();
    } else {
      _exitPlayer();
    }
  }

  static String _qualityLabel(VideoQuality q) {
    if (q.isAuto) return '自动';
    final h = q.height ?? 0;
    if (h >= 2160) return '4K';
    if (h >= 1080) return '1080P';
    if (h >= 720) return '720P';
    if (h >= 480) return '480P';
    if (h >= 360) return '360P';
    return '${h}P';
  }

  /// 1.0×、1.25×（设计稿 speedLabel）
  static String _speedLabel(double s) {
    if (s == s.truncateToDouble()) return '${s.toStringAsFixed(1)}×';
    return '$s×';
  }

  // ── 历史记录 ──

  // ── 投屏 ──

  Future<PlayableUrl> _castUrl(Episode episode) async {
    if (!canPlayEpisode(_site, episode)) {
      throw const FormatException('当前剧集没有可播放的地址');
    }
    if (!_site.isJar) return (url: episode.url, headers: episode.headers);
    final r = await ref
        .read(cmsApiProvider)
        .resolvePlayUrl(
          site: _site,
          flag: episode.sourceFlag,
          rawUrl: episode.url,
        );
    return (url: r.url, headers: r.headers);
  }

  /// 本机只保存已经确认起播的实际进度；投屏期间由电视的回报独占写入。
  void _saveHistory() {
    if (_castHold ||
        !_engineHasCurrentMedia ||
        _openingEpisode ||
        !_started ||
        _resumePositionMs > 0) {
      return;
    }
    _writeHistory(_episodeIndex, _position, _duration);
  }

  void _writeHistory(int index, Duration position, Duration duration) {
    final durationMs = duration.inMilliseconds;
    if (durationMs <= 0 || position.inMilliseconds <= 0) return;
    final group = _groups[_groupIndex];
    if (index < 0 || index >= group.length) return;
    final positionMs = math.min(position.inMilliseconds, durationMs);
    final last = _lastHistory;
    if (last != null &&
        last.episodeIndex == index &&
        last.positionMs == positionMs &&
        last.durationMs == durationMs) {
      return;
    }
    final history = WatchHistory(
      videoId: _videoId,
      siteKey: _site.key,
      title: widget.videoTitle,
      cover: widget.cover,
      episodeName: group[index].name,
      episodeIndex: index,
      groupIndex: _groupIndex,
      positionMs: positionMs,
      durationMs: durationMs,
      updatedAt: DateTime.now(),
      category: _category,
    );
    _lastHistory = history;
    unawaited(
      _historyStorage.save(history).catchError((Object error) {
        if (identical(_lastHistory, history)) _lastHistory = null;
        debugPrint('保存观看进度失败：$error');
      }),
    );
  }

  /// 投屏接管：本机停下，还在打开的这一集打开后也不播；[release] 时（电视上
  /// 收到投屏）把原生播放器也放掉，硬件解码器让给投屏播放页。按播放继续。
  void _holdForCast({bool release = false}) {
    _saveHistory();
    _castHold = true;
    _castRelease = _castRelease || release;
    _userPaused = true;
    // 停着不算卡住：别在投屏期间报「加载超时」
    _errorTimer?.cancel();
    _disarmStuckTimer();
    _parkEngine();
  }

  void _parkEngine() {
    final engine = _engine;
    if (_castRelease && engine is SuspendableEngine) {
      final suspendable = engine as SuspendableEngine;
      unawaited(suspendable.suspend().catchError((Object _) {}));
      return;
    }
    unawaited(engine.pause().catchError((Object _) {}));
  }

  /// 「投屏」：选好设备后本机暂停，投屏控制页退出时从电视停下的地方接着
  Future<void> _openCast() async {
    final queue = PublicCastQueue(
      title: widget.videoTitle,
      cover: widget.cover.startsWith('http') ? widget.cover : null,
      episodes: _groups[_groupIndex],
      resolveEpisode: _castUrl,
      save: _writeHistory,
    );
    final result = await startCasting(
      context,
      queue: queue,
      index: _episodeIndex,
      position: _position,
      autoNext: _playerSettings.autoNext,
      onPicked: _holdForCast,
    );
    if (result == null || !mounted) return;
    if (result.index != _episodeIndex) {
      // 历史里已经是电视上放到的那一集，不要用本机的旧进度盖掉；换过去后
      // 停在那个位置，按播放再继续
      _switchEpisode(_groupIndex, result.index, saveHistory: false);
      _resumePositionMs = result.position.inMilliseconds;
      _holdForCast();
      return;
    }
    if (_engineHasCurrentMedia && result.position > Duration.zero) {
      _resumePositionMs = 0;
      _resumeSeekRequested = false;
      setState(() => _position = result.position);
      _publishProgressState();
      _expectRecoveryAt(result.position);
      unawaited(_engine.seek(result.position));
    }
  }

  // ── 键盘 / 遥控器事件 ──

  String? _focusedActionId() {
    for (final id in _actionIds) {
      if (_actionNode(id).hasFocus) return id;
    }
    return null;
  }

  void _nudge(TraversalDirection direction) =>
      SbFocusRegistry.nudgePrimary(direction);

  bool _isPlayKey(LogicalKeyboardKey key) =>
      SbKeys.isPlayPause(key) ||
      key == LogicalKeyboardKey.space ||
      key == LogicalKeyboardKey.keyP;

  bool _isMenuKey(LogicalKeyboardKey key) =>
      SbKeys.isMenu(key) || key == LogicalKeyboardKey.keyM;

  bool _isSeekKey(LogicalKeyboardKey key) =>
      key == LogicalKeyboardKey.mediaFastForward ||
      key == LogicalKeyboardKey.mediaRewind;

  KeyEventResult _handleKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (event is KeyUpEvent) {
      if (key == _seekKey) {
        // 松手 0.65 秒后才跳转，期间再按继续累加
        _seekKey = null;
        _scheduleCommit();
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final repeat = event is KeyRepeatEvent;
    if (SbKeys.isBack(key) || SbKeys.isBackspace(key)) {
      if (!repeat) _handleBack();
      return KeyEventResult.handled;
    }
    if (_error != null || _ended) return _handlePanelKey(key, repeat);
    if (_isPlayKey(key)) {
      if (!repeat) _togglePlay();
      return KeyEventResult.handled;
    }
    if (_isMenuKey(key)) {
      if (!repeat) _openSettings();
      return KeyEventResult.handled;
    }
    if (SbKeys.isNextTrack(key) || SbKeys.isPrevTrack(key)) {
      if (!repeat) _stepEpisode(SbKeys.isNextTrack(key) ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (_isSeekKey(key)) {
      _previewSeek(
        key == LogicalKeyboardKey.mediaFastForward,
        key,
        repeat: repeat,
      );
      return KeyEventResult.handled;
    }

    final dir = SbKeys.direction(key);
    final ok = SbKeys.isOk(key);
    if (dir == null && !ok) return KeyEventResult.ignored;
    final horizontal =
        dir == TraversalDirection.left || dir == TraversalDirection.right;
    final forward = dir == TraversalDirection.right;
    final onTimeline = _progressFocusNode.hasFocus;
    final onCue = _skipFocusNode.hasFocus || _nextFocusNode.hasFocus;
    final cueShown = _skipOn || _nextOn;

    // 卡片出现时，焦点在时间轴上或控件隐藏，OK 执行卡片（不会变成暂停）
    if (ok &&
        cueShown &&
        _seekPreview == null &&
        !onCue &&
        (onTimeline || !_controlsVisible)) {
      if (!repeat) _runCue();
      return KeyEventResult.handled;
    }

    if (!_controlsVisible) {
      if (horizontal) {
        _previewSeek(forward, key, repeat: repeat);
      } else if (!repeat && !onCue) {
        // OK 和上下只唤出控件，不触发任何按钮
        _showControls(focusTimeline: true);
      } else if (!repeat &&
          onCue &&
          (dir == TraversalDirection.down || dir == TraversalDirection.up)) {
        // 焦点在卡片上时上下键也只唤出控件，焦点回到时间轴
        _showControls(focusTimeline: true);
      }
      return KeyEventResult.handled;
    }
    _scheduleHide();

    if (onCue) {
      if (horizontal) {
        _previewSeek(forward, key, repeat: repeat);
      } else if (dir == TraversalDirection.down) {
        _progressFocusNode.requestFocus();
      } else if (dir == TraversalDirection.up) {
        _nudge(TraversalDirection.up);
      }
      // OK 交给卡片自己（松键时执行）
      return ok ? KeyEventResult.ignored : KeyEventResult.handled;
    }

    if (onTimeline) {
      if (horizontal) {
        _previewSeek(forward, key, repeat: repeat);
      } else if (ok) {
        if (!repeat) {
          if (_seekPreview != null) {
            _commitSeek();
          } else {
            _togglePlay();
          }
        }
      } else if (dir == TraversalDirection.up) {
        // 离开时间轴取消预览，避免随后松开方向键时误跳转
        _cancelSeek();
        // 上键只走到「跳过片头 / 下一集」卡片；返回按钮留给鼠标和触屏
        final cue = _nextOn
            ? _nextFocusNode
            : _skipOn
            ? _skipFocusNode
            : null;
        if (cue != null) {
          cue.requestFocus();
        } else {
          _nudge(TraversalDirection.up);
        }
      } else if (dir == TraversalDirection.down) {
        _cancelSeek();
        final ids = _actionIds;
        _actionNode(
          ids.contains(_lastAction) ? _lastAction : ids.first,
        ).requestFocus();
      }
      return KeyEventResult.handled;
    }

    final actionId = _focusedActionId();
    if (actionId != null) {
      if (_seekPreview != null && !horizontal) _cancelSeek();
      final ids = _actionIds;
      final index = ids.indexOf(actionId);
      if (horizontal) {
        final next = index + (forward ? 1 : -1);
        if (next < 0 || next >= ids.length) {
          _nudge(dir!);
        } else {
          _actionNode(ids[next]).requestFocus();
        }
        return KeyEventResult.handled;
      }
      if (dir == TraversalDirection.up) {
        _progressFocusNode.requestFocus();
        return KeyEventResult.handled;
      }
      if (dir == TraversalDirection.down) {
        _nudge(TraversalDirection.down);
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }

    // 焦点在别处（返回按钮、控件刚唤出）：先回到时间轴
    if (_backFocusNode.hasFocus && ok) return KeyEventResult.ignored;
    if (!repeat) _progressFocusNode.requestFocus();
    return KeyEventResult.handled;
  }

  /// 失败 / 播完面板：左右在按钮之间移动，OK 由按钮自己处理
  KeyEventResult _handlePanelKey(LogicalKeyboardKey key, bool repeat) {
    if (_isPlayKey(key) || _isMenuKey(key)) return KeyEventResult.handled;
    final dir = SbKeys.direction(key);
    final ok = SbKeys.isOk(key);
    if (dir == null && !ok) return KeyEventResult.ignored;
    final ids = _error != null ? _errorIds : _endIds;
    FocusNode nodeOf(String id) =>
        _error != null ? _errorNode(id) : _endNode(id);
    final index = ids.indexWhere((id) => nodeOf(id).hasFocus);
    if (index < 0) {
      if (!repeat) nodeOf(ids.first).requestFocus();
      return KeyEventResult.handled;
    }
    if (ok) return KeyEventResult.ignored;
    if (dir == TraversalDirection.left || dir == TraversalDirection.right) {
      final next = index + (dir == TraversalDirection.right ? 1 : -1);
      if (next < 0 || next >= ids.length) {
        _nudge(dir!);
      } else {
        nodeOf(ids[next]).requestFocus();
      }
    } else {
      _nudge(dir!);
    }
    return KeyEventResult.handled;
  }

  // ── Build ──

  @override
  Widget build(BuildContext context) {
    final metrics = _PlayerMetrics.of(context);
    final showControls = _controlsVisible && _error == null && !_ended;
    final paused = !_playing && _started && _error == null && !_ended;
    final fade = context.sbDur(const Duration(milliseconds: 450));
    // 播放器里空格是播放 / 暂停，不当 OK
    return SbSpacePlays(
      child: PopScope(
        // 所有返回都走 _handleBack，退出时带上续播位置
        canPop: _allowExit,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _handleBack();
        },
        child: Material(
          color: Colors.black,
          child: Focus(
            focusNode: _rootFocusNode,
            autofocus: true,
            onKeyEvent: _handleKey,
            child: Listener(
              onPointerSignal: _onPointerSignal,
              child: MouseRegion(
                onEnter: (_) => _showControls(),
                onHover: (_) => _showControls(),
                onExit: _onMouseExit,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _toggleControls,
                  onSecondaryTapUp: _isDesktopPlatform
                      ? (_) => _openSettings()
                      : null,
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      Positioned.fill(child: _videoSurface),
                      if (_danmaku.available)
                        Positioned.fill(
                          child: DanmakuLayer(
                            controller: _danmaku,
                            clock: _danmakuClock,
                            hidden: _error != null || _ended,
                          ),
                        ),
                      // 暂停时画面压暗一点
                      IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: paused ? 1 : 0,
                          duration: fade,
                          child: const ColoredBox(color: Color(0x4D000000)),
                        ),
                      ),
                      // 上下渐变压暗，控件收起时一起淡出
                      IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: showControls ? 1 : 0,
                          duration: context.sbDur(
                            const Duration(milliseconds: 600),
                          ),
                          child: const _PlayerShade(),
                        ),
                      ),
                      ExcludeFocus(
                        excluding: !showControls,
                        child: IgnorePointer(
                          ignoring: !showControls,
                          child: _buildControls(metrics, showControls),
                        ),
                      ),
                      ..._buildCues(metrics),
                      Center(
                        child: _CenterFlash(
                          serial: _flashSerial,
                          playing: _flashPlaying,
                        ),
                      ),
                      if (_error == null && !_ended)
                        IgnorePointer(
                          child: ValueListenableBuilder<_LoadingUiState>(
                            valueListenable: _loadingState,
                            builder: (context, loading, _) => _BufferPill(
                              loading: loading,
                              sourceName: _sourceName,
                            ),
                          ),
                        ),
                      Positioned(
                        top: metrics.top + 80,
                        right: metrics.padRight,
                        child: IgnorePointer(
                          child: _VolumePill(
                            visible: _volumeShown,
                            volume: _volume,
                          ),
                        ),
                      ),
                      if (_error != null) _buildError(metrics),
                      if (_ended) _buildEnded(metrics),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 当前正在缓冲的秒数（已开始播放但 re-buffer、或首次加载）。
  /// `_buffStartAt` 为 null 时返回 0。
  int _bufferingSeconds() {
    final start = _buffStartAt;
    if (start == null) return 0;
    return DateTime.now().difference(start).inSeconds;
  }

  static String _fmt(Duration d) {
    if (d.isNegative) d = Duration.zero;
    final h = d.inHours;
    final m = d.inMinutes.remainder(60);
    final s = d.inSeconds.remainder(60);
    if (h > 0) {
      return '$h:'
          '${m.toString().padLeft(2, '0')}:'
          '${s.toString().padLeft(2, '0')}';
    }
    return '${m.toString().padLeft(2, '0')}:${s.toString().padLeft(2, '0')}';
  }
}
