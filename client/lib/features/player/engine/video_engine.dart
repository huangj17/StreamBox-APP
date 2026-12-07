import 'package:flutter/widgets.dart';

/// HLS 画质档位（或单码率的唯一档位 / auto）
class VideoQuality {
  final String id; // 'auto' 或 引擎内部标识（如 "${w}x${h}@${bitrate}"）
  final int? width;
  final int? height;
  final int? bitrate; // bits per second

  const VideoQuality({required this.id, this.width, this.height, this.bitrate});

  const VideoQuality.auto()
    : id = 'auto',
      width = null,
      height = null,
      bitrate = null;

  bool get isAuto => id == 'auto';

  @override
  bool operator ==(Object other) => other is VideoQuality && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// 字幕选择：自动选轨或某一条内嵌轨；关闭用 null 表示。
class SubtitleChoice {
  const SubtitleChoice({required this.id, required this.label});
  const SubtitleChoice.auto() : id = 'auto', label = '自动';

  bool get isAuto => id == 'auto';

  /// 引擎内部标识
  final String id;

  /// 给人看的名字（中文 / 英文 / 片源里写的标题）
  final String label;

  @override
  bool operator ==(Object other) => other is SubtitleChoice && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// 播放引擎抽象
///
/// 双实现：
/// - [MediaKitEngine] 桌面（libmpv）
/// - [NativeEngine]   Android / iOS（video_player / ExoPlayer / AVPlayer）
abstract class VideoEngine {
  // ── 状态流（全部 Dart 原生类型，不暴露底层） ──
  Stream<Duration> get positionStream;
  Stream<Duration> get durationStream;
  Stream<bool> get bufferingStream;

  /// 已缓冲到的位置（用于进度条上的缓冲指示）
  Stream<Duration> get bufferedStream;

  Stream<bool> get playingStream;

  /// Decoder-confirmed end of file; unlike `playing == false`, not buffering.
  Stream<bool> get completedStream;
  Stream<String> get errorStream;

  /// HLS 多码率列表。空列表表示无多码率或嗅探失败。
  Stream<List<VideoQuality>> get qualitiesStream;

  /// 当前生效的画质（auto 或具体档位）。
  Stream<VideoQuality> get currentQualityStream;

  /// 片源内嵌的字幕轨。没有字幕、或引擎不支持选轨时为空列表（播放器隐藏字幕入口）。
  Stream<List<SubtitleChoice>> get subtitlesStream;

  /// 当前字幕；[SubtitleChoice.auto] 由引擎选轨，只有 null 表示关闭。
  Stream<SubtitleChoice?> get currentSubtitleStream;

  // ── 动作 ──
  Future<void> open(String url, {Map<String, String>? headers});
  Future<void> play();
  Future<void> pause();
  Future<void> playOrPause();
  Future<void> seek(Duration position);
  Future<void> setRate(double rate);

  /// 音量 0.0 ~ 1.0
  Future<void> setVolume(double v01);

  /// 切画质；传 [VideoQuality.auto] 交还 ABR。
  Future<void> setQuality(VideoQuality q);

  /// 选字幕；传 [SubtitleChoice.auto] 恢复自动选轨，传 null 明确关闭。
  Future<void> setSubtitle(SubtitleChoice? s);

  Future<void> dispose();

  /// 视频 Widget（各引擎自带 Texture / PlatformView）。
  /// 默认全屏填充，外层用 [Positioned.fill] 包裹。
  Widget buildVideoView();
}
