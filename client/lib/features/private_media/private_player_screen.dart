import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/platform/platform_service.dart';
import '../../data/danmaku/danmaku_api.dart';
import '../../data/local/danmaku_settings.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/playback_sync.dart';
import '../../data/private_media/relay.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart'
    show playerSettingsStorageProvider;
import '../player/danmaku/danmaku_controller.dart';
import '../player/danmaku/danmaku_layer.dart';
import '../player/danmaku/danmaku_panel.dart';
import '../player/engine/video_engine.dart';
import '../player/engine/video_engine_factory.dart';
import '../player/player_buffering.dart';
import '../player/player_open_ring.dart';
import '../player/player_seek_bar.dart';
import '../player/playback_takeover.dart';
import '../cast/cast_control_screen.dart';
import 'private_cast_queue.dart';

part 'private_player_panels.dart';

/// 私人服务器上一集的弹幕查询。剧集带上「剧名 S01E05」先按文件名认（能认出
/// 季），认不出再按剧名 + 集数搜；电影按片名搜；WebDAV 文件只有文件名。
@visibleForTesting
DanmakuQuery privateDanmakuQuery(PrivateItem item) {
  String two(int n) => n.toString().padLeft(2, '0');
  final series = item.seriesName?.trim() ?? '';
  return switch (item.kind) {
    MediaKind.episode when series.isNotEmpty => DanmakuQuery(
      title: DanmakuQuery.cleanTitle(series),
      episode: item.episode,
      fileName: item.episode == null
          ? null
          : '$series S${two(item.season ?? 1)}E${two(item.episode!)}',
    ),
    MediaKind.movie => DanmakuQuery(title: DanmakuQuery.cleanTitle(item.title)),
    _ => DanmakuQuery(title: '', fileName: item.title),
  };
}

/// `/private-player` 的参数。剧集页把这一季的分集一起传进来（选集、上下集、
/// 自动播放下一集）；其他入口只传一个片子。
typedef PrivatePlayback = ({
  PrivateConnection connection,
  PrivateItem item,
  List<PrivateItem> episodes,
});

/// 路由 extra → 播放参数；只有一个片子的旧写法 `(connection:, item:)` 也认。
PrivatePlayback? privatePlaybackOf(Object? extra) => switch (extra) {
  (
    connection: final PrivateConnection connection,
    item: final PrivateItem item,
  ) =>
    (connection: connection, item: item, episodes: const <PrivateItem>[]),
  final PrivatePlayback playback => playback,
  _ => null,
};

final privatePlayerEngineFactoryProvider = Provider(
  (_) => createPrivateVideoEngine,
);

typedef PrivatePlayerRelay = ({Uri uri, Future<void> Function() close});

final privatePlayerRelayProvider = Provider((_) => _openRelay);
Future<PrivatePlayerRelay> _openRelay(
  Uri base,
  Uri media,
  Map<String, String> headers,
) async {
  final relay = await PrivateRelay.start(base, media, headers);
  return (uri: relay.uri, close: relay.close);
}

/// Checkpoints and server events are each FIFO. An unavailable server must not
/// hold local writes hostage, and an older progress request must not overtake stop.
class _Session {
  _Session(
    this.adapter,
    this.item,
    this.stream,
    this.checkpoint,
    this.refresh,
    this.sync,
    this.account,
  ) : duration = item.duration;
  final PrivatePlaybackSync sync;
  final String account;
  final PrivateAdapter adapter;
  final PrivateItem item;
  final PrivateStream stream;
  final Future<void> Function(PrivateItem) checkpoint;
  final VoidCallback refresh;
  final listeners = <StreamSubscription<dynamic>>[];
  final mediaReady = Completer<void>();
  bool userPaused = false;
  Future<void> _local = Future.value(), _remote = Future.value();
  Future<void> commands = Future.value();
  VideoEngine? engine;
  PrivatePlayerRelay? relay;
  Widget? surface;
  Duration position = Duration.zero, duration;
  Duration? seekAnchor;
  bool seekingBack = false, started = false, paused = false, seeking = false;
  int _pendingReports = 0;

  // 这个文件自带的字幕、音轨（换一集就是新的会话，列表跟着清空）
  List<SubtitleChoice> subtitles = const [];
  SubtitleChoice? subtitle = const SubtitleChoice.auto();
  List<AudioChoice> audios = const [];
  AudioChoice? audio;

