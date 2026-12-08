enum SourceHealthStatus { queued, checking, available, unavailable, unverified }

class SourceHealth {
  final SourceHealthStatus status;
  final String message;
  final DateTime? checkedAt;

  /// 列表接口返回用了多久（检测时顺便计时，不额外请求）
  final Duration? apiTime;

  /// 从请求播放地址到收到第一个视频字节用了多久：HLS 包括清单、密钥和
  /// 首个分片，接近点播放后要等多久才出画面
  final Duration? startTime;

  const SourceHealth({
    required this.status,
    required this.message,
    this.checkedAt,
    this.apiTime,
    this.startTime,
  });

  const SourceHealth.checking()
    : status = SourceHealthStatus.checking,
      message = '正在检测播放链路',
      checkedAt = null,
      apiTime = null,
      startTime = null;

  const SourceHealth.queued()
    : status = SourceHealthStatus.queued,
      message = '等待空闲检测位置',
      checkedAt = null,
      apiTime = null,
      startTime = null;

  bool get isPending =>
      status == SourceHealthStatus.queued ||
      status == SourceHealthStatus.checking;

  SourceHealth.available({
    this.message = '播放链路正常',
    this.apiTime,
    this.startTime,
  }) : status = SourceHealthStatus.available,
       checkedAt = DateTime.now();

  SourceHealth.unavailable({required this.message})
    : status = SourceHealthStatus.unavailable,
      checkedAt = DateTime.now(),
      apiTime = null,
      startTime = null;

  SourceHealth.unverified({required this.message, this.apiTime})
    : status = SourceHealthStatus.unverified,
      checkedAt = DateTime.now(),
      startTime = null;
}
