part of 'magnet_player_screen.dart';

/// 磁力播放器的起播进度、控件行和右侧抽屉（播放设置、选集、播放速度、字幕、
/// 音轨、音量）。和私人播放器同一套样式。

const _magnetPickCloseDelay = Duration(milliseconds: 160);

/// 打开一条磁力资源走到了哪一步。前几步按时间估，下载那一步跟着 rqbit 报的
/// 真实数据走（节点数、这个文件下载了多少）。
enum _MagnetStage {
  query(.05, 1500),
  engine(.12, 3000),
  metadata(.30, 40000),
  download(.40, 15000),
  starting(.96, 3000);

  const _MagnetStage(this.ceiling, this.millis);

  /// 这一步走完时停在哪
  final double ceiling;

  /// 走到 [ceiling] 大概要多久
  final int millis;
}

/// 播放器起播要先下载这么多（估计值：开头的索引和头几秒画面）
int _bufferTarget(int fileLength) {
  const min = 8 << 20, max = 48 << 20;
  final want = (fileLength * 0.01).round().clamp(min, max);
  return fileLength > 0 && fileLength < want ? fileLength : want;
}

extension _MagnetPanels on _MagnetPlayerScreenState {
  /// 起播缓冲的百分比（0–1）
  double _bufferFraction(_Session s) {
    final st = s.stream;
    if (st == null) return 0;
    return (s.downloaded / _bufferTarget(st.fileLength)).clamp(0.0, 1.0);
  }

  double _ringCeiling(_Session? s) {
    if (_stage == _MagnetStage.download && s != null && s.downloaded > 0) {
      return .40 + .52 * _bufferFraction(s);
    }
    return _stage.ceiling;
  }

  Duration _ringDuration(_Session? s) =>
      _stage == _MagnetStage.download && s != null && s.downloaded > 0
      ? const Duration(milliseconds: 900)
      : Duration(milliseconds: _stage.millis);

  String _stageText(_Session? s) {
    final waited = _stageAge >= 3 ? ' · 已等 $_stageAge 秒' : '';
    switch (_stage) {
      case _MagnetStage.query:
        return '正在查询资源';
      case _MagnetStage.engine:
        return '正在启动磁力引擎';
      case _MagnetStage.metadata:
        return '正在获取元数据$waited';
      case _MagnetStage.starting:
        return '即将开始播放';
      case _MagnetStage.download:
        final stats = s?.stats;
        if (s == null || stats == null) return '正在连接节点$waited';
        if (stats.initializing) return '正在校验已缓存的部分';
        if (s.complete) return '已经下载完，正在打开';
        final peers = stats.livePeers ?? 0;
        final speed = stats.downloadSpeed;
        final tail = [
          '$peers 个节点',
          if (speed != null && speed > 0) magnetSpeed(speed),
        ].join(' · ');
        if (peers == 0 && s.downloaded == 0) return '正在连接节点$waited';
        return '正在缓冲 ${(_bufferFraction(s) * 100).floor()}% · $tail';
    }
  }

  /// 控件上的一行小字：资源、下载进度、速度、节点
  String _downloadNote(_Session s) {
    final stats = s.stats;
    return [
      magnetSourceTitle(s.source),
      if (s.complete)
        '已下载完'
      else if (stats != null) ...[
        '已下载 ${(s.fileFraction * 100).floor()}%',
        if ((stats.downloadSpeed ?? 0) > 0) magnetSpeed(stats.downloadSpeed!),
        if (stats.livePeers != null) '${stats.livePeers} 个节点',
      ],
    ].join(' · ');
  }

  // ───────────────────────── 选集 ─────────────────────────

  List<MagnetEpisode> get _episodes => _request.episodes;

  int get _episodeIndex => _episodes.indexWhere((e) => e.episode == _episode);

  /// 有选集可言：剧集，而且这一季不止一集有资源
  bool get _hasEpisodes =>
      _episode != null && _episodes.length > 1 && _episodeIndex >= 0;

  MagnetEpisode? _neighbour(int delta) {
    final i = _episodeIndex;
    if (_episode == null || i < 0) return null;
    final j = i + delta;
    return j >= 0 && j < _episodes.length ? _episodes[j] : null;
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
    _switchEpisode(next.episode);
  }

  /// 选集里每一集的小字：资源情况、看过 / 看到哪
  String _episodeNote(MagnetEpisode e) {
    final p = _recordOf(e.episode);
    return [
      magnetEpisodeNote(e),
      if (p != null && p.isFinished())
        '看过'
      else if (p != null && p.position > Duration.zero)
        '看到 ${playerClock(p.position)}',
    ].join(' · ');
  }

  // ───────────────────────── 抽屉 ─────────────────────────

