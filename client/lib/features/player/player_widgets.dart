part of 'player_screen.dart';

/// 上下渐变压暗（`.pl-shade`），控件在暗处也读得清
class _PlayerShade extends StatelessWidget {
  const _PlayerShade();

  @override
  Widget build(BuildContext context) => const Stack(
    fit: StackFit.expand,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [Color(0xA8000000), Color(0x00000000)],
            stops: [0, .4],
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x73000000), Color(0x00000000)],
            stops: [0, .22],
          ),
        ),
      ),
    ],
  );
}

/// 控件的出现 / 收起（`.pl-fade`）：上浮 24 淡入，下沉淡出
class _PlFade extends StatelessWidget {
  const _PlFade({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(end: visible ? 1 : 0),
      duration: context.sbDur(Duration(milliseconds: visible ? 450 : 550)),
      curve: visible ? SbMotion.expoOut : Curves.easeIn,
      builder: (context, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.translate(
          offset: Offset(0, 24 * (1 - t)),
          child: child,
        ),
      ),
      child: child,
    );
  }
}

/// 「跳过片头」「下一集」卡片的位置：从右边滑进来；不显示时不能聚焦、点不到
class _CueSlot extends StatelessWidget {
  const _CueSlot({
    required this.visible,
    required this.dx,
    required this.child,
  });

