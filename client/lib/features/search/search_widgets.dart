part of 'search_screen.dart';

/// 右侧小标题（`.hot h3`）：22 / 600 三级文字，可带一段说明
class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child, this.note});

  final String title;
  final String? note;
  final Widget child;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text.rich(
        TextSpan(
          text: title,
          children: [
            if (note != null)
              TextSpan(
                text: '    $note',
                style: const TextStyle(fontWeight: FontWeight.w500),
              ),
          ],
        ),
        style: const TextStyle(
          fontSize: 22,
          fontWeight: FontWeight.w600,
          color: SbColors.text3,
        ),
      ),
      const SizedBox(height: 18),
      child,
    ],
  );
}

/// 热搜 / 联想的一行（`.hot-item`）：72 高，左边序号或图标，片名，右边说明。
/// 聚焦时白底深字、放大 1.03。
class _HotRow extends StatelessWidget {
  const _HotRow({
    required this.node,
    required this.lead,
    required this.title,
    required this.trailing,
    required this.onPressed,
    required this.onFocus,
    this.onPlay,
    this.onMenu,
  });

  final FocusNode node;
  final Widget Function(bool focused) lead;
  final String title;
  final Widget Function(bool focused) trailing;
  final VoidCallback onPressed;
  final VoidCallback onFocus;
  final VoidCallback? onPlay;
  final VoidCallback? onMenu;

  @override
  Widget build(BuildContext context) => SbRevealOnFocus(
    padStart: 20,
    padEnd: 60,
    child: SbFocusRow(
      focusNode: node,
      height: 72,
      radius: 22,
      ensureVisible: false,
      onPressed: onPressed,
      onPlay: onPlay,
      onMenu: onMenu,
      onFocusChange: (f) {
        if (f) onFocus();
      },
      builder: (context, focused) => Row(
        children: [
          SizedBox(width: 34, child: Center(child: lead(focused))),
          const SizedBox(width: 22),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 30, fontWeight: FontWeight.w600),
            ),
          ),
          const SizedBox(width: 22),
          trailing(focused),
        ],
      ),
    ),
  );
}

class _SkeletonRow extends StatelessWidget {
  const _SkeletonRow();

  @override
  Widget build(BuildContext context) => Container(
    height: 72,
    decoration: BoxDecoration(
      color: SbColors.faint,
      borderRadius: BorderRadius.circular(22),
    ),
  );
}

/// 结果还没到时的骨架卡片
class _SkeletonGrid extends StatelessWidget {
  const _SkeletonGrid({required this.compact});
  final bool compact;

  @override
  Widget build(BuildContext context) => ClipRect(
    child: Padding(
      padding: compact
          ? const EdgeInsets.only(top: 30)
          : const EdgeInsets.fromLTRB(40, 30, 96, 0),
      child: Wrap(
        spacing: compact ? 24 : 40,
        runSpacing: compact ? 40 : 82,
        children: [for (var i = 0; i < 8; i++) const SbSkeletonCard()],
      ),
    ),
  );
}

/// 结果区顶部的关键词（`.chip.kw`）：按 OK 清除关键词，回到键盘
class _KeywordChip extends StatelessWidget {
  const _KeywordChip({
    required this.keyword,
    required this.node,
    required this.onPressed,
  });

  final String keyword;
  final FocusNode node;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Semantics(
    label: '清除关键词 $keyword',
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 900),
      child: SbChip(
        label: keyword,
        icon: Icons.search_rounded,
        height: 60,
        fontSize: 26,
        focusNode: node,
        onPressed: onPressed,
        trailing: Builder(
          builder: (context) {
            final fg = IconTheme.of(context).color ?? SbColors.text;
            final focused = fg == SbColors.ink;
            return Container(
              width: 30,
              height: 30,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: focused
                    ? const Color(0x1F0D1016)
                    : const Color(0x29FFFFFF),
              ),
              child: Icon(Icons.close_rounded, size: 20, color: fg),
            );
          },
        ),
      ),
    ),
  );
}

/// 各站点进度（`.sites`）：「正在搜索 3/8 个站点」+ 每个站点的状态点、名字、
/// 返回条数或「超时 / 失败」。一行放不下的折成「等 N 个」。
class _SiteLine extends StatelessWidget {
  const _SiteLine({
    required this.sites,
    required this.completed,
    required this.total,
    required this.pending,
    this.lead,
  });

  final List<SearchSiteStatus> sites;
  final int completed;
  final int total;
  final bool pending;

  /// 换掉按站点数说的开头（私人服务器只有一台，不说「个站点」）
  final String? lead;

  static const _style = TextStyle(fontSize: 22, color: SbColors.text2);

