import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/models/source_health.dart';
import '../../../data/models/video_aggregation.dart';
import '../../../ui/controls.dart';
import '../../../ui/focus.dart';
import '../../../ui/overlays.dart';
import '../../../ui/tokens.dart';
import '../providers/aggregate_detail_provider.dart';
import '../providers/cross_site_provider.dart';
import 'detail_widgets.dart';

/// 换源用的数据：聚合详情的 [aggregateDetailProvider] 或按需查找的 [crossSiteProvider]
typedef SourcesProvider =
    AutoDisposeStateNotifierProvider<
      AggregateDetailNotifier,
      AggregateDetailState
    >;

/// 各站点的几行（详情页「切换片源」、播放器「线路」抽屉共用）。
///
/// 取到详情的显示可播集数（和响应时间）；正在取的显示检测中；还没取的按站点
/// 健康状态显示可用 / 检测中 / 不可用（拿不到延迟就不显示）。OK：还没取或失败
/// 的先取详情，取到了再交给 [onPick]。
class SourceSiteRows extends ConsumerWidget {
  const SourceSiteRows({
    super.key,
    required this.provider,
    required this.onPick,
    this.selected,
    this.autofocus = false,
    this.exclude,
    this.debugLabelPrefix = 'detail-source-',
  });

  final SourcesProvider provider;
  final ValueChanged<ResolvedVideoSource> onPick;

  /// 正在用的片源（打勾）
  final String? selected;

  /// 打开时焦点落在正在用的那一行（没有就落在第一行）
  final bool autofocus;

  /// 不列出的片源（播放器抽屉里当前站点已经在上面的线路里了）
  final String? exclude;
  final String debugLabelPrefix;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(provider);
    final notifier = ref.read(provider.notifier);
    final health = ref.watch(crossSiteHealthProvider);
    final best = state.ranked.firstOrNull?.identity;
    final focusId = !autofocus
        ? null
        : selected ??
              state.initialSelection ??
              state.candidates
                  .map(videoSourceIdentity)
                  .where((id) => id != exclude)
                  .firstOrNull;
    final rows = <Widget>[];
    // 同一站点可以有多个 ID；编号在排除当前片源前计算，播放器抽屉与详情一致。
    final siteCounts = <String, int>{}, siteIndices = <String, int>{};
    for (final candidate in state.candidates) {
      siteCounts.update(candidate.siteKey, (n) => n + 1, ifAbsent: () => 1);
    }
    for (final candidate in state.candidates) {
      final index = siteIndices.update(
        candidate.siteKey,
        (n) => n + 1,
        ifAbsent: () => 1,
      );
      final id = videoSourceIdentity(candidate);
      if (id == exclude) continue;
      final site = notifier.sites[candidate.siteKey];
      final resolved = state.resolvedOf(id);
      final checking = state.checking.contains(id);
      final failure = state.failures[id];
      final name = site?.name ?? '片源已移除';
      final ms = resolved?.responseMs ?? 0;
      final (
        String status,
        SbDotTone tone,
        bool pulse,
        bool bad,
      ) = resolved != null
          ? (
              [
                '${resolved.playableEpisodes} 集可播放',
                if (ms > 0) '$ms ms',
              ].join('  '),
              SbDotTone.ok,
              false,
              false,
            )
          : checking
          ? ('正在检测…', SbDotTone.warn, true, false)
          : failure != null
          ? ('$failure，按 OK 重试', SbDotTone.bad, false, true)
          : site == null
          ? ('片源已停用或移除', SbDotTone.bad, false, true)
          : switch (health[site.api]?.status) {
              SourceHealthStatus.available => (
                '可用',
                SbDotTone.ok,
                false,
                false,
              ),
              SourceHealthStatus.queued || SourceHealthStatus.checking => (
                '检测中',
                SbDotTone.warn,
                true,
                false,
              ),
              SourceHealthStatus.unavailable => (
                '不可用',
                SbDotTone.bad,
                false,
                true,
              ),
              _ => ('还没检测，按 OK 加载', SbDotTone.warn, false, false),
            };
      if (rows.isNotEmpty) rows.add(const SizedBox(height: 8));
      rows.add(
        DetailSheetRow(
          key: ValueKey(id),
          debugLabel: '$debugLabelPrefix$id',
          autofocus: id == focusId,
          badge: DetailBadge(
            text: name.characters.isEmpty ? '?' : name.characters.first,
            seed: candidate.siteKey,
          ),
          title: [
            name,
            if (siteCounts[candidate.siteKey]! > 1) '片源 $index',
            if (id == best && state.candidates.length > 1) '推荐',
          ].join(' · '),
          status: status,
          tone: tone,
          pulse: pulse,
          selected: id == selected,
          disabled: bad,
          onPressed: () async {
            if (checking || site == null) {
              SbFocusRegistry.nudgePrimary(TraversalDirection.right);
              return;
            }
            final source = await notifier.resolve(candidate);
            if (source == null) {
              SbFocusRegistry.nudgePrimary(TraversalDirection.right);
              return;
            }
            if (context.mounted) onPick(source);
          },
        ),
      );
    }
    // 按需查找的进度：搜到的站点一个个加进来
    final cross = notifier is CrossSiteNotifier ? notifier : null;
    String? note;
    if (cross != null && state.searching) {
      note = '正在其他站点里找这部片子 · ${state.searched}/${state.searchTotal}';
    } else if (cross != null && cross.searchFinished && rows.isEmpty) {
      note = '其他站点里没有找到这部片子';
    } else if (cross != null && !cross.canSearch && rows.isEmpty) {
      note = '没有其他可以搜索的站点';
    }
    if (note != null) {
      if (rows.isNotEmpty) rows.add(const SizedBox(height: 8));
      rows.add(_SearchNote(text: note, searching: state.searching));
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: rows,
    );
  }
}

