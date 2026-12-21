import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import '../../core/platform/platform_service.dart';
import '../../data/magnet/magnet_fast_start.dart';
import '../../data/magnet/magnet_index_api.dart';
import '../../data/magnet/magnet_models.dart';
import '../../data/magnet/magnet_pieces.dart';
import '../../data/magnet/magnet_providers.dart';
import '../../data/magnet/magnet_source_adapter.dart' show magnetEpisodeNote;
import '../../data/magnet/magnet_stream_service.dart';
import '../../data/magnet/rqbit/rqbit_client.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/relay.dart';
import '../../data/private_media/runtime.dart';
import '../../data/private_media/store.dart';
import '../../ui/appearance.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart'
    show playerSettingsStorageProvider;
import '../player/engine/video_engine.dart';
import '../player/engine/video_engine_factory.dart';
import '../player/playback_timeline.dart';
import '../player/player_buffering.dart';
import '../player/player_open_ring.dart';
import '../player/player_seek_bar.dart';
import 'magnet_play_request.dart';
import 'magnet_playback_window.dart';
import 'magnet_format.dart';
import '../cast/cast_control_screen.dart';
import 'magnet_cast_queue.dart';

part 'magnet_player_panels.dart';

/// 播放器经本机中转读 rqbit 的流：只看到一次性的令牌地址，认证头留在中转里
typedef MagnetRelay = ({Uri uri, Future<void> Function() close});

final magnetPlayerRelayProvider = Provider((_) => _openRelay);
Future<MagnetRelay> _openRelay(
  Uri base,
  Uri media,
  Map<String, String> headers,
  RelayBody mapBody,
) async {
  final relay = await PrivateRelay.start(
    base,
    media,
    headers,
    mapBody: mapBody,
  );
  return (uri: relay.uri, close: relay.close);
}

final magnetPlayerEngineFactoryProvider = Provider(
  (_) => createMagnetVideoEngine,
);

/// 起播和播放中的几个时限（测试里缩短）。都按秒计，跟着播放器每秒一次的
/// 检查走。
class MagnetPlayerTimeouts {
  const MagnetPlayerTimeouts({
    this.noPeers = 45,
    this.downloadStall = 60,
    this.firstFrame = 90,
    this.stallHint = 30,
    this.gapFallback = 35,
  });

  /// 取到元数据后这么久一个节点都没连上：这条资源没人做种
  final int noPeers;

  /// 起播前没有下载到新数据，或播放中没有可自动切换的备选且一直缺同一片。
  final int downloadStall;

  /// 取到流后还没有确认播放时钟推进。下载增长、下载完成都不能延长它。
  final int firstFrame;

  /// 播放中连续缓冲这么久：提示可以换资源
  final int stallHint;

  /// 自动选源时，重排后仍卡在同一个未校验字节，才从当前位置换资源。
  final int gapFallback;
}

/// 这一次尝试（一条资源、一集）
class _Session extends PlaybackTimeline {
  _Session(
    this.source,
    this.season,
    this.episode, {
    required this.fastFallback,
    this.continueAt,
  });

  final MagnetSource source;
  final int? season;
  final int? episode;
  final bool fastFallback;
  final Duration? continueAt;
  final cancel = CancelToken();
  final listeners = <StreamSubscription<dynamic>>[];
  final mediaReady = Completer<void>();
  final primingDone = Completer<void>();
  bool fastStart = false;
  MagnetPlaybackWindow? window;

  void stopPriming() {
    if (!primingDone.isCompleted) primingDone.complete();
  }

  Stream<List<int>> mapBody(int offset, Stream<List<int>> source) {
    // 文件头与尾部索引是探测，不是续播落点。一旦播放器自己定位到正文，
    // 撤下按时长估算的起播窗口，改为跟踪实际读取位置。
    if (stream?.isPayloadOffset(offset) == true) stopPriming();
    source = window?.observe(offset, source) ?? source;
    if (kDebugMode && !started) {
      // 只记录本次打开的相对时间和字节位置，不记录地址、片名或认证信息。
      final requested = clock.elapsedMilliseconds;
      debugPrint('[磁力起播] +${requested}ms 请求偏移 $offset');
      var waiting = true;
      source = source.map((bytes) {
        if (waiting && bytes.isNotEmpty) {
          waiting = false;
          debugPrint(
            '[磁力起播] 偏移 $offset 首包等待 ${clock.elapsedMilliseconds - requested}ms',
          );
        }
        return bytes;
      });
    }
    return fastStart && offset == 0
        ? matroskaFastStart(source, stream!.fileLength)
        : source;
  }

  /// 从开始这次尝试算起（起播用了多久，回传给索引）
  final clock = Stopwatch()..start();

  /// 这次尝试已经回传过的结果（同一个结果只报一次）
  final reported = <MagnetOutcome>{};
  MagnetStream? stream;
  MagnetRelay? relay;
  VideoEngine? engine;
  Widget? surface;
  RqbitStats? stats;
  bool finished = false, polling = false;
  bool readingPieces = false;
  MagnetPieces? pieces;

  /// 前台等待起播、等待新数据的秒数，校验已有缓存期间不计时。
  int sincePrepared = 0, sinceGrowth = 0;
  int downloaded = 0;
  int noPeerPolls = 0;
  Duration bufferedEnd = Duration.zero;

