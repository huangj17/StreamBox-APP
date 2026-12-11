part of 'settings_screen.dart';

// ─────────────────────────── 播放 ───────────────────────────

const _speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 2.0];
String _speedLabel(double s) => '$s×';

class _PlayerPanel extends ConsumerStatefulWidget {
  const _PlayerPanel();

  @override
  ConsumerState<_PlayerPanel> createState() => _PlayerPanelState();
}

class _PlayerPanelState extends ConsumerState<_PlayerPanel> {
  @override
  Widget build(BuildContext context) {
    final storage = ref.watch(playerSettingsStorageProvider);
    final danmaku = ref.watch(danmakuSettingsProvider);
    final server = danmaku.server;
    // 手机和电视走系统播放器，始终硬解
    final native = PlatformService.isMobile || PlatformService.isTv;
    final hwdec = native || storage.hardwareDecode;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SetHeader(title: '播放', lead: '这些设置对所有片源生效。'),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'hwdec-toggle',
              title: '硬件解码',
              subtitle: native ? '手机和电视上始终使用硬件解码' : '更省电；个别片源花屏时可以关掉',
              disabled: native,
              trailing: SbSwitch(value: hwdec),
              onPressed: native
                  ? null
                  : () => setState(() => storage.hardwareDecode = !hwdec),
            ),
            SbSettingRow(
              debugLabel: 'speed-row',
              title: '默认播放速度',
              trailing: SbMiniSeg(
                options: [for (final s in _speeds) _speedLabel(s)],
                current: _speedLabel(storage.defaultSpeed),
              ),
              onPressed: () => showSetChoice<double>(
                context,
                title: '默认播放速度',
                lead: '每次开始播放时使用的速度，播放中仍可单独调整。',
                options: _speeds,
                selected: storage.defaultSpeed,
                labelOf: _speedLabel,
                debugPrefix: 'speed-',
                onSelected: (v) {
                  if (mounted) setState(() => storage.defaultSpeed = v);
                },
              ),
            ),
            SbSettingRow(
              debugLabel: 'auto-next-toggle',
              title: '自动播放下一集',
              subtitle: '片尾倒计时结束后接着播下一集',
              trailing: SbSwitch(value: storage.autoNext),
              onPressed: () =>
                  setState(() => storage.autoNext = !storage.autoNext),
            ),
            SbSettingRow(
              debugLabel: 'skip-intro-toggle',
              title: '跳过片头',
              subtitle: '开头一分半内显示「跳过片头」，按 OK 直接跳到正片',
              trailing: SbSwitch(value: storage.skipIntro),
              onPressed: () =>
                  setState(() => storage.skipIntro = !storage.skipIntro),
            ),
          ],
        ),
        const SetGroupTitle('弹幕'),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'danmaku-server',
              title: '弹幕服务器',
              subtitle: server == null
                  ? '未设置 · 私人服务器装了弹幕插件时不用填'
                  : '${server.base.authority}'
                        '${server.signed ? ' · 已填 AppId' : ''}',
              trailing: SbValueTrailing(server == null ? '填写' : '修改'),
              onPressed: () => showSbSheet<void>(
                context,
                width: setSheetWidth(context, 880),
                builder: (_) => _DanmakuServerSheet(settings: danmaku),
              ),
            ),
            SbSettingRow(
              debugLabel: 'danmaku-toggle',
              title: '显示弹幕',
              subtitle: '播放时也可以在弹幕面板里开关',
              trailing: SbSwitch(value: danmaku.enabled),
              onPressed: () => danmaku.enabled = !danmaku.enabled,
            ),
          ],
        ),
        if (ref.watch(magnetSupportedProvider)) ..._magnetGroup(context),
        const SetGroupTitle('直播'),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'live-up-row',
              title: '上键换台',
              subtitle: '也作用于频道 + 键；数字键随时可以直接换台',
              trailing: SbMiniSeg(
                options: const ['上一台', '下一台'],
                current: storage.liveUpNext ? '下一台' : '上一台',
              ),
              onPressed: () => showSetChoice<bool>(
                context,
                title: '上键换台方向',
                lead: '直播时按上键（或频道 + 键）换到哪个台。默认是上一台（台号变小）；下键和频道 − 键总是反方向。',
                options: const [false, true],
                selected: storage.liveUpNext,
                labelOf: (v) => v ? '下一台' : '上一台',
                debugPrefix: 'live-up-',
                onSelected: (v) {
                  if (mounted) setState(() => storage.liveUpNext = v);
                },
              ),
            ),
          ],
        ),
      ],
    );
  }
}

