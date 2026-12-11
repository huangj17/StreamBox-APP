import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/platform/platform_service.dart';
import '../../data/cast/renderer/dlna_renderer_server.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/tokens.dart';
import '../player/engine/native_engine.dart';
import '../player/engine/playback_target.dart';
import '../player/engine/video_engine.dart';
import '../player/player_open_ring.dart' show playerClock;
import '../player/player_seek_bar.dart';
import 'cast_receiver.dart';

/// 投屏播放用的播放器（测试里换成假的）。地址只能是控制端给的公网或私网
/// 地址，不能是电视本机（[PlaybackTarget.cast]）。
final castReceiverEngineProvider = Provider<VideoEngine Function()>(
  (_) =>
      () => NativeEngine(target: const PlaybackTarget.cast()),
);

/// 电视上的投屏播放页：别的设备（StreamBox 或者别的 App）投过来的片子。
///
/// - 遥控器：OK / 播放键播放、暂停，左右在进度条上预览、松手跳转，返回键停止
///   并关掉（控制端那边显示「电视已停止播放」）；
/// - 命令来自 [CastReceiver]：换片、播放、暂停、跳转、音量、停止；
/// - 播放器状态回报给控制端（播放 / 暂停 / 停止、位置、时长）；
/// - 放完或出错后停在这里 8 秒，等控制端换下一集，没等到就关掉。
class CastReceiverScreen extends ConsumerStatefulWidget {
  const CastReceiverScreen({super.key});

  @override
  ConsumerState<CastReceiverScreen> createState() => _CastReceiverScreenState();
}