  /// 播放中连续缓冲了几秒（卡住提示）
  int stalledFor = 0;

  bool started = false, paused = false, userPaused = false;
  bool completed = false;
  Future<void> commands = Future.value();

  // 文件自带的字幕、音轨
  List<SubtitleChoice> subtitles = const [];
  SubtitleChoice? subtitle = const SubtitleChoice.auto();
  List<AudioChoice> audios = const [];
  AudioChoice? audio;

  /// 只取当前文件已校验的字节，合集的总下载量不能代表这一集。缺少统计时
  /// 不显示百分比，和确实下载了 0 字节区分开。
  ({int bytes, int total})? get fileCache {
    final st = stream, s = stats;
    if (st == null || st.fileLength <= 0 || s?.initializing == true) {
      return null;
    }
    final bytes =
        s != null && st.fileIndex >= 0 && st.fileIndex < s.fileProgress.length
        ? s.fileBytes(st.fileIndex)
        : pieces?.bytes;
    if (bytes == null) return null;
    return (bytes: bytes.clamp(0, st.fileLength), total: st.fileLength);
  }

  bool get complete {
    final cache = fileCache;
    return cache != null && cache.bytes == cache.total;
  }

  List<(double, double)> get cachedRanges {
    if (stats?.initializing == true) return const [];
    if (complete) return const [(0.0, 1.0)];
    return pieces?.ranges ?? const [];
  }

  /// 播放器实际读到的时间点，和可能散落在文件各处的磁力分片分开。
  PlaybackProgressState get progress => PlaybackProgressState(
    position: position,
    duration: duration,
    buffered: bounded(bufferedEnd),
  );

  Future<void> finish(
    MagnetStreamService service, {
    required bool stopped,
  }) async {
    if (finished) return;
    finished = true;
    stopPriming();
    if (!mediaReady.isCompleted) mediaReady.complete();
    if (!cancel.isCancelled) cancel.cancel();
    for (final l in listeners) {
      unawaited(l.cancel());
    }
    await Future.wait([
      if (relay case final r?) _bestEffort(r.close),
      if (engine case final e?) _bestEffort(e.dispose),
    ]);
    if (stream case final st?) {
      final reason = !started
          ? MagnetRelease.other
          : completed
          ? MagnetRelease.completed
          : stopped
          ? MagnetRelease.stopped
          : MagnetRelease.other;
      await _bestEffort(() => service.release(st, reason: reason));
    }
  }
}

Future<void> _bestEffort(Future<void> Function() action) async {
  try {
    await action();
  } catch (_) {
    // 播放器关的时候出错不用管
  }
}

/// 磁力播放器（只在 macOS / Windows）：从索引取这一集的资源，交给内置
/// rqbit 边下边播，经本机中转给 libmpv。结构同私人播放器。
class MagnetPlayerScreen extends ConsumerStatefulWidget {
  const MagnetPlayerScreen({
    super.key,
    required this.request,
    this.timeouts = const MagnetPlayerTimeouts(),
  });

  final MagnetPlayRequest request;
  final MagnetPlayerTimeouts timeouts;

  /// 有磁力播放器在前台（包括正在进场）。快速双击时不能再叠一个。
  static bool get showing => _MagnetPlayerScreenState._showing.isNotEmpty;

  @override
  ConsumerState<MagnetPlayerScreen> createState() => _MagnetPlayerScreenState();
}