  String get _lead =>
      lead ??
      (total == 0
          ? '正在准备搜索'
          : pending && completed < total
          ? '正在搜索 $completed/$total 个站点'
          : '$total 个站点已搜完');

  static String? _note(SearchSiteStatus s) => switch (s.state) {
    SearchSiteState.waiting => null,
    SearchSiteState.done => '${s.count}',
    SearchSiteState.timeout => '超时',
    SearchSiteState.failed => '失败',
  };

  @override
  Widget build(BuildContext context) {
    // 没有站点时下面的状态说明已经讲清楚了，这一行不再重复
    if (total == 0 && !pending) return const SizedBox.shrink();
    final scaler = MediaQuery.textScalerOf(context);
    double measure(String text, TextStyle style) {
      final tp = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = tp.width;
      tp.dispose();
      return w;
    }

    final base = DefaultTextStyle.of(context).style.merge(_style);
    final lead = base.merge(
      const TextStyle(fontWeight: FontWeight.w600, color: SbColors.text),
    );
    final bold = base.merge(const TextStyle(fontWeight: FontWeight.w700));
    return LayoutBuilder(
      builder: (context, c) {
        final children = <Widget>[Text(_lead, style: lead)];
        var used = measure(_lead, lead);
        var shown = 0;
        final reserve = measure('等 99 个', base) + 24;
        for (final s in sites) {
          final note = _note(s);
          final w =
              24 +
              10 +
              10 +
              measure(s.name, base) +
              (note == null ? 0 : 10 + measure(note, bold));
          final last = shown == sites.length - 1;
          if (used + w > c.maxWidth - (last ? 0 : reserve)) break;
          used += w;
          shown++;
          children.add(_site(s, note));
        }
        if (shown < sites.length) {
          children.add(Text('等 ${sites.length - shown} 个', style: _style));
        }
        return Wrap(
          spacing: 24,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: children,
        );
      },
    );
  }

  Widget _site(SearchSiteStatus s, String? note) {
    final bad =
        s.state == SearchSiteState.failed || s.state == SearchSiteState.timeout;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SbDot(
          tone: s.state == SearchSiteState.waiting
              ? SbDotTone.warn
              : bad
              ? SbDotTone.bad
              : SbDotTone.ok,
          pulse: s.state == SearchSiteState.waiting,
        ),
        const SizedBox(width: 10),
        Text(s.name, style: _style),
        if (note != null) ...[
          const SizedBox(width: 10),
          Text(
            note,
            style: _style.copyWith(
              color: bad ? SbColors.bad : SbColors.text,
              fontWeight: bad ? FontWeight.w500 : FontWeight.w700,
            ),
          ),
        ],
      ],
    );
  }
}

/// 右侧内容换了（输入、联想、结果）时上浮淡入（0.3 秒），不重建子树，焦点
/// 不会因为动画丢失。
class _Rise extends StatefulWidget {
  const _Rise({required this.trigger, required this.child});

  final Object trigger;
  final Widget child;

  @override
  State<_Rise> createState() => _RiseState();
}

class _RiseState extends State<_Rise> with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: 1,
  );

  @override
  void didUpdateWidget(_Rise old) {
    super.didUpdateWidget(old);
    if (old.trigger != widget.trigger && !context.sbReduceMotion) {
      _c.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    // 结构始终不变（动画结束后也包着 Opacity / Transform），子树不会被重建
    builder: (context, child) {
      final t = _c.value >= 1 ? 1.0 : SbMotion.expoOut.transform(_c.value);
      return Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 24 * (1 - t)),
          child: child,
        ),
      );
    },
    child: widget.child,
  );
}

/// 中文输入（`imeSheet`）：真正的输入框，电视上弹出系统输入法。确认键搜索
/// 所有站点；返回键关闭。
class _ImeSheet extends StatefulWidget {
  const _ImeSheet({required this.initial, required this.scope});
  final String initial;

  /// 搜索的范围：所有站点 / 这台服务器
  final String scope;

  @override
  State<_ImeSheet> createState() => _ImeSheetState();
}

class _ImeSheetState extends State<_ImeSheet> {
  late final _controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection.collapsed(offset: widget.initial.length);
  final _input = FocusNode(debugLabel: 'search-input');
  final _submit = FocusNode(debugLabel: 'search-submit');

  @override
  void initState() {
    super.initState();
    _input.addListener(_rebuild);
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _input.removeListener(_rebuild);
    _controller.dispose();
    _input.dispose();
    _submit.dispose();
    super.dispose();
  }

