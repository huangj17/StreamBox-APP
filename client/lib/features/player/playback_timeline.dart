/// 单次播放的时间线。引擎、持久化和页面切换由各自的播放器负责。
class PlaybackTimeline {
  PlaybackTimeline({this.duration = Duration.zero});

  Duration duration;
  Duration position = Duration.zero;
  bool seeking = false;
  Duration? _seekAnchor;
  bool _seekingBack = false;

  Duration bounded(Duration target) {
    if (target.isNegative) return Duration.zero;
    if (duration > Duration.zero && target > duration) return duration;
    return target;
  }

  void seekLanded(Duration target) {
    _seekingBack = target < position;
    _seekAnchor = position = target;
  }

  /// seek 返回后仍可能收到跳转前的缓存位置，直到采样到达目标附近才解除过滤。
  bool updatePosition(Duration sample) {
    if (seeking || sample.isNegative) return false;
    if (sample == Duration.zero && position > Duration.zero) return false;
    final anchor = _seekAnchor;
    if (anchor != null) {
      const tolerance = Duration(seconds: 2);
      if (_seekingBack
          ? sample > anchor + tolerance
          : sample < anchor - tolerance) {
        return false;
      }
      _seekAnchor = null;
    }
    position = sample;
    return true;
  }

  /// EOF 可能早于最后一帧，也可能晚于后台暂停。后台只收尾，不安排连播。
  T? finishAtEnd<T>({
    required T? next,
    required bool foreground,
    required bool autoNext,
  }) {
    if (duration <= Duration.zero) duration = position;
    position = duration;
    return foreground && autoNext ? next : null;
  }
}
