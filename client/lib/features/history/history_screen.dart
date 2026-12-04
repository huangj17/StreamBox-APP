import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/video_item.dart';
import '../../ui/controls.dart';
import '../../ui/layout.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import '../mine/mine_screen.dart' show mineEmptyHist;
import '../mine/mine_widgets.dart';
import '../shared/title_actions.dart';

/// 完整播放记录（v3 样式，不限条数，包含已看完）。主入口已经合并进「我的」
/// （`/history` 重定向到 `/mine`）；这里保留给设置页等嵌入使用（[embedded]）。
///
/// OK 从上次的位置续播（看完的进详情），长按 OK / 菜单键打开快捷菜单（可从
/// 继续观看中移除，播放记录一起删除）。
class HistoryScreen extends ConsumerWidget {
  final bool embedded;
  const HistoryScreen({super.key, this.embedded = false});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 播放记录有变化时 watchHistoryProvider 会被刷新，这里借它重建
    ref.watch(watchHistoryProvider);
    final histories = ref.read(historyStorageProvider).getAllUnfiltered();
    final siteKeys = {for (final s in ref.watch(sitesProvider)) s.key};

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 72,
          child: Row(
            children: [
              MineSectionTitle(
                '播放记录',
                note: histories.isEmpty ? null : '${histories.length} 条',
              ),
              const Spacer(),
              if (histories.isNotEmpty)
                Builder(
                  builder: (ctx) => SbButton(
                    label: '清空播放记录',
                    icon: Icons.delete_sweep_rounded,
                    debugLabel: 'hist-clear',
                    ensureVisible: false,
                    onPressed: () =>
                        confirmClearHistory(context, ref, from: ctx),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 10),
        Expanded(
          child: histories.isEmpty
              ? const Align(
                  alignment: Alignment.topLeft,
                  child: Padding(
                    padding: EdgeInsets.only(top: 20),
                    child: MineEmptyText(mineEmptyHist),
                  ),
                )
              : ListView.separated(
                  padding: const EdgeInsets.fromLTRB(0, 16, 0, 120),
                  itemCount: histories.length,
                  separatorBuilder: (_, _) => const SizedBox(height: 12),
                  itemBuilder: (context, i) {
                    final h = histories[i];
                    final v = VideoItem.fromHistory(h);
                    return SbRevealOnFocus(
                      padStart: 16,
                      padEnd: 90,
                      child: Builder(
                        builder: (rowCtx) => MineHistoryRow(
                          history: h,
                          stale: !siteKeys.contains(h.siteKey),
                          debugLabel: 'hist-row-$i',
                          onPressed: () => isFinished(h)
                              ? openTitle(context, ref, v)
                              : playTitle(context, ref, v),
                          onPlay: () => playTitle(context, ref, v),
                          onMenu: () =>
                              showTitleMenu(context, ref, v, from: rowCtx),
                        ),
                      ),
                    );
                  },
                ),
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
