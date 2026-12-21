import 'dart:async';

import 'package:flutter/foundation.dart';

import '../player_buffering.dart';

/// libmpv 的一条错误日志对这次播放意味着什么
enum MpvErrorKind {
  /// 和播放无关，或 media_kit 也不当错误的日志
  ignored,

  /// libmpv 自己多半能接着放：坏了几帧音频、硬解起不来改用软解……
  /// 要看播放时钟之后还走不走
  recoverable,

  /// 画面照放，但这条音轨解不出来
  silentAudio,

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
      return text.startsWith('Failed to recognize file format')
          ? MpvErrorKind.fatal
          : MpvErrorKind.recoverable;
    case 'vd':
      return text.startsWith(noDecoder)
          ? MpvErrorKind.fatal
          : MpvErrorKind.recoverable;
    case 'ad':
      return text.startsWith(noDecoder)
          ? MpvErrorKind.silentAudio
          : MpvErrorKind.recoverable;
    default:
      return MpvErrorKind.ignored;
  }
}

/// 决定 libmpv 的错误日志要不要当成播放失败。
///
/// libmpv 把能自己恢复的问题也记成 error。收到这类日志后等 [patience]：播放
/// 时钟接着走就当没发生，一直不走才报失败。暂停期间不算时间。
class MpvErrorWatch {
  MpvErrorWatch({
    required this.patience,
    required this.isPlaying,
    required this.onFailed,
    required this.onSilentAudio,
  });

  final Duration patience;
  final bool Function() isPlaying;
  final void Function(String message) onFailed;
  final VoidCallback onSilentAudio;

  final _progress = PlaybackProgressEvidence();
  Timer? _deadline;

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
      case MpvErrorKind.silentAudio:
        onSilentAudio();
      case MpvErrorKind.fatal:
        cancel();
        onFailed(text);
      case MpvErrorKind.recoverable:
        // 坏帧往往连着报好几条，从第一条算起
        if (_deadline != null) return;
        _progress.arm(null);
        _wait(text);
    }
  }

  void _wait(String text) {
    _deadline = Timer(patience, () {
      if (!isPlaying()) return _wait(text);
      cancel();
      onFailed(text);
    });
  }

  /// 播放位置更新
  void observe(Duration position) {
    if (_deadline != null && _progress.observe(position)) cancel();
  }

  /// 换片、放完、关闭播放器
  void cancel() {
    _deadline?.cancel();
    _deadline = null;
    _progress.disarm();
  }

  /// 日志里可能带中转地址或服务器地址
  @visibleForTesting
  static String withoutUrls(String text) =>
      text.replaceAll(RegExp(r'[a-zA-Z][a-zA-Z0-9+.\-]*://\S+'), '<地址>');
}
