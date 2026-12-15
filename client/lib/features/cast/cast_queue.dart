/// 交给电视的一集
class CastMedia {
  CastMedia({
    required this.url,
    required this.mime,
    this.duration,
    Future<void> Function()? release,
    Future<void> Function()? releaseCompleted,
  }) : _release = release,
       _releaseCompleted = releaseCompleted;

  /// 电视拉流的地址（公网原地址，或者本机的局域网中转 / 请求头代理）
  final Uri url;
  final String mime;
  final Duration? duration;
  Future<void> Function()? _release;
  Future<void> Function()? _releaseCompleted;

  /// 只有需要在片尾立即清理的片源才提前释放，其他片源仍在切集或退出时释放。
  Future<void> releaseIfCompleted() async {
    if (_releaseCompleted == null) return;
    _release = _releaseCompleted;
    await release();
  }

  /// 关掉这一集的中转、释放引擎引用（只调一次）
  Future<void> release() async {
    final r = _release;
    _release = null;
    _releaseCompleted = null;
    if (r == null) return;
    try {
      await r();
    } catch (_) {}
  }
}

/// 投屏的播放队列：一部片子当前线路 / 这一季的分集。公共片源、私人服务器、
/// 磁力各有一个实现，投屏控制页只认这个接口。
abstract class CastQueue {
  /// 片名（剧名）
  String get title;
  String? get cover;
  int get length;

  /// 第 [i] 集的名字（只有一集时可以为空）
  String episodeName(int i);

  /// 准备第 [i] 集给电视。[host] 是本机和电视同一网段的地址（中转要用）。
  Future<CastMedia> resolve(int i, {required String host});

  /// 写进度：播放中每 10 秒调用。
  Future<void> report(int i, Duration position, Duration duration);

  /// 这一集不放了（换集、放完、电视停了、退出投屏）：写最后的进度。
  Future<void> finish(int i, Duration position, Duration duration) =>
      report(i, position, duration);
}
