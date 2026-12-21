import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../player_buffering.dart';
import 'media_kit_subtitles.dart';
import 'mpv_error_watch.dart';
import 'playback_target.dart';
import 'video_engine.dart';

/// 基于 media_kit / libmpv 的播放引擎：桌面端全部播放，以及 iOS 的私人服务器播放
///
/// 修复了旧代码 `vo: null` 的 bug（`vo=null` 是"禁用视频输出"而非"软解"）。
/// 现在 `vo` 固定为 `gpu`，硬解由 libmpv 属性 `hwdec` 控制。
class MediaKitEngine implements VideoEngine, AudioTrackControl, AudioPresence {
  final bool hardwareDecode;
  final PlaybackTarget target;

  /// libmpv 等网络数据的上限。磁力的流在等数据块时连接一直开着、不回数据，
  /// 要放宽很多。
  final Duration networkTimeout;
  final bool magnetStream;
  late final Future<void> _cacheReady;

  late final Player _player;
  late final VideoController _controller;

  // 流订阅
  StreamSubscription<Duration>? _posSub;
  StreamSubscription<Duration>? _durSub;
  StreamSubscription<bool>? _bufSub;
  StreamSubscription<Duration>? _bufferedSub;
  StreamSubscription<bool>? _playSub;
  StreamSubscription<dynamic>? _errSub;
  StreamSubscription<bool>? _completedSub;
  StreamSubscription<Tracks>? _tracksSub;
  StreamSubscription<Track>? _trackSub;
  Timer? _positionThrottleTimer;
  Timer? _bufferThrottleTimer;

  Duration? _pendingPosition;
  Duration? _pendingBuffer;
  Duration? _lastPosition;
  Duration? _lastBuffer;

  double _playbackRate = 1.0;
  int? _selectedBitrate;
  PlaybackBufferTuning? _appliedTuning;

  /// 私人服务器和磁力：能自己恢复的错误不报给播放器，免得放得好好的被停掉。
  /// 等待时间比 [networkTimeout] 长一点，断流先由 libmpv 自己超时。
  late final _errorWatch = MpvErrorWatch(
    patience: networkTimeout + const Duration(seconds: 5),
    onFailed: (message) => _errorCtrl.add(target.errorMessage(message)),
    onSilentAudio: _audioStatusCtrl.add,
  );

  // 转发流
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _completedCtrl = StreamController<bool>.broadcast();
  final _qualitiesCtrl = StreamController<List<VideoQuality>>.broadcast();
  final _currentQualityCtrl = StreamController<VideoQuality>.broadcast();
  final _subtitlesCtrl = StreamController<List<SubtitleChoice>>.broadcast();
  final _currentSubtitleCtrl = StreamController<SubtitleChoice?>.broadcast();

  var _subtitleTracks = MediaKitSubtitles(const []);
  int _subtitleRevision = 0;

  final _audioTracksCtrl = StreamController<List<AudioChoice>>.broadcast();
  final _currentAudioCtrl = StreamController<AudioChoice?>.broadcast();
  final _audioStatusCtrl = StreamController<AudioStatus>.broadcast();
  bool? _hasAudio;
  // 音轨 id → 原始 AudioTrack（setAudioTrack 需要原始对象）
  Map<String, AudioTrack> _audioById = const {};
  List<AudioChoice> _audioChoices = const [];
  int _audioRevision = 0;

  // 画质 id → 原始 VideoTrack（setVideoTrack 需要原始对象）
  final Map<String, VideoTrack> _trackById = {};

  MediaKitEngine({
    required this.hardwareDecode,
    this.target = const PlaybackTarget.public(),
    this.networkTimeout = const Duration(seconds: 10),
    this.magnetStream = false,
  }) {
    _player = Player(
      // bufferSize 对应 libmpv 的 demuxer-max-bytes/back-bytes，必须构造时传入
      // （后置 setProperty 对已开流不生效）。默认 32 MiB 对 HLS 多码率偏小。
      configuration: const PlayerConfiguration(
        vo: 'gpu',
        bufferSize: 64 * 1024 * 1024,
      ),
    );
    _controller = VideoController(_player);
    _applyHwdec();
    _cacheReady = _applyCacheTuning();
    _wireStreams();
  }

  Future<void> _applyHwdec() async {
    try {
      final native = _player.platform;
      if (native is NativePlayer) {
        await native.setProperty('hwdec', hardwareDecode ? 'auto-safe' : 'no');
      }
    } catch (_) {
      // 属性设置失败不影响播放，libmpv 使用默认值
    }
  }