  /// [always]：还在打开、出错时也能开（换资源）
  Future<void> _openDrawer(WidgetBuilder builder, {bool always = false}) async {
    final s = _session;
    final playing = s != null && s.started && _error == null;
    if (_exiting || _ended || !(playing || always)) return;
    final origin = _layers == 0 ? FocusManager.instance.primaryFocus : null;
    _seekBar.cancel();
    _hide?.cancel();
    _redraw(() {
      _layers++;
      if (playing) _controls = true;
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
    Future<void>.delayed(_magnetPickCloseDelay, () {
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
          key: ValueKey('magnet-setting-$id'),
          debugLabel: 'magnetPlayerSetting:$id',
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
              '第 $_episode 集',
              _openEpisodes,
            ),
          if (_sources.length > 1)
            row(
              'sources',
              Icons.swap_horiz_rounded,
              '换资源',
              magnetSourceTitle(_sources[_current]),
              _openSources,
            ),
          row(
            'speed',
            Icons.speed_rounded,
            '播放速度',
            playerSpeedLabel(_speed),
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
      final season = _request.season;
      return _drawer(
        title: '选集',
        note: [
          if (season != null && season > 0) '第 $season 季',
          '${_episodes.length} 集有资源',
        ].join(' · '),
        rows: [
          for (final e in _episodes)
            SbOptionRow(
              key: ValueKey('magnet-episode-${e.episode}'),
              debugLabel: 'magnetPlayerEpisode:${e.episode}',
              icon: e.episode == _episode
                  ? Icons.play_arrow_rounded
                  : Icons.movie_outlined,
              title: '第 ${e.episode} 集',
              subtitle: _episodeNote(e),
              selected: e.episode == _episode,
              autofocus: e.episode == _episode,
              onPressed: () =>
                  _pickAndClose(ctx, () => _switchEpisode(e.episode)),
            ),
        ],
      );
    });
  }

  /// 换资源：这一集的每条资源，标出正在播的、试过不行的
  Future<void> _openSources() => _openDrawer((ctx) {
    final s = _session;
    String status(int i, MagnetSource src) {
      if (i == _current && _error == null && s != null) {
        return s.started ? '正在播放' : '正在打开';
      }
      final failed = _failed[src.infoHash];
      if (failed != null) return '不行：$failed';
      return i == _current ? '刚才试的' : '没试过';
    }

    return _drawer(
      title: '换资源',
      note: [
        if (_episode != null) '第 $_episode 集',
        '${_sources.length} 条资源',
      ].join(' · '),
      tip: '在播的换过去会从当前位置接着播；新资源要重新取元数据、连节点',
      rows: [
        for (final (i, src) in _sources.indexed)
          SbOptionRow(
            key: ValueKey('magnet-source-$i'),
            debugLabel: 'magnetPlayerSource:$i',
            icon: _failed.containsKey(src.infoHash) && i != _current
                ? Icons.block_rounded
                : Icons.movie_outlined,
            title: magnetSourceTitle(src),
            subtitle: [
              status(i, src),
              magnetSourceDetail(src),
            ].where((t) => t.isNotEmpty).join(' · '),
            selected: i == _current,
            autofocus: i == _current,
            onPressed: () => _pickAndClose(ctx, () => _chooseSource(i)),
          ),
      ],
    );
  }, always: true);

  void _openSpeed() {
    _openDrawer((ctx) {
      final current = playerSpeeds.contains(_speed) ? _speed : 1.0;
      return _drawer(
        title: '播放速度',
        note: '当前 ${playerSpeedLabel(_speed)}',
        rows: [
          for (final speed in playerSpeeds)
            SbOptionRow(
              key: ValueKey('magnet-speed-$speed'),
              debugLabel: 'magnetPlayerSpeed:${playerSpeedLabel(speed)}',
              title: playerSpeedLabel(speed),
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
              key: ValueKey('magnet-subtitle-${o?.id ?? 'off'}'),
              debugLabel: 'magnetPlayerSubtitle:${o?.id ?? 'off'}',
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
              key: ValueKey('magnet-audio-${a.id}'),
              debugLabel: 'magnetPlayerAudio:${a.id}',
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
              key: ValueKey('magnet-volume-$v'),
              debugLabel: 'magnetPlayerVolume:$v',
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
          key: ValueKey('magnet-player-$id'),
          debugLabel: 'magnetPlayer:$id',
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
          key: const ValueKey('magnet-player-previous'),
        ),
        round(
          Icons.skip_next_rounded,
          '下一集',
          () => _stepEpisode(1),
          key: const ValueKey('magnet-player-next'),
        ),
      ],
      Text(
        '${playerClock(s.position)}  /  ${s.duration > Duration.zero ? playerClock(s.duration) : '时长未知'}',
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
      if (_sources.length > 1)
        button(
          'sources',
          Icons.swap_horiz_rounded,
          '换资源',
          () => unawaited(_openSources()),
        ),
      button('settings', Icons.tune_rounded, '设置', _openSettings),
      button('cast', Icons.cast_rounded, '投屏', () => unawaited(_openCast())),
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
