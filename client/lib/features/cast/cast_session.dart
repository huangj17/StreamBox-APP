import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../data/cast/cast_media_server.dart';
import '../../data/cast/dlna_controller.dart';
import '../../data/cast/dlna_xml.dart';
import 'cast_queue.dart';

/// 投屏控制页上显示的阶段
enum CastPhase {
  /// 准备地址、等电视开始放
  loading,
  playing,
  paused,

  /// 电视那边停了（按了返回、被别的 App 抢走）
  stopped,

  /// 最后一集放完了
  ended,

  /// 出错了（[CastSession.error]）
  failed,
}

/// 一次投屏：把 [CastQueue] 里的一集交给电视、轮询进度、片尾自动下一集、
/// 写进度。投屏控制页只管显示和按键。
class CastSession extends ChangeNotifier {
  CastSession({
    required this.queue,
    required this.control,
    required int index,
    Duration start = Duration.zero,
    this.autoNext = true,
    Future<String?> Function(String rendererIp)? hostFor,
    this.pollInterval = const Duration(seconds: 1),
    this.reportInterval = const Duration(seconds: 10),
  }) : _index = index,
       _start = start,
       _hostFor = hostFor ?? localAddressFor;

  final CastQueue queue;
  final CastControl control;
  final bool autoNext;
  final Duration pollInterval;
  final Duration reportInterval;
  final Future<String?> Function(String) _hostFor;

  int _index;
  int get index => _index;
  Duration _start;

  CastPhase _phase = CastPhase.loading;
  CastPhase get phase => _phase;
  String? _error;
  String? get error => _error;
  String? _notice;

  /// 电视停了的原因（「电视已停止播放」「电视在放别的内容」）
  String? get notice => _notice;

  Duration _position = Duration.zero;
  Duration get position => _position;
  Duration _duration = Duration.zero;
  Duration get duration => _duration;
  int? _volume;
  int? get volume => _volume;

  CastMedia? _media;
  Timer? _poll;
  DateTime _lastReport = DateTime.fromMillisecondsSinceEpoch(0);
  int _failures = 0;
  int _generation = 0;
  bool _sawPlaying = false;
  bool _seekPending = false;
  bool _busy = false;

  /// 这一集已经 [CastQueue.finish] 过（放完、电视停了）
  bool _finishedIndex = false;
  bool _closed = false;
  bool _disposed = false;

  bool get hasPrevious => _index > 0;
  bool get hasNext => _index < queue.length - 1;

  String get episodeTitle {
    final name = queue.episodeName(_index);
    return name.isEmpty ? queue.title : '${queue.title} $name';
  }

  void _set(VoidCallback f) {
    if (_closed || _disposed) return;
    f();
    notifyListeners();
  }

  /// 开始放第 [index] 集（从 [start] 开始）
  Future<void> load(int index, {Duration start = Duration.zero}) async {
    final generation = ++_generation;
    _poll?.cancel();
    if (_media != null && _sawPlaying && !_finishedIndex) {
      unawaited(queue.finish(_index, _position, _duration));
    }
    final old = _media;
    _media = null;
    unawaited(old?.release());
    _set(() {
      _index = index;
      _start = start;
      _phase = CastPhase.loading;
      _error = null;
      _notice = null;
      _position = start;
      _duration = Duration.zero;
      _sawPlaying = false;
      _seekPending = start > const Duration(seconds: 3);
      _failures = 0;
      _finishedIndex = false;
    });
    try {
      final host = await _hostFor(control.renderer.host);
      if (host == null) throw const _CastFailure('这台设备没有连接局域网');
      if (!_current(generation)) return;
      final CastMedia media;
      try {
        media = await queue.resolve(index, host: host);
      } catch (e) {
        throw _CastFailure(switch (e) {
          FormatException(:final message) when message.isNotEmpty => message,
          StateError(:final message) => message,
          _ => '这一集准备失败，可以换一集或者回到本机播放',
        });
      }
      if (!_current(generation)) {
        unawaited(media.release());
        return;
      }
      _media = media;
      final metadata = didlLite(
        id: '$index',
        title: episodeTitle,
        url: media.url.toString(),
        mime: media.mime,
        cover: queue.cover,
        duration: media.duration,
      );
      try {
        await control.setUri(media.url.toString(), metadata);
      } on UpnpError {
        // 有的电视正在放时不让换：先停再设
        await control.stop();
        if (!_current(generation)) return;
        await control.setUri(media.url.toString(), metadata);
      }
      if (!_current(generation)) return;
      await control.play();
      if (!_current(generation)) return;
      _lastReport = DateTime.now();
      _poll = Timer.periodic(pollInterval, (_) => _tick(generation));
      unawaited(_readVolume());
    } catch (e) {
      if (!_current(generation)) return;
      _set(() {
        _phase = CastPhase.failed;
        _error = _describe(e);
      });
    }
  }

  bool _current(int generation) => !_closed && generation == _generation;

  static String _describe(Object e) => switch (e) {
    _CastFailure(:final message) => message,
    UpnpError(:final code) when code == 716 || code == 714 => '电视不支持这个地址或格式',
    UpnpError(:final description) => '电视拒绝了：$description',
    _ => '连不上电视，请确认电视开着、和这台设备在同一个 Wi-Fi',
  };

