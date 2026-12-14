import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:video_player/video_player.dart';

import '../../../core/network/bounded_response.dart';
import '../player_buffering.dart';
import 'native_subtitles.dart';
import 'playback_target.dart';
import 'subtitle_cue_view.dart';
import 'video_engine.dart';

/// 移动/TV 端播放引擎：基于 video_player
///
/// - Android：走 Media3 ExoPlayer，系统 MediaCodec 硬解
/// - iOS：走 AVPlayer
/// - 桌面：未支持（工厂层不会选到这里）
///
/// HLS 多码率：open 时并发拉取 master playlist 解析
/// `#EXT-X-STREAM-INF` 得到画质列表（同时记录每个档位的 sub-playlist URL）。
/// video_player 没有轨道选择 API，手动切画质通过 reopen sub-playlist URL
/// 实现（保留播放位置 + 播放状态）。依赖独立媒体组的 master 只走自动画质。
///
/// 内嵌字幕：video_player 同样没有文本轨 API，由 [NativeSubtitles] 通过自己的
/// 平台通道选轨、取字幕，[SubtitleCueView] 画在画面上。
class NativeEngine
    implements VideoEngine, AudioTrackControl, SuspendableEngine {
  NativeEngine({
    this.target = const PlaybackTarget.public(),
    NativeSubtitles? subtitles,
  }) : _subtitles = subtitles ?? NativeSubtitles();

  final PlaybackTarget target;
  final NativeSubtitles _subtitles;
  VideoPlayerController? _controller;
  Timer? _posTimer;
  // ExoPlayer/AVPlayer 有内部重试机制，瞬态错误（网络抖动、HLS master 首次
  // TLS 失败等）通常 1-2s 内自恢复。这里做 2.5s 去抖：收到 hasError 不立
  // 即冒泡，延迟后若 duration/isPlaying 显示实际已播放，则丢弃。
  Timer? _errorDebounceTimer;

  // 当前打开的 master / 源 URL（切画质或切 auto 时重开它）
  String _masterUrl = '';
  Map<String, String> _masterHeaders = const {};
  // quality.id → sub-playlist URL（仅 HLS master 有效）
  final Map<String, String> _qualityUrlById = {};
  int _openGeneration = 0;
  bool _disposed = false;
  bool _desiredPlaying = true;
  double _playbackRate = 1.0;
  double _volume = 1.0;

  VideoQuality _currentQuality = const VideoQuality.auto();

  // 最近一次打开的地址（切画质后是那一档的地址）和起播位置
  String _openedUrl = '';
  Duration _openedStart = Duration.zero;

  // 投屏接管时放掉了原生播放器：记下的地址和位置，播放时从这里重新打开
  ({String url, Duration position})? _suspended;

  // 去重 emit 的上一次值
  bool? _lastPlaying;
  bool? _lastCompleted;
  bool? _lastBuffering;
  Duration? _lastPosition;
  Duration? _lastDuration;
  Duration? _lastBuffered;
  String? _lastError;

  // 流
  final _positionCtrl = StreamController<Duration>.broadcast();
  final _durationCtrl = StreamController<Duration>.broadcast();
  final _bufferingCtrl = StreamController<bool>.broadcast();
  final _bufferedCtrl = StreamController<Duration>.broadcast();
  final _playingCtrl = StreamController<bool>.broadcast();
  final _completedCtrl = StreamController<bool>.broadcast();
  final _errorCtrl = StreamController<String>.broadcast();
  final _qualitiesCtrl = StreamController<List<VideoQuality>>.broadcast();
  final _currentQualityCtrl = StreamController<VideoQuality>.broadcast();
  final _audioTracksCtrl = StreamController<List<AudioChoice>>.broadcast();
  final _currentAudioCtrl = StreamController<AudioChoice?>.broadcast();

  // 用户选过的音轨：切画质重开地址后再选回来
  String? _audioId;

  // Widget 重建触发器（controller 切换时通知）
  final _controllerNotifier = ValueNotifier<VideoPlayerController?>(null);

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
  Stream<bool> get completedStream => _completedCtrl.stream;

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
    if (_disposed) return;
    url = target.require(url, headers: headers).toString();
    final generation = ++_openGeneration;
    _suspended = null;
    _masterUrl = url;
    _masterHeaders = Map.unmodifiable(headers ?? const {});
    _qualityUrlById.clear();
    _currentQuality = const VideoQuality.auto();
    _desiredPlaying = true;
    _qualitiesCtrl.add(const []);
    _currentQualityCtrl.add(const VideoQuality.auto());
    _audioId = null;
    _audioTracksCtrl.add(const []);
    _subtitles.reset();

    // 异步嗅探 HLS 画质列表（不阻塞播放）
    if (target.probesQualities) {
      unawaited(_probeQualities(url, generation, _masterHeaders));
    }

    await _openUrl(
      url,
      generation: generation,
      headers: _masterHeaders,
      resumePosition: start,
    );
  }

  /// 内部：打开指定 URL（切画质时复用），保留当前位置 + 播放状态
  Future<void> _openUrl(
    String url, {
    required int generation,
    Map<String, String> headers = const {},
    Duration? resumePosition,
  }) async {
    _openedUrl = url;
    _openedStart = resumePosition ?? Duration.zero;
    await _disposeController();
    if (_disposed || generation != _openGeneration) return;
    _resetCachedState();
    _bufferingCtrl.add(true);

    final controller = VideoPlayerController.networkUrl(
      // Disposing the previous controller may have yielded while the private
      // session was revoked. Recheck at the actual decoder boundary.
      target.isPrivate ? target.require(url, headers: headers) : Uri.parse(url),
      httpHeaders: headers,
    );
    _controller = controller;
    _controllerNotifier.value = controller;

    controller.addListener(_onControllerChanged);

    try {
      await controller.initialize().timeout(
        const Duration(seconds: 20),
        onTimeout: () {
          throw TimeoutException('打开视频超时（20s）');
        },
      );
    } catch (e) {
      if (!_stale(controller, generation)) {
        _errorCtrl.add(target.errorMessage(e.toString()));
      }
      return;
    }
    // 换片、挂起和销毁都由 _disposeController 统一接管旧播放器的释放。
    if (_stale(controller, generation)) return;

    final d = controller.value.duration;
    if (d > Duration.zero) {
      _lastDuration = d;
      _durationCtrl.add(d);
    }

    if (resumePosition != null && resumePosition > Duration.zero) {
      try {
        await controller.seekTo(resumePosition);
      } catch (error) {
        if (_stale(controller, generation)) return;
        debugPrint('恢复播放位置失败: $error');
      }
      if (_stale(controller, generation)) return;
    }

    try {
      await controller.setPlaybackSpeed(_playbackRate);
      if (_stale(controller, generation)) return;
      await controller.setVolume(_volume);
    } catch (error) {
      debugPrint('恢复播放器参数失败: $error');
    }
    if (_stale(controller, generation)) return;

    _startPositionTimer();
    unawaited(_loadAudioTracks(controller, generation));
    // video_player 只在测试里公开 playerId；字幕通道要用它在原生侧找到同一个播放器。
    // ignore: invalid_use_of_visible_for_testing_member
    unawaited(_subtitles.attach(controller.playerId));

    try {
      if (_desiredPlaying) {
        await controller.play();
      }
    } catch (e) {
      if (!_stale(controller, generation)) {
        _errorCtrl.add(target.errorMessage(e.toString()));
      }
    }
  }

  bool _stale(VideoPlayerController c, int generation) =>
      _disposed || generation != _openGeneration || !identical(_controller, c);

  /// ExoPlayer / AVPlayer 打开文件后就知道有哪些音轨；没有变化通知，选完再读一次。
  Future<void> _loadAudioTracks(
    VideoPlayerController c,
    int generation, {
    bool restore = true,
  }) async {
    try {
      if (!c.isAudioTrackSupportAvailable()) return;
      var tracks = await c.getAudioTracks();
      if (_stale(c, generation)) return;
      final wanted = _audioId;
      if (restore &&
          wanted != null &&
          tracks.any((t) => t.id == wanted && !t.isSelected)) {
        await c.selectAudioTrack(wanted);
        if (_stale(c, generation)) return;
        tracks = await c.getAudioTracks();
        if (_stale(c, generation)) return;
      }
      final choices = [
        for (final (i, t) in tracks.indexed)
          AudioChoice(
            id: t.id,
            label: trackLabel(t.label, t.language, '音轨 ${i + 1}'),
            detail: audioDetail(t.codec, t.channelCount),
          ),
      ];
      // 只有一条音轨时没得选，播放器隐藏入口
      _audioTracksCtrl.add(choices.length > 1 ? choices : const []);
      final selected = tracks.where((t) => t.isSelected).firstOrNull;
      _currentAudioCtrl.add(
        choices.where((a) => a.id == selected?.id).firstOrNull,
      );
    } catch (error) {
      debugPrint('读取音轨失败: $error');
    }
  }

  void _onControllerChanged() {
    final v = _controller?.value;
    if (v == null) return;

    if (v.hasError) {
      final msg = v.errorDescription ?? 'Unknown playback error';
      // 已经 emit 过这条错误，不再重复安排去抖
      if (msg == _lastError) return;
      // 去抖：延迟 2.5s 观察 ExoPlayer 是否自恢复
      if (_errorDebounceTimer?.isActive ?? false) return;
      _errorDebounceTimer = Timer(const Duration(milliseconds: 2500), () {
        final now = _controller?.value;
        if (now == null) return;
        // 2.5s 后底层仍明确处于错误态才冒泡。duration/playing 都不能证明
        // 首帧已渲染，也不应被用来吞掉真实错误。
        if (now.hasError && now.errorDescription == msg) {
          _lastError = msg;
          _errorCtrl.add(target.errorMessage(msg));
        }
      });
      return;
    }

    if (v.isPlaying != _lastPlaying) {
      _lastPlaying = v.isPlaying;
      _playingCtrl.add(v.isPlaying);
    }
    if (v.isBuffering != _lastBuffering) {
      _lastBuffering = v.isBuffering;
      _bufferingCtrl.add(v.isBuffering);
    }
    final d = v.duration;
    if (d > Duration.zero && d != _lastDuration) {
      _lastDuration = d;
      _durationCtrl.add(d);
    }
    // video_player also computes isCompleted as position == duration on
    // position updates. Initial 0/0 while the length is unknown isn't EOF.
    if (v.isInitialized &&
        d > Duration.zero &&
        v.isCompleted != _lastCompleted) {
      _lastCompleted = v.isCompleted;
      _completedCtrl.add(v.isCompleted);
    }
    // 只展示包含当前播放位置的连续缓冲段，避免 seek 后把离散区间之间的
    // 空洞误画成已缓存。
    final bufferedEnd = continuousBufferedEnd(
      position: v.position,
      ranges: v.buffered.map(
        (range) => PlaybackBufferRange(start: range.start, end: range.end),
      ),
    );
    final previousBuffered = _lastBuffered;
    final bufferedDelta = previousBuffered == null
        ? null
        : (bufferedEnd - previousBuffered).abs();
    if (bufferedEnd != previousBuffered &&
        (bufferedDelta == null ||
            bufferedDelta >= const Duration(milliseconds: 250))) {
      _lastBuffered = bufferedEnd;
      _bufferedCtrl.add(bufferedEnd);
    }
  }

  void _startPositionTimer() {
    _posTimer?.cancel();
    _posTimer = Timer.periodic(const Duration(milliseconds: 300), (_) {
      final v = _controller?.value;
      if (v == null || !v.isInitialized) return;
      final p = v.position;
      if (p != _lastPosition) {
        _lastPosition = p;
        _positionCtrl.add(p);
      }
    });
  }

  void _resetCachedState() {
    _lastPlaying = null;
    _lastCompleted = null;
    _lastBuffering = null;
    _lastPosition = null;
    _lastDuration = null;
    _lastBuffered = null;
    _lastError = null;
    _errorDebounceTimer?.cancel();
    _errorDebounceTimer = null;
  }

  Future<void> _disposeController() async {
    _posTimer?.cancel();
    _posTimer = null;
    _errorDebounceTimer?.cancel();
    _errorDebounceTimer = null;
    final old = _controller;
    _controller = null;
    _controllerNotifier.value = null;
    if (old != null) {
      old.removeListener(_onControllerChanged);
      // 原生播放器还在时先拆字幕会话
      await _subtitles.detach();
      await old.dispose();
    }
  }

  // ── HLS 画质嗅探 ──

  Future<void> _probeQualities(
    String url,
    int generation,
    Map<String, String> headers,
  ) async {
    if (!url.toLowerCase().contains('.m3u8')) return;
    try {
      final dio = Dio(
        BaseOptions(
          connectTimeout: const Duration(seconds: 5),
          receiveTimeout: const Duration(seconds: 5),
          responseType: ResponseType.plain,
        ),
      );
      final text = await getBoundedText(
        dio,
        url,
        headers: headers,
        maxBytes: 2 * 1024 * 1024,
      );
      if (!text.contains('#EXT-X-STREAM-INF')) return;
      final parsed = parseMasterPlaylist(text, url);
      if (_disposed || generation != _openGeneration) return;
      _qualityUrlById
        ..clear()
        ..addAll(parsed.urls);
      if (parsed.qualities.length > 1) {
        _qualitiesCtrl.add(parsed.qualities);
      }
    } catch (_) {
      // 嗅探失败不影响播放；画质菜单不显示
    }
  }

  /// 解析 master playlist：`#EXT-X-STREAM-INF: ...` 下一行为 sub-playlist URL
  @visibleForTesting
  static ({List<VideoQuality> qualities, Map<String, String> urls})
  parseMasterPlaylist(String text, String masterUrl) {
    final resolutionRe = RegExp(r'RESOLUTION=(\d+)x(\d+)');
    final bandwidthRe = RegExp(r'BANDWIDTH=(\d+)');
    final lines = text.split(RegExp(r'\r?\n'));
    final list = <VideoQuality>[];
    final urls = <String, String>{};

    // 直接打开子列表会丢掉 master 声明的音轨和字幕。媒体组也可能写在变体之后。
    final groupReference = RegExp(r'[:,]\s*(?:AUDIO|SUBTITLES|VIDEO)\s*=');
    for (var i = 0; i < lines.length; i++) {
      final line = lines[i].trim();
      final isVariant = line.startsWith('#EXT-X-STREAM-INF:');
      if (line.startsWith('#EXT-X-MEDIA:') ||
          (isVariant && groupReference.hasMatch(line))) {
        return (qualities: const [], urls: const {});
      }
      if (!isVariant) continue;
      // URL 一般在下一非空非注释行
      String? subUrl;
      for (var j = i + 1; j < lines.length; j++) {
        final next = lines[j].trim();
        if (next.isEmpty) continue;
        if (next.startsWith('#')) continue;
        subUrl = next;
        break;
      }
      if (subUrl == null) continue;

      final attrs = line.substring('#EXT-X-STREAM-INF:'.length);
      final res = resolutionRe.firstMatch(attrs);
      final bw = bandwidthRe.firstMatch(attrs);
      if (res == null) continue;
      final w = int.tryParse(res.group(1) ?? '');
      final h = int.tryParse(res.group(2) ?? '');
      final b = int.tryParse(bw?.group(1) ?? '');
      if (w == null || h == null) continue;

      final absoluteUrl = _resolveUrl(masterUrl, subUrl);
      final quality = VideoQuality(
        id: '${w}x$h${b != null ? '@$b' : ''}',
        width: w,
        height: h,
        bitrate: b,
      );
      urls[quality.id] = absoluteUrl;
      list.add(quality);
    }

    // 去重（同尺寸保留 bitrate 最大的）+ 按高度倒序
    final byKey = <String, VideoQuality>{};
    for (final q in list) {
      final key = '${q.width}x${q.height}';
      final prev = byKey[key];
      if (prev == null || (q.bitrate ?? 0) > (prev.bitrate ?? 0)) {
        byKey[key] = q;
      }
    }
    final dedup = byKey.values.toList();
    dedup.sort((a, b) => (b.height ?? 0).compareTo(a.height ?? 0));
    return (qualities: dedup, urls: urls);
  }

  static String _resolveUrl(String base, String relative) {
    if (relative.startsWith('http://') || relative.startsWith('https://')) {
      return relative;
    }
    try {
      return Uri.parse(base).resolve(relative).toString();
    } catch (_) {
      return relative;
    }
  }

  // ── 动作 ──

  @override
  bool get suspended => _suspended != null;

  @override
  Future<void> suspend() async {
    if (_disposed || _suspended != null || _openedUrl.isEmpty) return;
    final c = _controller;
    final position = c != null && c.value.isInitialized
        ? c.value.position
        : _openedStart;
    _suspended = (url: _openedUrl, position: position);
    _desiredPlaying = false;
    final generation = ++_openGeneration;
    await _disposeController();
    if (_disposed || generation != _openGeneration) return;
    _resetCachedState();
    _lastPlaying = false;
    _lastBuffering = false;
    _playingCtrl.add(false);
    _bufferingCtrl.add(false);
  }

  /// 放掉过：从记下的位置重新打开并播放。
  Future<void> _resumeSuspended() async {
    final s = _suspended;
    if (s == null || _disposed) return;
    _suspended = null;
    _desiredPlaying = true;
    await _openUrl(
      s.url,
      generation: ++_openGeneration,
      headers: _masterHeaders,
      resumePosition: s.position,
    );
  }

  @override
  Future<void> play() async {
    if (_suspended != null) return _resumeSuspended();
    _desiredPlaying = true;
    await _controller?.play();
  }

  @override
  Future<void> pause() async {
    _desiredPlaying = false;
    await _controller?.pause();
  }

  @override
  Future<void> playOrPause() async {
    if (_suspended != null) return _resumeSuspended();
    final c = _controller;
    if (c == null) return;
    if (c.value.isPlaying) {
      _desiredPlaying = false;
      await c.pause();
    } else {
      _desiredPlaying = true;
      await c.play();
    }
  }

  @override
  Future<void> seek(Duration position) async {
    final s = _suspended;
    if (s != null) {
      _suspended = (url: s.url, position: position);
      return;
    }
    await _controller?.seekTo(position);
  }

  @override
  Future<void> setRate(double rate) async {
    // AVPlayer 支持 0.5~2.0；超出会 throw，clamp 保护
    final clamped = rate.clamp(0.5, 2.0);
    _playbackRate = clamped;
    await _controller?.setPlaybackSpeed(clamped);
  }

  @override
  Future<void> setVolume(double v01) async {
    _volume = v01.clamp(0.0, 1.0);
    await _controller?.setVolume(_volume);
  }

  @override
  Stream<List<AudioChoice>> get audioTracksStream => _audioTracksCtrl.stream;

  @override
  Stream<AudioChoice?> get currentAudioStream => _currentAudioCtrl.stream;

  @override
  Future<void> setAudioTrack(AudioChoice a) async {
    final c = _controller;
    if (c == null || !c.value.isInitialized) return;
    final generation = _openGeneration;
    _audioId = a.id;
    await c.selectAudioTrack(a.id);
    if (_stale(c, generation)) return;
    await _loadAudioTracks(c, generation, restore: false);
  }

  @override
  Stream<List<SubtitleChoice>> get subtitlesStream => _subtitles.tracks;

  @override
  Stream<SubtitleChoice?> get currentSubtitleStream => _subtitles.current;

  @override
  Future<void> setSubtitle(SubtitleChoice? s) => _subtitles.select(s);

  @override
  Future<void> setQuality(VideoQuality q) async {
    if (_disposed || !target.probesQualities || q.id == _currentQuality.id) {
      return;
    }
    // 保存当前位置 + 播放状态
    final pos = _controller?.value.position ?? Duration.zero;
    final targetUrl = q.isAuto ? _masterUrl : _qualityUrlById[q.id];
    if (targetUrl == null || targetUrl.isEmpty) return;

    _currentQuality = q;
    _currentQualityCtrl.add(q);
    final suspended = _suspended;
    if (suspended != null) {
      // 放掉的时候换画质：只记下地址，播放时再打开
      _suspended = (url: targetUrl, position: suspended.position);
      return;
    }

    final generation = ++_openGeneration;
    await _openUrl(
      targetUrl,
      generation: generation,
      headers: _masterHeaders,
      resumePosition: pos,
    );
  }

  @override
  Widget buildVideoView() {
    return ValueListenableBuilder<VideoPlayerController?>(
      valueListenable: _controllerNotifier,
      builder: (context, c, _) {
        if (c == null) {
          return const ColoredBox(color: Color(0xFF000000));
        }
        return AnimatedBuilder(
          animation: c,
          builder: (context, _) {
            if (!c.value.isInitialized) {
              return const ColoredBox(color: Color(0xFF000000));
            }
            return Center(
              child: AspectRatio(
                aspectRatio: c.value.aspectRatio,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    VideoPlayer(c),
                    SubtitleCueView(cues: _subtitles.cues),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _openGeneration++;
    await _disposeController();
    await _subtitles.dispose();
    _controllerNotifier.dispose();
    await _positionCtrl.close();
    await _durationCtrl.close();
    await _bufferingCtrl.close();
    await _bufferedCtrl.close();
    await _playingCtrl.close();
    await _completedCtrl.close();
    await _errorCtrl.close();
    await _qualitiesCtrl.close();
    await _currentQualityCtrl.close();
    await _audioTracksCtrl.close();
    await _currentAudioCtrl.close();
  }
}
