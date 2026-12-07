part of 'private_section.dart';

String _description(PrivateItem item, {bool continuing = false}) {
  // 单集有集号时写「第 3 集」，其余写类型
  final ep = privateEpisodeLabel(item);
  final kind = ep.isNotEmpty ? ep : item.kind.display.$1;
  final position = item.position;
  if (!item.playable || position == Duration.zero) return kind;
  if (!continuing && item.isFinished()) return '$kind · 已看完';
  return '$kind · 看到 ${position.inMinutes}:${(position.inSeconds % 60).toString().padLeft(2, '0')}';
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    super.key,
    required this.connection,
    required this.item,
    required this.continuing,
    required this.onOpen,
    required this.onMenu,
    this.onPlay,
  });
  final PrivateConnection connection;
  final PrivateItem item;
  final bool continuing;
  final VoidCallback onOpen, onMenu;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) => SbFocusRow(
    debugLabel: 'private-item-${item.id}',
    onPressed: onOpen,
    onMenu: onMenu,
    onPlay: onPlay,
    background: SbColors.faint,
    scale: 1.015,
    padding: const EdgeInsets.all(12),
    builder: (_, focused) => Row(
      children: [
        SizedBox(
          width: 82,
          height: 122,
          child: PrivateArtwork(connection: connection, item: item),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: SbText.label.copyWith(
                  color: focused ? SbColors.ink : SbColors.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _description(item, continuing: continuing),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.tiny.copyWith(
                  color: focused ? SbColors.ink2 : SbColors.text2,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

enum _ItemAction { open, favorite }

class _ItemSheet extends StatelessWidget {
  const _ItemSheet({
    required this.connection,
    required this.item,
    required this.liked,
    required this.resume,
  });
  final PrivateConnection connection;
  final PrivateItem item;
  final bool liked, resume;

  @override
  Widget build(BuildContext context) {
    final meta = _meta(item);
    final overview = item.overview?.trim() ?? '';
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 94,
              height: 140,
              child: PrivateArtwork(connection: connection, item: item),
            ),
            const SizedBox(width: 24),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    item.title,
                    style: SbText.h2,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 6),
                  Text(
                    _description(item, continuing: resume),
                    style: SbText.meta,
                  ),
                  if (meta.isNotEmpty) ...[
                    const SizedBox(height: 4),
                    Text(
                      meta,
                      style: SbText.meta,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
          ],
        ),
        if (overview.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(
            overview,
            maxLines: 4,
            overflow: TextOverflow.ellipsis,
            style: SbText.body.copyWith(height: 1.5),
          ),
        ],
        const SizedBox(height: 24),
        SbOptionRow(
          title: !item.playable
              ? '打开目录'
              : resume && item.position > Duration.zero
              ? '继续播放'
              : '播放',
          icon: item.playable
              ? Icons.play_arrow_rounded
              : Icons.folder_open_rounded,
          autofocus: true,
          showCheck: false,
          onPressed: () => Navigator.pop(context, _ItemAction.open),
        ),
        SbOptionRow(
          title: liked ? '取消收藏' : '加入收藏',
          icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
          showCheck: false,
          onPressed: () => Navigator.pop(context, _ItemAction.favorite),
        ),
      ],
    );
  }

  /// 「第 1 季 第 3 集 · 2024 · 剧情 / 悬疑 · ★ 8.1」
  // 集号已经在上面一行（_description）
  static String _meta(PrivateItem item) => [
    if (item.year != null) '${item.year}',
    item.genres.take(3).join(' / '),
    if (item.rating != null) '★ ${item.rating!.toStringAsFixed(1)}',
  ].where((s) => s.isNotEmpty).join(' · ');
}