extension on _PlayerPanelState {
  /// 磁力（只在电脑上）：索引服务器、开关、缓存上限
  List<Widget> _magnetGroup(BuildContext context) {
    final magnet = ref.watch(magnetSettingsProvider);
    final url = magnet.indexUrl;
    final base = magnet.indexBase;
    return [
      const SetGroupTitle('磁力'),
      SetGroup(
        children: [
          SbSettingRow(
            debugLabel: 'magnet-index',
            title: '索引服务器',
            subtitle: url.isEmpty
                ? '未设置 · 填好后详情页会显示磁力资源'
                : base == null
                ? '地址无效 · 只支持 HTTPS'
                : base.authority,
            trailing: SbValueTrailing(url.isEmpty ? '填写' : '修改'),
            onPressed: () => showSbSheet<void>(
              context,
              width: setSheetWidth(context, 880),
              builder: (_) => _MagnetIndexSheet(settings: magnet),
            ),
          ),
          SbSettingRow(
            debugLabel: 'magnet-toggle',
            title: '磁力播放',
            subtitle: base == null
                ? '先填写索引服务器'
                : '详情页显示磁力资源，用内置引擎边下边播',
            disabled: base == null,
            trailing: SbSwitch(value: base != null && magnet.enabled),
            onPressed: base == null
                ? null
                : () => magnet.enabled = !magnet.enabled,
          ),
          SbSettingRow(
            debugLabel: 'magnet-cache-limit',
            title: '缓存上限',
            subtitle: '看过的磁力片子留在本机，超过上限时先删最久没看的',
            trailing: SbValueTrailing(
              MagnetSettings.cacheLimitLabel(magnet.cacheLimitGiB),
            ),
            onPressed: () => showSetChoice<int>(
              context,
              title: '缓存上限',
              lead: '边下边播的文件存在本机缓存目录，正在播放的不会被删。',
              options: MagnetSettings.cacheLimits,
              selected: magnet.cacheLimitGiB,
              labelOf: MagnetSettings.cacheLimitLabel,
              debugPrefix: 'magnet-cache-',
              onSelected: (v) {
                magnet.cacheLimitGiB = v;
                unawaited(_evictMagnetCache());
              },
            ),
          ),
          _magnetCacheRow(context),
        ],
      ),
    ];
  }

  Widget _magnetCacheRow(BuildContext context) {
    final size = ref.watch(magnetCacheSizeProvider);
    return SbSettingRow(
      debugLabel: 'magnet-cache-clear',
      title: '磁力缓存',
      subtitle: switch (size) {
        AsyncData(:final value) when value > 0 => '已占用 ${magnetSize(value)}',
        AsyncData() => '没有缓存',
        AsyncError() => '读取不到缓存大小',
        _ => '正在计算缓存大小…',
      },
      trailing: const SbValueTrailing('清空', chevron: false),
      onPressed: () => _clearMagnetCache(context),
    );
  }

  Future<void> _evictMagnetCache() async {
    try {
      await ref.read(magnetStreamServiceProvider).evict();
    } catch (_) {}
    if (mounted) ref.invalidate(magnetCacheSizeProvider);
  }