  final bool visible;
  final double dx;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ExcludeFocus(
      excluding: !visible,
      child: IgnorePointer(
        ignoring: !visible,
        child: TweenAnimationBuilder<double>(
          tween: Tween(end: visible ? 1 : 0),
          duration: context.sbDur(Duration(milliseconds: visible ? 520 : 300)),
          curve: visible ? SbMotion.expoOut : Curves.easeIn,
          builder: (context, t, child) => Opacity(
            opacity: t.clamp(0.0, 1.0),
            child: Transform.translate(
              offset: Offset(dx * (1 - t), 0),
              child: child,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}

/// 片尾下一集卡片（`.pl-next`）：缩略图、「下一集 / 集名 / N 秒后自动播放」、
/// 倒计时圆环。聚焦时整张卡片变成亮白玻璃。
class _NextCard extends StatelessWidget {
  const _NextCard({
    required this.focusNode,
    required this.nextName,
    required this.title,
    required this.cover,
    required this.progress,
    required this.compact,
    required this.onPressed,
  });

  final FocusNode focusNode;
  final String nextName;
  final String title;
  final String cover;
  final ValueListenable<PlaybackProgressState> progress;
  final bool compact;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return TvFocusable(
      focusNode: focusNode,
      onActivate: onPressed,
      ensureVisibleOnFocus: false,
      builder: (context, focused) {
        final sub = focused ? SbColors.ink2 : SbColors.text2;
        return SbFocusScale(
          focused: focused,
          scale: 1.04,
          child: Glass(
            radius: 36,
            dark: true,
            lit: focused,
            over: GlassOver.video,
            padding: const EdgeInsets.fromLTRB(16, 16, 28, 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!compact) ...[
                  ClipRRect(
                    borderRadius: BorderRadius.circular(22),
                    child: SizedBox(
                      width: 208,
                      height: 117,
                      child: ResolvableCover(
                        directUrl: cover.isEmpty ? null : cover,
                        title: title,
                        seed: title,
                        memCacheWidth: 320,
                      ),
                    ),
                  ),
                  const SizedBox(width: 24),
                ],
                ConstrainedBox(
                  constraints: const BoxConstraints(
                    minWidth: 220,
                    maxWidth: 360,
                  ),
                  child: ValueListenableBuilder<PlaybackProgressState>(
                    valueListenable: progress,
                    builder: (context, p, _) {
                      final left = p.duration - p.position;
                      final secs = math.max(
                        0,
                        (left.inMilliseconds / 1000).ceil(),
                      );
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '下一集',
                            style: SbText.sub.copyWith(
                              color: sub,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            nextName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SbText.h3.copyWith(
                              fontSize: 30,
                              color: focused ? SbColors.ink : SbColors.text,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            '$secs 秒后自动播放',
                            style: SbText.sub.copyWith(
                              color: sub,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      );
                    },
                  ),
                ),
                const SizedBox(width: 24),
                ValueListenableBuilder<PlaybackProgressState>(
                  valueListenable: progress,
                  builder: (context, p, _) {
                    final left = (p.duration - p.position).inMilliseconds;
                    final frac = (left / _outroCountdown.inMilliseconds).clamp(
                      0.0,
                      1.0,
                    );
                    return TweenAnimationBuilder<double>(
                      tween: Tween(end: 1 - frac),
                      duration: context.sbDur(
                        const Duration(milliseconds: 250),
                      ),
                      builder: (context, v, _) => CustomPaint(
                        size: const Size(64, 64),
                        painter: _RingPainter(progress: v, ink: focused),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 倒计时圆环 + 中间的播放三角（设计稿 44×44 的 SVG 放大到 64）
class _RingPainter extends CustomPainter {
  _RingPainter({required this.progress, required this.ink});

  final double progress;
  final bool ink;

  @override
  void paint(Canvas canvas, Size size) {
    final s = size.width / 44;
    final center = Offset(22 * s, 22 * s);
    final r = 19 * s;
    final fg = ink ? SbColors.ink : Colors.white;
    final bg = ink ? const Color(0x2E0D1016) : const Color(0x38FFFFFF);
    canvas.drawCircle(
      center,
      r,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5 * s
        ..color = bg,
    );
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: r),
      -math.pi / 2,
      2 * math.pi * progress.clamp(0.0, 1.0),
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 3.5 * s
        ..strokeCap = StrokeCap.round
        ..color = fg,
    );
    final tri = Path()
      ..moveTo(18 * s, 15 * s)
      ..lineTo(18 * s, 29 * s)
      ..lineTo(29 * s, 22 * s)
      ..close();
    canvas.drawPath(tri, Paint()..color = fg);
  }

  @override
  bool shouldRepaint(_RingPainter old) =>
      old.progress != progress || old.ink != ink;
}

/// 播放 / 暂停时屏幕中央闪一下的玻璃圆（`.pl-center`）
class _CenterFlash extends StatefulWidget {
  const _CenterFlash({required this.serial, required this.playing});

  final int serial;
  final bool playing;

  @override
  State<_CenterFlash> createState() => _CenterFlashState();
}

class _CenterFlashState extends State<_CenterFlash>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1000),
    value: 1,
  );

  @override
  void didUpdateWidget(covariant _CenterFlash old) {
    super.didUpdateWidget(old);
    if (old.serial != widget.serial) _c.forward(from: 0);
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduce = context.sbReduceMotion;
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _c,
        builder: (context, child) {
          final ms = _c.value * 1000;
          if (ms >= 1000) return const SizedBox.shrink();
          final inT = SbMotion.backOut.transform((ms / 450).clamp(0.0, 1.0));
          final outT = Curves.easeIn.transform(
            ((ms - 550) / 450).clamp(0.0, 1.0),
          );
          final opacity = ms < 450 ? (ms / 450).clamp(0.0, 1.0) : 1 - outT;
          final scale = reduce
              ? 1.0
              : ms < 550
              ? .5 + .5 * inT
              : 1 + .25 * outT;
          return Opacity(
            opacity: opacity.clamp(0.0, 1.0),
            child: Transform.scale(scale: scale, child: child),
          );
        },
        child: Glass(
          width: 150,
          height: 150,
          radius: 75,
          over: GlassOver.video,
          child: Center(
            child: Icon(
              widget.playing ? Icons.play_arrow_rounded : Icons.pause_rounded,
              size: 72,
              color: SbColors.text,
            ),
          ),
        ),
      ),
    );
  }
}

/// 缓冲胶囊（`.pl-buf`）：屏幕中央一颗玻璃胶囊，转圈 + 文案
class _BufferPill extends StatelessWidget {
  const _BufferPill({required this.loading, required this.sourceName});

  final _LoadingUiState loading;
  final String sourceName;

  @override
  Widget build(BuildContext context) {
    final on = loading.isInitialLoading || loading.isRebuffering;
    final main =
        loading.note ??
        (loading.isInitialLoading ? '正在连接 $sourceName' : '正在缓冲');
    final details = <String>[
      if (loading.waitingSeconds >= 2) '已等待 ${loading.waitingSeconds} 秒',
      if (NetworkSpeedMonitor.format(loading.appRxBytesPerSecond).isNotEmpty)
        '下行 ${NetworkSpeedMonitor.format(loading.appRxBytesPerSecond)}',
    ];
    final dur = context.sbDur(const Duration(milliseconds: 380));
    return Center(
      child: AnimatedOpacity(
        opacity: on ? 1 : 0,
        duration: dur,
        child: AnimatedScale(
          scale: on ? 1 : .85,
          duration: dur,
          curve: on ? SbMotion.backOut : Curves.easeIn,
          child: on
              ? Glass(
                  height: 88,
                  radius: 44,
                  over: GlassOver.video,
                  padding: const EdgeInsets.fromLTRB(28, 0, 40, 0),
                  child: Center(
                    widthFactor: 1,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(
                          width: 36,
                          height: 36,
                          child: CircularProgressIndicator(
                            strokeWidth: 4,
                            color: Colors.white,
                            backgroundColor: Color(0x38FFFFFF),
                          ),
                        ),
                        const SizedBox(width: 20),
                        Flexible(
                          child: Text(
                            main,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: SbText.label.copyWith(fontSize: 26),
                          ),
                        ),
                        if (details.isNotEmpty) ...[
                          const SizedBox(width: 18),
                          Text(
                            details.join('  ·  '),
                            maxLines: 1,
                            style: SbText.sub.copyWith(color: SbColors.text2),
                          ),
                        ],
                      ],
                    ),
                  ),
                )
              : const SizedBox(height: 88),
        ),
      ),
    );
  }
}

/// 滚轮调音量时右上角的提示
class _VolumePill extends StatelessWidget {
  const _VolumePill({required this.visible, required this.volume});

  final bool visible;
  final double volume;

  @override
  Widget build(BuildContext context) {
    final pct = (volume * 100).round();
    return AnimatedOpacity(
      opacity: visible ? 1 : 0,
      duration: context.sbDur(const Duration(milliseconds: 220)),
      child: Glass(
        height: 64,
        radius: 32,
        over: GlassOver.video,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Center(
          widthFactor: 1,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                pct == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
                size: 28,
                color: SbColors.text,
              ),
              const SizedBox(width: 14),
              SizedBox(
                width: 140,
                height: 8,
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(4),
                  child: LinearProgressIndicator(
                    value: volume,
                    color: Colors.white,
                    backgroundColor: const Color(0x38FFFFFF),
                  ),
                ),
              ),
              const SizedBox(width: 14),
              SizedBox(
                width: 72,
                child: Text(
                  pct == 0 ? '静音' : '$pct%',
                  style: SbText.label.copyWith(fontSize: 22),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// 右上角时钟（`.pl-clock`）
class _PlayerClock extends StatefulWidget {
  const _PlayerClock();

  @override
  State<_PlayerClock> createState() => _PlayerClockState();
}

class _PlayerClockState extends State<_PlayerClock> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _arm();
  }

  /// 对齐到下一个整分刷新（不是每隔固定秒数，免得最多晚十几秒才跳）
  void _arm() {
    final now = DateTime.now();
    final next = DateTime(
      now.year,
      now.month,
      now.day,
      now.hour,
      now.minute + 1,
    );
    _timer = Timer(next.difference(now), () {
      if (!mounted) return;
      setState(() {});
      _arm();
    });
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    return Text(
      '${two(now.hour)}:${two(now.minute)}',
      style: SbText.label.copyWith(fontSize: 26, color: SbColors.text2),
    );
  }
}

/// 失败 / 播完面板（`.pl-panel`）：居中的深色玻璃，图标、标题、说明、按钮
class _StatePanel extends StatelessWidget {
  const _StatePanel({
    required this.icon,
    required this.bad,
    required this.title,
    required this.text,
    required this.actions,
    required this.compact,
  });

  final IconData icon;
  final bool bad;
  final String title;
  final String text;
  final List<Widget> actions;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final width = math.min(900.0, MediaQuery.sizeOf(context).width - 80);
    return Center(
      child: TweenAnimationBuilder<double>(
        tween: Tween(begin: 0, end: 1),
        duration: context.sbDur(const Duration(milliseconds: 600)),
        curve: SbMotion.expoOut,
        builder: (context, t, child) => Opacity(
          opacity: t.clamp(0.0, 1.0),
          child: Transform.translate(
            offset: Offset(0, 30 * (1 - t)),
            child: Transform.scale(scale: .9 + .1 * t, child: child),
          ),
        ),
        child: Glass(
          width: width,
          radius: 52,
          dark: true,
          over: GlassOver.video,
          padding: EdgeInsets.fromLTRB(
            compact ? 32 : 56,
            52,
            compact ? 32 : 56,
            48,
          ),
          child: Center(
            heightFactor: 1,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  width: 84,
                  height: 84,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: bad
                        ? const Color(0x2EFF453A)
                        : const Color(0x3330D158),
                  ),
                  child: Icon(
                    icon,
                    size: 42,
                    color: bad ? SbColors.bad : SbColors.ok,
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: SbText.h1,
                ),
                const SizedBox(height: 16),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: Text(
                    text,
                    textAlign: TextAlign.center,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: SbText.body.copyWith(fontSize: 25, height: 1.55),
                  ),
                ),
                const SizedBox(height: 40),
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 18,
                  runSpacing: 18,
                  children: actions,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

extension _PlayerStatePanels on _PlayerScreenState {
  Widget _buildError(_PlayerMetrics m) {
    final alt = _alternativeGroup;
    final pick = _otherPick;
    final reason = playbackErrorReason(_error ?? '');
    final hint = alt != null
        ? '换一条线路继续看，进度会保留。'
        : switch (_other) {
            _OtherSite.searching => '正在其他片源里找这一集，找到后可以接着看。',
            _OtherSite.found => '换到其他片源继续看，进度会保留。',
            _OtherSite.none => '其他片源里也没找到这一集，可以重试或返回换一部。',
            _OtherSite.idle => '可以重试，或者返回换个片源。',
          };
    final Widget? switchButton = alt != null
        ? SbButton(
            label: '换到 ${_groupName(alt)}',
            icon: Icons.alt_route_rounded,
            primary: true,
            over: GlassOver.glass,
            focusNode: _errorNode('sources'),
            onPressed: () {
              if (_switchSourceGroup(alt)) _focusSoon(_progressFocusNode);
            },
          )
        : _other == _OtherSite.found && pick != null
        ? SbButton(
            label: '换到 ${pick.source.site.name}',
            sub: pick.source.responseMs > 0
                ? '${pick.source.responseMs} ms'
                : null,
            icon: Icons.alt_route_rounded,
            primary: true,
            over: GlassOver.glass,
            focusNode: _errorNode('sources'),
            onPressed: _pressOtherSite,
          )
        : _other == _OtherSite.searching
        ? SbButton(
            label: '正在找其他片源',
            icon: Icons.manage_search_rounded,
            primary: true,
            over: GlassOver.glass,
            focusNode: _errorNode('sources'),
            onPressed: _pressOtherSite,
          )
        : null;
    return _StatePanel(
      icon: Icons.error_outline_rounded,
      bad: true,
      title: '这条线路暂时放不了',
      text: '$_sourceName：$reason。$hint',
      compact: m.compact,
      actions: [
        ?switchButton,
        SbButton(
          label: '重试',
          icon: Icons.refresh_rounded,
          primary: switchButton == null,
          over: GlassOver.glass,
          focusNode: _errorNode('retry'),
          onPressed: _retry,
        ),
        SbButton(
          label: '返回',
          icon: Icons.chevron_left_rounded,
          over: GlassOver.glass,
          focusNode: _errorNode('back'),
          onPressed: _exitPlayer,
        ),
      ],
    );
  }

  Widget _buildEnded(_PlayerMetrics m) {
    final multi = _multiEpisode;
    final next = _hasNext ? _groups[_groupIndex][_episodeIndex + 1] : null;
    return _StatePanel(
      icon: Icons.check_rounded,
      bad: false,
      title: multi ? '${_current.name}看完了' : '已看完',
      text: '${widget.videoTitle}${next != null ? '  下一集已准备好' : ''}',
      compact: m.compact,
      actions: [
        if (next != null)
          SbButton(
            label: '播放${next.name}',
            icon: Icons.play_arrow_rounded,
            primary: true,
            over: GlassOver.glass,
            focusNode: _endNode('next'),
            onPressed: _playNext,
          ),
        SbButton(
          label: '重新播放',
          icon: Icons.refresh_rounded,
          primary: next == null,
          over: GlassOver.glass,
          focusNode: _endNode('replay'),
          onPressed: _replay,
        ),
        SbButton(
          label: '返回',
          icon: Icons.chevron_left_rounded,
          over: GlassOver.glass,
          focusNode: _endNode('back'),
          onPressed: _exitPlayer,
        ),
      ],
    );
  }
}
