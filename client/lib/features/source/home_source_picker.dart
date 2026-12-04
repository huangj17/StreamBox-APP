import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/source_health.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../home/providers/categories_provider.dart';
import 'providers/source_library_provider.dart';
import 'providers/source_provider.dart';

/// 选择首页片源：已启用的片源列表，选中后立即生效并关闭。
/// 不可用的片源灰掉；搜索不受影响（仍汇总所有已启用片源）。
Future<void> showHomeSourcePicker(BuildContext context) {
  final width = context.design.size.width - 48;
  return showSbSheet<void>(
    context,
    width: width < 720 ? width : 720,
    builder: (_) => const _HomeSourceSheet(),
  );
}

class _HomeSourceSheet extends ConsumerWidget {
  const _HomeSourceSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sites = ref.watch(sitesProvider);
    final health = ref.watch(sourceHealthProvider);
    final current = ref.watch(homeSitesProvider).firstOrNull;
    return Column(
      key: const ValueKey('home-source-sheet'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(title: '选择首页片源', lead: '首页展示一个片源，搜索仍使用所有已启用片源。'),
        if (sites.isEmpty)
          SbButton(
            label: '暂无可用片源',
            autofocus: true,
            expand: true,
            over: GlassOver.content,
            onPressed: () => Navigator.pop(context),
          )
        else
          SbOptionList(
            scroll: true,
            children: [
              for (final site in sites)
                SbOptionRow(
                  title: site.name,
                  subtitle:
                      health[site.api]?.status == SourceHealthStatus.unavailable
                      ? '当前不可用'
                      : null,
                  selected: current?.identity == site.identity,
                  autofocus: current == null
                      ? site == sites.first
                      : current.identity == site.identity,
                  disabled:
                      health[site.api]?.status ==
                      SourceHealthStatus.unavailable,
                  debugLabel: 'home-source-${site.key}',
                  onPressed:
                      health[site.api]?.status == SourceHealthStatus.unavailable
                      ? null
                      : () {
                          ref
                              .read(sourceLibraryProvider.notifier)
                              .selectHome(site);
                          Navigator.pop(context);
                        },
                ),
            ],
          ),
      ],
    );
  }
}

/// 首页上的「首页片源：xxx」按钮（打开 [showHomeSourcePicker]）
class HomeSourcePicker extends ConsumerWidget {
  const HomeSourcePicker({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sites = ref.watch(sitesProvider);
    final selected = ref.watch(homeSitesProvider).firstOrNull;
    if (sites.isEmpty) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerRight,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: SbButton(
          icon: Icons.swap_horiz_rounded,
          label: '首页片源：${selected?.name ?? '暂无可用源'}',
          height: 60,
          onPressed: () => showHomeSourcePicker(context),
        ),
      ),
    );
  }
}
