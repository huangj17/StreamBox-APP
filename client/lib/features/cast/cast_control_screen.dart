import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/cast/cast_media_server.dart' show localAddressFor;
import '../../data/cast/dlna_controller.dart';
import '../../data/cast/dlna_device.dart';
import '../../ui/design_canvas.dart';
import '../../ui/controls.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/tokens.dart';
import '../player/player_open_ring.dart' show playerClock;
import '../player/player_seek_bar.dart';
import 'cast_picker_sheet.dart';
import 'cast_queue.dart';
import 'cast_session.dart';

/// 退出投屏时电视停在哪：播放器从这里接着放
typedef CastResult = ({int index, Duration position});

/// 投屏控制器的工厂（测试里换成假的）
final castControlFactoryProvider = Provider<CastControl Function(DlnaRenderer)>(
  (_) => DlnaController.new,
);

/// 本机和电视同一网段的地址（中转写进给电视的地址；测试里换成固定的）
final castHostProvider = Provider<Future<String?> Function(String rendererIp)>(
  (_) => localAddressFor,
);

/// 从播放器开始投屏：先选设备，选好后调 [onPicked]（播放器在这里暂停），
/// 再打开投屏控制页。返回退出投屏时的集和位置；没选设备时返回 null。
Future<CastResult?> startCasting(
  BuildContext context, {
  required CastQueue queue,
  required int index,
  required Duration position,
  bool autoNext = true,
  VoidCallback? onPicked,
}) async {
  final renderer = await showCastPicker(context);
  if (renderer == null || !context.mounted) return null;
  onPicked?.call();
  return Navigator.of(context, rootNavigator: true).push<CastResult>(
    PageRouteBuilder(
      settings: const RouteSettings(name: 'cast-control'),
      transitionDuration: SbMotion.page,
      reverseTransitionDuration: SbMotion.fast,
      pageBuilder: (_, _, _) => CastControlScreen(
        queue: queue,
        renderer: renderer,
        index: index,
        position: position,
        autoNext: autoNext,
      ),
      transitionsBuilder: (_, animation, _, child) =>
          FadeTransition(opacity: animation, child: child),
    ),
  );
}

/// 投屏控制页：压在播放器上面，控制电视上的播放。返回（退出投屏）时让电视
/// 停下，把电视停下的集和位置交回播放器。
class CastControlScreen extends ConsumerStatefulWidget {
  const CastControlScreen({
    super.key,
    required this.queue,
    required this.renderer,
    required this.index,
    this.position = Duration.zero,
    this.autoNext = true,
  });

  final CastQueue queue;
  final DlnaRenderer renderer;
  final int index;
  final Duration position;
  final bool autoNext;

  @override
  ConsumerState<CastControlScreen> createState() => _CastControlScreenState();
}

class _CastControlScreenState extends ConsumerState<CastControlScreen> {
  late CastSession _session;
  late final PlayerSeekController _seek;
  final _seekNode = FocusNode(debugLabel: 'cast-seek');
  final _playNode = FocusNode(debugLabel: 'cast-play');
  bool _leaving = false;