  Future<void> _clearMagnetCache(BuildContext context) async {
    final ok = await showSbConfirm(
      context,
      title: '清空磁力缓存？',
      lead: '看过的磁力片子要重新下载才能播放。',
      confirmLabel: '清空',
      destructive: true,
    );
    if (!ok || !mounted) return;
    final service = ref.read(magnetStreamServiceProvider);
    var cleared = false;
    try {
      cleared = await service.clearCache();
    } catch (_) {
      cleared = false;
    }
    if (!mounted) return;
    ref.invalidate(magnetCacheSizeProvider);
    SbToast.show(
      cleared ? '磁力缓存已清空' : '正在播放磁力资源，退出播放后再清空',
      icon: Icons.cleaning_services_outlined,
    );
  }
}

/// 磁力索引服务器地址。边输入边保存，格式不对时提示。
class _MagnetIndexSheet extends StatefulWidget {
  const _MagnetIndexSheet({required this.settings});

  final MagnetSettings settings;

  @override
  State<_MagnetIndexSheet> createState() => _MagnetIndexSheetState();
}

class _MagnetIndexSheetState extends State<_MagnetIndexSheet> {
  late final _url = TextEditingController(text: widget.settings.indexUrl);
  final _urlNode = FocusNode(debugLabel: 'magnet-index-input');
  final _done = FocusNode(debugLabel: 'magnet-index-done');