  void _go() {
    final v = _controller.text.trim();
    if (v.isEmpty) {
      SbToast.show(
        '先输入片名',
        icon: Icons.keyboard_alt_outlined,
        tone: SbTone.neutral,
      );
      _input.requestFocus();
      return;
    }
    Navigator.of(context).pop(v);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (_input.hasFocus && e.logicalKey == LogicalKeyboardKey.arrowDown) {
      _submit.requestFocus();
      return KeyEventResult.handled;
    }
    if (_submit.hasFocus && e.logicalKey == LogicalKeyboardKey.arrowUp) {
      _input.requestFocus();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final focused = _input.hasFocus;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(
          title: '中文输入',
          lead: '电视上会弹出系统输入法。输入完整片名，搜索${widget.scope}。',
        ),
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _onKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AnimatedContainer(
                duration: context.sbDur(SbMotion.focus),
                height: 88,
                padding: const EdgeInsets.symmetric(horizontal: 34),
                alignment: Alignment.centerLeft,
                decoration: BoxDecoration(
                  color: const Color(0x1AFFFFFF),
                  borderRadius: BorderRadius.circular(44),
                  border: Border.all(
                    color: focused ? Colors.white : const Color(0x38FFFFFF),
                    width: focused ? 3 : 1.5,
                  ),
                  boxShadow: focused
                      ? const [
                          BoxShadow(color: Color(0x24FFFFFF), blurRadius: 40),
                        ]
                      : null,
                ),
                child: TextField(
                  controller: _controller,
                  focusNode: _input,
                  autofocus: true,
                  textInputAction: TextInputAction.search,
                  cursorColor: Colors.white,
                  style: const TextStyle(
                    fontSize: 34,
                    fontWeight: FontWeight.w600,
                    color: SbColors.text,
                  ),
                  decoration: const InputDecoration.collapsed(
                    hintText: '输入完整片名',
                    hintStyle: TextStyle(
                      fontSize: 34,
                      fontWeight: FontWeight.w500,
                      color: SbColors.text3,
                    ),
                  ),
                  onSubmitted: (_) => _go(),
                ),
              ),
              const SizedBox(height: 18),
              SbOptionRow(
                focusNode: _submit,
                icon: Icons.search_rounded,
                title: '搜索${widget.scope}',
                showCheck: false,
                onPressed: _go,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// 手机：系统键盘的输入框
class _CompactField extends StatelessWidget {
  const _CompactField({
    required this.controller,
    required this.node,
    required this.hint,
    required this.onSubmit,
    required this.onClear,
  });

  final TextEditingController controller;
  final FocusNode node;
  final String hint;
  final ValueChanged<String> onSubmit;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, node]),
      builder: (context, _) {
        final focused = node.hasFocus;
        return AnimatedContainer(
          duration: context.sbDur(SbMotion.focus),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(42),
            border: Border.all(
              color: focused ? Colors.white : const Color(0x00FFFFFF),
              width: 3,
            ),
          ),
          child: Glass(
            height: 84,
            radius: 42,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.only(left: 30, right: 14),
            child: Row(
              children: [
                const Icon(
                  Icons.search_rounded,
                  size: 32,
                  color: SbColors.text2,
                ),
                const SizedBox(width: 18),
                Expanded(
                  child: TextField(
                    controller: controller,
                    focusNode: node,
                    textInputAction: TextInputAction.search,
                    cursorColor: Colors.white,
                    style: const TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w600,
                      color: SbColors.text,
                    ),
                    decoration: InputDecoration.collapsed(
                      hintText: hint,
                      hintStyle: const TextStyle(
                        fontSize: 28,
                        color: SbColors.text3,
                      ),
                    ),
                    onSubmitted: onSubmit,
                  ),
                ),
                if (controller.text.isNotEmpty)
                  SbRoundButton(
                    icon: Icons.close_rounded,
                    size: 56,
                    tooltip: '清除',
                    debugLabel: 'search-text-clear',
                    onPressed: onClear,
                  ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// 搜索范围的说明（WebDAV 只搜根目录）
class _ScopeNote extends StatelessWidget {
  const _ScopeNote(this.text);
  final String text;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.info_outline_rounded, size: 28, color: SbColors.text2),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            text,
            style: const TextStyle(fontSize: 22, color: SbColors.text2),
          ),
        ),
      ],
    ),
  );
}

/// 空 / 出错状态放在内容区上方（设计稿 `.empty` 距顶 200），不垂直居中
class _TopState extends StatelessWidget {
  const _TopState({required this.padding, required this.child});
  final EdgeInsets padding;
  final Widget child;

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    clipBehavior: Clip.none,
    padding: padding,
    child: child,
  );
}
