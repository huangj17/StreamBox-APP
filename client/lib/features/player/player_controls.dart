part of 'player_screen.dart';

/// 播放器版式（设计像素）。电视 / 电脑按设计稿：安全区左右 96、底部 dock
/// 距底 60、宽 1600；手机（[DesignMetrics.compact]）收紧边距，dock 撑满。
@immutable
class _PlayerMetrics {
  const _PlayerMetrics({
    required this.compact,
    required this.padLeft,
    required this.padRight,
    required this.top,
    required this.bottom,
    required this.dockWidth,
  });

  final bool compact;
  final double padLeft;
  final double padRight;
  final double top;
  final double bottom;
  final double dockWidth;

  /// 时间轴 64 + 间距 22 + 控件行 64
  static const dockHeight = 150.0;

  /// 「跳过片头 / 下一集」卡片在 dock 上方 40（设计稿 bottom 250）
  double get cueBottom => bottom + dockHeight + 40;
  double get cueRight => compact ? padRight : padRight + 24;

  static _PlayerMetrics of(BuildContext context) {
    final mq = MediaQuery.of(context);
    final compact = context.design.compact;
    final pad = compact ? 40.0 : SbSize.safeX;
    final padLeft = pad + mq.padding.left;
    final padRight = pad + mq.padding.right;
    final avail = math.max(0.0, mq.size.width - padLeft - padRight);
    return _PlayerMetrics(
      compact: compact,
      padLeft: padLeft,
      padRight: padRight,
      top: (compact ? 32.0 : 60.0) + mq.padding.top,
      bottom: (compact ? 32.0 : 60.0) + mq.padding.bottom,
      dockWidth: compact ? avail : math.min(1600.0, avail),
    );
  }
}