  @override
  void initState() {
    super.initState();
    _seek = PlayerSeekController(onCommit: (d) => _session.seek(d));
    _session = _start(widget.renderer, widget.index, widget.position);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _playNode.requestFocus();
    });
  }

  CastSession _start(DlnaRenderer renderer, int index, Duration position) {
    final s = CastSession(
      queue: widget.queue,
      control: ref.read(castControlFactoryProvider)(renderer),
      index: index,
      start: position,
      autoNext: widget.autoNext,
      hostFor: ref.read(castHostProvider),
    )..addListener(_changed);
    unawaited(s.load(index, start: position));
    return s;
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _session.removeListener(_changed);
    _session.dispose();
    _seek.dispose();
    _seekNode.dispose();
    _playNode.dispose();
    super.dispose();
  }

  /// 换一台设备：旧电视停下，新电视从同一个位置接着放
  Future<void> _switchDevice() async {
    final renderer = await showCastPicker(context);
    if (renderer == null || !mounted) return;
    final old = _session;
    old.removeListener(_changed);
    final at = await old.end();
    old.dispose();
    if (!mounted) return;
    setState(() => _session = _start(renderer, at.index, at.position));
  }

  Future<void> _exit() async {
    if (_leaving) return;
    setState(() => _leaving = true);
    final result = await _session.end();
    if (mounted) Navigator.of(context).pop<CastResult>(result);
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    // 左右键：在进度条上预览跳转（进度条自己处理），在按钮行上换按钮
    if (SbKeys.isPlayPause(key) || key == LogicalKeyboardKey.space) {
      _session.playPause();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  String get _status {
    final s = _session;
    return switch (s.phase) {
      CastPhase.loading => '正在连接电视…',
      CastPhase.playing => '正在电视上播放',
      CastPhase.paused => '已暂停',
      CastPhase.stopped => '${s.notice ?? '电视已停止播放'}，按播放键重新投屏',
      CastPhase.ended => '已经播完',
      CastPhase.failed => s.error ?? '投屏失败',
    };
  }

  @override
  Widget build(BuildContext context) {
    final s = _session;
    final compact = context.design.compact;
    final side = compact ? 32.0 : SbSize.safeX;
    final playing = s.phase == CastPhase.playing;
    Widget round(
      IconData icon,
      String tip,
      VoidCallback? onTap, {
      double size = 72,
      FocusNode? node,
      String? id,
    }) => SbRoundButton(
      key: id == null ? null : ValueKey('cast-$id'),
      icon: icon,
      size: size,
      tooltip: tip,
      focusNode: node,
      over: GlassOver.content,
      onPressed: onTap,
    );

    return SbSpacePlays(
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _exit();
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF07080B),
          body: Focus(
            skipTraversal: true,
            onKeyEvent: _key,
            child: SafeArea(
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  side,
                  compact ? 32 : 60,
                  side,
                  side / 2,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        SbRoundButton(
                          key: const ValueKey('cast-exit-top'),
                          icon: Icons.chevron_left_rounded,
                          size: 56,
                          tooltip: '退出投屏',
                          over: GlassOver.content,
                          onPressed: _exit,
                        ),
                        const SizedBox(width: 20),
                        Flexible(
                          child: Glass(
                            radius: 28,
                            dark: true,
                            over: GlassOver.content,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 22,
                              vertical: 10,
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  s.control.renderer.isStreamBox
                                      ? Icons.tv_rounded
                                      : Icons.cast_connected_rounded,
                                  size: 26,
                                  color: SbColors.text,
                                ),
                                const SizedBox(width: 12),
                                Flexible(
                                  child: Text(
                                    '投屏到 ${s.control.renderer.name}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: SbText.label,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                    const Spacer(),
                    Icon(
                      Icons.connected_tv_rounded,
                      size: compact ? 120 : 160,
                      color: SbColors.text3,
                    ),
                    const SizedBox(height: 28),
                    Text(
                      widget.queue.title,
                      textAlign: TextAlign.center,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: compact ? SbText.h1 : SbText.pageTitle,
                    ),
                    if (widget.queue.episodeName(s.index).isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        widget.queue.episodeName(s.index),
                        textAlign: TextAlign.center,
                        style: SbText.h3.copyWith(color: SbColors.text2),
                      ),
                    ],
                    const SizedBox(height: 14),
                    Text(
                      _status,
                      key: const ValueKey('cast-status'),
                      textAlign: TextAlign.center,
                      style: SbText.body.copyWith(
                        color: s.phase == CastPhase.failed
                            ? SbColors.bad
                            : SbColors.text2,
                      ),
                    ),
                    const Spacer(),
                    PlayerSeekBar(
                      controller: _seek,
                      focusNode: _seekNode,
                      position: s.position,
                      duration: s.duration,
                      onActivate: s.playPause,
                    ),
                    const SizedBox(height: 6),
                    Row(
                      children: [
                        Text(
                          playerClock(_seek.preview ?? s.position),
                          style: SbText.meta,
                        ),
                        const Spacer(),
                        Text(
                          s.duration > Duration.zero
                              ? playerClock(s.duration)
                              : '--:--',
                          style: SbText.meta.copyWith(color: SbColors.text2),
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 18,
                      runSpacing: 18,
                      children: [
                        round(
                          Icons.skip_previous_rounded,
                          '上一集',
                          s.hasPrevious ? s.previous : null,
                          id: 'previous',
                        ),
                        round(
                          Icons.replay_10_rounded,
                          '后退 10 秒',
                          () => s.seekBy(const Duration(seconds: -10)),
                          id: 'rewind',
                        ),
                        round(
                          playing
                              ? Icons.pause_rounded
                              : Icons.play_arrow_rounded,
                          playing ? '暂停' : '播放',
                          s.phase == CastPhase.loading ? null : s.playPause,
                          size: 92,
                          node: _playNode,
                          id: 'play',
                        ),
                        round(
                          Icons.forward_10_rounded,
                          '前进 10 秒',
                          () => s.seekBy(const Duration(seconds: 10)),
                          id: 'forward',
                        ),
                        round(
                          Icons.skip_next_rounded,
                          '下一集',
                          s.hasNext ? s.next : null,
                          id: 'next',
                        ),
                      ],
                    ),
                    const SizedBox(height: 22),
                    Wrap(
                      alignment: WrapAlignment.center,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 14,
                      runSpacing: 14,
                      children: [
                        if (s.volume != null) ...[
                          round(
                            Icons.volume_down_rounded,
                            '音量减',
                            () => s.changeVolume(-5),
                            size: 64,
                            id: 'volume-down',
                          ),
                          SizedBox(
                            width: 64,
                            child: Text(
                              '${s.volume}',
                              textAlign: TextAlign.center,
                              style: SbText.label,
                            ),
                          ),
                          round(
                            Icons.volume_up_rounded,
                            '音量加',
                            () => s.changeVolume(5),
                            size: 64,
                            id: 'volume-up',
                          ),
                          const SizedBox(width: 18),
                        ],
                        SbButton(
                          key: const ValueKey('cast-device'),
                          icon: Icons.cast_rounded,
                          label: '换设备',
                          height: 64,
                          over: GlassOver.content,
                          onPressed: _leaving ? null : _switchDevice,
                        ),
                        SbButton(
                          key: const ValueKey('cast-exit'),
                          icon: Icons.close_rounded,
                          label: _leaving ? '正在退出…' : '退出投屏',
                          height: 64,
                          over: GlassOver.content,
                          onPressed: _leaving ? null : _exit,
                        ),
                      ],
                    ),
                    const SizedBox(height: 18),
                    Text(
                      '字幕、弹幕和音轨选择不会带到电视上。',
                      textAlign: TextAlign.center,
                      style: SbText.tiny.copyWith(color: SbColors.text3),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