  void publish(ReportEvent event, {bool periodic = false}) {
    if (!started) return;
    final snapshot = item.at(position, duration);
    final wasPaused = paused;
    // Don't accumulate ticks to replay when a stalled connection recovers.
    if (!periodic || _pendingReports == 0) {
      _pendingReports++;
      _remote = _remote.then((_) async {
        await _bestEffort(
          () =>
              adapter.report(item, stream, event, snapshot.position, wasPaused),
        );
        _pendingReports--;
      });
    }
    if (event != ReportEvent.start) {
      _local = _local.then((_) => _bestEffort(() => checkpoint(snapshot)));
    }
  }

  Future<void> finish() async {
    if (!mediaReady.isCompleted) mediaReady.complete();
    publish(ReportEvent.stop);
    final writes = Future.wait<void>([_local, _remote]).then<void>((_) {});
    if (started) sync.finishing(account, writes);
    for (final listener in listeners) {
      unawaited(listener.cancel());
    }
    // Close the socket even when open() is still waiting for its first bytes.
    final drained =
        Future.wait([
          if (relay case final r?) _bestEffort(r.close),
          if (engine case final e?) _bestEffort(e.dispose),
          writes,
        ]).then((_) {
          if (started) refresh();
        });
    // Returning to the library must not depend on a NAS replying. Commit
    // locally first; the eventual server stop refreshes server-backed lists too.
    await _local;
    await drained.timeout(
      const Duration(seconds: 2),
      onTimeout: () {
        if (started) refresh();
      },
    );
  }
}

Future<void> _bestEffort(Future<void> Function() action) async {
  try {
    await action();
  } catch (_) {
    // No raw transport/engine errors here: they can contain credentials or URLs.
  }
}

class PrivatePlayerScreen extends ConsumerStatefulWidget {
  const PrivatePlayerScreen({
    super.key,
    required this.connection,
    required this.item,
    this.episodes = const [],
  });
  final PrivateConnection connection;
  final PrivateItem item;

  /// 同一季的分集（按集数排好）。不止一集且包含 [item] 时显示选集、上下集。
  final List<PrivateItem> episodes;

  /// 有播放器在前台（包括正在进场）。快速双击片子时第二下不能再叠一个播放器：
  /// 两个会同时出声、各自向服务器上报进度。
  static bool get showing => _PrivatePlayerScreenState._showing.isNotEmpty;

  @override
  ConsumerState<PrivatePlayerScreen> createState() =>
      _PrivatePlayerScreenState();
}