  @override
  void dispose() {
    _url.dispose();
    _urlNode.dispose();
    _done.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.arrowDown && _urlNode.hasFocus) {
      _done.requestFocus();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp && !_urlNode.hasFocus) {
      _urlNode.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final url = _url.text.trim();
    String? error;
    if (url.isNotEmpty) {
      try {
        UrlPolicy.requireMagnetIndexUrl(url);
      } on FormatException catch (e) {
        error = e.message;
      }
    }
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SbSheetHeader(
            title: '索引服务器',
            lead: keyboard
                ? null
                : '影视索引服务的地址，例如 https://video.example.com。'
                      '只支持 HTTPS，本机调试可以填 http://localhost:端口。留空则不显示磁力资源。',
          ),
          const SizedBox(height: 18),
          SetTextField(
            controller: _url,
            focusNode: _urlNode,
            autofocus: true,
            hint: 'https://video.example.com',
            error: error,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onChanged: (v) {
              widget.settings.indexUrl = v;
              setState(() {});
            },
            onSubmitted: (_) => Navigator.of(context).pop(),
          ),
          const SizedBox(height: 28),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 16,
            runSpacing: 16,
            children: [
              SbButton(
                label: '清空',
                over: GlassOver.content,
                onPressed: () {
                  _url.clear();
                  widget.settings.indexUrl = '';
                  setState(() {});
                },
              ),
              SbButton(
                label: '完成',
                primary: true,
                focusNode: _done,
                over: GlassOver.content,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 弹幕服务器：地址、弹弹play 的 AppId / AppSecret。边输入边保存。
class _DanmakuServerSheet extends StatefulWidget {
  const _DanmakuServerSheet({required this.settings});

  final DanmakuSettings settings;

  @override
  State<_DanmakuServerSheet> createState() => _DanmakuServerSheetState();
}

class _DanmakuServerSheetState extends State<_DanmakuServerSheet> {
  late final _url = TextEditingController(text: widget.settings.serverUrl);
  late final _appId = TextEditingController(text: widget.settings.appId);
  late final _secret = TextEditingController(text: widget.settings.appSecret);
  final _urlNode = FocusNode(debugLabel: 'danmaku-url-input');
  final _appIdNode = FocusNode(debugLabel: 'danmaku-appid-input');
  final _secretNode = FocusNode(debugLabel: 'danmaku-secret-input');
  final _done = FocusNode(debugLabel: 'danmaku-done');
  bool _obscure = true;

  List<FocusNode> get _order => [_urlNode, _appIdNode, _secretNode, _done];

  @override
  void dispose() {
    for (final c in [_url, _appId, _secret]) {
      c.dispose();
    }
    for (final n in _order) {
      n.dispose();
    }
    super.dispose();
  }

  /// 遥控器上下键在三个输入框和「完成」之间移动
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final step = key == LogicalKeyboardKey.arrowDown
        ? 1
        : key == LogicalKeyboardKey.arrowUp
        ? -1
        : 0;
    if (step == 0) return KeyEventResult.ignored;
    final at = _order.indexWhere((n) => n.hasFocus);
    // 「完成」那一排按钮之间左右走，上键回到最后一个输入框
    if (at < 0 && step < 0) {
      _secretNode.requestFocus();
      return KeyEventResult.handled;
    }
    if (at < 0) return KeyEventResult.ignored;
    final next = at + step;
    if (next < 0 || next >= _order.length) return KeyEventResult.ignored;
    _order[next].requestFocus();
    return KeyEventResult.handled;
  }

  Widget _label(String text) => Padding(
    padding: const EdgeInsets.fromLTRB(4, 18, 4, 10),
    child: Text(text, style: SbText.sub),
  );

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    final url = _url.text.trim();
    final bad = url.isNotEmpty && DanmakuServer.parse(url) == null;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SbSheetHeader(
            title: '弹幕服务器',
            // 键盘弹出时收起说明，面板留在键盘上面
            lead: keyboard
                ? null
                : '弹弹play 兼容接口。自建 danmu_api 填「http://IP:9321/TOKEN」，'
                      '不用 AppId；用弹弹play 官方接口填 https://api.dandanplay.net，'
                      '再填上申请到的 AppId 和 AppSecret。留空则不显示弹幕。',
          ),
          _label('服务器地址'),
          SetTextField(
            controller: _url,
            focusNode: _urlNode,
            autofocus: true,
            hint: 'http://192.168.1.10:9321/87654321',
            error: bad ? '地址格式不对' : null,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.next,
            onChanged: (v) {
              widget.settings.serverUrl = v;
              setState(() {});
            },
            onSubmitted: (_) => _appIdNode.requestFocus(),
          ),
          _label('AppId（弹弹play 官方接口才要）'),
          SetTextField(
            controller: _appId,
            focusNode: _appIdNode,
            hint: '选填',
            textInputAction: TextInputAction.next,
            onChanged: (v) => widget.settings.appId = v,
            onSubmitted: (_) => _secretNode.requestFocus(),
          ),
          _label('AppSecret'),
          SetTextField(
            controller: _secret,
            focusNode: _secretNode,
            obscure: _obscure,
            hint: '选填',
            textInputAction: TextInputAction.done,
            onChanged: (v) => widget.settings.appSecret = v,
            onSubmitted: (_) => Navigator.of(context).pop(),
          ),
          const SizedBox(height: 28),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 16,
            runSpacing: 16,
            children: [
              SbButton(
                label: _obscure ? '显示密钥' : '隐藏密钥',
                icon: _obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                over: GlassOver.content,
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
              SbButton(
                label: '清空',
                over: GlassOver.content,
                onPressed: () {
                  for (final c in [_url, _appId, _secret]) {
                    c.clear();
                  }
                  widget.settings
                    ..serverUrl = ''
                    ..appId = ''
                    ..appSecret = '';
                  setState(() {});
                },
              ),
              SbButton(
                label: '完成',
                primary: true,
                focusNode: _done,
                over: GlassOver.content,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────── 外观 ───────────────────────────

class _LookPanel extends ConsumerWidget {
  const _LookPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final look = ref.watch(appearanceProvider);
    final notifier = ref.read(appearanceProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SetHeader(title: '外观', lead: '液态玻璃会透出它下面的画面。效果越完整，越吃显卡性能。'),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'look-glass',
              title: '玻璃材质',
              subtitle: '清透更通透，磨砂更易读',
              trailing: SbMiniSeg(
                options: [for (final m in GlassMaterial.values) m.label],
                current: look.glass.label,
              ),
              onPressed: () => showSetChoice<GlassMaterial>(
                context,
                title: '玻璃材质',
                lead: '清透更通透，磨砂在亮画面上更容易看清文字。',
                options: GlassMaterial.values,
                selected: look.glass,
                labelOf: (m) => m.label,
                debugPrefix: 'glass-',
                onSelected: notifier.setGlass,
              ),
            ),
            SbSettingRow(
              debugLabel: 'look-fx',
              title: '界面效果',
              subtitle: look.fxSubtitle,
              trailing: SbMiniSeg(
                options: [for (final f in FxSetting.values) f.label],
                current: look.fx.label,
              ),
              onPressed: () => showSetChoice<FxSetting>(
                context,
                title: '界面效果',
                lead:
                    '“自动”让电视和盒子用流畅、手机用均衡、电脑用完整。'
                    '电视的显卡比手机弱很多，“流畅”看起来差别不大，换页和滚动更稳。',
                options: FxSetting.values,
                selected: look.fx,
                labelOf: (f) => f.label,
                descOf: (f) => f == FxSetting.auto
                    ? '这台设备会用“${Appearance.autoTier().label}”'
                    : look.copyWith(fx: f).tier.desc,
                debugPrefix: 'fx-',
                onSelected: notifier.setFx,
              ),
            ),
            Builder(
              builder: (context) {
                // 系统「减少动态效果 / 移除动画」开着时界面已经按减少处理（见
                // SbRoot），开关也要显示为开（原型把系统偏好写进开关）
                final system =
                    MediaQuery.maybeDisableAnimationsOf(context) ?? false;
                return SbSettingRow(
                  debugLabel: 'look-reduce',
                  title: '减少动态效果',
                  subtitle: system ? '系统已开启“减少动态效果”，这里跟随系统' : '关闭倾斜、回弹和背景缓慢移动',
                  trailing: SbSwitch(value: look.reduceMotion || system),
                  onPressed: () {
                    if (system) {
                      SbToast.show(
                        '要关闭请到系统设置里关掉“移除动画”',
                        icon: Icons.info_outline_rounded,
                        tone: SbTone.neutral,
                      );
                      return;
                    }
                    notifier.setReduceMotion(!look.reduceMotion);
                  },
                );
              },
            ),
          ],
        ),
      ],
    );
  }
}

// ─────────────────────────── 封面补全 ───────────────────────────

class _CoverPanel extends ConsumerStatefulWidget {
  const _CoverPanel();

  @override
  ConsumerState<_CoverPanel> createState() => _CoverPanelState();
}

class _CoverPanelState extends ConsumerState<_CoverPanel> {
  late String _key = ref.read(appSettingsStorageProvider).tmdbApiKey;

  Future<void> _editKey() async {
    await showSbSheet<void>(
      context,
      width: setSheetWidth(context, 820),
      builder: (_) => _TmdbKeySheet(
        initial: _key,
        onChanged: (v) => ref.read(appSettingsStorageProvider).tmdbApiKey = v,
      ),
    );
    if (mounted) {
      setState(() => _key = ref.read(appSettingsStorageProvider).tmdbApiKey);
    }
  }

  Future<void> _clearCoverCache() async {
    await ref.read(coverCacheProvider).clearMisses();
    ref.read(coverCacheVersionProvider.notifier).state++;
    SbToast.show('封面缓存已清除，正在重新获取', icon: Icons.refresh_rounded);
  }

  @override
  Widget build(BuildContext context) {
    final tail = _key.length <= 4 ? _key : _key.substring(_key.length - 4);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SetHeader(
          title: '封面补全',
          lead:
              '片源没有封面时，按「豆瓣 → TMDB → Bing 图片」依次搜索。豆瓣和 Bing '
              '国内可以直连；TMDB 对海外片更准，但需要能访问 themoviedb.org。'
              '都查不到时用片名渐变海报。',
        ),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'tmdb-key',
              leading: const SetIcon(
                icon: Icons.key_rounded,
                color: Color(0xFF01B4E4),
              ),
              title: 'TMDB API Key',
              subtitle: _key.isEmpty ? '未填写 · 国内直连不通时留空即可' : '已填写 · 尾号 $tail',
              trailing: SbValueTrailing(_key.isEmpty ? '填写' : '修改'),
              onPressed: _editKey,
            ),
            SbSettingRow(
              debugLabel: 'cover-clear',
              leading: const SetIcon(icon: Icons.refresh_rounded),
              title: '清除封面缓存并重试',
              subtitle: '查不到的封面会缓存 24 小时；修改 Key 后可以立即重试',
              onPressed: _clearCoverCache,
            ),
          ],
        ),
      ],
    );
  }
}

