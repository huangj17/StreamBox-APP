part of 'private_player_screen.dart';

/// 私人播放器的控件行和右侧抽屉：播放设置、选集、播放速度、字幕、音轨、音量。
/// 从「播放设置」进入的子菜单叠在上面，返回键回到播放设置；选中某一项后一次
/// 关掉整组抽屉。和公共播放器（`player_panels.dart`）同一套样式。

const _privateSpeeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
const _privatePickCloseDelay = Duration(milliseconds: 160);

String _privateSpeedLabel(double s) =>
    s == s.truncateToDouble() ? '${s.toStringAsFixed(1)}×' : '$s×';

/// 「第 3 集」；没有集数时用文件名 / 集名
String _privateEpisodeName(PrivateItem e) =>
    e.episode == null ? e.title : '第 ${e.episode} 集';

/// 选集里每一集的小字：集名、看过 / 剩几分钟
String? _privateEpisodeNote(PrivateItem e) {
  final parts = [
    if (e.episode != null && e.title.trim().isNotEmpty) e.title.trim(),
    if (e.watched)
      '看过'
    else if (e.position > Duration.zero && e.duration > e.position)
      '剩 ${((e.duration - e.position).inMilliseconds / 60000).ceil()} 分钟',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

extension _PrivatePanels on _PrivatePlayerScreenState {
  int get _episodeIndex => widget.episodes.indexWhere((e) => e.id == _item.id);

  /// 有选集可言：从剧集页打开，而且这一季不止一集
  bool get _hasEpisodes => widget.episodes.length > 1 && _episodeIndex >= 0;

  PrivateItem? _neighbour(int delta) {
    final i = _episodeIndex;
    if (i < 0) return null;
    final j = i + delta;
    return j >= 0 && j < widget.episodes.length ? widget.episodes[j] : null;
  }

  void _stepEpisode(int delta) {
    final next = _neighbour(delta);
    if (next == null) {
      SbToast.show(
        delta > 0 ? '已经是最后一集' : '已经是第一集',
        icon: Icons.info_outline_rounded,
        tone: SbTone.neutral,
      );
      return;
    }
    _switchEpisode(next);
  }

  // ───────────────────────── 抽屉 ─────────────────────────

  Future<void> _openDrawer(WidgetBuilder builder) async {
    final s = _session;
    if (s == null || !s.started || _exiting || _ended || _error != null) {
      return;
    }
    // 抽屉关上后焦点回到打开它的按钮
    final origin = _layers == 0 ? FocusManager.instance.primaryFocus : null;
    _hide?.cancel();
    _redraw(() {
      _layers++;
      _controls = true;
    });
    try {
      await showSbDrawer<void>(
        context,
        builder: (ctx) => ValueListenableBuilder<int>(
          valueListenable: _layerRevision,
          builder: (ctx, _, _) => mounted ? builder(ctx) : const SizedBox(),
        ),
      );
    } finally {
      if (mounted) {
        _redraw(() => _layers--);
        if (_layers == 0) {
          _drawerClosing = false;
          _scheduleHide();
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || _layers > 0 || _exiting) return;
            if (sbNodeAlive(origin) && origin!.canRequestFocus) {
              origin.requestFocus();
            } else if (_controls && sbNodeAlive(_play)) {
              _play.requestFocus();
            } else {
              _root.requestFocus();
            }
          });
        }
      }
    }
  }

  Widget _drawer({
    required String title,
    String? note,
    required List<Widget> rows,
    String? tip,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbDrawerHeader(title: title, note: note),
        SbOptionList(scroll: true, children: rows),
        if (tip != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(8, 18, 8, 0),
            child: Text(tip, style: SbText.sub),
          ),
      ],
    );
  }

  /// 选中一项：先生效（勾移到这一项），0.16 秒后再关上整组抽屉
  void _pickAndClose(BuildContext ctx, [VoidCallback? apply]) {
    if (_drawerClosing) return;
    _drawerClosing = true;
    apply?.call();
    _layerRevision.value++;
    Future<void>.delayed(_privatePickCloseDelay, () {
      if (ctx.mounted) closeSbLayers(ctx);
    });
  }

  void _openSettings() {
    _openDrawer((ctx) {
      final s = _session;
      var first = true;
      Widget row(
        String id,
        IconData icon,
        String title,
        String value,
        VoidCallback onTap,
      ) {
        final auto = first;
        first = false;
        return SbOptionRow(
          key: ValueKey('private-setting-$id'),
          debugLabel: 'privatePlayerSetting:$id',
          autofocus: auto,
          icon: icon,
          title: title,
          showCheck: false,
          trailing: SbValueTrailing(value),
          onPressed: onTap,
        );
      }

      return _drawer(
        title: '播放设置',
        tip: '遥控器上的菜单键随时可以打开这里',
        rows: [
          if (_hasEpisodes)
            row(
              'episodes',
              Icons.format_list_bulleted_rounded,
              '选集',
              _privateEpisodeName(_item),
              _openEpisodes,
            ),
          row(
            'speed',
            Icons.speed_rounded,
            '播放速度',
            _privateSpeedLabel(_speed),
            _openSpeed,
          ),
          if (s != null && s.subtitles.isNotEmpty)
            row(
              'subtitles',
              Icons.closed_caption_outlined,
              '字幕',
              s.subtitle?.label ?? '关闭',
              _openSubtitles,
            ),
          if (s != null && s.audios.isNotEmpty)
            row(
              'audio',
              Icons.multitrack_audio_rounded,
              '音轨',
              s.audio?.label ?? '默认',
              _openAudio,
            ),
          if (_danmaku.available)
            row(
              'danmaku',
              danmakuIcon(_danmaku.settings.enabled),
              '弹幕',
              _danmaku.label,
              _openDanmaku,
            ),
          row(
            'volume',
            Icons.volume_up_rounded,
            '音量',
            _volume == 0 ? '静音' : '${(_volume * 100).round()}%',
            _openVolume,
          ),
        ],
      );
    });
  }

  void _openEpisodes() {
    if (!_hasEpisodes) return;
    _openDrawer((ctx) {
      final eps = widget.episodes;
      final season = _item.season;
      return _drawer(
        title: '选集',
        note: [
          if (season != null) '第 $season 季',
          '共 ${eps.length} 集',
        ].join(' · '),
        rows: [
          for (final e in eps)
            SbOptionRow(
              key: ValueKey('private-episode-${e.id}'),
              debugLabel: 'privatePlayerEpisode:${e.id}',
              icon: e.id == _item.id
                  ? Icons.play_arrow_rounded
                  : e.watched
                  ? Icons.check_circle_outline_rounded
                  : Icons.movie_outlined,
              title: _privateEpisodeName(e),
              subtitle: _privateEpisodeNote(e),
              selected: e.id == _item.id,
              autofocus: e.id == _item.id,
              onPressed: () => _pickAndClose(ctx, () => _switchEpisode(e)),
            ),
        ],
      );
    });
  }

  void _openSpeed() {
    _openDrawer((ctx) {
      final current = _privateSpeeds.contains(_speed) ? _speed : 1.0;
      return _drawer(
        title: '播放速度',
        note: '当前 ${_privateSpeedLabel(_speed)}',
        rows: [
          for (final speed in _privateSpeeds)
            SbOptionRow(
              key: ValueKey('private-speed-$speed'),
              debugLabel: 'privatePlayerSpeed:${_privateSpeedLabel(speed)}',
              title: _privateSpeedLabel(speed),
              subtitle: speed == 1 ? '正常速度' : null,
              selected: speed == _speed,
              autofocus: speed == current,
              onPressed: () => _pickAndClose(ctx, () => _setSpeed(speed)),
            ),
        ],
      );
    });
  }

  void _openSubtitles() {
    _openDrawer((ctx) {
      final s = _session;
      final options = <SubtitleChoice?>[
        const SubtitleChoice.auto(),
        null,
        ...?s?.subtitles,
      ];
      final selected = s?.subtitle;
      final hasCurrent = options.contains(selected);
      return _drawer(
        title: '字幕',
        note: '文件自带的字幕',
        rows: [
          for (final o in options)
            SbOptionRow(
              key: ValueKey('private-subtitle-${o?.id ?? 'off'}'),
              debugLabel: 'privatePlayerSubtitle:${o?.id ?? 'off'}',
              icon: o == null
                  ? Icons.subtitles_off_outlined
                  : Icons.closed_caption_outlined,
              title: o?.label ?? '关闭',
              selected: o == selected,
              autofocus: hasCurrent ? o == selected : o?.isAuto == true,
              onPressed: () => _pickAndClose(ctx, () => _selectSubtitle(o)),
            ),
        ],
      );
    });
  }

  void _openAudio() {
    _openDrawer((ctx) {
      final s = _session;
      final options = s?.audios ?? const <AudioChoice>[];
      final selected = s?.audio;
      final hasCurrent = options.contains(selected);
      return _drawer(
        title: '音轨',
        note: '文件里的 ${options.length} 条音轨',
        rows: [
          for (final (i, a) in options.indexed)
            SbOptionRow(
              key: ValueKey('private-audio-${a.id}'),
              debugLabel: 'privatePlayerAudio:${a.id}',
              icon: Icons.multitrack_audio_rounded,
              title: a.label,
              subtitle: a.detail,
              selected: a == selected,
              autofocus: hasCurrent ? a == selected : i == 0,
              onPressed: () => _pickAndClose(ctx, () => _selectAudio(a)),
            ),
        ],
      );
    });
  }

  void _openDanmaku() =>
      _openDrawer((ctx) => DanmakuPanel(controller: _danmaku));

  void _openVolume() {
    _openDrawer((ctx) {
      final now = (_volume * 100).round();
      final values = {0, 25, 50, 75, 100, now}.toList()..sort();
      return _drawer(
        title: '音量',
        note: '系统音量可用遥控器调节',
        rows: [
          for (final v in values)
            SbOptionRow(
              key: ValueKey('private-volume-$v'),
              debugLabel: 'privatePlayerVolume:$v',
              icon: v == 0 ? Icons.volume_off_rounded : Icons.volume_up_rounded,
              title: v == 0 ? '静音' : '$v%',
              selected: v == now,
              autofocus: v == now,
              onPressed: () => _pickAndClose(ctx, () => _setVolume(v / 100)),
            ),
        ],
      );
    });
  }

  // ───────────────────────── 控件行 ─────────────────────────

  /// 左边播放 / 快退快进 / 上下集 / 时间，右边选集、字幕、设置。放不下时
  /// （手机、窄窗口）可以横向滚动。
  Widget _actionRow(_Session s) {
    Widget round(
      IconData icon,
      String tip,
      VoidCallback onTap, {
      FocusNode? node,
      Key? key,
    }) => SbRoundButton(
      key: key,
      focusNode: node,
      icon: icon,
      tooltip: tip,
      over: GlassOver.glass,
      onPressed: () {
        _scheduleHide();
        onTap();
      },
    );

    Widget button(String id, IconData icon, String label, VoidCallback onTap) =>
        SbButton(
          key: ValueKey('private-player-$id'),
          debugLabel: 'privatePlayer:$id',
          icon: icon,
          label: label,
          over: GlassOver.glass,
          onPressed: onTap,
        );

    final subtitle = s.subtitle;
    final left = <Widget>[
      round(
        s.paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
        s.paused ? '继续播放' : '暂停',
        () => _setUserPaused(!s.userPaused),
        node: _play,
      ),
      for (final forward in [false, true])
        round(
          forward ? Icons.forward_10_rounded : Icons.replay_10_rounded,
          forward ? '前进 10 秒' : '后退 10 秒',
          () => unawaited(_seek(Duration(seconds: forward ? 10 : -10))),
        ),
      if (_hasEpisodes) ...[
        round(
          Icons.skip_previous_rounded,
          '上一集',
          () => _stepEpisode(-1),
          key: const ValueKey('private-player-previous'),
        ),
        round(
          Icons.skip_next_rounded,
          '下一集',
          () => _stepEpisode(1),
          key: const ValueKey('private-player-next'),
        ),
      ],
      Text(
        '${_PrivatePlayerScreenState._clock(s.position)}  /  ${s.duration > Duration.zero ? _PrivatePlayerScreenState._clock(s.duration) : '时长未知'}',
        style: SbText.sub,
      ),
    ];
    final right = <Widget>[
      if (_hasEpisodes)
        button(
          'episodes',
          Icons.format_list_bulleted_rounded,
          '选集',
          _openEpisodes,
        ),
      if (s.subtitles.isNotEmpty)
        button(
          'subtitles',
          Icons.closed_caption_outlined,
          subtitle == null
              ? '字幕关'
              : subtitle.isAuto
              ? '字幕'
              : subtitle.label,
          _openSubtitles,
        ),
      if (_danmaku.available)
        button(
          'danmaku',
          danmakuIcon(_danmaku.settings.enabled),
          '弹幕',
          _openDanmaku,
        ),
      button('settings', Icons.tune_rounded, '设置', _openSettings),
    ];
    List<Widget> spaced(List<Widget> items) => [
      for (final (i, w) in items.indexed) ...[
        if (i > 0) const SizedBox(width: 16),
        w,
      ],
    ];
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        clipBehavior: Clip.none,
        child: ConstrainedBox(
          constraints: BoxConstraints(minWidth: box.maxWidth),
          child: IntrinsicWidth(
            child: Row(
              children: [
                ...spaced(left),
                const Spacer(),
                const SizedBox(width: 24),
                ...spaced(right),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 打开一个片子走到了哪一步。服务器不会告诉我们要读多少才能出画面，所以
/// 百分比按步骤算：每一步在自己那一段里先快后慢地往上走，走不完就停在
/// 这一段的顶上等，进了下一步再接着走，只进不退。
enum _OpenStage {
  preparing(.06, 600, '正在准备'),
  resolving(.30, 2500, '正在读取播放信息'),
  connecting(.40, 1000, '正在连接服务器'),
  loading(.80, 5000, '正在读取影片'),
  starting(.96, 3000, '即将开始播放');

  const _OpenStage(this.ceiling, this.millis, this.label);

  /// 这一步走完时停在哪
  final double ceiling;

  /// 走到 [ceiling] 大概要多久
  final int millis;
  final String label;
}

/// 打开时代替图标圆的百分比进度环。换集、重试会换一个 key，从 0 开始。
class _OpenProgress extends StatefulWidget {
  const _OpenProgress({super.key, required this.stage});
  final _OpenStage stage;

  @override
  State<_OpenProgress> createState() => _OpenProgressState();
}

class _OpenProgressState extends State<_OpenProgress>
    with SingleTickerProviderStateMixin {
  late final _c = AnimationController(vsync: this);
  bool _started = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_started) return;
    _started = true;
    _walk();
  }

  @override
  void didUpdateWidget(_OpenProgress old) {
    super.didUpdateWidget(old);
    if (old.stage != widget.stage) _walk();
  }

  void _walk() {
    final stage = widget.stage;
    if (_c.value >= stage.ceiling) return;
    unawaited(
      _c.animateTo(
        stage.ceiling,
        duration: context.sbDur(Duration(milliseconds: stage.millis)),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) => SbProgressRing(value: _c.value),
  );
}