extension _PlayerControls on _PlayerScreenState {
  Widget _buildControls(_PlayerMetrics m, bool visible) {
    final multi = _multiEpisode;
    final sub = [
      if (multi || _current.name.isNotEmpty) _current.name,
      _site.name,
    ].where((s) => s.trim().isNotEmpty).join('  ·  ');
    return Stack(
      children: [
        // 左上：返回按钮（只给鼠标和触屏，遥控器直接按返回键）+ 片名
        Positioned(
          left: m.padLeft,
          top: m.top,
          right: m.padRight + (m.compact ? 120 : 190),
          child: _PlFade(
            visible: visible,
            child: LayoutBuilder(
              builder: (context, box) => Row(
                children: [
                  SbRoundButton(
                    icon: Icons.chevron_left_rounded,
                    size: 56,
                    over: GlassOver.video,
                    focusNode: _backFocusNode,
                    tooltip: '退出播放',
                    ensureVisible: false,
                    onPressed: _exitPlayer,
                  ),
                  const SizedBox(width: 20),
                  Flexible(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 1100),
                      child: Text(
                        widget.videoTitle,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SbText.h3.copyWith(
                          fontSize: m.compact ? 30 : 34,
                          shadows: const [
                            Shadow(color: Color(0x80000000), blurRadius: 20),
                          ],
                        ),
                      ),
                    ),
                  ),
                  if (sub.isNotEmpty) ...[
                    const SizedBox(width: 20),
                    // 副标题最多占四成宽度，窄屏上片名和副标题都省略而不溢出
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: math.min(520.0, box.maxWidth * 0.4),
                      ),
                      child: Text(
                        sub,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: SbText.sub.copyWith(color: SbColors.text2),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
        // 右上：时钟
        Positioned(
          right: m.padRight,
          top: m.top + 10,
          child: _PlFade(visible: visible, child: const _PlayerClock()),
        ),
        // 底部 dock：时间轴 + 控件行
        Positioned(
          left: 0,
          right: 0,
          bottom: m.bottom,
          child: Center(
            child: SizedBox(
              width: m.dockWidth,
              child: _PlFade(
                visible: visible,
                child: GestureDetector(
                  // 点 dock 空白处不切换控件显隐
                  behavior: HitTestBehavior.opaque,
                  onTap: _scheduleHide,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      ValueListenableBuilder<PlaybackProgressState>(
                        valueListenable: _progressState,
                        builder: (_, progress, _) => _PlayerTimeline(
                          compact: m.compact,
                          focusNode: _progressFocusNode,
                          progress: progress,
                          preview: _seekPreview,
                          onFocused: _scheduleHide,
                          onTapSeek: (fraction) {
                            _cancelSeek();
                            final target = Duration(
                              milliseconds:
                                  (fraction * progress.duration.inMilliseconds)
                                      .round(),
                            );
                            _update(() => _seekPreview = target);
                            _commitSeek();
                          },
                          onDrag: (fraction) {
                            _hideTimer?.cancel();
                            _commitTimer?.cancel();
                            _update(() {
                              _seeking = true;
                              _seekKey = null;
                              _seekPreview = Duration(
                                milliseconds:
                                    (fraction *
                                            progress.duration.inMilliseconds)
                                        .round(),
                              );
                            });
                          },
                          onDragEnd: _commitSeek,
                        ),
                      ),
                      const SizedBox(height: 22),
                      _buildActionRow(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _action(String id) {
    final node = _actionNode(id);
    void focused(bool f) {
      if (!f) return;
      _lastAction = id;
      _scheduleHide();
    }

    Widget round(IconData icon, String tip, VoidCallback onTap) =>
        SbRoundButton(
          key: ValueKey('player-$id'),
          icon: icon,
          size: 64,
          over: GlassOver.video,
          focusNode: node,
          tooltip: tip,
          onFocusChange: focused,
          onPressed: () {
            onTap();
            _scheduleHide();
          },
        );

    Widget button(IconData icon, String label, VoidCallback onTap) => SbButton(
      key: ValueKey('player-$id'),
      icon: icon,
      label: label,
      height: 64,
      over: GlassOver.video,
      focusNode: node,
      onFocusChange: focused,
      onPressed: () {
        onTap();
        _scheduleHide();
      },
    );

    void buttonSeek(bool forward) {
      _previewSeek(forward, LogicalKeyboardKey.select);
      _seekKey = null;
      _scheduleCommit();
    }

    return switch (id) {
      'playPause' => round(
        _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        _playing ? '暂停' : '播放',
        _togglePlay,
      ),
      'rewind' => round(
        Icons.replay_10_rounded,
        '后退 10 秒',
        () => buttonSeek(false),
      ),
      'forward' => round(
        Icons.forward_10_rounded,
        '前进 10 秒',
        () => buttonSeek(true),
      ),
      'previous' => round(
        Icons.skip_previous_rounded,
        '上一集',
        () => _stepEpisode(-1),
      ),
      'next' => round(Icons.skip_next_rounded, '下一集', () => _stepEpisode(1)),
      'episodes' => button(
        Icons.format_list_bulleted_rounded,
        '选集',
        _openEpisodes,
      ),
      'speed' => button(
        Icons.speed_rounded,
        _PlayerScreenState._speedLabel(_playbackSpeed),
        _openSpeed,
      ),
      'sources' => button(Icons.alt_route_rounded, _sourceName, _openSources),
      'quality' => button(
        Icons.hd_outlined,
        _PlayerScreenState._qualityLabel(_currentQuality),
        _openQuality,
      ),
      'subtitles' => button(
        Icons.closed_caption_outlined,
        _subtitle == null || _subtitle!.isAuto ? '字幕' : _subtitle!.label,
        _openSubtitles,
      ),
      'danmaku' => button(
        danmakuIcon(_danmaku.settings.enabled),
        '弹幕',
        _openDanmaku,
      ),
      'settings' => button(Icons.tune_rounded, '设置', _openSettings),
      _ => round(
        _isFullscreen
            ? Icons.fullscreen_exit_rounded
            : Icons.fullscreen_rounded,
        _isFullscreen ? '退出全屏' : '全屏',
        _toggleFullscreen,
      ),
    };
  }

  /// 控件行：左边播放 / 快退快进 / 上下集，右边选集、倍速、线路、画质、设置。
  /// 放不下时（手机、窄窗口）可以横向滚动。
  Widget _buildActionRow() {
    const right = {
      'episodes',
      'speed',
      'sources',
      'quality',
      'subtitles',
      'danmaku',
      'settings',
    };
    final ids = _actionIds;
    final children = <Widget>[];
    var rightStarted = false;
    for (var i = 0; i < ids.length; i++) {
      final id = ids[i];
      if (!rightStarted && right.contains(id)) {
        rightStarted = true;
        children.add(const Spacer());
        children.add(const SizedBox(width: 24));
      } else if (i > 0) {
        children.add(
          SizedBox(width: id == 'previous' || id == 'fullscreen' ? 26 : 14),
        );
      }
      children.add(_action(id));
    }
    return SizedBox(
      height: 64,
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          clipBehavior: Clip.none,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: IntrinsicWidth(child: Row(children: children)),
          ),
        ),
      ),
    );
  }

  List<Widget> _buildCues(_PlayerMetrics m) => [
    Positioned(
      right: m.cueRight,
      bottom: m.cueBottom,
      child: _CueSlot(
        visible: _skipOn,
        dx: 40,
        child: SbButton(
          label: '跳过片头',
          icon: Icons.fast_forward_rounded,
          over: GlassOver.video,
          focusNode: _skipFocusNode,
          ensureVisible: false,
          onPressed: _skipIntro,
        ),
      ),
    ),
    if (_nextEpisode case final next?)
      Positioned(
        right: m.cueRight,
        bottom: m.cueBottom,
        child: _CueSlot(
          visible: _nextOn,
          dx: 60,
          child: _NextCard(
            focusNode: _nextFocusNode,
            nextName: next.name,
            title: widget.videoTitle,
            cover: widget.cover,
            progress: _progressState,
            compact: m.compact,
            onPressed: _playNext,
          ),
        ),
      ),
  ];
}

/// 时间轴（`.tl`）：64 高玻璃胶囊，左边当前时间，右边剩余时间，中间白色
/// 进度轨道（8px，聚焦 12px）。聚焦时出现圆点；预览快进时上方冒出时间气泡。
/// 鼠标 / 触屏：点哪跳哪，拖动预览、松手跳转。
class _PlayerTimeline extends StatefulWidget {
  const _PlayerTimeline({
    required this.focusNode,
    required this.progress,
    required this.preview,
    required this.onFocused,
    required this.onTapSeek,
    required this.onDrag,
    required this.onDragEnd,
    this.compact = false,
  });

  final FocusNode focusNode;
  final PlaybackProgressState progress;
  final Duration? preview;
  final VoidCallback onFocused;
  final ValueChanged<double> onTapSeek;
  final ValueChanged<double> onDrag;
  final VoidCallback onDragEnd;

  /// 手机上收紧两侧时间的宽度，给进度条留出可拖动的长度
  final bool compact;

  double get padX => compact ? 22 : 34;
  double get timeWidth => compact ? 108 : 124;
  double get gap => compact ? 14 : 26;
  double get railInset => padX + timeWidth + gap;

  @override
  State<_PlayerTimeline> createState() => _PlayerTimelineState();
}

class _PlayerTimelineState extends State<_PlayerTimeline>
    with SingleTickerProviderStateMixin
    implements SbFocusTarget {
  bool _focused = false;

  /// 预览刚开始：气泡直接出现在圆点上方，不从上一次的位置滑过来
  bool _bubbleJump = true;
  late final AnimationController _nudge = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 260),
  );
  Offset _nudgeTo = Offset.zero;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocus);
    SbFocusRegistry.attach(widget.focusNode, this);
  }

  @override
  void didUpdateWidget(covariant _PlayerTimeline old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      old.focusNode.removeListener(_onFocus);
      SbFocusRegistry.detach(old.focusNode, this);
      widget.focusNode.addListener(_onFocus);
      SbFocusRegistry.attach(widget.focusNode, this);
    }
    _bubbleJump = old.preview == null && widget.preview != null;
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocus);
    SbFocusRegistry.detach(widget.focusNode, this);
    _nudge.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (_focused == widget.focusNode.hasFocus) return;
    setState(() => _focused = widget.focusNode.hasFocus);
    if (_focused) widget.onFocused();
  }

  @override
  void nudge(TraversalDirection direction) {
    if (!mounted || context.sbReduceMotion) return;
    _nudgeTo = switch (direction) {
      TraversalDirection.left => const Offset(-14, 0),
      TraversalDirection.right => const Offset(14, 0),
      TraversalDirection.up => const Offset(0, -10),
      TraversalDirection.down => const Offset(0, 10),
    };
    _nudge.forward(from: 0);
  }

  @override
  bool menu() => false;

  @override
  bool play() => false;

  double _fraction(double dx, double width) {
    final rail = width - widget.railInset * 2;
    if (rail <= 0) return 0;
    return ((dx - widget.railInset) / rail).clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.progress;
    final known = p.hasKnownDuration;
    double ratio(Duration d) => known
        ? (d.inMilliseconds / p.duration.inMilliseconds).clamp(0.0, 1.0)
        : 0.0;
    final preview = widget.preview;
    final played = ratio(p.position);
    final shown = ratio(preview ?? p.position);
    final buffered = p.bufferedRatio.clamp(played, 1.0);
    final timeStyle = SbText.label.copyWith(
      color: _focused ? SbColors.text : SbColors.text2,
      fontSize: widget.compact ? 20 : null,
    );
    final format = _PlayerScreenState._fmt;
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        final railWidth = math.max(0.0, width - widget.railInset * 2);
        final knobX = widget.railInset + railWidth * shown;
        final delta = preview == null ? Duration.zero : preview - p.position;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            AnimatedBuilder(
              animation: _nudge,
              builder: (context, child) {
                final v = _nudge.value;
                final k = v < .3 ? v / .3 : 1 - (v - .3) / .7;
                return Transform.translate(
                  offset: _nudgeTo * Curves.easeOut.transform(k.clamp(0, 1)),
                  child: child,
                );
              },
              child: Focus(
                focusNode: widget.focusNode,
                child: Semantics(
                  slider: true,
                  label: '播放进度',
                  value: format(preview ?? p.position),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: known
                        ? (d) => widget.onTapSeek(
                            _fraction(d.localPosition.dx, width),
                          )
                        : null,
                    onHorizontalDragStart: known
                        ? (d) => widget.onDrag(
                            _fraction(d.localPosition.dx, width),
                          )
                        : null,
                    onHorizontalDragUpdate: known
                        ? (d) => widget.onDrag(
                            _fraction(d.localPosition.dx, width),
                          )
                        : null,
                    onHorizontalDragEnd: known
                        ? (_) => widget.onDragEnd()
                        : null,
                    child: SbFocusScale(
                      focused: _focused,
                      scale: 1.015,
                      child: Glass(
                        key: const ValueKey('player-timeline'),
                        height: 64,
                        radius: 32,
                        over: GlassOver.video,
                        padding: EdgeInsets.symmetric(horizontal: widget.padX),
                        child: Center(
                          child: Row(
                            children: [
                              SizedBox(
                                width: widget.timeWidth,
                                child: Text(
                                  format(p.position),
                                  maxLines: 1,
                                  style: timeStyle,
                                ),
                              ),
                              SizedBox(width: widget.gap),
                              Expanded(
                                child: _Rail(
                                  played: played,
                                  buffered: buffered,
                                  shown: shown,
                                  focused: _focused,
                                  previewing: preview != null,
                                ),
                              ),
                              SizedBox(width: widget.gap),
                              SizedBox(
                                width: widget.timeWidth,
                                child: Text(
                                  known
                                      ? '-${format(p.duration - p.position)}'
                                      : '时长未知',
                                  maxLines: 1,
                                  textAlign: TextAlign.right,
                                  style: timeStyle,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            // 预览气泡：时间 + 前进 / 后退多少
            AnimatedPositioned(
              duration: _bubbleJump
                  ? Duration.zero
                  : context.sbDur(const Duration(milliseconds: 300)),
              curve: SbMotion.expoOut,
              left: knobX - _Bubble.width / 2,
              bottom: 64 + 18,
              child: IgnorePointer(
                child: _Bubble(
                  visible: preview != null,
                  time: format(preview ?? p.position),
                  delta: delta.isNegative
                      ? '后退 ${format(-delta)}'
                      : '前进 ${format(delta)}',
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

/// 进度轨道：底 .18 白、已缓冲 .26 白、已播放纯白（带光晕）、预览段 .5 白、圆点
class _Rail extends StatelessWidget {
  const _Rail({
    required this.played,
    required this.buffered,
    required this.shown,
    required this.focused,
    required this.previewing,
  });

  final double played;
  final double buffered;
  final double shown;
  final bool focused;
  final bool previewing;

  @override
  Widget build(BuildContext context) {
    final dur = context.sbDur(SbMotion.focus);
    final h = focused ? 12.0 : 8.0;
    return LayoutBuilder(
      builder: (context, c) {
        final w = c.maxWidth;
        final lo = math.min(played, shown);
        final hi = math.max(played, shown);
        return SizedBox(
          height: 30,
          child: Stack(
            clipBehavior: Clip.none,
            alignment: Alignment.centerLeft,
            children: [
              AnimatedContainer(
                duration: dur,
                curve: SbMotion.spring,
                height: h,
                decoration: BoxDecoration(
                  color: const Color(0x2EFFFFFF),
                  borderRadius: BorderRadius.circular(h / 2),
                ),
              ),
              AnimatedContainer(
                duration: dur,
                curve: SbMotion.spring,
                height: h,
                width: w * buffered,
                decoration: BoxDecoration(
                  color: const Color(0x42FFFFFF),
                  borderRadius: BorderRadius.circular(h / 2),
                ),
              ),
              AnimatedContainer(
                duration: dur,
                curve: SbMotion.spring,
                height: h,
                width: w * played,
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(h / 2),
                  boxShadow: const [
                    BoxShadow(color: Color(0x66FFFFFF), blurRadius: 16),
                  ],
                ),
              ),
              if (previewing)
                Positioned(
                  left: w * lo,
                  width: w * (hi - lo),
                  child: AnimatedContainer(
                    duration: dur,
                    curve: SbMotion.spring,
                    height: h,
                    decoration: BoxDecoration(
                      color: const Color(0x80FFFFFF),
                      borderRadius: BorderRadius.circular(h / 2),
                    ),
                  ),
                ),
              Positioned(
                left: w * shown - 11,
                child: AnimatedScale(
                  scale: previewing
                      ? 1.3
                      : focused
                      ? 1
                      : 0,
                  duration: dur,
                  curve: SbMotion.spring,
                  child: Container(
                    width: 22,
                    height: 22,
                    decoration: const BoxDecoration(
                      color: Colors.white,
                      shape: BoxShape.circle,
                      boxShadow: [
                        BoxShadow(
                          color: Color(0x66000000),
                          offset: Offset(0, 2),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// 预览气泡（`.bubble`）。片源没有缩略图，只显示目标时间和前进 / 后退多少。
class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.visible,
    required this.time,
    required this.delta,
  });

  static const width = 240.0;

  final bool visible;
  final String time;
  final String delta;

  @override
  Widget build(BuildContext context) {
    final dur = context.sbDur(const Duration(milliseconds: 320));
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: dur,
      child: AnimatedSlide(
        offset: visible ? Offset.zero : const Offset(0, .15),
        duration: dur,
        curve: SbMotion.expoOut,
        child: AnimatedScale(
          scale: visible ? 1 : .8,
          alignment: Alignment.bottomCenter,
          duration: dur,
          curve: visible ? SbMotion.backOut : Curves.easeIn,
          child: Glass(
            width: width,
            radius: 28,
            over: GlassOver.video,
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 14),
            child: Center(
              heightFactor: 1,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    time,
                    maxLines: 1,
                    style: SbText.h3.copyWith(fontSize: 34),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    delta,
                    maxLines: 1,
                    style: SbText.sub.copyWith(
                      color: SbColors.text2,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
