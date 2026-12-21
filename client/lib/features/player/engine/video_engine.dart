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

/// 一条音轨（国语 / 粤语 / 评论音轨……）
class AudioChoice {
  const AudioChoice({required this.id, required this.label, this.detail});

  /// 引擎内部标识
  final String id;

  /// 给人看的名字（片源里写的标题或语言）
  final String label;

  /// 编码、声道等补充说明，没有时为 null
  final String? detail;

  @override
  bool operator ==(Object other) => other is AudioChoice && other.id == id;

  @override
  int get hashCode => id.hashCode;
}

/// 能先放掉原生播放器、之后从原来的位置接着放的引擎。电视上收到投屏时，
/// 暂停的播放器用它把硬件解码器让给投屏播放页（有的电视只能同时开一路）。
///
/// 放掉以后画面是黑的；[VideoEngine.play] / [VideoEngine.playOrPause] 从记下
/// 的位置重新打开，[VideoEngine.seek] 只改记下的位置，[VideoEngine.open] 换片
/// 时作废。
abstract interface class SuspendableEngine {
  Future<void> suspend();

  /// 现在是放掉的状态
  bool get suspended;
}

/// 片源有没有声音。除了 [available]，画面都照放。
enum AudioStatus {
  /// 文件里有音轨
  available,

  /// 文件里没有音轨（磁力资源偶尔只有画面）
  missing,

  /// 有音轨，但这台设备放不了正在用的这条，换一条可能就有声音
  undecodable,

  /// 系统的声音输出打不开，和片源无关
  deviceFailed,
}

/// 能报告片源有没有声音的引擎
abstract interface class AudioPresence {
  /// 文件打开、知道有哪些轨道后发出 [AudioStatus.available] 或
  /// [AudioStatus.missing]。之后每出一次问题发一次，换音轨后又放不了会再发。
  Stream<AudioStatus> get audioStatusStream;
}

/// 能切音轨的引擎。不是每个引擎都支持，播放器用 `is` 判断后再显示入口。
abstract interface class AudioTrackControl {
  /// 片源里的音轨。只有一条或取不到时为空列表。
  Stream<List<AudioChoice>> get audioTracksStream;

  /// 当前音轨；还不知道时为 null
  Stream<AudioChoice?> get currentAudioStream;

  Future<void> setAudioTrack(AudioChoice a);
}

/// 轨道的显示名：片源写的标题优先，其次是语言，都没有时用 [fallback]。
String trackLabel(String? title, String? language, String fallback) {
  final t = title?.trim() ?? '';
  if (t.isNotEmpty) return t;
  final lang = (language ?? '').trim().toLowerCase();
  const names = {
    'chi': '中文',
    'zho': '中文',
    'zh': '中文',
    'chs': '简体中文',
    'cht': '繁体中文',
    'zh-cn': '简体中文',
    'zh-hans': '简体中文',
    'zh-tw': '繁体中文',
    'zh-hant': '繁体中文',
    'zh-hk': '粤语',
    'yue': '粤语',
    'eng': '英文',
    'en': '英文',
    'jpn': '日文',
    'ja': '日文',
    'kor': '韩文',
    'ko': '韩文',
  };
  if (lang.isEmpty || lang == 'und') return fallback;
  return names[lang] ?? lang.toUpperCase();
}

/// 音轨的补充说明：「AAC · 5.1 声道」；什么都不知道时为 null。
String? audioDetail(String? codec, int? channels) {
  final parts = [
    if (codec != null && codec.trim().isNotEmpty) codec.trim().toUpperCase(),
    if (channels != null && channels > 0)
      switch (channels) {
        1 => '单声道',
        2 => '立体声',
        6 => '5.1 声道',
        8 => '7.1 声道',
        _ => '$channels 声道',
      },
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 播放引擎抽象
///
/// 双实现：
/// - [MediaKitEngine] 桌面（libmpv）；iOS 的私人服务器播放也用它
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
  /// [start]：从这个位置开始播放。解码器打开文件时就定位到这里，比打开后
  /// 再 [seek] 少一次读取（网络片源每次读取都要重新请求）。
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
  });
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
