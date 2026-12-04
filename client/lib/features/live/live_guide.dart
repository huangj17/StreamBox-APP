import 'package:flutter/material.dart';

import '../../data/live/xmltv.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/glass.dart';
import '../../ui/tokens.dart';
import '../../widgets/tv_focus.dart';
import 'live_catalog.dart';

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
