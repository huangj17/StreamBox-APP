part of 'player_screen.dart';

/// 右侧抽屉（`showSbDrawer`）：播放设置、选集、播放速度、线路、画质、音量、
/// 播放信息。从「播放设置」进入的子菜单叠在上面，返回键回到播放设置；在任何
/// 一级选中某一项，一次关掉整组抽屉。
extension _PlayerPanels on _PlayerScreenState {
  static const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];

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
    Future<void>.delayed(_pickCloseDelay, () {
      if (ctx.mounted) closeSbLayers(ctx);
    });
  }

  void _openSettings() {
    if (_error != null || _ended) return;
    _openDrawer((ctx) {
      final isNative = PlatformService.isMobile || PlatformService.isTv;
      final hw = isNative || _playerSettings.hardwareDecode;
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
          key: ValueKey('setting-$id'),
          debugLabel: 'playerSetting:$id',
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
          if (_multiEpisode)
            row(
              'episodes',
              Icons.format_list_bulleted_rounded,
              '选集',
              _current.name,
              _openEpisodes,
            ),
          row(
            'speed',
            Icons.speed_rounded,
            '播放速度',
            _PlayerScreenState._speedLabel(_playbackSpeed),
            _openSpeed,
          ),
          if (_canSwitchSource)
            row(
              'sources',
              Icons.alt_route_rounded,
              '线路',
              _sourceName,
              _openSources,
            ),
          if (_qualities.length > 1)
            row(
              'quality',
              Icons.hd_outlined,
              '画质',
              _PlayerScreenState._qualityLabel(_currentQuality),
              _openQuality,
            ),
          if (_subtitles.isNotEmpty)
            row(
              'subtitles',
              Icons.closed_caption_outlined,
              '字幕',
              _subtitle?.label ?? '关闭',
              _openSubtitles,
            ),
          if (_audios.isNotEmpty)
            row(
              'audio',
              Icons.multitrack_audio_rounded,
              '音轨',
              _audio?.label ?? '默认',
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
          SbFocusRow(
            key: const ValueKey('setting-hwdec'),
            debugLabel: 'playerSetting:hwdec',
            scale: 1.025,
            onPressed: () {
              if (isNative) {
                SbToast.show(
                  '电视和手机始终使用硬件解码',
                  icon: Icons.memory_rounded,
                  tone: SbTone.neutral,
                );
                return;
              }
              _playerSettings.hardwareDecode = !hw;
              _layerRevision.value++;
              SbToast.show(
                hw ? '已关闭硬件解码，下次播放生效' : '已开启硬件解码，下次播放生效',
                icon: Icons.memory_rounded,
                tone: SbTone.neutral,
              );
            },
            builder: (context, focused) => Row(
              children: [
                const SizedBox(
                  width: 44,
                  child: Icon(Icons.memory_rounded, size: 28),
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '硬件解码',
                          style: SbText.label.copyWith(
                            color: focused ? SbColors.ink : SbColors.text,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          isNative ? '电视和手机始终开启' : '下次打开播放器时生效',
                          maxLines: 2,
                          style: SbText.sub.copyWith(
                            color: focused ? SbColors.ink2 : SbColors.text3,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                SbSwitchFocusScope(
                  focused: focused,
                  child: SbSwitch(value: hw),
                ),
              ],
            ),
          ),
          row('info', Icons.info_outline_rounded, '播放信息', '', _openInfo),
        ],
      );
    });
  }

  void _openEpisodes() {
    _openDrawer(
      (ctx) => _EpisodesDrawer(
        site: _site,
        episodes: _groups[_groupIndex],
        current: _episodeIndex,
        sourceName: _sourceName,
        onPick: (i) => _pickAndClose(ctx, () {
          if (i != _episodeIndex) _switchEpisode(_groupIndex, i);
        }),
      ),
    );
  }

  void _openSpeed() {
    _openDrawer((ctx) {
      final current = _speeds.contains(_playbackSpeed) ? _playbackSpeed : 1.0;
      return _drawer(
        title: '播放速度',
        note: '当前 ${_PlayerScreenState._speedLabel(_playbackSpeed)}',
        rows: [
          for (final speed in _speeds)
            SbOptionRow(
              key: ValueKey('speed-$speed'),
              debugLabel:
                  'playerSpeed:${_PlayerScreenState._speedLabel(speed)}',
              title: _PlayerScreenState._speedLabel(speed),
              subtitle: speed == 1 ? '正常速度' : null,
              selected: speed == _playbackSpeed,
              autofocus: speed == current,
              onPressed: () => _pickAndClose(ctx, () {
                if (speed != _playbackSpeed) _setSpeed(speed);
              }),
            ),
        ],
      );
    });
  }

  /// 线路抽屉：本站的线路（标出有没有这一集），下面是其他站点（打开时才去找）
  void _openSources() {
    final cross = _cross;
    final crossOk = cross != null && cross.mounted && cross.canSearch;
    if (crossOk) unawaited(cross.search());
    _openDrawer((ctx) {
      final name = _current.name;
      return _drawer(
        title: '线路',
        note: _site.name,
        rows: [
          for (var i = 0; i < _groups.length; i++)
            if (_groups[i].isNotEmpty)
              Builder(
                key: ValueKey('source-$i'),
                builder: (_) {
                  final cur = i == _groupIndex;
                  final has =
                      cur ||
                      matchingEpisodeIndex(
                            _groups[i],
                            name,
                            playable: (e) => canPlayEpisode(_site, e),
                          ) !=
                          null;
                  return DetailSheetRow(
                    debugLabel: 'playerSource:$i',
                    autofocus: cur,
                    badge: DetailBadge(text: '${i + 1}', seed: _groupName(i)),
                    title: _groupName(i),
                    // 提前标出缺这一集的线路（红点、置灰），不用选了才知道
                    status: cur
                        ? '当前线路'
                        : has
                        ? '有这一集 · 共 ${_groups[i].length} 集'
                        : '没有「$name」',
                    tone: has ? SbDotTone.ok : SbDotTone.bad,
                    selected: cur,
                    disabled: !has,
                    onPressed: () {
                      if (_drawerClosing) return;
                      if (!cur && !_switchSourceGroup(i)) {
                        SbFocusRegistry.nudgePrimary(TraversalDirection.right);
                        return;
                      }
                      _pickAndClose(ctx);
                    },
                  );
                },
              ),
          if (crossOk) ...[
            const DetailSheetLabel('其他片源'),
            SourceSiteRows(
              provider: crossSiteProvider(_query),
              exclude: _identity,
              debugLabelPrefix: 'playerSite:',
              onPick: (source) => _pickOtherSite(ctx, source),
            ),
          ],
        ],
      );
    });
  }

  /// 抽屉里选了别的站点：按集名找到这一集再换过去，对不上就留在当前站点
  void _pickOtherSite(BuildContext ctx, ResolvedVideoSource source) {
    if (_drawerClosing) return;
    final at = matchingEpisodeLocation(
      source.detail.episodeGroups,
      _current.name,
      preferredGroupIndex: source.recommendedGroup,
      playable: (e) => canPlayEpisode(source.site, e),
    );
    if (at == null) {
      SbFocusRegistry.nudgePrimary(TraversalDirection.right);
      SbToast.show(
        '「${source.site.name}」没有可匹配的「${_current.name}」，已保留当前片源',
        icon: Icons.info_outline_rounded,
        tone: SbTone.warn,
      );
      return;
    }
    _pickAndClose(ctx, () => _switchSite((source: source, at: at)));
  }

  void _openQuality() {
    _openDrawer((ctx) {
      final qualities = [
        const VideoQuality.auto(),
        ..._qualities.where((q) => !q.isAuto),
      ];
      final hasCurrent = qualities.contains(_currentQuality);
      return _drawer(
        title: '画质',
        note: '这条线路提供的清晰度',
        rows: [
          for (final q in qualities)
            SbOptionRow(
              key: ValueKey('quality-${q.id}'),
              debugLabel: 'playerQuality:${q.id}',
              icon: Icons.hd_outlined,
              title: _PlayerScreenState._qualityLabel(q),
              subtitle: q.isAuto
                  ? '根据网络状况调整'
                  : '${q.width ?? "—"} × ${q.height ?? "—"}',
              selected: q == _currentQuality,
              autofocus: hasCurrent ? q == _currentQuality : q.isAuto,
              onPressed: () => _pickAndClose(ctx, () {
                if (q == _currentQuality) return;
                _selectQuality(q);
                SbToast.show(
                  '画质 ${_PlayerScreenState._qualityLabel(q)}',
                  icon: Icons.hd_outlined,
                  tone: SbTone.neutral,
                );
              }),
            ),
        ],
      );
    });
  }

  void _openSubtitles() {
    _openDrawer((ctx) {
      final options = <SubtitleChoice?>[
        const SubtitleChoice.auto(),
        null,
        ..._subtitles,
      ];
      final hasCurrent = options.contains(_subtitle);
      return _drawer(
        title: '字幕',
        note: '片源自带的字幕',
        rows: [
          for (final o in options)
            SbOptionRow(
              key: ValueKey('subtitle-${o?.id ?? 'off'}'),
              debugLabel: 'playerSubtitle:${o?.id ?? 'off'}',
              icon: o == null
                  ? Icons.subtitles_off_outlined
                  : Icons.closed_caption_outlined,
              title: o?.label ?? '关闭',
              selected: o == _subtitle,
              autofocus: hasCurrent ? o == _subtitle : o?.isAuto == true,
              onPressed: () =>
                  _pickAndClose(ctx, () => unawaited(_selectSubtitle(o))),
            ),
        ],
      );
    });
  }

  void _openAudio() {
    _openDrawer((ctx) {
      final options = _audios;
      final hasCurrent = options.contains(_audio);
      return _drawer(
        title: '音轨',
        note: '片源里的 ${options.length} 条音轨',
        rows: [
          for (final (i, a) in options.indexed)
            SbOptionRow(
              key: ValueKey('audio-${a.id}'),
              debugLabel: 'playerAudio:${a.id}',
              icon: Icons.multitrack_audio_rounded,
              title: a.label,
              subtitle: a.detail,
              selected: a == _audio,
              autofocus: hasCurrent ? a == _audio : i == 0,
              onPressed: () => _pickAndClose(ctx, () {
                if (a != _audio) unawaited(_selectAudio(a));
              }),
            ),
        ],
      );
    });
  }

  void _openDanmaku() {
    if (_error != null || _ended) return;
    _openDrawer((ctx) => DanmakuPanel(controller: _danmaku));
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
              key: ValueKey('volume-$v'),
              debugLabel: 'playerVolume:$v',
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

  void _openInfo() {
    _openDrawer(
      (ctx) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SbDrawerHeader(title: '播放信息'),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: ValueListenableBuilder<PlaybackProgressState>(
                valueListenable: _progressState,
                builder: (_, p, _) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _infoLine('影片', widget.videoTitle),
                    _infoLine('片源', _site.name),
                    _infoLine('线路', _sourceName),
                    _infoLine('当前集数', _current.name),
                    _infoLine(
                      '播放速度',
                      _PlayerScreenState._speedLabel(_playbackSpeed),
                    ),
                    _infoLine(
                      '画质',
                      _PlayerScreenState._qualityLabel(_currentQuality),
                    ),
                    if (_audios.isNotEmpty)
                      _infoLine('音轨', _audio?.label ?? '默认'),
                    _infoLine(
                      '播放进度',
                      p.hasKnownDuration
                          ? '${_PlayerScreenState._fmt(p.position)} / '
                                '${_PlayerScreenState._fmt(p.duration)}'
                          : '时长未知',
                    ),
                    _infoLine('已缓冲', '${p.bufferAhead.inSeconds} 秒'),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _infoLine(String label, String value) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: SbText.sub),
        const SizedBox(height: 6),
        Text(
          value,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: SbText.label,
        ),
      ],
    ),
  );
}

/// 选集抽屉：超过 30 集按 30 集一段分页，焦点停在分段标签上就切换；列表先
/// 定位到正在播放的那一集。一段的最后一集按下键进入下一段。
class _EpisodesDrawer extends StatefulWidget {
  const _EpisodesDrawer({
    required this.site,
    required this.episodes,
    required this.current,
    required this.sourceName,
    required this.onPick,
  });

  static const range = 30;

  final Site site;
  final List<Episode> episodes;
  final int current;
  final String sourceName;
  final ValueChanged<int> onPick;

  @override
  State<_EpisodesDrawer> createState() => _EpisodesDrawerState();
}

class _EpisodesDrawerState extends State<_EpisodesDrawer> {
  late int _range = widget.current ~/ _EpisodesDrawer.range;
  final _nodes = <int, FocusNode>{};
  final _scroll = ScrollController();

  int get _rangeCount =>
      (widget.episodes.length + _EpisodesDrawer.range - 1) ~/
      _EpisodesDrawer.range;

  FocusNode _node(int i) =>
      _nodes.putIfAbsent(i, () => FocusNode(debugLabel: 'playerPanel:$i'));

  @override
  void dispose() {
    for (final n in _nodes.values) {
      n.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  String _label(int r) {
    final a = r * _EpisodesDrawer.range + 1;
    final b = math.min(widget.episodes.length, (r + 1) * _EpisodesDrawer.range);
    return '$a–$b';
  }

  void _setRange(int r, {int? focus}) {
    if (r == _range) return;
    setState(() => _range = r);
    if (_scroll.hasClients) _scroll.jumpTo(0);
    if (focus != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _node(focus).requestFocus();
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final total = widget.episodes.length;
    final start = _range * _EpisodesDrawer.range;
    final end = math.min(total, start + _EpisodesDrawer.range);
    final rows = <Widget>[];
    for (var i = start; i < end; i++) {
      final episode = widget.episodes[i];
      final playable = canPlayEpisode(widget.site, episode);
      final last = i == end - 1 && _range < _rangeCount - 1;
      if (i > start) rows.add(const SizedBox(height: 8));
      rows.add(
        SbOptionRow(
          key: ValueKey('episode-$i'),
          focusNode: _node(i),
          autofocus: i == widget.current,
          title: episode.name,
          subtitle: !playable
              ? '暂无可播放地址'
              : i == widget.current
              ? '正在播放'
              : null,
          selected: i == widget.current,
          disabled: !playable,
          onPressed: playable ? () => widget.onPick(i) : null,
          onKeyEvent: last
              ? (node, event) {
                  if (event is! KeyUpEvent &&
                      event.logicalKey == LogicalKeyboardKey.arrowDown) {
                    _setRange(_range + 1, focus: end);
                    return KeyEventResult.handled;
                  }
                  return KeyEventResult.ignored;
                }
              : null,
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbDrawerHeader(title: '选集', note: '${widget.sourceName} · 共 $total 集'),
        if (_rangeCount > 1)
          Padding(
            padding: const EdgeInsets.only(bottom: 18),
            child: Align(
              alignment: Alignment.centerLeft,
              child: SbSegmented<int>(
                options: [for (var r = 0; r < _rangeCount; r++) r],
                selected: _range,
                onSelected: _setRange,
                labelOf: _label,
                height: 60,
                fontSize: 22,
                over: GlassOver.glass,
                scrollable: true,
                debugLabelPrefix: 'playerRange:',
              ),
            ),
          ),
        Flexible(
          child: SingleChildScrollView(
            controller: _scroll,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: rows,
            ),
          ),
        ),
      ],
    );
  }
}