  /// 调优 libmpv 缓冲参数，改善起播速度和卡顿率。
  ///
  /// libmpv 的 `demuxer-readahead-secs` / `cache-secs` 默认仅 1s，对 HLS
  /// （2-6s 分片）极不友好，是卡顿主因。每个属性独立 try-catch，
  /// 失败回退默认值，不影响其他属性。
  Future<void> _applyCacheTuning() async {
    final native = _player.platform;
    if (native is! NativePlayer) return;
    final props = {
      // 磁力只用解封装后的连续播放时间作为起播、断流后恢复的水位。
      // 不因拿到一两帧就立刻开播，也不必等整个预读窗口填满。
      'cache-pause-initial': magnetStream ? 'yes' : 'no',
      if (magnetStream) ...{
        'cache': 'yes',
        'cache-pause': 'yes',
        'cache-pause-wait': '5',
      },
      // media_kit 默认 5s，HLS master 握手慢时易误判
      'network-timeout': '${networkTimeout.inSeconds}',
      // 软解时多线程加速（默认 1）；hwdec=auto-safe 时影响小
      'vd-lavc-threads': '4',
    };
    for (final e in props.entries) {
      try {
        await native.setProperty(e.key, e.value);
      } catch (_) {
        // 单个属性失败不影响其他
      }
    }
    await _applyDynamicCacheTuning(force: true);
  }

  Future<void> _applyDynamicCacheTuning({bool force = false}) async {
    final native = _player.platform;
    if (native is! NativePlayer) return;
    // 磁力尽早把下一段拉进解码器，仍由 demuxer-max-bytes 限制在 64 MiB。
    final tuning = magnetStream
        ? const PlaybackBufferTuning(readaheadSeconds: 90, cacheSeconds: 90)
        : PlaybackBufferTuning.forPlayback(
            playbackRate: _playbackRate,
            bitrate: _selectedBitrate,
          );
    if (!force && tuning == _appliedTuning) return;

    final props = {
      'cache-secs': '${tuning.cacheSeconds}',
      'demuxer-readahead-secs': '${tuning.readaheadSeconds}',
    };
    for (final property in props.entries) {
      try {
        await native.setProperty(property.key, property.value);
      } catch (_) {
        // 动态调优失败时继续沿用上一次或 libmpv 默认配置。
      }
    }
    _appliedTuning = tuning;
  }

  void _wireStreams() {
    _posSub = _player.stream.position.listen(_onPosition);
    _durSub = _player.stream.duration.distinct().listen(_durationCtrl.add);
    _bufSub = _player.stream.buffering.distinct().listen(_bufferingCtrl.add);
    _bufferedSub = _player.stream.buffer.listen(_onBuffer);
    _playSub = _player.stream.playing.distinct().listen((playing) {
      _errorWatch.setPlaying(playing);
      _playingCtrl.add(playing);
    });
    if (target.isPrivate) {
      _errSub = _player.stream.log.listen(
        (e) => _errorWatch.log(prefix: e.prefix, level: e.level, text: e.text),
      );
      _completedSub = _player.stream.completed.listen((completed) {
        final state = _player.state;
        // 出错断掉的已经走 errorStream，不能再当成放完
        if (!completed || _errorWatch.ended(state.position, state.duration)) {
          _completedCtrl.add(completed);
        }
      });
    } else {
      // 公共片源的播放页自己等恢复、换线路
      _errSub = _player.stream.error.listen((e) {
        if (e.isNotEmpty) _errorCtrl.add(target.errorMessage(e));
      });
    }

    _tracksSub = _player.stream.tracks.listen((tracks) {
      // 缓存所有 track（包含 auto/no）以备后续 setVideoTrack 用
      for (final t in tracks.video) {
        _trackById[t.id] = t;
      }
      final usable = tracks.video
          .where(
            (t) => t.id != 'auto' && t.id != 'no' && t.w != null && t.h != null,
          )
          .toList();
      usable.sort((a, b) => (b.h ?? 0).compareTo(a.h ?? 0));
      _qualitiesCtrl.add(usable.map(_toQuality).toList(growable: false));

      _subtitleTracks = MediaKitSubtitles(tracks.subtitle);
      _subtitlesCtrl.add(_subtitleTracks.embedded);
      unawaited(_publishSubtitle());

      final audio = [
        for (final t in tracks.audio)
          if (t.id != 'auto' && t.id != 'no' && !t.uri) t,
      ];
      _audioById = {for (final t in audio) t.id: t};
      _audioChoices = List.unmodifiable([
        for (final (i, t) in audio.indexed)
          AudioChoice(
            id: t.id,
            label: trackLabel(t.title, t.language, '音轨 ${i + 1}'),
            detail: audioDetail(t.codec, t.channelscount),
          ),
      ]);
      // 文件打开后（有了真正的视频轨）才能判断有没有音轨
      if (tracks.video.any((t) => t.id != 'auto' && t.id != 'no')) {
        // 轨道列表会重复发，只在变了的时候说一次
        if (_hasAudio != audio.isNotEmpty) {
          _hasAudio = audio.isNotEmpty;
          _audioStatusCtrl.add(
            audio.isNotEmpty ? AudioStatus.available : AudioStatus.missing,
          );
        }
      }
      // 只有一条音轨时没得选，播放器隐藏入口
      _audioTracksCtrl.add(_audioChoices.length > 1 ? _audioChoices : const []);
      unawaited(_publishAudio());
    });

    _trackSub = _player.stream.track.listen((track) {
      unawaited(_publishSubtitle());
      unawaited(_publishAudio());
      final v = track.video;
      if (v.id == 'auto' || v.id == 'no') {
        _selectedBitrate = null;
        _currentQualityCtrl.add(const VideoQuality.auto());
      } else {
        final cached = _trackById[v.id] ?? v;
        _selectedBitrate = cached.bitrate;
        _currentQualityCtrl.add(_toQuality(cached));
      }
      unawaited(_applyDynamicCacheTuning());
    });
  }

