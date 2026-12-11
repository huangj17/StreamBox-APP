import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/magnet/magnet_index_api.dart' show MagnetIndexException;
import '../../data/magnet/magnet_models.dart';
import '../../data/magnet/magnet_progress_store.dart';
import '../../data/magnet/magnet_query.dart';
import '../../data/magnet/magnet_settings.dart';
import '../../ui/controls.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../detail/widgets/detail_widgets.dart'
    show DetailEpisodeCard, kEpisodeRange;
import '../player/player_open_ring.dart' show playerClock;
import '../shared/title_page.dart';
import 'magnet_format.dart';
import 'providers/magnet_title_provider.dart';

/// 要播的一集（电影 [season] / [episode] 为 null）
@immutable
class MagnetPlayRequest {
  const MagnetPlayRequest({
    required this.media,
    required this.displayTitle,
    this.season,
    this.episode,
    this.episodes = const [],
    this.preferred,
  });

  final MagnetMedia media;

  /// 详情页上的片名（播放器标题用）
  final String displayTitle;
  final int? season;
  final int? episode;

  /// 这一季有资源的集（播放器里的上一集 / 下一集）
  final List<MagnetEpisode> episodes;

  /// 在「选择资源」里挑好的资源，先试它
  final MagnetSource? preferred;

  /// 同一集，先试 [source]
  MagnetPlayRequest withSource(MagnetSource source) => MagnetPlayRequest(
    media: media,
    displayTitle: displayTitle,
    season: season,
    episode: episode,
    episodes: episodes,
    preferred: source,
  );
}

/// 详情页磁力分区的界面状态：选中的季 / 分段、卡片和分段的焦点。由详情页持有
/// （聚合详情页换站点时不丢），变化时通知详情页重建。
class MagnetRowsController extends ChangeNotifier {
  /// 第一次 build 时定下的查询：聚合详情页换了站点（片名写法、年份可能略有
  /// 不同）也还是同一部片子，不重新查
  MagnetLookupQuery? query;

  /// 选中的季和分段；null = 还没选（用片名里的季号或第一季）
  (int season, int range)? _choice;

  final _cards = <String, FocusNode>{};
  final _choices = <(int, int), FocusNode>{};
  final retryNode = FocusNode(debugLabel: 'magnet-retry');

  FocusNode card(String key) =>
      _cards.putIfAbsent(key, () => FocusNode(debugLabel: 'magnet-ep-$key'));

  FocusNode choice((int, int) c) => _choices.putIfAbsent(
    c,
    () => FocusNode(debugLabel: 'magnet-season-${c.$1}-${c.$2}'),
  );

  void _select((int, int) c) {
    if (_choice == c) return;
    _choice = c;
    notifyListeners();
  }

  @override
  void dispose() {
    for (final n in [..._cards.values, ..._choices.values, retryNode]) {
      n.dispose();
    }
    super.dispose();
  }
}

/// 季 + 分段（每段 30 集）
typedef _Choice = ({int season, int range, int start, int count, String label});

List<_Choice> _choicesOf(List<MagnetSeason> seasons) {
  final multi = seasons.length > 1;
  return [
    for (final s in seasons)
      for (var r = 0; r * kEpisodeRange < s.episodes.length; r++)
        () {
          final start = r * kEpisodeRange;
          final count = math.min(kEpisodeRange, s.episodes.length - start);
          final first = s.episodes[start].episode;
          final last = s.episodes[start + count - 1].episode;
          final span = first == last ? '$first' : '$first–$last';
          final ranged = s.episodes.length > kEpisodeRange;
          return (
            season: s.season,
            range: r,
            start: start,
            count: count,
            label: !multi
                ? span
                : ranged
                ? '${s.name} $span'
                : s.name,
          );
        }(),
  ];
}