  Future<void> _readVolume() async {
    try {
      final v = await control.volume();
      if (v != null) _set(() => _volume = v);
    } catch (_) {}
  }

  Future<void> _tick(int generation) async {
    if (_busy || !_current(generation)) return;
    _busy = true;
    try {
      final transport = await control.transport();
      final pos = await control.position();
      if (!_current(generation)) return;
      _failures = 0;
      final mine = _media?.url.toString();
      final foreign =
          _sawPlaying &&
          pos.uri != null &&
          pos.uri!.isNotEmpty &&
          mine != null &&
          pos.uri != mine;
      if (foreign) {
        _stopPolling('电视在放别的内容');
        return;
      }
      switch (transport) {
        case CastTransport.playing:
          final first = !_sawPlaying;
          _sawPlaying = true;
          _set(() {
            _phase = CastPhase.playing;
            if (pos.duration > Duration.zero) _duration = pos.duration;
            if (!_seekPending) _position = pos.position;
          });
          if (_seekPending && (_duration > Duration.zero || !first)) {
            _seekPending = false;
            await control.seek(_start);
          }
          _maybeReport();
        case CastTransport.paused:
          _sawPlaying = true;
          _set(() {
            _phase = CastPhase.paused;
            if (pos.duration > Duration.zero) _duration = pos.duration;
            _position = pos.position;
          });
          _maybeReport();
        case CastTransport.stopped || CastTransport.noMedia:
          if (!_sawPlaying) return; // 还没开始放
          final nearEnd =
              _duration > Duration.zero &&
              _duration - _position < const Duration(seconds: 20);
          if (nearEnd) {
            await _finished(generation);
          } else {
            _stopPolling('电视已停止播放');
          }
        case CastTransport.transitioning || CastTransport.unknown:
          break;
      }
    } catch (e) {
      if (!_current(generation)) return;
      if (++_failures >= 5) {
        _poll?.cancel();
        _set(() {
          _phase = CastPhase.failed;
          _error = '电视没有响应';
        });
      }
    } finally {
      _busy = false;
    }
  }

  void _maybeReport() {
    final now = DateTime.now();
    if (now.difference(_lastReport) < reportInterval) return;
    _lastReport = now;
    unawaited(queue.report(_index, _position, _duration));
  }

  Future<void> _finished(int generation) async {
    _poll?.cancel();
    _finishedIndex = true;
    await queue.finish(_index, _duration, _duration);
    if (!_current(generation)) return;
    if (autoNext && hasNext) {
      await load(_index + 1);
    } else {
      _set(() {
        _phase = CastPhase.ended;
        _position = _duration;
      });
    }
  }

  void _stopPolling(String notice) {
    _poll?.cancel();
    _finishedIndex = true;
    unawaited(queue.finish(_index, _position, _duration));
    _set(() {
      _phase = CastPhase.stopped;
      _notice = notice;
    });
  }

  // -------------------------------------------------------------------------
  // 按键

  Future<void> playPause() async {
    try {
      switch (_phase) {
        case CastPhase.playing:
          await control.pause();
          _set(() => _phase = CastPhase.paused);
        case CastPhase.paused:
          await control.play();
          _set(() => _phase = CastPhase.playing);
        case CastPhase.stopped || CastPhase.ended || CastPhase.failed:
          // 电视停了：从停下的地方重新投
          await load(
            _index,
            start: _phase == CastPhase.ended ? Duration.zero : _position,
          );
        case CastPhase.loading:
          break;
      }
    } catch (e) {
      _set(() {
        _phase = CastPhase.failed;
        _error = _describe(e);
      });
    }
  }

  Future<void> seek(Duration to) async {
    if (_phase != CastPhase.playing && _phase != CastPhase.paused) return;
    if (to.isNegative) to = Duration.zero;
    if (_duration > Duration.zero && to > _duration) to = _duration;
    _set(() => _position = to);
    try {
      await control.seek(to);
    } catch (_) {}
  }

  Future<void> seekBy(Duration delta) => seek(_position + delta);

  Future<void> previous() async {
    if (hasPrevious) await load(_index - 1);
  }

  Future<void> next() async {
    if (hasNext) await load(_index + 1);
  }

  Future<void> changeVolume(int delta) async {
    final v = ((_volume ?? 50) + delta).clamp(0, 100);
    _set(() => _volume = v);
    try {
      await control.setVolume(v);
    } catch (_) {}
  }

  /// 退出投屏：写进度、让电视停下（[stopTv]）、关掉中转。返回电视停下时的
  /// 集和位置，播放器从那里接着放。
  Future<({int index, Duration position})> end({bool stopTv = true}) async {
    final result = (index: _index, position: _position);
    if (_closed) return result;
    _generation++;
    _poll?.cancel();
    if (_sawPlaying && !_finishedIndex) {
      await queue.finish(_index, _position, _duration);
    }
    if (stopTv && _media != null) {
      try {
        await control.stop().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
    final media = _media;
    _media = null;
    await media?.release();
    control.close();
    _closed = true;
    return result;
  }

  @override
  void dispose() {
    _disposed = true;
    if (!_closed) unawaited(end());
    super.dispose();
  }
}

class _CastFailure implements Exception {
  const _CastFailure(this.message);
  final String message;
}
