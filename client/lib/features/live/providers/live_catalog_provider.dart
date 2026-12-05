import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../live_catalog.dart';
import 'live_provider.dart';

typedef LiveViewingDirectory = ({String subscription, LiveCatalog catalog});

/// 频道页和节目单共享同一份可观看频道索引；时钟、预约及加载状态变化不重建它。
final liveViewingDirectoryProvider =
    Provider.autoDispose<LiveViewingDirectory?>((ref) {
      final (subscription, playlist) = ref.watch(
        liveProvider.select((s) => (s.selected?.identity, s.playablePlaylist)),
      );
      if (subscription == null || playlist == null) return null;
      return (
        subscription: subscription,
        catalog: LiveCatalog(liveViewingChannels(playlist.channels)),
      );
    });
