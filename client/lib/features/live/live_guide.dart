import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/live/xmltv.dart';
import '../../data/models/live_channel.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../../widgets/tv_focus.dart';
import 'live_catalog.dart';
import 'providers/live_catalog_provider.dart';
import 'providers/live_epg_provider.dart';
import 'providers/live_provider.dart';

/// 节目单的界面部分：直播页、频道行、播放器共用。

/// 频道行里显示的正在播出的节目
typedef LiveRowProgramme = ({String title, double progress});

/// 某个台正在播出的节目和后面两档。台有几条线路时用第一条有节目的。
/// 没有节目单、或者这个台没有正在播出的节目时返回 null（界面保持原样）。
EpgNowNext? liveGuideFor(
  LiveEpg? epg,
  LiveCatalog catalog,
  int station,
  DateTime now,
) {
  if (epg == null || epg.isEmpty) return null;
  if (station < 0 || station >= catalog.stations.length) return null;
  for (final line in catalog.stations[station].lines) {
    final guide = epg.nowNext(catalog.channels[line], now);
    if (guide != null) return guide;
  }
  return null;
}

/// 本地时间 HH:MM
String liveClockText(DateTime time) {
  final t = time.toLocal();
  return '${t.hour.toString().padLeft(2, '0')}:'
      '${t.minute.toString().padLeft(2, '0')}';
}

/// 大标题下面的一行（`.lv-now .chn`）：正在播出的显示已播出多少，后面的
/// 显示还有多久开始
String liveProgrammeInfo(EpgProgramme p, DateTime now) {
  final start = '${liveClockText(p.start)} 开始';
  if (p.airingAt(now)) {
    return '$start  已播出 ${(p.progressAt(now) * 100).round()}%';
  }
  final wait = p.start.difference(now);
  if (wait.isNegative) return start;
  final minutes = (wait.inSeconds / 60).ceil();
  final h = minutes ~/ 60;
  final m = minutes % 60;
  final left = h == 0
      ? '$m 分钟'
      : m == 0
      ? '$h 小时'
      : '$h 小时 $m 分钟';
  return '$start  还有 $left';
}

typedef _GuideStation = ({LiveCatalog catalog, int station});

final _guideStationProvider = Provider.autoDispose
    .family<_GuideStation?, (String, LiveChannel)>((ref, id) {
      final directory = ref.watch(liveViewingDirectoryProvider);
      if (directory == null || directory.subscription != id.$1) return null;
      final catalog = directory.catalog;
      final line = catalog.matchLine(id.$2);
      return line == null
          ? null
          : (catalog: catalog, station: catalog.stationForLine(line));
    });

bool sameLiveProgramme(EpgProgramme a, EpgProgramme b) =>
    a.start == b.start && a.title == b.title;

/// 确认时按订阅、频道和节目重新定位，不能沿用上次绘制时的档位或时钟。
({LiveChannel channel, EpgProgramme programme})? liveGuideSelection(
  WidgetRef ref,
  String subscription,
  LiveChannel channel,
  EpgProgramme displayed, {
  required bool airing,
}) {
  final target = ref.read(_guideStationProvider((subscription, channel)));
  if (target == null) return null;
  final now = ref.read(liveClockProvider)();
  final guide = liveGuideFor(
    ref.read(liveEpgProvider),
    target.catalog,
    target.station,
    now,
  );
  if (guide == null) return null;
  final candidates = airing ? [guide.now] : guide.next;
  for (final p in candidates) {
    if (sameLiveProgramme(p, displayed) && (airing || p.start.isAfter(now))) {
      return (
        channel: target.catalog.channelForStation(target.station),
        programme: p,
      );
    }
  }
  return null;
}

/// 竖屏的节目单浮层：绑定订阅和频道；要求全屏时，返回当前目录中对应的台。
class LiveCompactGuideSheet extends ConsumerStatefulWidget {
  const LiveCompactGuideSheet({
    super.key,
    required this.subscription,
    required this.channel,
    required this.onReserve,
  });

