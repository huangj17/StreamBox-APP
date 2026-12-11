import 'dart:async';

import '../../data/cast/dlna_xml.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/relay.dart';
import '../cast/cast_queue.dart';

/// 私人服务器投屏：这一季的分集（或者单个文件）。
///
/// 电视从本机的局域网中转拉流（[PrivateRelay.startLan]），服务器凭据只在
/// 中转里。进度写本机记录；Emby / Jellyfin 同时照常向服务器上报（开始、
/// 进度、停止），换集或退出投屏时发停止。
class PrivateCastQueue extends CastQueue {
  PrivateCastQueue({
    required this.title,
    required this.episodes,
    required this.adapter,
    required this.checkpoint,
    this.refresh,
  });

  @override
  final String title;
  final List<PrivateItem> episodes;
  final PrivateAdapter adapter;
  final Future<void> Function(PrivateItem) checkpoint;

  /// 写完一集的进度后刷新列表（继续观看、分集卡片）
  final void Function()? refresh;

  final _streams = <int, PrivateStream>{};
  final _started = <int>{};

  @override
  String? get cover => null;

  @override
  int get length => episodes.length;

  @override
  String episodeName(int i) {
    final e = episodes[i];
    if (e.episode != null) return '第 ${e.episode} 集';
    return episodes.length > 1 ? e.title : '';
  }

  @override
  Future<CastMedia> resolve(int i, {required String host}) async {
    final item = episodes[i];
    final stream = await adapter.resolve(item);
    _streams[i] = stream;
    _started.remove(i);
    final relay = await PrivateRelay.startLan(
      adapter.requestRoot,
      stream.url,
      adapter.headers,
      host: host,
    );
    return CastMedia(
      url: relay.uri,
      mime: guessVideoMimeFromName(
        stream.url.pathSegments.lastOrNull ?? item.title,
      ),
      duration: item.duration > Duration.zero ? item.duration : null,
      release: relay.close,
    );
  }

  // 服务器事件、本机记录各排一队：旧的进度不会晚于「停止」到达，也不会
  // 盖掉后写的记录（和本机播放器一样）。服务器不在线不耽误本机记录。
  Future<void> _remote = Future.value(), _local = Future.value();

  Future<void> _server(int i, ReportEvent event, Duration position) {
    final stream = _streams[i];
    if (stream == null) return Future.value();
    final item = episodes[i];
    return _remote = _remote.then((_) async {
      try {
        if (event != ReportEvent.start && _started.add(i)) {
          await adapter.report(
            item,
            stream,
            ReportEvent.start,
            position,
            false,
          );
        }
        await adapter.report(item, stream, event, position, false);
      } catch (_) {
        // 服务器不在线不影响投屏；本机记录照写
      }
    });
  }

  Future<void> _record(PrivateItem item) => _local = _local.then((_) async {
    try {
      await checkpoint(item);
    } catch (_) {}
  });

  @override
  Future<void> report(int i, Duration position, Duration duration) async {
    if (duration <= Duration.zero) return;
    unawaited(_server(i, ReportEvent.progress, position));
    await _record(episodes[i].at(position, duration));
  }

  @override
  Future<void> finish(int i, Duration position, Duration duration) async {
    if (duration > Duration.zero) {
      final remote = _server(i, ReportEvent.stop, position);
      await _record(episodes[i].at(position, duration));
      // 退出投屏不为慢的服务器久等：停止照样排在队里发出去
      await remote.timeout(const Duration(seconds: 3), onTimeout: () {});
    }
    _remote = _remote.then((_) {
      _started.remove(i);
    });
    refresh?.call();
  }
}