class _TmdbKeySheet extends StatefulWidget {
  const _TmdbKeySheet({required this.initial, required this.onChanged});

  final String initial;
  final ValueChanged<String> onChanged;

  @override
  State<_TmdbKeySheet> createState() => _TmdbKeySheetState();
}

class _TmdbKeySheetState extends State<_TmdbKeySheet> {
  late final _controller = TextEditingController(text: widget.initial);
  final _input = FocusNode(debugLabel: 'tmdb-key-input');
  final _done = FocusNode(debugLabel: 'tmdb-key-done');
  bool _obscure = true;

  @override
  void dispose() {
    _controller.dispose();
    _input.dispose();
    _done.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_input.hasFocus && event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _done.requestFocus();
      return KeyEventResult.handled;
    }
    if (!_input.hasFocus && event.logicalKey == LogicalKeyboardKey.arrowUp) {
      _input.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SbSheetHeader(
            title: 'TMDB API Key',
            // 键盘弹出时收起说明，面板留在键盘上面
            lead: keyboard
                ? null
                : '免费申请：themoviedb.org/settings/api。国内直连不通时留空即可，'
                      '会直接使用豆瓣和 Bing。',
          ),
          SetTextField(
            controller: _controller,
            focusNode: _input,
            autofocus: true,
            obscure: _obscure,
            hint: '粘贴 TMDB v3 API Key（32 位）',
            textInputAction: TextInputAction.done,
            onChanged: widget.onChanged,
            onSubmitted: (_) => Navigator.of(context).pop(),
          ),
          const SizedBox(height: 28),
          Wrap(
            alignment: WrapAlignment.end,
            spacing: 16,
            runSpacing: 16,
            children: [
              SbButton(
                label: _obscure ? '显示' : '隐藏',
                icon: _obscure
                    ? Icons.visibility_outlined
                    : Icons.visibility_off_outlined,
                over: GlassOver.content,
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
              SbButton(
                label: '清空',
                over: GlassOver.content,
                onPressed: () {
                  _controller.clear();
                  widget.onChanged('');
                },
              ),
              SbButton(
                label: '完成',
                primary: true,
                focusNode: _done,
                over: GlassOver.content,
                onPressed: () => Navigator.of(context).pop(),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ─────────────────────────── 关于 ───────────────────────────

class _AboutPanel extends ConsumerStatefulWidget {
  const _AboutPanel();

  @override
  ConsumerState<_AboutPanel> createState() => _AboutPanelState();
}

class _AboutPanelState extends ConsumerState<_AboutPanel> {
  int _imageCacheBytes = 0;
  int _tempCacheBytes = 0;
  bool _loading = true;
  bool _clearing = false;
  String? _version;

  @override
  void initState() {
    super.initState();
    _calcCacheSize();
    _loadVersion();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (mounted) setState(() => _version = info.version);
    } catch (error) {
      debugPrint('读取应用版本失败: $error');
    }
  }

  Future<void> _calcCacheSize() async {
    setState(() => _loading = true);
    var imageBytes = 0;
    var tempBytes = 0;
    try {
      // 图片缓存（cached_network_image 使用 flutter_cache_manager）
      imageBytes = await _dirSize(await _imageCacheDirectory());
    } catch (error) {
      debugPrint('计算图片缓存失败: $error');
    }
    try {
      // 应用文档目录中的 Hive 临时文件（.lock）
      final docDir = await getApplicationDocumentsDirectory();
      final lockFiles = docDir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.lock'),
      );
      for (final f in lockFiles) {
        tempBytes += await f.length();
      }
    } catch (error) {
      debugPrint('计算临时文件失败: $error');
    }
    if (mounted) {
      setState(() {
        _imageCacheBytes = imageBytes;
        _tempCacheBytes = tempBytes;
        _loading = false;
      });
    }
  }

  Future<int> _dirSize(Directory dir) async {
    var total = 0;
    try {
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) total += await entity.length();
      }
    } catch (error) {
      debugPrint('遍历缓存目录失败: $error');
    }
    return total;
  }

  Future<Directory> _imageCacheDirectory() async {
    final temporary = await getTemporaryDirectory();
    return Directory(
      '${temporary.path}${Platform.pathSeparator}${AppImageCacheManager.key}',
    );
  }

  String _formatSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(1)} GB';
  }