  Future<void> _publishSubtitle() async {
    final revision = ++_subtitleRevision;
    final tracks = _subtitleTracks;
    SubtitleChoice? selected;
    try {
      selected = await tracks.current(_player);
    } catch (_) {
      selected = tracks.selection(_player.state.track.subtitle);
    }
    if (revision == _subtitleRevision && !_currentSubtitleCtrl.isClosed) {
      _currentSubtitleCtrl.add(selected);
    }
  }

  /// 当前音轨。选的是 auto 时问 libmpv 实际在放哪一条。
  Future<void> _publishAudio() async {
    final revision = ++_audioRevision;
    var id = _player.state.track.audio.id;
    final native = _player.platform;
    if ((id == 'auto' || !_audioById.containsKey(id)) &&
        native is NativePlayer) {
      try {
        final actual = await native.getProperty('current-tracks/audio/id');
        if (actual.isNotEmpty) id = actual;
      } catch (_) {
        // 读不到就按 media_kit 报的算
      }
    }
    final current = _audioChoices.where((a) => a.id == id).firstOrNull;
    if (revision == _audioRevision && !_currentAudioCtrl.isClosed) {
      _currentAudioCtrl.add(current);
    }
  }

  void _onPosition(Duration value) {
    if (value == _lastPosition || value == _pendingPosition) return;
    _pendingPosition = value;
    if (_positionThrottleTimer != null) return;
    _emitPendingPosition();
    _positionThrottleTimer = Timer(const Duration(milliseconds: 250), () {
      _positionThrottleTimer = null;
      _emitPendingPosition();
    });
  }

  void _emitPendingPosition() {
    final value = _pendingPosition;
    _pendingPosition = null;
    if (value == null || value == _lastPosition) return;
    _lastPosition = value;
    _errorWatch.observe(value);
    _positionCtrl.add(value);
  }

  void _onBuffer(Duration value) {
    if (value == _lastBuffer || value == _pendingBuffer) return;
    _pendingBuffer = value;
    if (_bufferThrottleTimer != null) return;
    _emitPendingBuffer();
    _bufferThrottleTimer = Timer(const Duration(milliseconds: 250), () {
      _bufferThrottleTimer = null;
      _emitPendingBuffer();
    });
  }

  void _emitPendingBuffer() {
    final value = _pendingBuffer;
    _pendingBuffer = null;
    if (value == null || value == _lastBuffer) return;
    _lastBuffer = value;
    _bufferedCtrl.add(value);
  }

  VideoQuality _toQuality(VideoTrack t) {
    if (t.id == 'auto' || t.id == 'no') return const VideoQuality.auto();
    return VideoQuality(id: t.id, width: t.w, height: t.h, bitrate: t.bitrate);
  }

