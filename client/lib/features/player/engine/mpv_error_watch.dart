import 'dart:async';

import 'package:flutter/foundation.dart';

import '../player_buffering.dart';
import 'video_engine.dart';

/// libmpv 的一条错误日志对这次播放意味着什么
enum MpvErrorKind {
  /// 和播放无关，或 media_kit 也不当错误的日志
  ignored,

  /// libmpv 自己多半能接着放：坏了几帧音频、硬解起不来改用软解……
  /// 要看播放时钟之后还走不走
  recoverable,

  /// 画面照放，但这条音轨解不出来
  undecodableAudio,

  /// 画面照放，但系统的声音输出打不开
  audioDevice,

  /// 打不开文件、认不出格式、没有能用的视频解码器
  fatal,
}

/// 按日志来源（[prefix]）和内容分类。来源的范围和 media_kit 的 error 流一致；
/// 文字取自 libmpv 源码（0.36 和 Windows 包用的 652a1dd 相同）。
MpvErrorKind classifyMpvError({
  required String prefix,
  required String level,
  required String text,
}) {
  if (level != 'error') return MpvErrorKind.ignored;
  const noDecoder = 'Failed to initialize a decoder';
  switch (prefix) {
    case 'file':
      return MpvErrorKind.fatal;
    case 'ffmpeg':
      // 连不上本机中转。之后 libmpv 会当成文件放完，不能等
      return text.startsWith('tcp:')
          ? MpvErrorKind.fatal
          : MpvErrorKind.ignored;
    case 'stream':
      const unopened = [
        'Failed to open',
        'No protocol handler',
        'The protocol is either unsupported',
        'URL too large',
      ];
      return unopened.any(text.startsWith)
          ? MpvErrorKind.fatal
          : MpvErrorKind.recoverable;
    case 'cplayer':
      if (text.startsWith('Failed to recognize file format')) {
        return MpvErrorKind.fatal;
      }
      // 这两种之后都会放弃声音、只放画面
      if (text.startsWith('Could not open/initialize audio device')) {
        return MpvErrorKind.audioDevice;
      }
      return text.startsWith('Audio filter initialized failed')
          ? MpvErrorKind.undecodableAudio
          : MpvErrorKind.recoverable;
    case 'vd':
      return text.startsWith(noDecoder)
          ? MpvErrorKind.fatal
          : MpvErrorKind.recoverable;
    case 'ad':
      return text.startsWith(noDecoder)
          ? MpvErrorKind.undecodableAudio
          : MpvErrorKind.recoverable;
    default:
      return MpvErrorKind.ignored;
  }
}

/// 决定 libmpv 的错误日志要不要当成播放失败。
///
/// libmpv 把能自己恢复的问题也记成 error。收到这类日志后等 [patience]：播放
/// 时钟接着走就当没发生，一直不走才报失败。暂停时不等，继续播放后重新等满
/// [patience]。
class MpvErrorWatch {
  MpvErrorWatch({
    required this.patience,
    required this.onFailed,
    required this.onSilentAudio,
  });

  final Duration patience;
  final void Function(String message) onFailed;
  final void Function(AudioStatus status) onSilentAudio;

  final _progress = PlaybackProgressEvidence();

  /// 还没恢复的错误
  String? _pending;
  Timer? _deadline;
  bool _playing = false;
  Duration _position = Duration.zero;

  /// 最近一次能自己恢复的错误，和当时放到的位置
  ({String text, Duration at})? _last;

  void log({
    required String prefix,
    required String level,
    required String text,
  }) {
    final kind = classifyMpvError(prefix: prefix, level: level, text: text);
    if (kind == MpvErrorKind.ignored) return;
    debugPrint('[libmpv] $prefix: ${withoutUrls(text)}（${kind.name}）');
    switch (kind) {
      case MpvErrorKind.ignored:
        break;
      case MpvErrorKind.undecodableAudio:
        onSilentAudio(AudioStatus.undecodable);
      case MpvErrorKind.audioDevice:
        onSilentAudio(AudioStatus.deviceFailed);
      case MpvErrorKind.fatal:
        _fail(text);
      case MpvErrorKind.recoverable:
        _last = (text: text, at: _position);
        // 坏帧往往连着报好几条，从第一条算起
        if (_pending != null) return;
        _pending = text;
        if (_playing) _wait();
    }
  }

  void _wait() {
    _progress.arm(null);
    _deadline?.cancel();
    _deadline = Timer(patience, () => _fail(_pending!));
  }

  void _fail(String text) {
    cancel();
    onFailed(text);
  }

  void _recovered() {
    _pending = null;
    _deadline?.cancel();
    _deadline = null;
    _progress.disarm();
  }

  /// 开始播放、暂停
  void setPlaying(bool playing) {
    if (playing == _playing) return;
    _playing = playing;
    if (_pending == null) return;
    if (playing) {
      _wait();
    } else {
      _deadline?.cancel();
    }
  }

  /// 播放位置更新
  void observe(Duration position) {
    _position = position;
    if (_pending != null && _progress.observe(position)) _recovered();
  }

  /// libmpv 说放到头了。数据中途断掉时它也这么说：刚出过错、离片尾又还远，就
  /// 不是放完，报失败并返回 false。
  ///
  /// 断掉之前多半还能把已经解好的放出来，看着像恢复了，所以不只看 [_pending]。
  bool ended(Duration position, Duration duration) {
    final last = _last;
    final broken =
        _pending ??
        (last != null && (position - last.at).abs() < _justBefore
            ? last.text
            : null);
    // 连时长都没读到就结束，又有错误没恢复：根本没放起来
    final early = duration > Duration.zero
        ? duration - position > _nearEnd
        : _pending != null;
    if (broken != null && early) {
      _fail(broken);
      return false;
    }
    cancel();
    return true;
  }

  static const _justBefore = Duration(seconds: 10);
  static const _nearEnd = Duration(minutes: 1);

  /// 换片、放完、关闭播放器
  void cancel() {
    _recovered();
    _last = null;
  }

  /// 日志里可能带中转地址或服务器地址
  @visibleForTesting
  static String withoutUrls(String text) =>
      text.replaceAll(RegExp(r'[a-zA-Z][a-zA-Z0-9+.\-]*://\S+'), '<地址>');
}
