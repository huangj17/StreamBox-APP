import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/video_item.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/layout.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import '../mine/mine_screen.dart' show mineEmptyFav;
import '../mine/mine_widgets.dart';
import '../shared/title_actions.dart';

/// 收藏（v3 样式）。主入口已经合并进「我的」（`/favorites` 重定向到 `/mine`）；
/// 这里保留给设置页等嵌入使用（[embedded]）。
///
/// 卡片：OK → 详情，播放键 → 直接播放，长按 OK / 菜单键 → 快捷菜单（可取消收藏）。
class FavoritesScreen extends ConsumerWidget {
  final bool embedded;
  const FavoritesScreen({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref
        .watch(favoritesProvider)
        .map(VideoItem.fromFavorite)
        .toList();
    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 72,
          child: Row(
            children: [
              MineSectionTitle('我的收藏', note: '${items.length} 部'),
              const Spacer(),
              if (items.isNotEmpty)
                Builder(
                  builder: (ctx) => SbButton(
                    label: '清空收藏',
                    icon: Icons.heart_broken_rounded,
                    debugLabel: 'fav-clear',
                    ensureVisible: false,
                    onPressed: () =>
                        confirmClearFavorites(context, ref, from: ctx),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: items.isEmpty
              ? const Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: EdgeInsets.only(top: 20),
                    child: MineEmptyText(mineEmptyFav),
                  ),
                )
              : _FavoritesGrid(items: items),
        ),
      ],
    );
    if (embedded) return content;
    return Scaffold(
      body: Padding(
        padding: const EdgeInsets.fromLTRB(SbSize.gutter, 96, SbSize.gutter, 0),
        child: content,
      ),
    );
  }
}

class _FavoritesGrid extends ConsumerWidget {
  const _FavoritesGrid({required this.items});
  final List<VideoItem> items;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return LayoutBuilder(
      builder: (context, c) {
        const w = SbSize.gridPosterW, gap = 40.0;
        final cols = ((c.maxWidth + gap) / (w + gap)).floor().clamp(1, 12);
        return GridView.builder(
          clipBehavior: Clip.hardEdge,
          padding: const EdgeInsets.fromLTRB(0, 30, 0, 120),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: gap,
            mainAxisSpacing: 60,
            childAspectRatio: 2 / 3,
          ),
          itemCount: items.length,
          itemBuilder: (context, i) {
            final v = items[i];
            return SbRevealOnFocus(
              padStart: 30,
              padEnd: 90,
              child: LayoutBuilder(
                builder: (cellCtx, cell) => SbPosterCard.poster(
                  title: v.title,
                  imageUrl: v.cover,
                  year: v.year,
                  subtitle: v.year,
                  width: cell.maxWidth,
                  height: cell.maxHeight,
                  titleSize: 22,
                  debugLabel: 'fav-card-$i',
                  onPressed: () => openTitle(context, ref, v),
                  onPlay: () => playTitle(context, ref, v),
                  onMenu: () => showTitleMenu(context, ref, v, from: cellCtx),
                ),
              ),
            );
          },
        );
      },
    );
  }
}