  @override
  Stream<Duration> get positionStream => _positionCtrl.stream;

  @override
  Stream<Duration> get durationStream => _durationCtrl.stream;

  @override
  Stream<bool> get bufferingStream => _bufferingCtrl.stream;

  @override
  Stream<Duration> get bufferedStream => _bufferedCtrl.stream;

  @override
  Stream<bool> get playingStream => _playingCtrl.stream;

  @override
  Stream<bool> get completedStream =>
      target.isPrivate ? _completedCtrl.stream : _player.stream.completed;

  @override
  Stream<String> get errorStream => _errorCtrl.stream;

  @override
  Stream<List<VideoQuality>> get qualitiesStream => _qualitiesCtrl.stream;

  @override
  Stream<VideoQuality> get currentQualityStream => _currentQualityCtrl.stream;

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
  }) async {
    final validated = target.require(url, headers: headers);
    _errorWatch.cancel();
    _hasAudio = null;
    if (magnetStream) await _cacheReady;
    return _player.open(
      Media(
        validated.toString(),
        httpHeaders: target.isPrivate ? null : headers,
        // libmpv 的 start：加载文件时直接定位
        start: start > Duration.zero ? start : null,
      ),
    );
  }

  @override
  Future<void> play() => _player.play();

  @override
  Future<void> pause() => _player.pause();

  @override
  Future<void> playOrPause() => _player.playOrPause();

  @override
  Future<void> seek(Duration position) => _player.seek(position);

  @override
  Future<void> setRate(double rate) async {
    _playbackRate = rate;
    await _player.setRate(rate);
    await _applyDynamicCacheTuning();
  }

  @override
  Future<void> setVolume(double v01) =>
      _player.setVolume((v01.clamp(0.0, 1.0)) * 100);

  @override
  Stream<List<SubtitleChoice>> get subtitlesStream => _subtitlesCtrl.stream;

  @override
  Stream<SubtitleChoice?> get currentSubtitleStream =>
      _currentSubtitleCtrl.stream;

  @override
  Future<void> setSubtitle(SubtitleChoice? s) async {
    await _player.setSubtitleTrack(_subtitleTracks.trackFor(s));
    // 再点同一模式时，media_kit 的去重流不一定发事件。
    await _publishSubtitle();
  }

  @override
  Stream<AudioStatus> get audioStatusStream => _audioStatusCtrl.stream;

  @override
  Stream<List<AudioChoice>> get audioTracksStream => _audioTracksCtrl.stream;

  @override
  Stream<AudioChoice?> get currentAudioStream => _currentAudioCtrl.stream;

  @override
  Future<void> setAudioTrack(AudioChoice a) async {
    final t = _audioById[a.id];
    if (t == null) throw StateError('该音轨已不可用');
    await _player.setAudioTrack(t);
    await _publishAudio();
  }

  @override
  Future<void> setQuality(VideoQuality q) async {
    _selectedBitrate = q.bitrate;
    await _applyDynamicCacheTuning();
    if (q.isAuto) {
      await _player.setVideoTrack(VideoTrack.auto());
      return;
    }
    final t = _trackById[q.id];
    if (t != null) await _player.setVideoTrack(t);
  }

  @override
  Widget buildVideoView() {
    return Video(controller: _controller, controls: NoVideoControls);
  }

  @override
  Future<void> dispose() async {
    _subtitleRevision++;
    _audioRevision++;
    _positionThrottleTimer?.cancel();
    _bufferThrottleTimer?.cancel();
    await _posSub?.cancel();
    await _durSub?.cancel();
    await _bufSub?.cancel();
    await _bufferedSub?.cancel();
    await _playSub?.cancel();
    await _errSub?.cancel();
    await _completedSub?.cancel();
    _errorWatch.cancel();
    await _tracksSub?.cancel();
    await _trackSub?.cancel();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _bufferingCtrl.close();
    await _bufferedCtrl.close();
    await _playingCtrl.close();
    await _errorCtrl.close();
    await _completedCtrl.close();
    await _qualitiesCtrl.close();
    await _currentQualityCtrl.close();
    await _subtitlesCtrl.close();
    await _currentSubtitleCtrl.close();
    await _audioTracksCtrl.close();
    await _currentAudioCtrl.close();
    await _audioStatusCtrl.close();
    await _player.dispose();
  }
}
