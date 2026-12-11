import 'dart:async';
import 'dart:math' as math;

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/magnet/magnet_index_api.dart';
import '../../data/magnet/magnet_models.dart';
import '../../data/magnet/magnet_source_adapter.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';

/// 磁力索引详情页：这部片子有几个资源，索引是不是还在全网搜索
class MagnetBackfillView {
  const MagnetBackfillView({
    this.magnets,
    this.searching = false,
    this.paused = false,
    this.ahead,
    this.revision = 0,
  });

  /// 资源数；还不知道时为 null
  final int? magnets;
  final bool searching, paused;

  /// 排队时前面还有几部
  final int? ahead;

  /// 搜到新资源、丢掉了缓存后加一：详情页据此重新取季和分集
  final int revision;

  /// 确定一个资源也没有
  bool get empty => magnets == 0;

  /// 播放按钮下面的一行
  String? get note {
    if (searching) {
      if (paused) return '索引暂停了全网搜索，稍后会继续';
      final n = ahead ?? 0;
      return n > 0 ? '排队搜索资源，前面还有 $n 部' : '索引正在全网搜索资源…';
    }
    return empty ? '索引里还没有这部片子的资源' : null;
  }
}

typedef MagnetBackfillKey = ({PrivateConnection connection, String media});

/// 打开详情页时读一次详情里的回溯状态；还在搜索就每 5 秒查一次
/// `/media/:id/backfill`，最多 2 分钟，被限流（429）时间隔加倍。资源数变了或
/// 搜索结束时丢掉适配器里的缓存，[MagnetBackfillView.revision] 加一。
class MagnetBackfillNotifier extends StateNotifier<MagnetBackfillView> {
  MagnetBackfillNotifier(
    this._adapter,
    this._media, {
    this.poll = const Duration(seconds: 5),
    this.pollFor = const Duration(minutes: 2),
  }) : super(const MagnetBackfillView()) {
    unawaited(_load());
  }

  final Future<MagnetIndexAdapter?> _adapter;
  final String _media;
  final Duration poll, pollFor;
  Timer? _timer;

  Future<void> _load() async {
    try {
      final a = await _adapter;
      if (a == null || !mounted) return;
      final d = await a.detail(_media);
      if (!mounted) return;
      _publish(d.backfill, d.magnets, state.revision);
      if (state.searching) _schedule(a, DateTime.now(), poll);
    } catch (_) {
      // 详情取不到时详情页自己显示加载失败
    }
  }

  void _schedule(MagnetIndexAdapter a, DateTime start, Duration interval) {
    _timer?.cancel();
    _timer = Timer(interval, () => unawaited(_poll(a, start, interval)));
  }

  Future<void> _poll(
    MagnetIndexAdapter a,
    DateTime start,
    Duration interval,
  ) async {
    if (!mounted) return;
    final over = DateTime.now().difference(start) >= pollFor;
    try {
      final s = await a.api.backfill(_media);
      if (!mounted) return;
      final magnets = s.magnets ?? state.magnets;
      final searching = (s.backfill?.searching ?? false) && !over;
      var revision = state.revision;
      if (magnets != state.magnets || !searching) {
        // 有新资源（或者搜完了）：丢掉缓存，详情页重新取季和分集
        final detail = a.detail(_media, refresh: true);
        final seasons = a.seasons(_media, refresh: true);
        try {
          await detail;
          await seasons;
        } catch (_) {}
        if (!mounted) return;
        revision++;
      }
      _publish(searching ? s.backfill : null, magnets, revision);
      if (searching) _schedule(a, start, poll);
    } on MagnetIndexException catch (e) {
      if (!mounted) return;
      if (e.busy && !over) {
        _schedule(a, start, _slower(interval));
        return;
      }
      _publish(null, state.magnets, state.revision);
    } catch (_) {
      if (mounted) _publish(null, state.magnets, state.revision);
    }
  }

  static Duration _slower(Duration d) =>
      Duration(milliseconds: math.min(d.inMilliseconds * 2, 30000));

  void _publish(MagnetBackfill? b, int? magnets, int revision) {
    final searching = b?.searching ?? false;
    state = MagnetBackfillView(
      magnets: magnets,
      searching: searching,
      paused: searching && b!.paused,
      ahead: searching ? b!.ahead : null,
      revision: revision,
    );
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

/// 详情页的资源状态（离开页面时停止轮询）
final magnetBackfillProvider = StateNotifierProvider.autoDispose
    .family<MagnetBackfillNotifier, MagnetBackfillView, MagnetBackfillKey>(
      (ref, k) => MagnetBackfillNotifier(
        privateMagnetOf(ref.watch(privateAdapterProvider(k.connection))),
        k.media,
      ),
    );
