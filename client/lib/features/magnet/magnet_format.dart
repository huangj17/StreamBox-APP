import '../../data/magnet/magnet_models.dart';

/// 文件大小：850 MB、2.3 GB
String magnetSize(int bytes) {
  if (bytes >= 1 << 30) {
    final gb = bytes / (1 << 30);
    return '${gb >= 100 ? gb.round() : gb.toStringAsFixed(1)} GB';
  }
  return '${(bytes / (1 << 20)).round().clamp(1, 1023)} MB';
}

/// 下载速度：1.2 MB/s、350 KB/s
String magnetSpeed(double bytesPerSecond) {
  if (bytesPerSecond >= 1 << 20) {
    return '${(bytesPerSecond / (1 << 20)).toStringAsFixed(1)} MB/s';
  }
  return '${(bytesPerSecond / 1024).round()} KB/s';
}

String? _quality(String resolution) =>
    resolution.isEmpty || resolution == 'OTHER' ? null : resolution;

/// 资源的标题行：「1080P · XX字幕组」，没有这些信息时用资源原始标题
String magnetSourceTitle(MagnetSource s) {
  final parts = [?_quality(s.resolution), ?s.group];
  return parts.isEmpty ? s.title : parts.join(' · ');
}

/// 资源的说明：「HEVC 10bit · HDR10 · 2.3 GB · 做种 45 · 中字」
String magnetSourceDetail(MagnetSource s) {
  final video = switch (s.videoCodec) {
    'h265' => 'HEVC',
    'h264' => 'H.264',
    'av1' => 'AV1',
    _ => null,
  };
  final size = s.file?.size ?? s.sizeBytes;
  return [
    if (video != null) [video, if (s.bitDepth == 10) '10bit'].join(' '),
    if (s.hdr != null) s.hdr == 'dv' ? '杜比视界' : s.hdr!.toUpperCase(),
    if (size != null && size > 0) magnetSize(size),
    if (s.seeders != null) '做种 ${s.seeders}',
    if (s.hasCnSub) '中字',
    if (s.isPack) '合集',
    if (!s.metaReady) '待取文件列表',
  ].join(' · ');
}

/// 选集卡片的说明：「1080P · 中字 · 6 个资源」
String magnetEpisodeNote(MagnetEpisode e) =>
    [?_quality(e.best), if (e.hasCnSub) '中字', '${e.sources} 个资源'].join(' · ');