  final String subscription;
  final LiveChannel channel;
  final void Function(String, EpgProgramme) onReserve;

  @override
  ConsumerState<LiveCompactGuideSheet> createState() => _CompactGuideState();
}

class _CompactGuideState extends ConsumerState<LiveCompactGuideSheet> {
  late final Timer _clock;
  final _back = FocusNode(debugLabel: 'live:guide:back');
  final _rows = List.generate(3, (i) => FocusNode(debugLabel: 'live:guide:$i'));

  @override
  void initState() {
    super.initState();
    _clock = Timer.periodic(
      const Duration(seconds: 30),
      (_) => setState(() {}),
    );
  }

  @override
  void dispose() {
    _clock.cancel();
    _back.dispose();
    for (final node in _rows) {
      node.dispose();
    }
    super.dispose();
  }

  (String, LiveChannel) get _id => (widget.subscription, widget.channel);

  bool _waitingForChannel(LiveState s) =>
      s.selected?.identity == widget.subscription &&
      s.playablePlaylist == null &&
      (s.awaitingNewEndpoint ||
          s.catalogLoading ||
          s.loading.contains(s.selectedUrl));

  EpgNowNext? _guide(_GuideStation? target, LiveEpg? epg) => target == null
      ? null
      : liveGuideFor(
          epg,
          target.catalog,
          target.station,
          ref.read(liveClockProvider)(),
        );

  void _activate(EpgProgramme displayed, {required bool airing}) {
    final latest = liveGuideSelection(
      ref,
      widget.subscription,
      widget.channel,
      displayed,
      airing: airing,
    );
    if (latest == null) {
      setState(() {});
    } else if (airing) {
      Navigator.pop(context, latest.channel);
    } else {
      widget.onReserve(latest.channel.name, latest.programme);
    }
  }

  @override
  Widget build(BuildContext context) {
    final target = ref.watch(_guideStationProvider(_id));
    final waiting = ref.watch(liveProvider.select(_waitingForChannel));
    final guide = _guide(target, ref.watch(liveEpgProvider));
    ref.watch(liveReservationsProvider);
    final slots = guide?.slots ?? const <EpgProgramme>[];
    final name =
        target?.catalog.channelForStation(target.station).name ??
        widget.channel.name;
    final reservations = ref.read(liveReservationsProvider.notifier);
    String action(int i, EpgProgramme p) {
      if (i == 0) return '正在播出 · 全屏观看';
      return reservations.has(name, p.start) ? '已预约 · 取消预约' : '预约节目';
    }

    if (target == null && !waiting) {
      // 订阅已切走或台已移除；不要因目录暂时正在加载而关掉浮层。
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            ref.read(_guideStationProvider(_id)) == null &&
            !_waitingForChannel(ref.read(liveProvider))) {
          Navigator.pop(context);
        }
      });
    } else if (_rows.skip(slots.length).any((node) => node.hasFocus)) {
      final target = slots.isEmpty ? _back : _rows.first;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && ModalRoute.of(context)?.isCurrent == true) {
          target.requestFocus();
        }
      });
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(
          title: '$name · 节目单',
          lead: waiting
              ? '正在更新频道列表'
              : slots.isEmpty
              ? '暂无节目单'
              : null,
        ),
        SbOptionList(
          scroll: true,
          children: [
            for (final (i, p) in slots.indexed)
              SbOptionRow(
                key: ValueKey((p.start, p.title)),
                focusNode: _rows[i],
                autofocus: i == 0,
                title: p.title,
                subtitle:
                    '${liveClockText(p.start)}–${liveClockText(p.stop)} · ${action(i, p)}',
                icon: i == 0
                    ? Icons.play_arrow_rounded
                    : Icons.notifications_rounded,
                showCheck: false,
                onPressed: () => _activate(p, airing: i == 0),
              ),
            SbOptionRow(
              focusNode: _back,
              autofocus: slots.isEmpty,
              icon: Icons.arrow_back_rounded,
              title: '返回频道列表',
              showCheck: false,
              onPressed: () => Navigator.pop(context),
            ),
          ],
        ),
      ],
    );
  }
}