class _MagnetPlayerScreenState extends ConsumerState<MagnetPlayerScreen>
    with WidgetsBindingObserver {
  final _root = FocusNode(debugLabel: 'magnetPlayer:screen');
  final _play = FocusNode(debugLabel: 'magnetPlayer:play');
  final _retry = FocusNode(debugLabel: 'magnetPlayer:retry');
  final _back = FocusNode(debugLabel: 'magnetPlayer:back');
  final _seekNode = FocusNode(debugLabel: 'magnetPlayer:seek');

  /// 左右键、快进键、拖动进度条：先预览，松手后才跳转（边下边播，少跳几次
  /// 就少让引擎改几次下载顺序）
  late final _seekBar = PlayerSeekController(
    onCommit: (target) => unawaited(_seekTo(target)),
  )..addListener(_onSeekPreview);
  _Session? _session;
  Future<void> _finished = Future.value();
  Timer? _tick, _save, _hide, _seekHintTimer;
  int _generation = 0;
  bool _controls = false,
      _foreground = true,
      _casting = false,
      _reopenOnResume = false,
      _exiting = false,
      _seekHint = false,
      _buffering = false,
      _ended = false,
      _replayFromStart = false;
  String? _error;

  /// 打开到了哪一步，这一步过了几秒
  _MagnetStage _stage = _MagnetStage.query;
  int _stageAge = 0;

  /// 正在播放的这一集（电影为 null）
  late int? _episode = widget.request.episode;

  /// 这一集的资源（按索引的可播性排好，先试挑好的、上次播的）和正在试的那条
  List<MagnetSource> _sources = const [];
  int? _sourcesFor;
  bool _sourcesLoaded = false;
  int _current = 0;

  /// 这一集试过、不行的资源 → 简短原因（换资源面板里显示）
  final _failed = <String, String>{};

  /// 这一轮自动试到第几条（用户自己点的从 1 开始；资源不行时自动换下一条，
  /// 最多试 [_maxTries] 条）
  int _tries = 1;
  static const _maxTries = 3;
  String? _appVersion;

  /// 片源的索引接口（片源已经换走时为 null）
  late final Future<MagnetIndexApi?> _api;

  // 倍速、音量跟着播放器走，换集后保留
  double _speed = 1, _volume = 1;

  // 打开着的抽屉层数；有抽屉时控件不自动隐藏
  int _layers = 0;
  bool _drawerClosing = false;
  final _layerRevision = ValueNotifier(0);

  static final _showing = <_MagnetPlayerScreenState>{};

  MagnetPlayRequest get _request => widget.request;

  // 关播放器（dispose）时还要用：先拿好，那时 ref 已经不能用了
  late final MagnetStreamService _service;

  /// 进度记在片源的本机播放记录里（继续观看、详情页都看它）
  late final PrivateStore _store;
  late final StateController<int> _revision;

  /// 给 `magnet_player_panels.dart` 里的扩展用
  void _redraw([VoidCallback? change]) => setState(change ?? () {});

  @override
  void initState() {
    super.initState();
    _showing.add(this);
    _service = ref.read(magnetStreamServiceProvider);
    final c = _request.connection;
    _store = ref.read(privateStoreProvider);
    _revision = ref.read(privateCatalogRevisionProvider(c.id).notifier);
    try {
      _api = privateMagnetOf(
        ref.read(privateAdapterProvider(c)),
      ).then((a) => a?.api, onError: (Object _) => null);
    } catch (_) {
      // 片源已经换走
      _api = Future.value();
    }
    unawaited(
      ref
          .read(magnetAppVersionProvider.future)
          .then((v) => _appVersion = v, onError: (_) => null),
    );
    WidgetsBinding.instance.addObserver(this);
    _awake(true);
    unawaited(_open());
  }

  void _awake(bool on) {
    unawaited(_bestEffort(() => WakelockPlus.toggle(enable: on)));
    unawaited(PlatformService.setKeepScreenOn(on));
  }

  /// 下一帧把焦点给 [node]；它这一帧没有显示出来（比如还在打开时没有按钮），
  /// 焦点放在根上，按键（返回、菜单键换资源）照样由播放器处理
  void _focusAfter(FocusNode node, int generation) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _exiting || generation != _generation) return;
      if (node.context?.mounted == true) {
        node.requestFocus();
      } else if (!_root.hasFocus) {
        _root.requestFocus();
      }
    });
  }

  void _setStage(_MagnetStage stage) {
    if (!mounted || _stage == stage) return;
    setState(() {
      _stage = stage;
      _stageAge = 0;
    });
  }

  Future<void> _retire({bool stopped = false}) {
    _seekBar.cancel();
    ++_generation;
    _tick?.cancel();
    _save?.cancel();
    _hide?.cancel();
    _seekHintTimer?.cancel();
    _seekHint = false;
    final s = _session;
    _session = null;
    if (s != null) {
      s.window?.reset();
      // 先记下进度再收尾：换资源时新的那条从这里接着播
      _finished = (s.started ? _saveProgress(s) : Future<void>.value()).then((
        _,
      ) {
        // 继续观看、详情页的进度跟着更新
        if (s.started && _revision.mounted) _revision.state++;
        return s.finish(_service, stopped: stopped);
      });
    }
    return _finished;
  }

  /// 本机播放记录里的这一集
  PrivateItem? _recordOf(int? episode) {
    final id = _request.record(episode).id;
    return _store
        .history(_request.connection.id)
        .where((i) => i.id == id)
        .firstOrNull;
  }

  /// 这一集的资源：挑好的那条（只对详情页点的那一集）、上次播的那条排在前面
  Future<List<MagnetSource>> _loadSources(int? episode) async {
    final api = await _api;
    if (api == null) {
      throw const MagnetIndexException('片源已经切换，请重新打开');
    }
    final r = await api.playSources(
      _request.media,
      season: _request.season,
      episode: episode,
    );
    final out = <MagnetSource>[];
    void add(MagnetSource? s) {
      if (s != null && !out.any((o) => o.infoHash == s.infoHash)) out.add(s);
    }

    if (episode == _request.episode) add(_request.preferred);
    final last = _recordOf(episode)?.source;
    if (last != null) {
      add(r.items.where((i) => i.infoHash == last).firstOrNull);
    }
    r.items.forEach(add);
    return out;
  }

  /// 打开（重新打开）正在选中的这一集、这一条资源。[fallback]：上一条不行，
  /// 自动换到这一条
  Future<void> _open({
    bool fallback = false,
    bool manual = false,
    Duration? continueAt,
  }) async {
    _tries = fallback ? _tries + 1 : 1;
    final previous = _retire(stopped: !fallback);
    final generation = _generation;
    // 查询和取元数据不依赖窗口可见性。只有启动解码器时才要求在前台。
    bool current() => mounted && !_exiting && generation == _generation;
    setState(() {
      _error = null;
      _ended = _buffering = _controls = false;
      _stage = _MagnetStage.query;
      _stageAge = 0;
    });
    _focusAfter(_back, generation);
    await previous;
    if (!current()) return;
    final episode = _episode;

    // ── 查询资源 ──
    if (!_sourcesLoaded || _sourcesFor != episode) {
      try {
        final sources = await _loadSources(episode);
        if (!current()) return;
        _sources = sources;
        _sourcesFor = episode;
        _sourcesLoaded = true;
        _current = 0;
        _failed.clear();
      } on MagnetIndexException catch (e) {
        if (current()) _fail('取不到资源列表：${e.message}');
        return;
      } catch (_) {
        if (current()) _fail('取不到资源列表：索引服务器出错');
        return;
      }
    }
    if (_sources.isEmpty) {
      _fail(episode == null ? '暂时没有可以播的资源' : '第 $episode 集暂时没有可以播的资源');
      return;
    }
    final source = _sources[_current.clamp(0, _sources.length - 1)];
    // 手选、续播和最后一次机会保留完整等待时间。只在有可用备选时提前切换。
    final s = _Session(
      source,
      _request.season,
      episode,
      continueAt: continueAt,
      fastFallback:
          !manual &&
          _tries < _maxTries &&
          !(episode == _request.episode &&
              source.infoHash == _request.preferred?.infoHash) &&
          source.infoHash != _recordOf(episode)?.source &&
          _nextUntried() != null,
    );
    _session = s;
    _tick = Timer.periodic(const Duration(seconds: 1), (_) => _onTick(s));
    try {
      // ── 启动引擎、取元数据、选文件 ──
      final stream = await _service.prepare(
        source,
        season: _request.season,
        episode: episode,
        cancel: s.cancel,
        // 索引存了种子文件：直接用，不用等节点给元数据
        torrentFile: source.hasTorrent
            ? () async =>
                  (await _api)?.torrentFile(source.infoHash, cancel: s.cancel)
            : null,
        onStage: (stage) {
          if (!current()) return;
          _setStage(switch (stage) {
            MagnetPrepareStage.engine => _MagnetStage.engine,
            MagnetPrepareStage.metadata => _MagnetStage.metadata,
            MagnetPrepareStage.checking => _MagnetStage.checking,
          });
        },
      );
      if (s.finished) {
        await _bestEffort(() => _service.release(stream));
        return;
      }
      s.stream = stream;
      if (!current()) return;
      s.window = MagnetPlaybackWindow(_service, stream);
      _setStage(_MagnetStage.download);

      // ── 本机中转 + 播放器 ──
      final relay = await ref.read(magnetPlayerRelayProvider)(
        stream.endpoint.base,
        stream.media,
        stream.headers,
        s.mapBody,
      );
      if (s.finished) {
        await _bestEffort(relay.close);
        return;
      }
      s.relay = relay;
      if (current() && _foreground) unawaited(_startDecoder(s));
    } on MagnetPrepareException catch (e) {
      if (!current()) return;
      final (short, outcome) = switch (e.kind) {
        MagnetPrepareFailure.noMetadata => ('没取到元数据', MagnetOutcome.noMetadata),
        MagnetPrepareFailure.noFile => ('没有这一集的文件', null),
        MagnetPrepareFailure.disc => ('是光盘原盘', null),
        MagnetPrepareFailure.badLink => ('链接无效', null),
        MagnetPrepareFailure.rejected => ('引擎处理不了', null),
        MagnetPrepareFailure.engine => ('', null),
      };
      _fail(e.message, short: short.isEmpty ? null : short, outcome: outcome);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) return;
      if (current()) _fail('磁力引擎出错');
    } catch (_) {
      if (current()) _fail('本机中转启动失败');
    }
  }

  Future<void> _primeStartup(
    _Session s,
    Duration position,
    Duration duration,
  ) async {
    // 和底栏共享首次位图。即使旧引擎不支持或位图迟到，也不阻塞播放器开流。
    await _refreshPieces(
      s,
    ).timeout(const Duration(milliseconds: 350), onTimeout: () {});
    if (s != _session || s.primingDone.isCompleted || s.complete) return;
    await _service.prioritizeStartup(
      s.stream!,
      position: position,
      duration: duration,
      pieces: s.pieces,
      until: s.primingDone.future,
    );
  }

  /// open 会立即播放。最小化时保留已准备好的流和中转，等恢复窗口再启动。
  Future<void> _startDecoder(_Session s) async {
    final relay = s.relay!;
    bool current() => s == _session;
    try {
      final engine = ref.read(magnetPlayerEngineFactoryProvider)(
        hardwareDecode: ref.read(playerSettingsStorageProvider).hardwareDecode,
        sessionUri: relay.uri,
      );
      s.engine = engine;
      s.surface = engine.buildVideoView();
      final startup = PlaybackProgressEvidence();
      _listen(s, engine, startup, _generation);
      setState(() {});
      final record = _replayFromStart ? null : _recordOf(s.episode);
      final start = s.bounded(
        s.continueAt ?? record?.resumePosition() ?? Duration.zero,
      );
      s.position = start;
      s.fastStart = start == Duration.zero && s.stream!.matroska;
      unawaited(_primeStartup(s, start, record?.duration ?? Duration.zero));
      // open 自带播放，最小化时的 pause 必须排在它之后，不能被迟到的 open 覆盖。
      s.commands = _decoderCommand(
        s,
        () => engine.open(relay.uri.toString(), start: start),
      );
      await s.commands;
      if (!current()) return;
      if (_speed != 1) await _bestEffort(() => engine.setRate(_speed));
      if (_volume != 1) await _bestEffort(() => engine.setVolume(_volume));
      if (!current()) return;
      await s.mediaReady.future;
      if (!current()) return;
      if (start == Duration.zero) s.stopPriming();
      _setStage(_MagnetStage.starting);
      final target = s.bounded(start);
      if (target != start) {
        await engine.seek(target);
        if (!current()) return;
      }
      s.position = target;
      startup.arm(target);
    } catch (_) {
      if (current()) _fail(_decodeError);
    }
  }

  static const _decodeError = '无法读取或解码这个文件：可能是封装或编码不支持，或者下载的数据有问题。';

  Future<void> _decoderCommand(_Session s, Future<void> Function() run) async {
    try {
      await run();
    } catch (_) {
      if (s == _session) {
        _fail(_decodeError, short: '解码失败', outcome: MagnetOutcome.decodeError);
      }
    }
  }

  void _listen(
    _Session s,
    VideoEngine engine,
    PlaybackProgressEvidence startup,
    int generation,
  ) {
    bool current() => _session == s;
    s.listeners.addAll([
      engine.errorStream.listen((_) {
        if (_session == s) {
          _fail(
            _decodeError,
            short: '解码失败',
            outcome: MagnetOutcome.decodeError,
          );
        }
      }),
      if (engine case final AudioPresence presence)
        presence.audioStatusStream.listen((status) {
          if (status == AudioStatus.available || !_foreground || !current()) {
            return;
          }
          // 只有文件真的没有音轨才告诉索引；本机放不了不是资源的问题
          if (status == AudioStatus.missing) _report(s, MagnetOutcome.noAudio);
          final others = _sources.length > 1;
          SbToast.show(
            switch (status) {
              AudioStatus.deviceFailed => '系统的声音输出打不开，请检查音频设备',
              AudioStatus.undecodable when s.audios.length > 1 =>
                '这条音轨放不出声音，可以按菜单键换音轨',
              AudioStatus.undecodable =>
                others ? '本机放不出这条资源的声音，可以按菜单键换资源' : '本机放不出这条资源的声音',
              _ => others ? '这条资源没有声音，可以按菜单键换资源' : '这条资源没有声音',
            },
            icon: Icons.volume_off_rounded,
            tone: SbTone.warn,
          );
        }),
      engine.durationStream.listen((d) {
        if (!current() || d <= Duration.zero) return;
        if (!s.mediaReady.isCompleted) s.mediaReady.complete();
        if (s.duration != d) setState(() => s.duration = d);
      }),
      engine.bufferedStream.listen((end) {
        // 和节点、速度一起每秒刷新；这是播放器缓冲到的时间点，不是下载字节数。
        if (current() && !s.seeking) s.bufferedEnd = end;
      }),
      engine.positionStream.listen((p) {
        if (!current()) return;
        if (p > Duration.zero && !s.mediaReady.isCompleted) {
          s.mediaReady.complete();
        }
        if (!_foreground) return;
        if (!s.started) {
          if (p < s.position || !startup.observe(p)) return;
          _onStarted(s, generation);
        }
        final redraw = s.position.inSeconds != p.inSeconds;
        final previous = s.position;
        if (!s.updatePosition(p)) return;
        if (s.position != previous) s.window?.playbackAdvanced();
        if (_controls && redraw) setState(() {});
      }),
      engine.bufferingStream.listen((b) {
        if (!current() || _buffering == b) return;
        if (!b) s.window?.playbackAdvanced();
        setState(() => _buffering = b);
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
  }

  void _onStarted(_Session s, int generation) {
    if (kDebugMode) {
      debugPrint('[磁力起播] 播放时钟已推进 +${s.clock.elapsedMilliseconds}ms');
    }
    s.stopPriming();
    s.started = true;
    _replayFromStart = false;
    _failed.remove(s.source.infoHash);
    _report(s, MagnetOutcome.started);
    _save = Timer.periodic(const Duration(seconds: 10), (_) {
      if (s == _session && !s.paused) unawaited(_saveProgress(s));
    });
    setState(() {});
    _focusAfter(_root, generation);
  }

  /// 位图独立于超时检查。旧引擎或种子缺少分片信息时只显示已知的缓存量。
  Future<void> _refreshPieces(_Session s) async {
    final stream = s.stream;
    final visible = !s.started || _controls || _buffering;
    if (stream == null ||
        s.readingPieces ||
        s.complete ||
        s.stats?.initializing == true ||
        !_foreground ||
        // 控件收起时也要维护连续窗口，但不必每秒都取整种位图。
        (!visible && (s.window?.reading != true || s.sincePrepared % 3 != 0))) {
      return;
    }
    final stats = s.stats;
    if (stats != null &&
        stream.fileIndex < stats.fileProgress.length &&
        s.pieces?.bytes == stats.fileBytes(stream.fileIndex)) {
      return;
    }
    s.readingPieces = true;
    try {
      final pieces = await _service.cachedPieces(stream, cancel: s.cancel);
      if (s != _session || !mounted || pieces == null || s.complete) return;
      if (pieces.bytes != s.pieces?.bytes ||
          !listEquals(pieces.ranges, s.pieces?.ranges)) {
        s.pieces = pieces;
        if (!s.started || _controls || _buffering) setState(() {});
      }
    } catch (_) {
      // 校验中或引擎暂时不可用，不影响播放、换源和返回。
    } finally {
      s.readingPieces = false;
    }
  }

  /// 每秒一次：问 rqbit 下载情况，起播前检查有没有节点、是不是停住了
  Future<void> _onTick(_Session s) async {
    if (s != _session || s.finished || !_foreground) return;
    _stageAge++;
    final stream = s.stream;
    if (stream != null) {
      s.sincePrepared++;
      s.sinceGrowth++;
      if (!s.polling) {
        s.polling = true;
        try {
          final stats = await _service.stats(stream);
          if (s != _session) return;
          s.stats = stats;
          unawaited(_refreshPieces(s));
          final have = s.fileCache?.bytes ?? 0;
          final noPeers =
              stats.state == 'live' &&
              have == 0 &&
              stats.livePeers == 0 &&
              (stats.downloadSpeed ?? 0) <= 0;
          s.noPeerPolls = noPeers ? s.noPeerPolls + 1 : 0;
          // 校验已缓存的部分时不算停住，也还没开始连节点
          if (have > s.downloaded || stats.initializing) {
            s.downloaded = have;
            s.sinceGrowth = 0;
          }
          if (stats.initializing) s.sincePrepared = 0;
        } catch (_) {
          // 引擎一时没回：下一秒再问
          s.noPeerPolls = 0;
        } finally {
          s.polling = false;
        }
      }
    }
    if (s != _session || !mounted || !_foreground) return;
    final pieces = s.pieces;
    if (pieces == null ||
        s.complete ||
        s.seeking ||
        s.paused ||
        s.stats?.initializing == true) {
      s.window?.reset();
    } else {
      s.window?.tick(
        pieces: pieces,
        duration: s.duration,
        speed: _speed,
        waiting: !s.started || _buffering,
        bufferAhead: s.progress.bufferAhead,
      );
    }
    if (!s.started && s.fastFallback && _layers == 0) {
      // 不把提前放弃当作确定失败回传。下载有进展不代表播放器拿到了起播分片。
      if (stream == null &&
          _stage == _MagnetStage.metadata &&
          _stageAge >= 30) {
        _fail('获取元数据较慢', short: '获取元数据较慢');
        return;
      }
      if (_stage == _MagnetStage.download &&
          !s.complete &&
          s.noPeerPolls >= 20) {
        _fail('等待下载时间过长', short: '暂时没连上节点');
        return;
      }
      if (stream != null && s.sincePrepared >= 45) {
        _fail('等待起播时间过长', short: '起播较慢');
        return;
      }
    }
    if (!s.started && stream != null && _layers == 0) {
      final t = widget.timeouts;
      final peers = s.stats?.livePeers ?? 0;
      if (!s.complete &&
          peers == 0 &&
          s.downloaded == 0 &&
          s.sincePrepared >= t.noPeers) {
        _fail(
          '等了 ${t.noPeers} 秒一个节点都没有连上：这条资源可能没人做种了',
          short: '连不上节点',
          outcome: MagnetOutcome.stalled,
        );
        return;
      }
      if (!s.complete && s.sinceGrowth >= t.downloadStall) {
        _fail(
          '下载停住了：${t.downloadStall} 秒没有新的数据',
          short: '下载停住了',
          outcome: MagnetOutcome.stalled,
        );
        return;
      }
      if (s.sincePrepared >= t.firstFrame) {
        _fail(
          '已等 ${t.firstFrame} 秒仍未开始播放，${_sources.length > 1 ? '请重试或换资源' : '请重试'}。',
          short: '起播超时',
          outcome: MagnetOutcome.stalled,
        );
        return;
      }
    }
    if (s.started) {
      // 普通缓冲只提示。必须是正在等的同一字节一直未校验，才允许换源；
      // 其他位置下载再快也不能重置这个时限。
      final blocked = s.window?.blockedFor ?? 0;
      final limit = s.fastFallback
          ? widget.timeouts.gapFallback
          : widget.timeouts.downloadStall;
      if (blocked >= limit && _layers == 0 && !_seekBar.active && !_casting) {
        _fail(
          '当前播放位置的分片等了 $blocked 秒仍未下载到，${_sources.length > 1 ? '请重试或换资源' : '请重试'}。',
          short: '缺少当前分片',
          outcome: MagnetOutcome.stalled,
          switchOnGap: s.fastFallback,
        );
        return;
      }
      s.stalledFor = _buffering && !s.paused ? s.stalledFor + 1 : 0;
      if (s.stalledFor == widget.timeouts.stallHint) {
        _report(s, MagnetOutcome.stalled);
        SbToast.show(
          blocked > 0 && s.fastFallback
              ? '当前分片迟迟未到，即将换资源续播'
              : _sources.length > 1
              ? '下载太慢，卡住了：可以按菜单键换资源'
              : '下载太慢，卡住了',
          icon: Icons.hourglass_bottom_rounded,
          tone: SbTone.warn,
        );
      }
    }
    if (!s.started || _controls || _buffering) setState(() {});
  }

  Future<void> _saveProgress(_Session s) async {
    if (!s.started || s.position <= Duration.zero) return;
    final item = _request.record(
      s.episode,
      position: s.position,
      duration: s.duration,
      source: s.stream?.infoHash ?? s.source.infoHash,
    );
    await _bestEffort(() => _store.checkpoint(_request.connection.id, item));
  }

  void _complete(_Session s) {
    // 只认解码器的 EOF，不能用下载完成或历史记录的 95% 阈值代替。
    // 连播会通过 _open 收尾，切集之前先标记本集。
    s.completed = true;
    final next = s.finishAtEnd(
      next: _neighbour(1),
      foreground: _foreground,
      autoNext: ref.read(playerSettingsStorageProvider).autoNext,
    );
    _closeLayers();
    if (next != null) {
      SbToast.show(
        '继续播放第 ${next.episode} 集',
        icon: Icons.skip_next_rounded,
        tone: SbTone.neutral,
      );
      _switchEpisode(next.episode);
      return;
    }
    unawaited(_retire());
    setState(() => _ended = true);
    _focusAfter(_play, _generation);
  }

  /// 「投屏」：选好设备后结束本机这一集（记下进度），投屏自己向引擎要流；
  /// 退出投屏后从电视停下的集重新打开（进度已经写进播放记录，从那里接着）。
  Future<void> _openCast() async {
    final s = _session;
    if (s == null || _exiting) return;
    final episodes = <int?>[
      if (_hasEpisodes)
        for (final e in _episodes) e.episode
      else
        _episode,
    ];
    final index = _hasEpisodes ? _episodeIndex : 0;
    final queue = MagnetCastQueue(
      title: _request.title,
      episodes: episodes,
      season: _request.season,
      sourcesFor: _loadSources,
      service: _service,
      startEpisode: _episode,
      startSource: s.source,
      save: (episode, position, duration, hash) async {
        await _store.checkpoint(
          _request.connection.id,
          _request.record(
            episode,
            position: position,
            duration: duration,
            source: hash,
          ),
        );
        if (_revision.mounted) _revision.state++;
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
    if (!handedOver || !mounted || _exiting) return;
    _casting = false;
    if (result != null) _episode = episodes[result.index];
    _replayFromStart = false;
    // 在电视上已经播完，不要刚清掉缓存又自动从头下载。
    if (result != null && queue.completedIndex == result.index) {
      setState(() => _ended = true);
      if (_foreground) _focusAfter(_play, _generation);
      return;
    }
    _ended = false;
    if (!_foreground) {
      _reopenOnResume = true;
      return;
    }
    unawaited(_open());
  }

  /// 换一集：结束这一集（记下进度、让 rqbit 暂停），再查那一集的资源
  void _switchEpisode(int episode) {
    if (_exiting || !_foreground) return;
    if (episode == _episode && !_ended && _error == null) return;
    _episode = episode;
    _replayFromStart = false;
    unawaited(_open());
  }

  void _setSpeed(double speed) {
    if (speed == _speed) return;
    setState(() => _speed = speed);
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

  void _closeLayers() {
    if (_layers > 0 && mounted) closeSbLayers(context);
  }

  void _replay() {
    if (!_ended || _exiting || !_foreground) return;
    _replayFromStart = true;
    unawaited(_open());
  }

  /// 这次尝试不行。资源本身的问题（[short] 不为空：没元数据、没节点、
  /// 停住、解码失败……）起播前自动换一条没试过的，一轮最多试 [_maxTries] 条；
  /// 引擎、索引、中转出错直接停在错误页。
  void _fail(
    String message, {
    String? short,
    MagnetOutcome? outcome,
    bool switchOnGap = false,
  }) {
    final s = _session;
    if (s != null) {
      if (outcome != null) _report(s, outcome);
      if (short != null) _failed[s.source.infoHash] = short;
    }
    _closeLayers();
    if (short != null &&
        s != null &&
        (!s.started || switchOnGap) &&
        _tries < _maxTries) {
      final next = _nextUntried();
      if (next != null) {
        SbToast.show(
          '这条资源$short，换下一条试试',
          icon: Icons.swap_horiz_rounded,
          tone: SbTone.neutral,
        );
        _current = next;
        // 即使已看过 95%（历史记录通常视为已播完），此处仍要原位续播。
        unawaited(
          _open(
            fallback: true,
            continueAt: s.started ? s.position : s.continueAt,
          ),
        );
        return;
      }
    }
    unawaited(_retire());
    setState(() => _error = message);
    _focusAfter(_retry, _generation);
  }

  /// 下一条还没试过的资源
  int? _nextUntried() {
    for (var i = 0; i < _sources.length; i++) {
      if (i != _current &&
          !_sources[i].disc &&
          !_failed.containsKey(_sources[i].infoHash)) {
        return i;
      }
    }
    return null;
  }

  /// 换到第 [i] 条资源（换资源面板里选的）：在播的从当前位置接着播
  void _chooseSource(int i) {
    if (_exiting || !_foreground || i < 0 || i >= _sources.length) return;
    final s = _session;
    if (i == _current && s != null && _error == null && !_ended) return;
    _current = i;
    _ended = false;
    unawaited(_open(manual: true));
  }

  static String get _platform =>
      defaultTargetPlatform == TargetPlatform.windows ? 'windows' : 'macos';

  /// 告诉索引这条资源能不能播（帮它给资源排序）。同一次尝试同一个结果只报
  /// 一次，失败不影响播放。
  void _report(_Session s, MagnetOutcome outcome) {
    if (!s.reported.add(outcome)) return;
    final report = MagnetPlaybackReport(
      infoHash: s.source.infoHash,
      outcome: outcome,
      platform: _platform,
      fileIndex: s.stream?.fileIndex,
      startupMs: outcome == MagnetOutcome.started
          ? s.clock.elapsedMilliseconds
          : null,
      appVersion: _appVersion,
    );
    unawaited(
      _api.then((api) async {
        await api?.report(report);
      }, onError: (Object _) {}),
    );
  }

  Future<void> _seek(Duration step) async {
    final s = _session;
    if (s != null) await _seekTo(s.position + step);
  }

  Future<void> _seekTo(Duration to) async {
    final s = _session;
    if (s == null || !s.started || s.seeking || !_foreground) return;
    final target = s.bounded(to);
    if (target == s.position) return;
    s.window?.reset();
    s.stalledFor = 0;
    s.seeking = true;
    try {
      await s.engine!.seek(target);
      if (_session != s) return;
      setState(() {
        s.seekLanded(target);
        s.bufferedEnd = Duration.zero;
        _seekHint = !_controls;
      });
      _seekHintTimer?.cancel();
      if (_seekHint) {
        _seekHintTimer = Timer(const Duration(milliseconds: 1400), () {
          if (s == _session) setState(() => _seekHint = false);
        });
      }
    } catch (_) {
      if (_session == s) {
        _fail(_decodeError, short: '解码失败', outcome: MagnetOutcome.decodeError);
      }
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
    final paused = s.userPaused || !_foreground;
    if (s.paused == paused) return;
    setState(() => s.paused = paused);
    if (paused) s.window?.reset();
    if (paused && s.started) {
      unawaited(_saveProgress(s));
      _showControls();
    } else {
      _scheduleHide();
    }
    s.commands = s.commands.then((_) async {
      if (s != _session || s.paused != paused) return;
      await _decoderCommand(s, paused ? s.engine!.pause : s.engine!.play);
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_exiting) return;
    if (state == AppLifecycleState.detached) {
      _foreground = false;
      _awake(false);
      _reopenOnResume = !_casting && !_ended && _error == null;
      unawaited(_retire());
    } else if (state == AppLifecycleState.resumed && !_foreground) {
      _foreground = true;
      _awake(true);
      if (_casting) return;
      if (_ended) {
        _focusAfter(_play, _generation);
        return;
      }
      if (_error != null) return;
      final s = _session;
      if (_reopenOnResume) {
        _reopenOnResume = false;
        unawaited(_open());
      } else if (s != null && s.engine != null) {
        _syncPause(s);
      } else if (s != null && s.relay != null) {
        unawaited(_startDecoder(s));
      }
    } else if (_foreground &&
        (state == AppLifecycleState.hidden ||
            state == AppLifecycleState.paused)) {
      _foreground = false;
      _awake(false);
      // 即使还没收到连续的时钟采样，已打开的解码器也可能出声。
      final s = _session;
      if (s != null && s.engine != null) _syncPause(s);
    }
  }

  void _scheduleHide() {
    _hide?.cancel();
    final s = _session;
    if (_controls &&
        _layers == 0 &&
        !_seekBar.active &&
        s != null &&
        s.started &&
        !s.paused) {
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
      if (_session case final s?) unawaited(_refreshPieces(s));
    }
    _scheduleHide();
  }

  Future<void> _exit() async {
    if (_exiting) return;
    _exiting = true;
    _showing.remove(this);
    final done = _retire(stopped: true);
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
        next == null ? _replay() : _switchEpisode(next.episode);
      }
      return KeyEventResult.handled;
    }
    final s = _session;
    if (SbKeys.isMenu(key) &&
        (s == null || !s.started) &&
        !_exiting &&
        !_ended &&
        _sources.length > 1) {
      // 还在打开或者出错了：菜单键直接换资源
      if (down) unawaited(_openSources());
      return KeyEventResult.handled;
    }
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
    _seekBar.dispose();
    for (final n in [_root, _back, _retry, _play, _seekNode]) {
      n.dispose();
    }
    _layerRevision.dispose();
    super.dispose();
  }

  String get _title {
    final name = _request.title;
    final ep = _episode;
    return ep == null ? name : '$name · 第 $ep 集';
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
                if (!opening)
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
                              ? Icons.link_off_rounded
                              : Icons.downloading_rounded,
                          title: _exiting
                              ? '正在退出播放'
                              : _ended
                              ? '播放完毕'
                              : '无法播放这条资源',
                          text:
                              _error ??
                              [
                                _title,
                                if (s != null) magnetSourceTitle(s.source),
                              ].join('\n'),
                          actions: [
                            if (_ended && !_exiting && _neighbour(1) != null)
                              SbStateAction(
                                label: '播放下一集',
                                icon: Icons.skip_next_rounded,
                                focusNode: _play,
                                onPressed: () =>
                                    _switchEpisode(_neighbour(1)!.episode),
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
                                onPressed: () => _open(manual: true),
                              ),
                            if (!_ended && !_exiting && _sources.length > 1)
                              SbStateAction(
                                label: '换资源',
                                icon: Icons.swap_horiz_rounded,
                                onPressed: _openSources,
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
                else if (s == null || !s.started)
                  _playerPanel(context, s, side)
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
                  if (_controls || _buffering) _playerPanel(context, s, side),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}