  Future<void> _clearCache() async {
    setState(() => _clearing = true);
    try {
      // ResolvableCover 使用专用 CacheManager；只清它的目录，避免误删
      // video_player、插件或系统放在临时目录中的活跃文件。
      await AppImageCacheManager().emptyCache();
    } catch (error) {
      debugPrint('清除图片缓存失败: $error');
    }
    await _calcCacheSize();
    if (mounted) {
      setState(() => _clearing = false);
      SbToast.show('缓存已清除', icon: Icons.cleaning_services_outlined);
    }
  }

  @override
  Widget build(BuildContext context) {
    final update = ref.watch(appUpdateProvider.select((s) => s.supported));
    final total = _imageCacheBytes + _tempCacheBytes;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SetHeader(title: '关于', lead: 'StreamBox · 电视优先的影视播放器'),
        SetGroup(
          padding: const EdgeInsets.fromLTRB(30, 26, 30, 26),
          children: [
            _Kv([
              ('版本', _version == null ? '—' : 'v$_version'),
              ('片源', '苹果 CMS 接口；JAR 插件站点只在 Android 设备显示'),
              ('播放', '电脑使用 media_kit，手机和电视使用系统播放器'),
              ('界面', '1920 × 1080 设计画布，按屏幕等比缩放'),
            ]),
          ],
        ),
        if (update) ...[
          const SetGroupTitle('应用更新'),
          const SetGroup(children: [AppUpdateCard()]),
        ],
        const SetGroupTitle('存储'),
        SetGroup(
          children: [
            SbSettingRow(
              debugLabel: 'cache-clear',
              leading: const SetIcon(icon: Icons.cleaning_services_outlined),
              title: '图片缓存',
              subtitle: _loading
                  ? '正在计算缓存大小…'
                  : _imageCacheBytes > 0
                  ? '已占用 ${_formatSize(total)} · 图片 ${_formatSize(_imageCacheBytes)}'
                  : '已占用 ${_formatSize(total)}',
              disabled: _loading || _clearing,
              trailing: SbValueTrailing(
                _clearing ? '清除中…' : '清除缓存',
                chevron: false,
              ),
              onPressed: _clearing || _loading ? null : _clearCache,
            ),
          ],
        ),
        const SetGroupTitle('遥控器与键盘'),
        const Wrap(
          spacing: 12,
          runSpacing: 12,
          children: [
            SetKeycap('方向键', '移动焦点'),
            SetKeycap('OK', '选择'),
            SetKeycap('长按 OK / 菜单键', '片子的快捷操作'),
            SetKeycap('返回', '逐层返回，首页连按两次退出'),
            SetKeycap('菜单键', '当前页面的更多操作'),
            SetKeycap('数字键', '直播时直接换到对应台号'),
            SetKeycap('语音键 / 搜索键', '说出片名直接搜索'),
          ],
        ),
      ],
    );
  }
}

/// 关于页的键值表（`.kv`）
class _Kv extends StatelessWidget {
  const _Kv(this.rows);
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (var i = 0; i < rows.length; i++)
        Padding(
          padding: EdgeInsets.only(top: i == 0 ? 0 : 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                width: 96,
                child: Text(
                  rows[i].$1,
                  style: SbText.label.copyWith(
                    fontWeight: FontWeight.w400,
                    color: SbColors.text3,
                  ),
                ),
              ),
              const SizedBox(width: 30),
              Expanded(
                child: Text(
                  rows[i].$2,
                  style: SbText.label.copyWith(fontWeight: FontWeight.w400),
                ),
              ),
            ],
          ),
        ),
    ],
  );
}
