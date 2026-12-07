import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/platform/platform_service.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/playback_sync.dart';
import '../../data/private_media/relay.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart'
    show playerSettingsStorageProvider;
import '../player/engine/video_engine.dart';
import '../player/engine/video_engine_factory.dart';
import '../player/player_buffering.dart';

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
  });
  final PrivateConnection connection;
  final PrivateItem item;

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
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _awake(true);
    unawaited(_open());
  }

  void _awake(bool on) {
    unawaited(_bestEffort(() => WakelockPlus.toggle(enable: on)));
    unawaited(PlatformService.setKeepScreenOn(on));
  }

  @override
  void didUpdateWidget(PrivatePlayerScreen old) {
    super.didUpdateWidget(old);
    if (widget.connection != old.connection || widget.item.id != old.item.id) {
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
    ++_generation;
    _timer?.cancel();
    _hide?.cancel();
    _openTimeout?.cancel();
    _seekHintTimer?.cancel();
    _seekHint = false;
    final s = _session;
    _session = null;
    if (s != null) _finished = s.finish();
    return _finished;
  }

  Future<void> _open() async {
    final previous = _retire();
    final generation = _generation;
    bool current() =>
        mounted && !_exiting && _foreground && generation == _generation;
    setState(() {
      _error = null;
      _ended = _buffering = _controls = false;
    });
    _focusAfter(_back, generation);
    await previous;
    if (!current()) return;
    var decoding = false;
    _openTimeout = Timer(const Duration(seconds: 30), () {
      if (current()) _fail('读取超时，请检查私人服务器连接后重试。');
    });
    try {
      final connection = widget.connection, item = widget.item;
      final store = ref.read(privateStoreProvider);
      final adapter = ref.read(privateAdapterProvider(connection));
      final sync = ref.read(privatePlaybackSyncProvider);
      await sync.settled(connection.id);
      if (!current()) return; // Left / retried while the previous stop drained.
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
            _focusAfter(_root, generation);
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
          if (_controls && redraw) setState(() {});
        }),
        engine.bufferingStream.listen((b) {
          if (current() && _buffering != b) setState(() => _buffering = b);
        }),
        engine.completedStream.listen((completed) {
          if (completed && _session == s) _complete(s);
        }),
      ]);
      setState(() {});
      // Only the ephemeral loopback URI crosses the decoder boundary.
      await engine.open(relay.uri.toString());
      if (!current()) return;
      // libmpv's open() selects the playlist entry before it loads the file.
      // Stored metadata is not evidence that the actual decoder can seek yet.
      await s.mediaReady.future;
      if (!current()) return;
      final target = _replayFromStart
          ? Duration.zero
          : _bounded(
              s,
              local?.resumePosition(fallbackDuration: s.duration) ??
                  stream.position,
            );
      if (target > Duration.zero) {
        await engine.seek(target);
        if (!current()) return;
      }
      s.position = target;
      startup.arm(target);
    } catch (_) {
      if (current()) {
        _fail(decoding ? _decodeError : '请检查连接和文件权限。这里只支持原文件直放，不能播放仅提供转码的片源。');
      }
    }
  }

  static const _decodeError =
      '无法直放此文件。请检查设备是否支持文件的封装和编码，或更换兼容版本；此播放器不会请求服务器转码。';

  void _complete(_Session s) {
    // EOF can arrive before the last position tick or after a background pause.
    // Retire through the normal path: one stop, one final write fence, no more
    // ticks or decoder callbacks. Unconfirmed starts still publish nothing.
    if (s.duration > Duration.zero) {
      s.position = s.duration;
    } else {
      s.duration = s.position;
    }
    unawaited(_retire());
    setState(() => _ended = true);
    _focusAfter(_play, _generation);
  }

  void _replay() {
    if (!_ended || _exiting || !_foreground) return;
    // Explicit replay opens a fresh server session but starts at zero even if
    // that server still returns an EOF bookmark. Retries preserve this intent.
    _replayFromStart = true;
    unawaited(_open());
  }

  void _fail(String message) {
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
    if (s == null || !s.started || s.seeking || !_foreground) return;
    final target = _bounded(s, s.position + step);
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
    if (_exiting) return;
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
    if (_controls && _session?.paused == false) {
      _hide = Timer(const Duration(seconds: 5), _hideControls);
    }
  }

  void _hideControls() {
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
    final done = _retire();
    setState(() {});
    await done;
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  void _onBack() {
    if (_controls && !_exiting && _session?.started == true) {
      _hideControls();
    } else {
      unawaited(_exit());
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final down = event is KeyDownEvent;
    if (SbKeys.isBack(key) || SbKeys.isBackspace(key)) {
      if (down) _onBack();
      return KeyEventResult.handled;
    }
    final playKey = SbKeys.isPlayPause(key) || key == LogicalKeyboardKey.space;
    if (_ended && playKey) {
      if (down && key != LogicalKeyboardKey.mediaPause) _replay();
      return KeyEventResult.handled;
    }
    final s = _session;
    if (s == null || !s.started || _exiting) return KeyEventResult.ignored;
    if (playKey) {
      if (down) {
        _setUserPaused(
          key == LogicalKeyboardKey.mediaPause ||
              (key != LogicalKeyboardKey.mediaPlay && !s.userPaused),
        );
      }
      return KeyEventResult.handled;
    }
    final forward =
        key == LogicalKeyboardKey.mediaFastForward ||
        (!_controls && key == LogicalKeyboardKey.arrowRight);
    final rewind =
        key == LogicalKeyboardKey.mediaRewind ||
        (!_controls && key == LogicalKeyboardKey.arrowLeft);
    if (forward || rewind) {
      if (event is! KeyUpEvent) {
        unawaited(_seek(Duration(seconds: forward ? 10 : -10)));
      }
      return KeyEventResult.handled;
    }
    if (!_controls && (SbKeys.isOk(key) || SbKeys.direction(key) != null)) {
      if (event is KeyUpEvent) _showControls();
      return KeyEventResult.handled;
    }
    if (down) _scheduleHide();
    return KeyEventResult.ignored;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _awake(false);
    unawaited(_retire());
    for (final n in [_root, _back, _retry, _play]) {
      n.dispose();
    }
    super.dispose();
  }

  static String _clock(Duration d) {
    final seconds = (d.inSeconds % 60).toString().padLeft(2, '0');
    if (d.inHours == 0) return '${d.inMinutes}:$seconds';
    return '${d.inHours}:${(d.inMinutes % 60).toString().padLeft(2, '0')}:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    final s = _session;
    final side = context.design.compact ? 32.0 : SbSize.safeX;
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
                          text: _error ?? widget.item.title,
                          actions: [
                            if (_ended && !_exiting)
                              SbStateAction(
                                label: '从头重看',
                                icon: Icons.replay_rounded,
                                focusNode: _play,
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
                          child: Text(_clock(s.position), style: SbText.h3),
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
                                  widget.item.title,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: SbText.h3,
                                ),
                                const SizedBox(height: 12),
                                SbProgressBar(
                                  value: s.duration.inMilliseconds <= 0
                                      ? 0
                                      : (s.position.inMilliseconds /
                                                s.duration.inMilliseconds)
                                            .clamp(0, 1),
                                  height: 8,
                                ),
                                const SizedBox(height: 16),
                                Wrap(
                                  spacing: 16,
                                  runSpacing: 12,
                                  crossAxisAlignment: WrapCrossAlignment.center,
                                  children: [
                                    SbRoundButton(
                                      focusNode: _play,
                                      icon: s.paused
                                          ? Icons.play_arrow_rounded
                                          : Icons.pause_rounded,
                                      tooltip: s.paused ? '继续播放' : '暂停',
                                      over: GlassOver.glass,
                                      onPressed: () =>
                                          _setUserPaused(!s.userPaused),
                                    ),
                                    for (final forward in [false, true])
                                      SbRoundButton(
                                        icon: forward
                                            ? Icons.forward_10_rounded
                                            : Icons.replay_10_rounded,
                                        tooltip: forward
                                            ? '前进 10 秒'
                                            : '后退 10 秒',
                                        over: GlassOver.glass,
                                        onPressed: () {
                                          _scheduleHide();
                                          unawaited(
                                            _seek(
                                              Duration(
                                                seconds: forward ? 10 : -10,
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    SbButton(
                                      label: '退出播放',
                                      icon: Icons.arrow_back_rounded,
                                      over: GlassOver.glass,
                                      onPressed: _exit,
                                    ),
                                    Text(
                                      '${_clock(s.position)}  /  ${s.duration > Duration.zero ? _clock(s.duration) : '时长未知'}',
                                      style: SbText.sub,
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
              ],
            ),
          ),
        ),
      ),
    );
  }
}