/// 节目单里的一档（`.epg .slot`）：时间、节目名，正在播出的带进度条。
/// 聚焦时白色点亮并显示 OK 的作用；已预约的带一个铃铛。
class LiveEpgSlot extends StatelessWidget {
  const LiveEpgSlot({
    super.key,
    required this.programme,
    required this.airing,
    required this.progress,
    required this.reserved,
    required this.focusNode,
    required this.onPressed,
    this.onPlay,
    this.onFocusChange,
    this.onKeyEvent,
  });

  final EpgProgramme programme;

  /// 正在播出（第一档）
  final bool airing;
  final double progress;
  final bool reserved;
  final FocusNode focusNode;
  final VoidCallback onPressed;
  final VoidCallback? onPlay;
  final ValueChanged<bool>? onFocusChange;
  final KeyEventResult Function(FocusNode, KeyEvent)? onKeyEvent;

  @override
  Widget build(BuildContext context) => TvFocusable(
    focusNode: focusNode,
    onActivate: onPressed,
    onPlay: onPlay,
    onFocusChange: onFocusChange,
    onKeyEvent: onKeyEvent,
    ensureVisibleOnFocus: false,
    builder: (context, focused) {
      final time = liveClockText(programme.start);
      final hint = airing
          ? 'OK 全屏观看'
          : reserved
          ? 'OK 取消预约'
          : 'OK 预约';
      return SbFocusScale(
        focused: focused,
        scale: 1.04,
        child: Glass(
          radius: 24,
          lit: focused,
          padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 62),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        airing ? '正在播出  $time' : time,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SbText.sub.copyWith(
                          fontWeight: FontWeight.w600,
                          color: focused
                              ? const Color(0x990D1016)
                              : airing
                              ? SbColors.text
                              : SbColors.text3,
                        ),
                      ),
                    ),
                    if (focused) ...[
                      const SizedBox(width: 10),
                      Text(
                        hint,
                        maxLines: 1,
                        style: SbText.tiny.copyWith(
                          fontSize: 20,
                          fontWeight: FontWeight.w700,
                          color: SbColors.ink,
                        ),
                      ),
                    ] else if (reserved) ...[
                      const SizedBox(width: 10),
                      const Icon(
                        Icons.notifications_rounded,
                        size: 22,
                        color: SbColors.warn,
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  programme.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.sub.copyWith(
                    fontWeight: FontWeight.w600,
                    color: focused ? SbColors.ink : SbColors.text,
                  ),
                ),
                const SizedBox(height: 6),
                // 后面的节目也留出进度条的位置：几档一样高
                Opacity(
                  opacity: airing ? 1 : 0,
                  child: SbProgressBar(
                    value: progress,
                    color: focused ? SbColors.ink : Colors.white,
                    track: focused
                        ? const Color(0x260D1016)
                        : const Color(0x33FFFFFF),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// 频道行里正在播出的节目（`.ch .pg` + `.pp`）：节目名和一条细进度条
class LiveRowProgrammeLine extends StatelessWidget {
  const LiveRowProgrammeLine({
    super.key,
    required this.programme,
    required this.focused,
  });

  final LiveRowProgramme programme;
  final bool focused;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        programme.title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: SbText.sub.copyWith(
          color: focused ? SbColors.ink2 : SbColors.text2,
        ),
      ),
      const SizedBox(height: 6),
      SbProgressBar(
        value: programme.progress,
        color: focused ? const Color(0xCC0D1016) : const Color(0xCCFFFFFF),
        track: focused ? const Color(0x260D1016) : const Color(0x2EFFFFFF),
      ),
    ],
  );
}