class _SearchNote extends StatelessWidget {
  const _SearchNote({required this.text, required this.searching});
  final String text;
  final bool searching;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(22, 14, 22, 14),
    child: Row(
      children: [
        if (searching) ...[
          const SbDot(tone: SbDotTone.warn, pulse: true),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: Text(
            text,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.sub.copyWith(color: SbColors.text3),
          ),
        ),
      ],
    ),
  );
}

/// 「切换片源」面板（`openSourceSheet`）。
///
/// 聚合详情：先列各站点（选中的打勾），下面附上当前站点的线路。单站详情
/// （[linesFirst]）：先列当前站点的线路，下面是按需查到的其他站点；只有一条
/// 线路时直接列出各站点。
class SourceSheet extends StatelessWidget {
  const SourceSheet({
    super.key,
    required this.provider,
    required this.selected,
    required this.onPick,
    this.lines,
    this.linesFirst = false,
  });

  final SourcesProvider provider;
  final String? selected;
  final ValueChanged<ResolvedVideoSource> onPick;
  final List<Widget> Function(BuildContext sheet)? lines;
  final bool linesFirst;

  @override
  Widget build(BuildContext context) {
    final extra = lines?.call(context) ?? const <Widget>[];
    List<Widget> spaced(List<Widget> items) => [
      for (var i = 0; i < items.length; i++) ...[
        if (i > 0) const SizedBox(height: 8),
        items[i],
      ],
    ];
    final List<Widget> children;
    if (linesFirst && extra.isNotEmpty) {
      children = [
        ...spaced(extra),
        const DetailSheetLabel('其他片源'),
        SourceSiteRows(provider: provider, exclude: selected, onPick: onPick),
      ];
    } else {
      children = [
        SourceSiteRows(
          provider: provider,
          selected: selected,
          autofocus: true,
          onPick: onPick,
        ),
        if (extra.isNotEmpty) ...[
          const DetailSheetLabel('当前片源的线路'),
          ...spaced(extra),
        ],
      ];
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(title: '切换片源', lead: '选择这部影片的其他片源或播放线路。'),
        Flexible(
          child: SingleChildScrollView(
            clipBehavior: Clip.none,
            padding: const EdgeInsets.symmetric(vertical: 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        ),
      ],
    );
  }
}
