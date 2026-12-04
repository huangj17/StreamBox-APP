import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/episode.dart';
import '../../data/models/playback_resume.dart';
import '../../data/models/video_item.dart';
import '../../ui/backdrop.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import 'detail_screen.dart';
import 'providers/aggregate_detail_provider.dart';
import 'providers/cross_site_provider.dart';
import 'widgets/detail_widgets.dart';
import 'widgets/source_sheet.dart';

/// 聚合详情页：多个站点里的同一部片子。片源列表就是各个站点，切换站点后
/// 换成该站点的剧集，并按集名定位到正在看的那一集。
class AggregateDetailScreen extends ConsumerStatefulWidget {
  final VideoItem video;
  const AggregateDetailScreen({super.key, required this.video});

  @override
  ConsumerState<AggregateDetailScreen> createState() =>
      _AggregateDetailScreenState();
}

class _AggregateDetailScreenState extends ConsumerState<AggregateDetailScreen> {
  final _switchFocus = FocusNode(debugLabel: 'detail-source-switch');
  final _retryFocus = FocusNode(debugLabel: 'aggregate-retry');
  String? _selected;
  PlaybackResume? _resume;

  @override
  void initState() {
    super.initState();
    // 详情还没加载出来时，舞台背景先用搜索结果的封面
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final v = widget.video;
      ref
          .read(stageBackdropProvider.notifier)
          .show(
            BackdropSpec(
              url: v.cover.trim().isEmpty ? null : v.cover,
              title: v.title,
              year: v.year,
            ),
            instant: true,
          );
    });
  }

  @override
  void dispose() {
    _switchFocus.dispose();
    _retryFocus.dispose();
    super.dispose();
  }

  /// 打开换源面板。[lines] 是当前站点的线路（详情页提供）。
  Future<void> _openSources([
    List<Widget> Function(BuildContext sheet)? lines,
  ]) async {
    final back = FocusManager.instance.primaryFocus;
    await showSbSheet<void>(
      context,
      width: 820,
      builder: (ctx) => SourceSheet(
        provider: aggregateDetailProvider(widget.video),
        selected: _selected,
        lines: lines,
        onPick: (source) {
          closeSbLayers(ctx);
          _switchTo(source.identity);
        },
      ),
    );
    if (!mounted) return;
    // 面板关上后焦点回到打开它的那一行（换源后页面已经换了剧集）
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final target = _switchFocus.context != null
          ? _switchFocus
          : (back != null && back.context != null ? back : null);
      target?.requestFocus();
    });
  }

  void _switchTo(String selected) {
    if (selected == _selected) return;
    final target = ref
        .read(aggregateDetailProvider(widget.video))
        .resolved
        .where((s) => s.identity == selected)
        .firstOrNull;
    if (target == null) return;
    final resume = _resume;
    if (resume == null) {
      setState(() => _selected = selected);
      _toastSwitched(target.site.name);
      return;
    }
    final groups = target.detail.episodeGroups;
    final match = matchingEpisodeLocation(
      groups,
      resume.episodeName,
      preferredGroupIndex: target.recommendedGroup,
      playable: (ep) => canPlayEpisode(target.site, ep),
    );
    if (match == null) {
      SbToast.show(
        '「${target.site.name}」没有可匹配的「${resume.episodeName}」，已保留当前片源',
        icon: Icons.info_outline_rounded,
        tone: SbTone.warn,
      );
      return;
    }
    setState(() {
      _resume = resume.at(
        match,
        groups[match.groupIndex][match.episodeIndex].name,
      );
      _selected = selected;
    });
    _toastSwitched(target.site.name);
  }

  /// 播放器里换到了别的站点：详情页跟着换过去，选集定位到播放器里的那一集
  void _adopt(SourceSwitchResume resume) {
    ref
        .read(aggregateDetailProvider(widget.video).notifier)
        .adopt(resume.source);
    setState(() {
      _selected = resume.source.identity;
      _resume = resume;
    });
  }

  void _toastSwitched(String name) =>
      SbToast.show('已切换到 $name', icon: Icons.alt_route_rounded);

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(aggregateDetailProvider(widget.video));
    _selected ??= state.initialSelection;
    if (_resume == null &&
        !state.loading &&
        state.failures.containsKey(_selected)) {
      _selected = state.firstAvailableIdentity;
    }
    final selection = state.resolved
        .where((s) => s.identity == _selected)
        .firstOrNull;
    final total = state.candidates.length;
    final siteCount = state.candidates.map((v) => v.siteKey).toSet().length;

    if (selection == null) {
      if (state.loading) {
        return Stack(
          children: [
            DetailSkeleton(compact: context.design.compact),
            Positioned(
              left: context.design.compact ? 48 : 120,
              bottom: 64,
              child: Glass(
                height: 64,
                radius: 32,
                padding: const EdgeInsets.symmetric(horizontal: 26),
                child: Center(
                  widthFactor: 1,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const SbDot(tone: SbDotTone.warn, pulse: true),
                      const SizedBox(width: 14),
                      Text(
                        '正在加载影片详情 · 已检查 ${state.completed}/$total 个片源',
                        style: SbText.sub.copyWith(color: SbColors.text),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        );
      }
      return SbStateView(
        icon: Icons.cloud_off_rounded,
        tone: SbColors.bad,
        title: '暂未找到可播放的片源',
        text:
            '已检查 ${state.completed}/$total 个片源，都没能加载出可播放的剧集。可以逐个重试，或者返回换一部看看。',
        actions: [
          SbStateAction(
            label: '返回',
            debugLabel: 'aggregate-back',
            onPressed: () => Navigator.maybePop(context),
          ),
          SbStateAction(
            label: '查看片源 / 重试',
            icon: Icons.refresh_rounded,
            focusNode: _retryFocus,
            autofocus: false,
            onPressed: _openSources,
          ),
        ],
      );
    }

    final status = state.loading
        ? '正在检查 ${state.completed}/$total'
        : [
            '${selection.responseMs} ms',
            if (siteCount > 1) '共 $siteCount 个',
          ].join(' · ');
    return DetailScreen(
      site: selection.site,
      videoId: selection.video.id,
      preloadedDetail: selection.detail,
      defaultGroupIndex: selection.recommendedGroup,
      initialGroupIndex: _resume?.groupIndex,
      initialEpisodeIndex: _resume?.episodeIndex,
      initialPositionMs: _resume?.positionMs,
      onPlaybackResumeChanged: (resume) {
        if (_selected == selection.identity) _resume = resume;
      },
      sources: DetailSources(
        focusNode: _switchFocus,
        status: status,
        tone: state.loading ? SbDotTone.warn : SbDotTone.ok,
        pulse: state.loading,
        open: _openSources,
        adopt: _adopt,
        crossSite: CrossSiteQuery(
          siteKey: widget.video.siteKey,
          videoId: widget.video.id,
          title: widget.video.title,
          year: widget.video.year,
          mediaType: widget.video.mediaType,
          category: widget.video.category,
          doubanId: widget.video.doubanId,
          known: state.candidates,
        ),
      ),
    );
  }
}