/// 详情页里「选集」和「相似内容」之间的磁力分区。由详情页在 build 里按顺序
/// 调用（上下键的顺序跟着登记顺序走）；磁力没启用时返回空列表，不发请求。
///
/// [onPlay] 为 null 时，选集卡片打开「选择资源」。
List<Widget> buildMagnetRows<R extends Object>({
  required BuildContext context,
  required WidgetRef ref,
  required TitleRows<R> rows,
  required R choiceRow,
  required R episodesRow,
  required MagnetRowsController controller,
  required MagnetLookupQuery Function() query,
  required String displayTitle,
  required double pad,
  ValueChanged<MagnetPlayRequest>? onPlay,
}) {
  if (!ref.watch(magnetEnabledProvider)) return const [];
  final q = controller.query ??= query();
  if (!q.valid) return const [];
  final state = ref.watch(magnetTitleProvider(q));
  final media = state.media;

  Widget title(String? note) =>
      TitleSectionTitle(pad: pad, title: '磁力', note: note);

  Widget button(String label, VoidCallback onPressed) => Padding(
    padding: EdgeInsets.fromLTRB(pad, 22, pad, 0),
    child: Align(
      alignment: Alignment.centerLeft,
      child: SbButton(
        label: label,
        icon: Icons.refresh_rounded,
        focusNode: controller.retryNode,
        over: GlassOver.content,
        onPressed: onPressed,
      ),
    ),
  );

  List<Widget> only(Widget child, {bool retry = false}) => [
    const SizedBox(height: TitlePageBody.gap),
    rows.row(
      episodesRow,
      child,
      entry: retry ? () => controller.retryNode : null,
    ),
  ];

  void retry() => ref.read(magnetTitleProvider(q).notifier).retry();

  final searchingNote = state.paused
      ? '索引暂停了搜索，稍后再来看看'
      : (state.ahead ?? 0) > 0
      ? '索引排队搜索中，前面还有 ${state.ahead} 部'
      : '索引正在全网搜索资源';

  switch (state.phase) {
    case MagnetTitlePhase.loading:
      return only(title('正在查找磁力资源…'));
    case MagnetTitlePhase.failed:
      return only(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            title('磁力索引暂时不可用：${state.error ?? '未知错误'}'),
            button('重试', retry),
          ],
        ),
        retry: true,
      );
    case MagnetTitlePhase.missing:
      final note = '索引里没有找到「${q.title}」';
      if (!state.retryable) return only(title(note));
      return only(
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [title(note), button('重新查找', retry)],
        ),
        retry: true,
      );
    case MagnetTitlePhase.empty:
      return only(title(state.searching ? '$searchingNote…' : '暂时没有磁力资源'));
    case MagnetTitlePhase.ready:
      break;
  }
  if (media == null) return const [];
  final more = state.searching ? ' · $searchingNote' : '';

  // 「选择资源」：能播时选一条就先试它
  void sources(MagnetPlayRequest request) => showMagnetSourcesSheet(
    context,
    request,
    onPick: onPlay == null ? null : (s) => onPlay(request.withSource(s)),
  );

  void open(MagnetPlayRequest request) {
    if (onPlay != null) {
      onPlay(request);
    } else {
      sources(request);
    }
  }

  // 本机看过的进度
  final progress = ref.watch(magnetProgressStoreProvider);
  String? watched(int? season, int? episode) {
    final p = progress.get(media.id, season, episode);
    if (p == null) return null;
    if (p.finished) return '看过';
    if (p.positionMs <= 0) return null;
    return '看到 ${playerClock(Duration(milliseconds: p.positionMs))}';
  }

  // ── 电影：一张「正片」卡 ──
  if (media.movie) {
    final node = controller.card('movie');
    final request = MagnetPlayRequest(media: media, displayTitle: displayTitle);
    return [
      const SizedBox(height: TitlePageBody.gap),
      rows.row(
        episodesRow,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            title('${state.magnets} 个资源$more'),
            const SizedBox(height: 26),
            TitleTrack(
              pad: pad,
              height: DetailEpisodeCard.height,
              gap: DetailEpisodeCard.gap,
              itemExtent: DetailEpisodeCard.width,
              itemCount: 1,
              itemBuilder: (_, _) => DetailEpisodeCard(
                focusNode: node,
                name: '正片',
                note: watched(null, null) ?? '边下边播',
                onPressed: () => open(request),
                onLongPress: () => sources(request),
              ),
            ),
          ],
        ),
        entry: () => node,
      ),
    ];
  }

  // ── 剧集：季 / 分段 + 这一段的分集 ──
  final choices = _choicesOf(state.seasons);
  var at = controller._choice == null
      ? -1
      : choices.indexWhere(
          (c) =>
              c.season == controller._choice!.$1 &&
              c.range == controller._choice!.$2,
        );
  if (at < 0) {
    at = choices.indexWhere((c) => c.season == state.seasonHint);
    if (at < 0) at = choices.indexWhere((c) => c.season >= 1);
    if (at < 0) at = 0;
  }
  final chosen = choices[at];
  final season = state.seasons.firstWhere((s) => s.season == chosen.season);
  final episodes = season.episodes.sublist(
    chosen.start,
    chosen.start + chosen.count,
  );

  Widget card(int i) {
    final e = episodes[i];
    final request = MagnetPlayRequest(
      media: media,
      displayTitle: displayTitle,
      season: season.season,
      episode: e.episode,
      episodes: season.episodes,
    );
    return DetailEpisodeCard(
      focusNode: controller.card('${season.season}-${e.episode}'),
      name: '第 ${e.episode} 集',
      note: [
        magnetEpisodeNote(e),
        ?watched(season.season, e.episode),
      ].join(' · '),
      onPressed: () => open(request),
      onLongPress: () => sources(request),
    );
  }

  final track = TitleTrack(
    key: ValueKey(('magnet-episodes', media.id, chosen.season, chosen.range)),
    pad: pad,
    height: DetailEpisodeCard.height,
    gap: DetailEpisodeCard.gap,
    itemExtent: DetailEpisodeCard.width,
    itemCount: episodes.length,
    itemBuilder: (_, i) => card(i),
  );
  FocusNode first() =>
      controller.card('${season.season}-${episodes.first.episode}');
  final header = title('${state.episodeCount} 集有资源$more');

  if (choices.length <= 1) {
    return [
      const SizedBox(height: TitlePageBody.gap),
      rows.row(
        episodesRow,
        Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [header, const SizedBox(height: 26), track],
        ),
        entry: first,
      ),
    ];
  }
  final key = (chosen.season, chosen.range);
  return [
    const SizedBox(height: TitlePageBody.gap),
    rows.row(
      choiceRow,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          header,
          const SizedBox(height: 18),
          Padding(
            padding: EdgeInsets.symmetric(horizontal: pad),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SbSegmented<int>(
                options: List.generate(choices.length, (i) => i),
                selected: at,
                height: 58,
                fontSize: 22,
                over: GlassOver.content,
                scrollable: true,
                debugLabelPrefix: 'magnet-season-',
                labelOf: (i) => choices[i].label,
                onSelected: (i) {
                  rows.forget(episodesRow);
                  controller._select((choices[i].season, choices[i].range));
                },
                focusNodeOf: (i) =>
                    controller.choice((choices[i].season, choices[i].range)),
              ),
            ),
          ),
        ],
      ),
      entry: () => controller.choice(key),
      remember: false,
    ),
    const SizedBox(height: 30),
    rows.row(episodesRow, track, entry: first),
  ];
}

/// 「选择资源」：这一集的资源，按可播性排好序。选一个先试它（没有 [onPick]
/// 时只是看看）。
Future<void> showMagnetSourcesSheet(
  BuildContext context,
  MagnetPlayRequest request, {
  ValueChanged<MagnetSource>? onPick,
}) {
  final name = request.episode == null ? '正片' : '第 ${request.episode} 集';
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
        _SourceList(request: request, onPick: onPick),
      ],
    ),
  );
}

class _SourceList extends ConsumerWidget {
  const _SourceList({required this.request, this.onPick});

  final MagnetPlayRequest request;
  final ValueChanged<MagnetSource>? onPick;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sources = ref.watch(
      magnetPlaySourcesProvider((
        mediaId: request.media.id,
        season: request.season,
        episode: request.episode,
      )),
    );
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