class _CastReceiverScreenState extends ConsumerState<CastReceiverScreen>
    with WidgetsBindingObserver
    implements CastReceiverSink {
  late final CastReceiver _receiver;
  final _seekNode = FocusNode(debugLabel: 'castReceiver:seek');
  late final _seek = PlayerSeekController(
    onCommit: (target) => unawaited(_seekTo(target)),
  )..addListener(_redraw);

  VideoEngine? _engine;
  Widget? _surface;
  final _subs = <StreamSubscription<dynamic>>[];
  int _generation = 0;

  RendererMedia? _media;
  Duration _position = Duration.zero, _duration = Duration.zero;

  /// 控制端或遥控器要的是播放（播放器缓冲时也会报「没在播」）
  bool _wantPlaying = false;
  bool _loading = false, _buffering = false, _ended = false, _closing = false;

  /// 控制端换了片子、还没说播放
  bool _waiting = false;
  String? _error;

  bool _controls = true;
  Timer? _hide, _close;

  @override
  void initState() {
    super.initState();
    _receiver = ref.read(castReceiverProvider);
    WidgetsBinding.instance.addObserver(this);
    // 先问再开：下面压着的播放器已经让屏幕常亮时，关这一页不能把它关掉
    _awakeBefore = WakelockPlus.enabled.catchError((Object _) => false);
    _awake(true);
    final media = _receiver.attach(this);
    if (media != null) {
      unawaited(_load(media, play: true));
    } else {
      // 推页面的时候控制端已经停了
      WidgetsBinding.instance.addPostFrameCallback((_) => _leave());
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _seekNode.requestFocus();
    });
  }

  void _redraw() {
    if (mounted) setState(() {});
  }

  /// 打开这一页之前屏幕是不是已经常亮（电视上正在看片子时来了投屏）
  late final Future<bool> _awakeBefore;

  void _awake(bool on) {
    unawaited(WakelockPlus.toggle(enable: on).catchError((Object _) {}));
    unawaited(PlatformService.setKeepScreenOn(on));
  }

  // ---------------------------------------------------------------------------
  // 控制端的命令

  @override
  void handle(RendererCommand command) {
    if (_closing) return;
    switch (command) {
      case RendererLoad(:final media, :final autoplay):
        if (autoplay) {
          unawaited(_load(media, play: true));
        } else {
          _hold(media);
        }
      case RendererPlay(:final media):
        if (_engine == null ||
            _waiting ||
            _ended ||
            _error != null ||
            media.uri != _media?.uri) {
          unawaited(_load(media, play: true));
        } else {
          _resume();
        }
      case RendererPause():
        _pause();
      case RendererStop():
        _leave();
      case RendererSeek(:final position):
        unawaited(_seekTo(position));
      case RendererVolume():
      case RendererMute():
        _applyVolume();
    }
  }

  /// 控制端换了片子、还没说播放：停下现在的，等「播放」
  void _hold(RendererMedia media) {
    ++_generation;
    _close?.cancel();
    _seek.cancel();
    final old = _engine;
    _dropEngine();
    if (old != null) unawaited(old.dispose().catchError((Object _) {}));
    setState(() {
      _media = media;
      _waiting = true;
      _wantPlaying = false;
      _loading = _buffering = _ended = false;
      _error = null;
      _position = _duration = Duration.zero;
    });
    _showControls(hide: false);
  }

  void _dropEngine() {
    for (final s in _subs) {
      unawaited(s.cancel());
    }
    _subs.clear();
    _engine = null;
    _surface = null;
  }

  Future<void> _load(RendererMedia media, {required bool play}) async {
    final generation = ++_generation;
    bool current() => mounted && !_closing && generation == _generation;
    _close?.cancel();
    _seek.cancel();
    final old = _engine;
    _dropEngine();
    setState(() {
      _media = media;
      _waiting = false;
      _wantPlaying = play;
      _loading = true;
      _buffering = _ended = false;
      _error = null;
      _position = _duration = Duration.zero;
    });
    _showControls(hide: false);
    _receiver.report(
      state: TransportState.transitioning,
      position: Duration.zero,
      duration: Duration.zero,
    );
    if (old != null) await old.dispose().catchError((Object _) {});
    if (!current()) return;
    final engine = ref.read(castReceiverEngineProvider)();
    _engine = engine;
    _surface = engine.buildVideoView();
    _subs.addAll([
      engine.positionStream.listen((p) {
        if (!current() || _seek.active) return;
        _position = p;
        _receiver.report(position: p);
        if (_controls) setState(() {});
      }),
      engine.durationStream.listen((d) {
        if (!current() || d <= Duration.zero) return;
        setState(() => _duration = d);
        _receiver.report(duration: d);
      }),
      engine.bufferingStream.listen((b) {
        if (current()) setState(() => _buffering = b);
      }),
      engine.playingStream.listen((playing) {
        if (!current() || !playing || !_loading) return;
        setState(() => _loading = false);
        _reportState();
        _showControls();
      }),
      engine.completedStream.listen((done) {
        if (done && current()) _complete();
      }),
      engine.errorStream.listen((message) {
        if (current()) _fail();
      }),
    ]);
    setState(() {});
    try {
      await engine.open(media.uri.toString());
      if (!current()) return;
      _applyVolume();
      if (!_wantPlaying) await engine.pause();
    } catch (_) {
      if (current()) _fail();
    }
  }

  void _reportState() {
    _receiver.report(
      state: _ended || _error != null || _waiting
          ? TransportState.stopped
          : _loading
          ? TransportState.transitioning
          : _wantPlaying
          ? TransportState.playing
          : TransportState.paused,
    );
  }

  void _applyVolume() {
    final engine = _engine;
    if (engine == null) return;
    final v = _receiver.muted ? 0.0 : _receiver.volume / 100;
    unawaited(engine.setVolume(v).catchError((Object _) {}));
  }

  void _pause() {
    final engine = _engine;
    if (engine == null || _ended || _error != null || _waiting) return;
    _wantPlaying = false;
    unawaited(engine.pause().catchError((Object _) {}));
    setState(() {});
    _reportState();
    _showControls(hide: false);
  }

  void _resume() {
    final engine = _engine;
    if (engine == null) return;
    _wantPlaying = true;
    unawaited(engine.play().catchError((Object _) {}));
    setState(() {});
    _reportState();
    _showControls();
  }

  /// 遥控器 OK / 播放键
  void _toggle() {
    final media = _media;
    if (media == null) return;
    if (_waiting || _ended || _error != null || _engine == null) {
      unawaited(_load(media, play: true));
    } else if (_wantPlaying) {
      _pause();
    } else {
      _resume();
    }
  }

  Future<void> _seekTo(Duration target) async {
    final engine = _engine;
    if (engine == null || _ended || _error != null) return;
    var to = target < Duration.zero ? Duration.zero : target;
    if (_duration > Duration.zero && to > _duration) to = _duration;
    setState(() => _position = to);
    _receiver.report(position: to);
    _showControls();
    try {
      await engine.seek(to);
    } catch (_) {}
  }

  void _complete() {
    if (_duration > Duration.zero) _position = _duration;
    setState(() {
      _ended = true;
      _loading = _buffering = false;
    });
    // 位置停在片尾：控制端据此判断是放完了（自动下一集），不是中途被停
    _receiver.report(state: TransportState.stopped, position: _position);
    _showControls(hide: false);
    _closeLater();
  }

  void _fail() {
    setState(() {
      _error = '这个视频放不了：电视读不到地址，或者不支持它的格式';
      _loading = _buffering = false;
    });
    _receiver.report(state: TransportState.stopped);
    _showControls(hide: false);
    _closeLater();
  }

  /// 放完 / 出错后等控制端换下一集，等不到就关掉
  void _closeLater() {
    _close?.cancel();
    _close = Timer(const Duration(seconds: 8), _leave);
  }

  /// 关掉接收页。之后的命令交回接收端（再「播放」会重新打开）。
  void _leave() {
    if (_closing || !mounted) return;
    _closing = true;
    _receiver.detach(this);
    final nav = Navigator.of(context);
    if (nav.canPop()) nav.pop();
  }

  // ---------------------------------------------------------------------------
  // 界面

  void _showControls({bool hide = true}) {
    _hide?.cancel();
    if (!_controls) setState(() => _controls = true);
    if (hide && _wantPlaying && !_ended && _error == null) {
      _hide = Timer(const Duration(seconds: 4), () {
        if (mounted && _wantPlaying && !_seek.active) {
          setState(() => _controls = false);
        }
      });
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (SbKeys.isPlayPause(key)) {
      if (event is KeyDownEvent) _toggle();
      return KeyEventResult.handled;
    }
    if (!SbKeys.isBack(key)) _showControls(hide: !_seek.active);
    return KeyEventResult.ignored;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    // 回到后台时接收端会停掉并关这一页；这里先停下声音
    if (state == AppLifecycleState.paused && _wantPlaying) _pause();
  }

  @override
  void dispose() {
    ++_generation;
    _closing = true;
    WidgetsBinding.instance.removeObserver(this);
    _receiver.detach(this);
    _receiver.report(state: TransportState.stopped);
    _hide?.cancel();
    _close?.cancel();
    final engine = _engine;
    _dropEngine();
    if (engine != null) unawaited(engine.dispose().catchError((Object _) {}));
    _seek
      ..removeListener(_redraw)
      ..dispose();
    _seekNode.dispose();
    // 下面的播放器还要常亮（它只在打开时开一次）：那时不关
    unawaited(
      _awakeBefore.then((before) {
        if (!before) _awake(false);
      }),
    );
    super.dispose();
  }

  String get _status {
    if (_error != null) return _error!;
    if (_waiting) return '等待播放…';
    if (_ended) return '播放完毕';
    if (_loading) return '正在打开…';
    if (_buffering) return '缓冲中…';
    return _wantPlaying ? '播放中' : '已暂停';
  }

  @override
  Widget build(BuildContext context) {
    final title = _media?.title?.trim();
    final busy = (_loading || _buffering) && _error == null && !_ended;
    final notice = _error != null || _ended || _waiting;
    return SbSpacePlays(
      child: Scaffold(
        backgroundColor: Colors.black,
        body: Focus(
          skipTraversal: true,
          onKeyEvent: _key,
          child: Stack(
            fit: StackFit.expand,
            children: [
              if (_surface case final surface?) Positioned.fill(child: surface),
              if (busy)
                const Center(
                  child: SizedBox(
                    width: 64,
                    height: 64,
                    child: CircularProgressIndicator(
                      strokeWidth: 4,
                      color: SbColors.text,
                    ),
                  ),
                ),
              if (notice)
                Center(
                  child: Glass(
                    radius: 28,
                    dark: true,
                    over: GlassOver.content,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 36,
                      vertical: 24,
                    ),
                    child: Text(
                      _status,
                      key: const ValueKey('cast-receiver-notice'),
                      textAlign: TextAlign.center,
                      style: SbText.h3.copyWith(
                        color: _error != null ? SbColors.bad : SbColors.text,
                      ),
                    ),
                  ),
                ),
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: AnimatedOpacity(
                  opacity: _controls ? 1 : 0,
                  duration: SbMotion.fast,
                  child: DecoratedBox(
                    decoration: const BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Color(0xCC000000)],
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(
                        SbSize.safeX,
                        96,
                        SbSize.safeX,
                        48,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.cast_connected_rounded,
                                size: 26,
                                color: SbColors.text2,
                              ),
                              const SizedBox(width: 10),
                              Text(
                                '投屏播放',
                                style: SbText.label.copyWith(
                                  color: SbColors.text2,
                                ),
                              ),
                              const SizedBox(width: 18),
                              Expanded(
                                child: Text(
                                  title == null || title.isEmpty
                                      ? '投屏视频'
                                      : title,
                                  key: const ValueKey('cast-receiver-title'),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SbText.h3,
                                ),
                              ),
                              const SizedBox(width: 18),
                              Text(
                                _status,
                                key: const ValueKey('cast-receiver-status'),
                                style: SbText.meta.copyWith(
                                  color: SbColors.text2,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 18),
                          PlayerSeekBar(
                            controller: _seek,
                            focusNode: _seekNode,
                            position: _position,
                            duration: _duration,
                            onActivate: _toggle,
                            onInteract: () => _showControls(),
                          ),
                          const SizedBox(height: 6),
                          Row(
                            children: [
                              Text(
                                playerClock(_seek.preview ?? _position),
                                style: SbText.meta,
                              ),
                              const Spacer(),
                              Text(
                                _duration > Duration.zero
                                    ? playerClock(_duration)
                                    : '--:--',
                                style: SbText.meta.copyWith(
                                  color: SbColors.text2,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
