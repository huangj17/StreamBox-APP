part of 'source_manage_page.dart';

/// 状态圆点 + 文字（`.set-row .s` 里的 `.dot`）。[tone] 为空时是中性灰点。
///
/// 不用脉冲动画：「检测全部」时几十行同时检测，低端电视上每行一个循环动画太重。
class _StatusLabel extends StatelessWidget {
  const _StatusLabel(this.label, {this.tone});

  final String label;
  final SbDotTone? tone;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (tone == null)
        Container(
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: DefaultTextStyle.of(context).style.color ?? SbColors.text3,
            shape: BoxShape.circle,
          ),
        )
      else
        SbDot(tone: tone!),
      const SizedBox(width: 10),
      Flexible(
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
      ),
    ],
  );
}

/// 片源健康状态：可用（绿点）/ 等待检测、检测中（黄点）/ 不可用（红点）/ 待验证（灰点）
class SourceHealthBadge extends StatelessWidget {
  final SourceHealth health;

  /// 在状态后面接上测速结果（「可用 · 接口 0.3 秒 · 起播 0.8 秒」）
  final bool speed;

  const SourceHealthBadge(this.health, {super.key, this.speed = false});

  @override
  Widget build(BuildContext context) {
    final (label, tone) = switch (health.status) {
      SourceHealthStatus.queued => ('等待检测', SbDotTone.warn),
      SourceHealthStatus.checking => ('检测中', SbDotTone.warn),
      SourceHealthStatus.available => ('可用', SbDotTone.ok),
      SourceHealthStatus.unavailable => ('不可用', SbDotTone.bad),
      SourceHealthStatus.unverified => ('待验证', null),
    };
    final timing = speed
        ? sourceSpeedText(health, short: context.design.compact)
        : null;
    return _StatusLabel(
      timing == null ? label : '$label · $timing',
      tone: tone,
    );
  }
}

/// 测速结果「接口 0.3 秒 · 起播 0.8 秒」，没测出耗时（不可用、检测中）时为空。
/// [short] 只留一项，手机上一行放不下两项：有起播耗时就只显示起播。
String? sourceSpeedText(SourceHealth health, {bool short = false}) {
  if (health.status != SourceHealthStatus.available &&
      health.status != SourceHealthStatus.unverified) {
    return null;
  }
  String seconds(Duration time) {
    final s = time.inMilliseconds / 1000;
    if (s >= 10) return '${s.round()} 秒';
    return '${s < 0.1 ? '0.1' : s.toStringAsFixed(1)} 秒';
  }

  final api = health.apiTime;
  final start = health.startTime;
  final parts = [
    if (api != null && !(short && start != null)) '接口 ${seconds(api)}',
    if (start != null) '起播 ${seconds(start)}',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// 站点图标块的颜色：按片源身份固定取色（原型 `.src-ic`）
const _siteColors = [
  Color(0xFF4B8DFF),
  Color(0xFF8A6BFF),
  Color(0xFF2FB58A),
  Color(0xFFFF7A59),
  Color(0xFFE2A93B),
  Color(0xFFE05D9A),
  Color(0xFF3FB6C9),
];

Color _siteColor(Site site) {
  var h = 0;
  for (final c in site.identity.codeUnits) {
    h = (h * 31 + c) & 0x7fffffff;
  }
  return _siteColors[h % _siteColors.length];
}

String _siteLetter(Site site) {
  final name = site.name.trim();
  return name.isEmpty ? '?' : String.fromCharCode(name.runes.first);
}

class _WarehousePicker extends StatelessWidget {
  final List<Warehouse> warehouses;
  final String? selectedUrl;
  final String? loadingUrl;
  final void Function(String url) onSelect;

  const _WarehousePicker({
    required this.warehouses,
    required this.selectedUrl,
    this.loadingUrl,
    required this.onSelect,
  });

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('选择仓库', style: SbText.label),
        const SizedBox(height: 14),
        Wrap(
          spacing: 14,
          runSpacing: 14,
          children: [
            for (var index = 0; index < warehouses.length; index++)
              SbChip(
                key: ValueKey(warehouses[index].url),
                label: warehouses[index].url == loadingUrl
                    ? '加载中…'
                    : warehouses[index].name.isEmpty
                    ? '仓库 ${index + 1}'
                    : warehouses[index].name,
                on: warehouses[index].url == selectedUrl,
                over: GlassOver.content,
                debugLabel: 'source-warehouse-$index',
                onPressed: () => onSelect(warehouses[index].url),
              ),
          ],
        ),
      ],
    );
  }
}

/// 添加配置源面板：输入地址 → 「添加」。返回输入的地址（取消为 null）。
class _AddSourceSheet extends StatefulWidget {
  const _AddSourceSheet();
  @override
  State<_AddSourceSheet> createState() => _AddSourceSheetState();
}

class _AddSourceSheetState extends State<_AddSourceSheet> {
  final _controller = TextEditingController();
  final _inputFocus = FocusNode(debugLabel: 'add-source-input');
  final _cancelFocus = FocusNode(debugLabel: 'add-source-cancel');
  final _confirmFocus = FocusNode(debugLabel: 'add-source-confirm');
  String? _error;

  @override
  void dispose() {
    _inputFocus.dispose();
    _cancelFocus.dispose();
    _confirmFocus.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _confirm() {
    final url = _controller.text.trim();
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      setState(() => _error = '请输入完整的 http:// 或 https:// 地址');
      _inputFocus.requestFocus();
      return;
    }
    Navigator.pop(context, url);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (_inputFocus.hasFocus &&
        event.logicalKey == LogicalKeyboardKey.arrowDown) {
      _confirmFocus.requestFocus();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.arrowUp &&
        (_confirmFocus.hasFocus || _cancelFocus.hasFocus)) {
      _inputFocus.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    // 手机键盘弹出时收起说明：面板居中显示，变矮才能留在键盘上面
    final keyboard = MediaQuery.viewInsetsOf(context).bottom > 0;
    return Focus(
      key: const ValueKey('source-add-sheet'),
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SbSheetHeader(
            title: '添加配置源',
            lead: keyboard ? null : '支持 CMS 接口、TVBox 配置和 OuonnkiTV 片源列表',
          ),
          SetTextField(
            controller: _controller,
            focusNode: _inputFocus,
            autofocus: true,
            hint: 'https://example.com/config.json',
            error: _error,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.done,
            onSubmitted: (_) => _confirm(),
          ),
          const SizedBox(height: 28),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              SbButton(
                label: '取消',
                focusNode: _cancelFocus,
                over: GlassOver.content,
                onPressed: () => Navigator.pop(context),
              ),
              const SizedBox(width: 20),
              SbButton(
                label: '添加',
                icon: Icons.add_rounded,
                primary: true,
                focusNode: _confirmFocus,
                over: GlassOver.content,
                onPressed: _confirm,
              ),
            ],
          ),
        ],
      ),
    );
  }
}
