import 'dart:async';

import 'package:dio/dio.dart';

import '../../data/magnet/magnet_pieces.dart';
import '../../data/magnet/magnet_stream_service.dart';

class _Read {
  _Read(this.next);
  int next;
}

/// 一个播放会话的真实读取窗口。VBR、片头索引和 seek 都会让按时长推算的
/// 字节位置偏离解码器；一旦开流，只认中转实际交付的字节。
class MagnetPlaybackWindow {
  MagnetPlaybackWindow(this._service, this._stream);

  final MagnetStreamService _service;
  final MagnetStream _stream;
  final _reads = <_Read>[];
  CancelToken? _probe;
  int? _probeOffset;
  int? _blockedOffset;
  int _initialBytes = 0;
  int _gapAge = 0;
  int _cooldown = 0;
  bool _requeued = false;
  int _blockedFor = 0;
  int get blockedFor => _blockedFor;
  bool get reading => _reads.isNotEmpty;

  /// 最新的 Range 优先。片尾探测结束后恢复正文流；旧请求迟到的数据只更新
  /// 自己的游标。透传背压和取消，等不到首包也能取消。
  Stream<List<int>> observe(int offset, Stream<List<int>> source) =>
      Stream.multi((sink) {
        final read = _Read(offset);
        _reads.add(read);
        reset();
        void remove() {
          if (_reads.lastOrNull == read) reset();
          _reads.remove(read);
        }

        final sub = source.listen(
          (bytes) {
            if (_blockedOffset != null &&
                _reads.lastOrNull == read &&
                bytes.isNotEmpty) {
              reset();
            }
            read.next += bytes.length;
            sink.addSync(bytes);
          },
          onError: sink.addErrorSync,
          onDone: () {
            remove();
            sink.closeSync();
          },
        );
        sink.onPause = sub.pause;
        sink.onResume = sub.resume;
        sink.onCancel = () {
          remove();
          return sub.cancel();
        };
      });

  void reset() {
    _cancelProbe();
    _blockedOffset = null;
    _blockedFor = 0;
  }

  /// 时钟推进只取消“画面卡死”的判断。读取仍可能在等下一片。
  void playbackAdvanced() => _blockedFor = 0;

  void _cancelProbe() {
    _probe?.cancel();
    _probe = null;
    _probeOffset = null;
  }

  /// 跟随播放页每秒一次的检查，不另开定时器。窗口大小按码率和倍速估算，
  /// 但起点和缺口必须来自实际读点和校验位图。
  void tick({
    required MagnetPieces pieces,
    required Duration duration,
    required double speed,
    required bool waiting,
    Duration bufferAhead = Duration.zero,
  }) {
    if (_cooldown > 0) _cooldown--;
    final length = _stream.fileLength;
    final read = _reads.lastOrNull;
    if (read == null || read.next >= length || pieces.bytes == length) {
      reset();
      return;
    }
    final next = read.next;
    final ahead = duration.inMilliseconds > 0
        ? (length * 90000 * speed / duration.inMilliseconds).ceil().clamp(
            64 << 20,
            128 << 20,
          )
        : 64 << 20;
    final gap = pieces.firstMissing(
      length,
      next,
      (next + ahead).clamp(0, length),
    );
    if (gap == next) {
      _cancelProbe();
      if (_blockedOffset != next) {
        _blockedOffset = next;
        _initialBytes = pieces.bytes;
        _gapAge = 0;
        _requeued = false;
        _blockedFor = 0;
      }
      _gapAge++;
      _blockedFor = waiting ? _blockedFor + 1 : 0;
      // 下载持续绕过当前片，且解码缓冲只够再播 15 秒时，提前抢救。
      // 一直没有新片则多等一轮；同一缺口只重排一次，避免反复打断慢节点。
      final low =
          bufferAhead > Duration.zero &&
          bufferAhead.inMilliseconds <= 15000 * speed;
      final grew = pieces.bytes > _initialBytes;
      final scattered =
          pieces.ranges.isNotEmpty &&
          (pieces.ranges.last.$2 * length).round() > next;
      if (_cooldown == 0 &&
          !_requeued &&
          scattered &&
          (_gapAge >= 12 && grew && (waiting || low) || _blockedFor >= 24)) {
        _requeued = true;
        _cooldown = 60;
        _service
            .requeueGap(
              _stream,
              next,
              stillBlocked: () =>
                  _reads.lastOrNull == read &&
                  read.next == next &&
                  _blockedOffset == next,
            )
            .ignore();
      }
      return;
    }
    _blockedOffset = null;
    _blockedFor = 0;

    // rqbit 自带读点后 32 MiB 的优先队列。近处缺片完全交给正文流；
    // 连续段超出它后，只给下一个缺口开一个窗口，不能让远处分片抢当前片。
    if (waiting || gap == null || gap - next < 32 << 20) {
      _cancelProbe();
    } else if (_probeOffset != gap) {
      _cancelProbe();
      _probeOffset = gap;
      final cancel = _probe = CancelToken();
      unawaited(_prime(gap, cancel));
    }
  }

  Future<void> _prime(int offset, CancelToken cancel) async {
    try {
      await _service.prioritizeGap(_stream, offset, cancel: cancel);
      // 位图的刷新可能晚于正文。成功后记住这个读点，不重复提交。
      if (_probe == cancel) _probe = null;
    } catch (_) {
      // 跳转、退出或预读超时：下一轮按新位图判断，不影响正文流。
      if (_probe == cancel) _cancelProbe();
    }
  }
}
