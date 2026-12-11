import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/magnet/magnet_index_api.dart' show MagnetIndexException;
import '../../data/magnet/magnet_models.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/controls.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import 'magnet_format.dart';

/// 磁力索引片源里的一集（电影 [season] / [episode] 为 null）
typedef MagnetEpisodeRef = ({
  PrivateConnection connection,
  String media,
  int? season,
  int? episode,
});

/// 一集可以播的资源（选择资源面板用）
final magnetPlaySourcesProvider = FutureProvider.autoDispose
    .family<MagnetPlaySources, MagnetEpisodeRef>((ref, e) async {
      final adapter = await privateMagnetOf(
        ref.watch(privateAdapterProvider(e.connection)),
      );
      if (adapter == null) {
        throw const MagnetIndexException('当前片源不是磁力索引');
      }
      return adapter.api.playSources(
        e.media,
        season: e.season,
        episode: e.episode,
      );
    });

/// 「选择资源」：这一集的资源，按可播性排好序。选一个先试它（没有 [onPick]
/// 时只是看看）。
Future<void> showMagnetSourcesSheet(
  BuildContext context,
  MagnetEpisodeRef episode, {
  ValueChanged<MagnetSource>? onPick,
}) {
  final name = episode.episode == null ? '正片' : '第 ${episode.episode} 集';
  return showSbSheet<void>(
    context,
    width: 900,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(
          title: '$name · 选择资源',
          lead: '按可播性排序：做种多、单集文件、取到文件列表的排在前面。',
        ),
        // 资源多时 SbOptionList 自己滚动（它外面包了 Flexible）
        _SourceList(episode: episode, onPick: onPick),
      ],
    ),
  );
}

class _SourceList extends ConsumerWidget {
  const _SourceList({required this.episode, this.onPick});

  final MagnetEpisodeRef episode;
  final ValueChanged<MagnetSource>? onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sources = ref.watch(magnetPlaySourcesProvider(episode));
    Widget text(String s) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 24),
      child: Text(s, style: SbText.sub),
    );
    return sources.when(
      loading: () => text('正在取资源列表…'),
      error: (e, _) =>
          text('取不到资源列表：${e is MagnetIndexException ? e.message : '索引服务器出错'}'),
      data: (r) {
        final items = r.items;
        if (items.isEmpty) return text('这一集暂时没有可以播的资源');
        return SbOptionList(
          scroll: true,
          children: [
            for (final (i, s) in items.indexed)
              SbOptionRow(
                autofocus: i == 0,
                icon: s.disc ? Icons.album_outlined : Icons.movie_outlined,
                title: magnetSourceTitle(s),
                subtitle: magnetSourceDetail(s),
                debugLabel: 'magnet-source-$i',
                showCheck: false,
                onPressed: () {
                  closeSbLayers(context);
                  onPick?.call(s);
                },
              ),
          ],
        );
      },
    );
  }
}