class _PrivatePlayerScreenState extends ConsumerState<PrivatePlayerScreen>
    with WidgetsBindingObserver {
  final _root = FocusNode(debugLabel: 'privatePlayer:screen');
  final _play = FocusNode(debugLabel: 'privatePlayer:play');
  final _retry = FocusNode(debugLabel: 'privatePlayer:retry');
  final _back = FocusNode(debugLabel: 'privatePlayer:back');
  final _seekNode = FocusNode(debugLabel: 'privatePlayer:seek');

  /// 左右键、快进键、拖动进度条：先预览，松手后才跳转
  late final _seekBar = PlayerSeekController(
    onCommit: (target) => unawaited(_seekTo(target)),
  )..addListener(_onSeekPreview);
  _Session? _session;
  Future<void> _finished = Future.value();
  Timer? _timer, _hide, _openTimeout, _seekHintTimer;
  int _generation = 0;
  bool _controls = false,
      _foreground = true,
      _exiting = false,
      _seekHint = false;
  bool _buffering = false;
  bool _ended = false, _replayFromStart = false;

  // 投屏中：本机会话已经结束，前后台切换不重新打开
  bool _casting = false;

  // 电视上收到投屏时还没开始放：开始放时马上停下
  bool _pauseOnStart = false;
  String? _error;

  /// 投屏回来：下一次打开从电视停下的地方接着放（只用一次）
  Duration? _resumeOverride;

  /// 打开到了哪一步（加载界面的百分比跟着它走）
  _OpenStage _stage = _OpenStage.preparing;

  /// 正在播放的这一集（播放器里换集时和 widget.item 不同）
  late PrivateItem _item = widget.item;

  // 倍速、音量跟着播放器走，换集后保留
  double _speed = 1, _volume = 1;

  // 弹幕（设置里填了弹幕服务器才有入口），换集后跟着换
  late final DanmakuController _danmaku;
  final _danmakuClock = DanmakuClock();

  // 打开着的抽屉层数；有抽屉时控件不自动隐藏
  int _layers = 0;
  bool _drawerClosing = false;
  final _layerRevision = ValueNotifier(0);

  static final _showing = <_PrivatePlayerScreenState>{};

  /// 给 `private_player_panels.dart` 里的扩展用（扩展不能直接调 setState）
  void _redraw([VoidCallback? change]) => setState(change ?? () {});

  @override
  void initState() {
    super.initState();
    _showing.add(this);
    WidgetsBinding.instance.addObserver(this);
    _awake(true);
    _danmaku = DanmakuController(
      settings: ref.read(danmakuSettingsProvider),
      api: ref.read(danmakuApiProvider),
    )..addListener(_onDanmaku);
    ref.listenManual(danmakuApiProvider, (_, api) => _danmaku.api = api);
    // 电视上收到投屏：先停下这里，原生播放器也放掉
    ref.listenManual(playbackTakeoverProvider, (_, _) => _yieldToCast());
    unawaited(_open());
  }

  void _onDanmaku() {
    if (!mounted) return;
    setState(() {});
    _layerRevision.value++;
  }

  /// 弹幕跟着片子走：暂停、缓冲时停住，倍速时一起快
  void _syncDanmakuClock() {
    final s = _session;
    _danmakuClock.update(
      playing: s != null && s.started && !s.paused && !_buffering,
      rate: _speed,
    );
  }

  void _awake(bool on) {
    unawaited(_bestEffort(() => WakelockPlus.toggle(enable: on)));
    unawaited(PlatformService.setKeepScreenOn(on));
  }

  @override
  void didUpdateWidget(PrivatePlayerScreen old) {
    super.didUpdateWidget(old);
    if (widget.connection != old.connection || widget.item.id != old.item.id) {
      _item = widget.item;
      _replayFromStart = false;
      unawaited(_open());
    }
  }

  void _focusAfter(FocusNode node, int generation) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          !_exiting &&
          generation == _generation &&
          node.context?.mounted == true) {
        node.requestFocus();
      }
    });
  }

  Future<void> _retire() {
    _seekBar.cancel();
    ++_generation;
    _timer?.cancel();
    _hide?.cancel();
    _openTimeout?.cancel();
    _seekHintTimer?.cancel();
    _seekHint = false;
    final s = _session;
    _session = null;
    _danmakuClock.update(playing: false);
    if (s != null) _finished = s.finish();
    return _finished;
  }

  Future<void> _open() async {
    final previous = _retire();
    final generation = _generation;
    final override = _resumeOverride;
    _resumeOverride = null;
    bool current() =>
        mounted && !_exiting && _foreground && generation == _generation;
    setState(() {
      _error = null;
      _ended = _buffering = _controls = false;
      _stage = _OpenStage.preparing;
    });
    _danmakuClock.update(position: Duration.zero, playing: false);
    // 先看服务器自己有没有（弹幕插件、同名 .xml），没有再问弹幕服务器
    final item = _item;
    final adapter = ref.read(privateAdapterProvider(widget.connection));
    unawaited(
      _danmaku.load(
        privateDanmakuQuery(item),
        local: () => privateDanmaku(adapter, item),
      ),
    );
    _focusAfter(_back, generation);
    await previous;
    if (!current()) return;
    var decoding = false;
    _openTimeout = Timer(const Duration(seconds: 30), () {
      if (current()) _fail('读取超时，请检查私人服务器连接后重试。');
    });
    try {
      final connection = widget.connection, item = _item;
      final store = ref.read(privateStoreProvider);
      final adapter = ref.read(privateAdapterProvider(connection));
      final sync = ref.read(privatePlaybackSyncProvider);
      await sync.settled(connection.id);
      if (!current()) return; // Left / retried while the previous stop drained.
      setState(() => _stage = _OpenStage.resolving);
      final stream = await adapter.resolve(item);
      if (!current()) return;
      final revision = ref.read(
        privateCatalogRevisionProvider(connection.id).notifier,
      );
      final s = _Session(
        adapter,
        item,
        stream,
        (it) => store.checkpoint(connection.id, it),
        () {
          // A forced route removal may finish writing after the widget unmounts.
          // The notifier belongs to the provider scope, not to this widget's ref.
          if (revision.mounted) revision.state++;
        },
        sync,
        connection.id,
      );
      _session = s;
      PrivateItem? local;
      if (connection.kind == PrivateKind.webdav) {
        local =
            store
                .history(connection.id)
                .where((it) => it.id == item.id)
                .firstOrNull ??
            item;
        if (s.duration <= Duration.zero) s.duration = local.duration;
      }
      setState(() => _stage = _OpenStage.connecting);
      final relay = await ref.read(privatePlayerRelayProvider)(
        adapter.requestRoot,
        stream.url,
        adapter.headers,
      );
      if (!current()) {
        await relay.close();
        return;
      }
      s.relay = relay;
      decoding = true;
      setState(() => _stage = _OpenStage.loading);
      final engine = ref.read(privatePlayerEngineFactoryProvider)(
        hardwareDecode: ref.read(playerSettingsStorageProvider).hardwareDecode,
        sessionUri: relay.uri,
      );
      s.engine = engine;
      s.surface = engine.buildVideoView();
      final startup = PlaybackProgressEvidence();
      s.listeners.addAll([
        engine.errorStream.listen((_) {
          // A sleeping device can lose its decoder or the NAS socket. Keep
          // retry reachable on resume, without autoplaying a manually paused file.
          if (_session == s) _fail(_decodeError);
        }),
        engine.durationStream.listen((d) {
          if (!current() || d <= Duration.zero) return;
          if (!s.mediaReady.isCompleted) s.mediaReady.complete();
          if (s.duration != d) setState(() => s.duration = d);
        }),
        engine.positionStream.listen((p) {
          if (!current()) return;
          if (p > Duration.zero && !s.mediaReady.isCompleted) {
            s.mediaReady.complete();
          }
          if (s.seeking || p.isNegative) return;
          if (!s.started) {
            // Metadata only unlocks the seek; its landing position is not a
            // ticking clock. Ignore stale pre-seek samples (including 0).
            if (p < s.position || !startup.observe(p)) return;
            s.started = true;
            _replayFromStart = false;
            s.publish(ReportEvent.start);
            _openTimeout?.cancel();
            _timer = Timer.periodic(const Duration(seconds: 10), (_) {
              if (current() && !s.paused) {
                s.publish(ReportEvent.progress, periodic: true);
              }
            });
            setState(() {});
            _syncDanmakuClock();
            _focusAfter(_root, generation);
            if (_pauseOnStart) {
              _pauseOnStart = false;
              _parkForCast(s);
            }
          }
          if (p == Duration.zero && s.position > Duration.zero) return;
          // A decoder may still deliver its cached pre-seek position (often 0)
          // after the seek future completes. Never save that as a new checkpoint.
          final anchor = s.seekAnchor;
          if (anchor != null) {
            const tolerance = Duration(seconds: 2);
            if (s.seekingBack
                ? p > anchor + tolerance
                : p < anchor - tolerance) {
              return;
            }
            s.seekAnchor = null;
          }
          final redraw = s.position.inSeconds != p.inSeconds;
          s.position = p;
          _danmakuClock.update(position: p);
          if (_controls && redraw) setState(() {});
        }),
        engine.bufferingStream.listen((b) {
          if (current() && _buffering != b) {
            setState(() => _buffering = b);
            _syncDanmakuClock();
          }
        }),
        engine.completedStream.listen((completed) {
          if (completed && _session == s) _complete(s);
        }),
        engine.subtitlesStream.listen((list) {
          if (current()) setState(() => s.subtitles = list);
        }),
        engine.currentSubtitleStream.listen((choice) {
          if (current()) setState(() => s.subtitle = choice);
        }),
        if (engine case final AudioTrackControl audio) ...[
          audio.audioTracksStream.listen((list) {
            if (current()) setState(() => s.audios = list);
          }),
          audio.currentAudioStream.listen((choice) {
            if (current()) setState(() => s.audio = choice);
          }),
        ],
      ]);
      setState(() {});
      Duration resumeAt() => _replayFromStart
          ? Duration.zero
          : _bounded(
              s,
              override ??
                  local?.resumePosition(fallbackDuration: s.duration) ??
                  stream.position,
            );
      // The decoder starts at the resume point while it loads the file: a
      // seek afterwards costs one more read, a whole redirect chain for some
      // servers.
      final start = resumeAt();
      // Only the ephemeral loopback URI crosses the decoder boundary.
      await engine.open(relay.uri.toString(), start: start);
      if (!current()) return;
      // 换集是新的解码器：沿用这次播放里选过的倍速和音量
      if (_speed != 1) await _bestEffort(() => engine.setRate(_speed));
      if (_volume != 1) await _bestEffort(() => engine.setVolume(_volume));
      if (!current()) return;
      // libmpv's open() selects the playlist entry before it loads the file.
      // Stored metadata is not evidence that the actual decoder can seek yet.
      await s.mediaReady.future;
      if (!current()) return;
      setState(() => _stage = _OpenStage.starting);
      // The decoder's own duration can bound the resume point differently.
      final target = resumeAt();
      if (target != start) {
        await engine.seek(target);
        if (!current()) return;
      }
      s.position = target;
      startup.arm(target);
    } on UnsupportedError catch (_) {
      // The adapter found no direct-play source; its own text is not shown.
      if (current()) _fail(decoding ? _decodeError : _noDirectSource);
    } catch (_) {
      if (current()) _fail(decoding ? _decodeError : _resolveError);
    }
  }

  static const _noDirectSource =
      '服务器没有为这个片子提供可直接播放的原文件。此播放器不会请求服务器转码，请在服务器上准备可直放的版本。';
  static const _resolveError = '读取播放信息失败，请检查服务器连接和账号权限后重试。';
  static const _decodeError =
      '无法读取或解码此文件。可能是服务器把视频跳转到了其他地址（例如网盘直链），或设备不支持它的封装和编码；此播放器不会请求服务器转码。';

  void _complete(_Session s) {
    // EOF can arrive before the last position tick or after a background pause.
    // Retire through the normal path: one stop, one final write fence, no more
    // ticks or decoder callbacks. Unconfirmed starts still publish nothing.
    if (s.duration > Duration.zero) {
      s.position = s.duration;
    } else {
      s.duration = s.position;
    }
    _closeLayers();
    final next = _neighbour(1);
    // 设置 › 播放 › 自动播放下一集
    if (next != null && ref.read(playerSettingsStorageProvider).autoNext) {
      SbToast.show(
        '继续播放 ${_privateEpisodeName(next)}',
        icon: Icons.skip_next_rounded,
        tone: SbTone.neutral,
      );
      _switchEpisode(next);
      return;
    }
    unawaited(_retire());
    setState(() => _ended = true);
    _focusAfter(_play, _generation);
  }

  /// 「投屏」：选好设备后结束本机这一集的会话（上报停止、写进度），由投屏
  /// 接着上报；退出投屏后从电视停下的集和位置重新打开。
  Future<void> _openCast() async {
    final s = _session;
    if (s == null || _exiting) return;
    final connection = widget.connection;
    final store = ref.read(privateStoreProvider);
    final revision = ref.read(
      privateCatalogRevisionProvider(connection.id).notifier,
    );
    final episodes = _hasEpisodes ? widget.episodes : [_item];
    final index = _hasEpisodes ? _episodeIndex : 0;
    final queue = PrivateCastQueue(
      title: _item.seriesName ?? _item.title,
      episodes: episodes,
      adapter: ref.read(privateAdapterProvider(connection)),
      checkpoint: (it) => store.checkpoint(connection.id, it),
      refresh: () {
        if (revision.mounted) revision.state++;
      },
    );
    var handedOver = false;
    final result = await startCasting(
      context,
      queue: queue,
      index: index,
      position: s.position,
      autoNext: ref.read(playerSettingsStorageProvider).autoNext,
      onPicked: () {
        handedOver = true;
        _casting = true;
        unawaited(_retire());
        setState(() => _controls = false);
      },
    );
    _casting = false;
    if (!handedOver || !mounted || _exiting) return;
    final at = result ?? (index: index, position: s.position);
    _item = episodes[at.index];
    _replayFromStart = false;
    _ended = false;
    _resumeOverride = at.position;
    unawaited(_open());
  }

  /// 电视上收到投屏：停在这里，原生播放器放掉（解码器让给投屏播放页）；
  /// 还没开始放的，开始时马上停下。按播放继续。
  void _yieldToCast() {
    final s = _session;
    if (s == null || !s.started) {
      _pauseOnStart = true;
      return;
    }
    _parkForCast(s);
  }

  void _parkForCast(_Session s) {
    if (!s.userPaused) _setUserPaused(true);
    final engine = s.engine;
    if (engine is! SuspendableEngine) return;
    final suspendable = engine as SuspendableEngine;
    s.commands = s.commands.then((_) async {
      if (s == _session) await _bestEffort(suspendable.suspend);
    });
  }

  /// 换一集：结束这一集的会话（上报停止、写进度），再打开那一集。
  void _switchEpisode(PrivateItem episode) {
    if (_exiting || !_foreground) return;
    if (episode.id == _item.id && !_ended && _error == null) return;
    _pauseOnStart = false;
    _item = episode;
    _replayFromStart = false;
    unawaited(_open());
  }

  void _setSpeed(double speed) {
    if (speed == _speed) return;
    setState(() => _speed = speed);
    _syncDanmakuClock();
    final e = _session?.engine;
    if (e != null) unawaited(_bestEffort(() => e.setRate(speed)));
  }

  void _setVolume(double volume) {
    if (volume == _volume) return;
    setState(() => _volume = volume);
    final e = _session?.engine;
    if (e != null) unawaited(_bestEffort(() => e.setVolume(volume)));
  }

  Future<void> _selectSubtitle(SubtitleChoice? choice) async {
    final s = _session;
    final e = s?.engine;
    if (s == null || e == null) return;
    setState(() => s.subtitle = choice);
    try {
      await e.setSubtitle(choice);
    } catch (_) {
      if (s == _session) {
        SbToast.show(
          '字幕切换失败',
          icon: Icons.info_outline_rounded,
          tone: SbTone.warn,
        );
      }
    }
  }

  Future<void> _selectAudio(AudioChoice choice) async {
    final s = _session;
    final e = s?.engine;
    if (s == null || e is! AudioTrackControl) return;
    setState(() => s.audio = choice);
    try {
      await (e as AudioTrackControl).setAudioTrack(choice);
    } catch (_) {
      if (s == _session) {
        SbToast.show(
          '音轨切换失败',
          icon: Icons.info_outline_rounded,
          tone: SbTone.warn,
        );
      }
    }
  }

  /// 播完、出错时关掉还开着的抽屉（里面的选项已经不对了）
  void _closeLayers() {
    if (_layers > 0 && mounted) closeSbLayers(context);
  }

  void _replay() {
    if (!_ended || _exiting || !_foreground) return;
    // Explicit replay opens a fresh server session but starts at zero even if
    // that server still returns an EOF bookmark. Retries preserve this intent.
    _replayFromStart = true;
    unawaited(_open());
  }

  void _fail(String message) {
    _pauseOnStart = false;
    _closeLayers();
    unawaited(_retire());
    setState(() => _error = message);
    _focusAfter(_retry, _generation);
  }

  Duration _bounded(_Session s, Duration target) => target.isNegative
      ? Duration.zero
      : s.duration > Duration.zero && target > s.duration
      ? s.duration
      : target;

  Future<void> _seek(Duration step) async {
    final s = _session;
    if (s != null) await _seekTo(s.position + step);
  }

  Future<void> _seekTo(Duration to) async {
    final s = _session;
    if (s == null || !s.started || s.seeking || !_foreground) return;
    final target = _bounded(s, to);
    if (target == s.position) return;
    s.seeking = true;
    try {
      await s.engine!.seek(target);
      if (_session != s) return;
      setState(() {
        s.seekAnchor = target;
        s.seekingBack = target < s.position;
        s.position = target;
        _seekHint = !_controls;
      });
      _danmakuClock.update(position: target);
      _seekHintTimer?.cancel();
      if (_seekHint) {
        _seekHintTimer = Timer(const Duration(milliseconds: 1400), () {
          if (s == _session) setState(() => _seekHint = false);
        });
      }
      if (s.paused) s.publish(ReportEvent.progress);
    } catch (_) {
      if (_session == s) _fail(_decodeError);
    } finally {
      s.seeking = false;
    }
  }

  /// 左右键 / 快进键：预览式快进，按住逐级加速。控件隐藏时唤出控件、焦点
  /// 放到进度条上。时长还不知道时没法预览，直接跳 10 秒。
  void _previewSeek(
    bool forward,
    LogicalKeyboardKey key, {
    required bool repeat,
  }) {
    final s = _session!;
    final previewing = _seekBar.step(
      forward: forward,
      key: key,
      repeat: repeat,
      position: s.position,
      duration: s.duration,
    );
    if (!previewing) {
      if (s.duration <= Duration.zero) {
        unawaited(_seek(Duration(seconds: forward ? 10 : -10)));
      }
      return;
    }
    _hide?.cancel();
    if (!_controls) {
      setState(() => _controls = true);
      _focusAfter(_seekNode, _generation);
    }
  }

  /// 预览结束（跳转或取消）后控件照常自动隐藏
  void _onSeekPreview() {
    if (!_seekBar.active) _scheduleHide();
  }

  void _setUserPaused(bool paused) {
    final s = _session;
    if (s == null || !s.started) return;
    s.userPaused = paused;
    _syncPause(s);
  }

  void _syncPause(_Session s) {
    // ExoPlayer also emits isPlaying=false while buffering. Only user input
    // and foreground state decide which command to send or report as paused.
    final paused = s.userPaused || !_foreground;
    if (s.paused == paused) return;
    setState(() => s.paused = paused);
    _syncDanmakuClock();
    s.publish(ReportEvent.progress);
    if (paused) {
      _showControls();
    } else {
      _scheduleHide();
    }
    s.commands = s.commands.then((_) async {
      if (s != _session) return;
      try {
        if (paused) {
          await s.engine!.pause();
        } else {
          await s.engine!.play();
        }
      } catch (_) {
        if (s == _session) _fail(_decodeError);
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 投屏时本机没有会话：锁屏、最小化回来不能在投屏页下面重新开始放
    if (_exiting || _casting) return;
    if (state == AppLifecycleState.detached) {
      _foreground = false;
      _awake(false);
      unawaited(_retire());
    } else if (state == AppLifecycleState.resumed && !_foreground) {
      _foreground = true;
      _awake(true);
      if (_ended) {
        _focusAfter(_play, _generation);
        return;
      }
      if (_error != null) return;
      if (_session?.started != true) {
        unawaited(_open());
      } else {
        _syncPause(_session!);
      }
    } else if (_foreground &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused)) {
      _foreground = false;
      _awake(false);
      final s = _session;
      if (s != null && s.started) {
        _syncPause(s);
      } else {
        unawaited(_retire());
      }
    }
  }

  void _scheduleHide() {
    _hide?.cancel();
    if (_controls &&
        _layers == 0 &&
        !_seekBar.active &&
        _session?.paused == false) {
      _hide = Timer(const Duration(seconds: 5), _hideControls);
    }
  }

  void _hideControls() {
    _seekBar.cancel();
    _hide?.cancel();
    _root.requestFocus();
    setState(() => _controls = false);
  }

  void _showControls() {
    if (!_controls) {
      setState(() => _controls = true);
      _focusAfter(_play, _generation);
    }
    _scheduleHide();
  }

  Future<void> _exit() async {
    if (_exiting) return;
    _exiting = true;
    _showing.remove(this);
    final done = _retire();
    setState(() {});
    await done;
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  void _onBack() {
    if (_seekBar.active) {
      // 先只取消预览，控件还在
      _seekBar.cancel();
    } else if (_controls && !_exiting && _session?.started == true) {
      _hideControls();
    } else {
      unawaited(_exit());
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    // 松开快进的键：0.65 秒后才跳转，期间再按继续累加
    if (event is KeyUpEvent && _seekBar.release(key)) {
      return KeyEventResult.handled;
    }
    if (SbKeys.isBack(key) || SbKeys.isBackspace(key)) {
      if (down) _onBack();
      return KeyEventResult.handled;
    }
    final playKey = SbKeys.isPlayPause(key) || key == LogicalKeyboardKey.space;
    if (_ended && playKey) {
      if (down && key != LogicalKeyboardKey.mediaPause) {
        final next = _neighbour(1);
        next == null ? _replay() : _switchEpisode(next);
      }
      return KeyEventResult.handled;
    }
    final s = _session;
    if (s == null || !s.started || _exiting) return KeyEventResult.ignored;
    if (SbKeys.isMenu(key)) {
      if (down) _openSettings();
      return KeyEventResult.handled;
    }
    if (_hasEpisodes && (SbKeys.isNextTrack(key) || SbKeys.isPrevTrack(key))) {
      if (down) _stepEpisode(SbKeys.isNextTrack(key) ? 1 : -1);
      return KeyEventResult.handled;
    }
    if (playKey) {
      if (down) {
        _setUserPaused(
          key == LogicalKeyboardKey.mediaPause ||
              (key != LogicalKeyboardKey.mediaPlay && !s.userPaused),
        );
      }
      return KeyEventResult.handled;
    }
    // 控件隐藏时左右键快进；按住时唤出的控件还没接过焦点，重复事件也算
    final arrows = !_controls || _seekBar.holds(key);
    final forward =
        key == LogicalKeyboardKey.mediaFastForward ||
        (arrows && key == LogicalKeyboardKey.arrowRight);
    final rewind =
        key == LogicalKeyboardKey.mediaRewind ||
        (arrows && key == LogicalKeyboardKey.arrowLeft);
    if (forward || rewind) {
      if (event is! KeyUpEvent) {
        _previewSeek(forward, key, repeat: event is KeyRepeatEvent);
      }
      return KeyEventResult.handled;
    }
    if (!_controls && (SbKeys.isOk(key) || SbKeys.direction(key) != null)) {
      if (event is KeyUpEvent) _showControls();
      return KeyEventResult.handled;
    }
    // 进度条上按下键：回到播放按钮（不按距离挑控件行里的按钮）
    if (_seekNode.hasFocus && key == LogicalKeyboardKey.arrowDown) {
      if (down) {
        _play.requestFocus();
        _scheduleHide();
      }
      return KeyEventResult.handled;
    }
    if (down) _scheduleHide();
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    _showing.remove(this);
    WidgetsBinding.instance.removeObserver(this);
    _awake(false);
    unawaited(_retire());
    _danmaku
      ..removeListener(_onDanmaku)
      ..dispose();
    _danmakuClock.dispose();
    _seekBar.dispose();
    for (final n in [_root, _back, _retry, _play, _seekNode]) {
      n.dispose();
    }
    _layerRevision.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = _session;
    final side = context.design.compact ? 32.0 : SbSize.safeX;
    final opening = _error == null && !_ended && !_exiting;
    return SbSpacePlays(
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _onBack();
        },
        child: Scaffold(
          backgroundColor: Colors.black,
          body: Focus(
            focusNode: _root,
            skipTraversal: true,
            onKeyEvent: _key,
            child: Stack(
              fit: StackFit.expand,
              children: [
                ?s?.surface,
                if (_danmaku.available && s != null && s.started)
                  Positioned.fill(
                    child: DanmakuLayer(
                      controller: _danmaku,
                      clock: _danmakuClock,
                    ),
                  ),
                if (s == null || !s.started)
                  SafeArea(
                    child: SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight:
                              MediaQuery.sizeOf(context).height -
                              MediaQuery.paddingOf(context).vertical,
                        ),
                        child: SbStateView(
                          key: ValueKey((_error != null, _ended, _exiting)),
                          leading: opening
                              ? PlayerOpenRing(
                                  key: ValueKey(_generation),
                                  ceiling: _stage.ceiling,
                                  duration: Duration(
                                    milliseconds: _stage.millis,
                                  ),
                                )
                              : null,
                          detail: opening ? _stage.label : null,
                          icon: _ended
                              ? Icons.check_circle_outline_rounded
                              : _error != null
                              ? Icons.movie_filter_outlined
                              : Icons.personal_video_rounded,
                          title: _exiting
                              ? '正在退出播放'
                              : _ended
                              ? '播放完毕'
                              : _error != null
                              ? '无法播放此文件'
                              : '正在打开私人影片',
                          text: _error ?? _item.title,
                          actions: [
                            if (_ended && !_exiting && _neighbour(1) != null)
                              SbStateAction(
                                label: '播放下一集',
                                icon: Icons.skip_next_rounded,
                                focusNode: _play,
                                onPressed: () => _stepEpisode(1),
                              ),
                            if (_ended && !_exiting)
                              SbStateAction(
                                label: '从头重看',
                                icon: Icons.replay_rounded,
                                focusNode: _neighbour(1) == null ? _play : null,
                                onPressed: _replay,
                              ),
                            if (_error != null && !_exiting)
                              SbStateAction(
                                label: '重试',
                                icon: Icons.refresh_rounded,
                                focusNode: _retry,
                                onPressed: _open,
                              ),
                            if (!_exiting)
                              SbStateAction(
                                label: '返回',
                                focusNode: _back,
                                icon: Icons.arrow_back_rounded,
                                onPressed: _exit,
                              ),
                          ],
                        ),
                      ),
                    ),
                  )
                else ...[
                  GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _controls ? _hideControls : _showControls,
                  ),
                  if (_buffering)
                    const Center(
                      child: CircularProgressIndicator(color: Colors.white),
                    ),
                  if (_seekHint && !_controls)
                    IgnorePointer(
                      child: Center(
                        child: Glass(
                          over: GlassOver.video,
                          dark: true,
                          radius: 32,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 28,
                            vertical: 12,
                          ),
                          child: Text(
                            playerClock(s.position),
                            style: SbText.h3,
                          ),
                        ),
                      ),
                    ),
                  // 左上：返回按钮，和公共播放器一致
                  if (_controls)
                    SafeArea(
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            side,
                            context.design.compact ? 32 : 60,
                            0,
                            0,
                          ),
                          child: SbRoundButton(
                            icon: Icons.chevron_left_rounded,
                            size: 56,
                            over: GlassOver.video,
                            tooltip: '退出播放',
                            ensureVisible: false,
                            onPressed: _exit,
                          ),
                        ),
                      ),
                    ),
                  if (_controls)
                    SafeArea(
                      child: Align(
                        alignment: Alignment.bottomCenter,
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(side, 0, side, side / 2),
                          child: Glass(
                            over: GlassOver.video,
                            dark: true,
                            radius: 36,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 32,
                              vertical: 22,
                            ),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Text(
                                  _item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SbText.h3,
                                ),
                                const SizedBox(height: 1),
                                PlayerSeekBar(
                                  controller: _seekBar,
                                  focusNode: _seekNode,
                                  position: s.position,
                                  duration: s.duration,
                                  onActivate: () =>
                                      _setUserPaused(!s.userPaused),
                                  onInteract: _scheduleHide,
                                ),
                                const SizedBox(height: 5),
                                _actionRow(s),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
