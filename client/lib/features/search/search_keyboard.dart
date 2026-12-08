part of 'search_screen.dart';

/// 输入框（`.search-field`）：84 高的玻璃胶囊，只显示，不可聚焦。键盘输入
/// 的首字母字距加宽；看结果时显示中文关键词。鼠标点一下打开中文输入。
class _SearchField extends StatelessWidget {
  const _SearchField({
    required this.text,
    required this.keyword,
    required this.hidden,
    required this.caretKey,
    required this.onTap,
  });

  final String text;

  /// 显示的是中文关键词（不是首字母）
  final bool keyword;

  /// 末尾还在飞的字母个数（先隐藏）
  final int hidden;
  final GlobalKey caretKey;
  final VoidCallback onTap;

  static const queryStyle = TextStyle(
    fontSize: 34,
    fontWeight: FontWeight.w600,
    letterSpacing: 2,
    color: SbColors.text,
    height: 1.2,
  );

  @override
  Widget build(BuildContext context) {
    final shown = text.substring(0, text.length - hidden);
    final tail = text.substring(text.length - hidden);
    return Semantics(
      textField: true,
      label: '搜索',
      value: text,
      child: GestureDetector(
        onTap: onTap,
        child: MouseRegion(
          cursor: SystemMouseCursors.text,
          child: Glass(
            height: 84,
            radius: 42,
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 30),
            child: Row(
              children: [
                const Icon(
                  Icons.search_rounded,
                  size: 32,
                  color: SbColors.text2,
                ),
                const SizedBox(width: 18),
                if (text.isNotEmpty)
                  Flexible(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(text: shown),
                          if (tail.isNotEmpty)
                            TextSpan(
                              text: tail,
                              style: const TextStyle(color: Color(0x00FFFFFF)),
                            ),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: keyword
                          ? queryStyle.copyWith(letterSpacing: 0)
                          : queryStyle,
                    ),
                  ),
                Padding(
                  padding: EdgeInsets.only(
                    left: text.isEmpty ? 0 : 4,
                    right: 12,
                  ),
                  child: _Caret(key: caretKey),
                ),
                if (text.isEmpty)
                  const Expanded(
                    child: Text(
                      '输入片名首字母，如 XHLX',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontSize: 26, color: SbColors.text3),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 闪烁的光标（1.05 秒一个周期）。减少动态效果或页面不可见时常亮。
class _Caret extends StatefulWidget {
  const _Caret({super.key});

  @override
  State<_Caret> createState() => _CaretState();
}

class _CaretState extends State<_Caret> {
  Timer? _timer;
  bool _on = true;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final blink =
        TickerMode.valuesOf(context).enabled && !context.sbReduceMotion;
    if (blink && _timer == null) {
      _timer = Timer.periodic(const Duration(milliseconds: 525), (_) {
        if (mounted) setState(() => _on = !_on);
      });
    } else if (!blink && _timer != null) {
      _timer!.cancel();
      _timer = null;
      _on = true;
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Opacity(
    opacity: _on ? 1 : 0,
    child: Container(
      width: 3,
      height: 40,
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(2),
      ),
    ),
  );
}

/// 屏幕键盘（`.kbd`）：一块玻璃里 6 列的键。字母和数字 6 行，下面是
/// 「清空 / 删除」和「中文输入 / 手机输入」，有系统语音识别时最后一行再加
/// 「语音输入」。方向键在键盘里按格子走（[_Keys.move]）。
class _SearchKeyboard extends StatelessWidget {
  const _SearchKeyboard({
    required this.nodes,
    required this.voice,
    required this.onKey,
    required this.onMove,
    required this.onFocus,
    required this.autofocusFirst,
  });

  final List<FocusNode> nodes;

  /// 显示「语音输入」键
  final bool voice;
  final ValueChanged<int> onKey;
  final KeyEventResult Function(int index, KeyEvent event) onMove;
  final void Function(int index, bool focused) onFocus;
  final bool autofocusFirst;

  static const _gap = 8.0;

  Widget _key(int i, {IconData? icon, String? label}) => _KeyCap(
    node: nodes[i],
    label: label ?? _Keys.letters[i],
    icon: icon,
    wide: label != null,
    autofocus: i == 0 && autofocusFirst,
    onPressed: () => onKey(i),
    onKeyEvent: (_, e) => onMove(i, e),
    onFocusChange: (f) => onFocus(i, f),
  );

  Widget _row(List<Widget> keys) => Row(
    children: [
      for (var i = 0; i < keys.length; i++) ...[
        if (i > 0) const SizedBox(width: _gap),
        Expanded(child: keys[i]),
      ],
    ],
  );

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[
      for (var r = 0; r < 6; r++)
        _row([for (var c = 0; c < 6; c++) _key(r * 6 + c)]),
      _row([
        _key(_Keys.clear, label: '清空', icon: Icons.clear_all_rounded),
        _key(_Keys.delete, label: '删除', icon: Icons.backspace_outlined),
      ]),
      _row([
        _key(_Keys.ime, label: '中文输入', icon: Icons.keyboard_alt_outlined),
        _key(_Keys.phone, label: '手机输入', icon: Icons.phone_iphone_rounded),
        if (voice)
          _key(_Keys.voice, label: '语音输入', icon: Icons.mic_none_rounded),
      ]),
    ];
    return Glass(
      radius: 40,
      padding: const EdgeInsets.all(14),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < rows.length; i++) ...[
            if (i > 0) const SizedBox(height: _gap),
            rows[i],
          ],
        ],
      ),
    );
  }
}

/// 一个键（`.key`）：平时只有字，聚焦时变成亮白玻璃并放大 1.12。
class _KeyCap extends StatelessWidget {
  const _KeyCap({
    required this.node,
    required this.label,
    required this.onPressed,
    required this.onKeyEvent,
    required this.onFocusChange,
    this.icon,
    this.wide = false,
    this.autofocus = false,
  });

  final FocusNode node;
  final String label;
  final IconData? icon;
  final bool wide;

  final bool autofocus;
  final VoidCallback onPressed;
  final KeyEventResult Function(FocusNode, KeyEvent) onKeyEvent;
  final ValueChanged<bool> onFocusChange;

  static const _lit = BoxDecoration(
    borderRadius: BorderRadius.all(Radius.circular(22)),
    gradient: LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xF7FFFFFF), Color(0xE6ECF0F6)],
    ),
    boxShadow: [
      BoxShadow(
        color: Color(0x99000000),
        offset: Offset(0, 22),
        blurRadius: 50,
        spreadRadius: -14,
      ),
      BoxShadow(color: Color(0xB3FFFFFF), spreadRadius: 1),
      BoxShadow(color: Color(0x29FFFFFF), blurRadius: 46),
    ],
  );

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      child: TvFocusable(
        focusNode: node,
        autofocus: autofocus,
        ensureVisibleOnFocus: false,
        onActivate: onPressed,
        onKeyEvent: onKeyEvent,
        onFocusChange: onFocusChange,
        builder: (context, focused) {
          final dur = context.sbDur(SbMotion.focus);
          final fg = focused ? SbColors.ink : SbColors.text2;
          return SbFocusScale(
            focused: focused,
            scale: 1.12,
            child: SizedBox(
              height: 66,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  AnimatedOpacity(
                    opacity: focused ? 1 : 0,
                    duration: dur,
                    curve: SbMotion.ease,
                    child: const DecoratedBox(decoration: _lit),
                  ),
                  Center(
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (icon != null) ...[
                          Icon(icon, size: 26, color: fg),
                          const SizedBox(width: 10),
                        ],
                        AnimatedDefaultTextStyle(
                          duration: dur,
                          style: DefaultTextStyle.of(context).style.merge(
                            TextStyle(
                              fontSize: wide ? 24 : 30,
                              fontWeight: FontWeight.w600,
                              color: fg,
                            ),
                          ),
                          child: Text(label, maxLines: 1),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 键盘下面的提示（`.voice-tip`）：有系统语音识别时提示语音键，否则提示
/// 电脑键盘和遥控器数字键
class _KeyboardTip extends StatelessWidget {
  const _KeyboardTip({required this.voice});

  final bool voice;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      children: [
        Icon(
          voice ? Icons.mic_none_rounded : Icons.keyboard_outlined,
          size: 28,
          color: SbColors.text2,
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            voice ? '按遥控器上的语音键，直接说片名' : '电脑键盘和遥控器数字键也能直接输入',
            style: const TextStyle(fontSize: 22, color: SbColors.text2),
          ),
        ),
      ],
    ),
  );
}

/// 字母从键盘「跳」进输入框（0.38 秒）
class _FlyLayer extends StatefulWidget {
  const _FlyLayer({super.key});

  @override
  State<_FlyLayer> createState() => _FlyLayerState();
}

class _Flight {
  _Flight(this.letter, this.from, this.to, this.style, this.controller);
  final String letter;
  final Offset from;
  final Offset to;
  final TextStyle style;
  final AnimationController controller;
}

class _FlyLayerState extends State<_FlyLayer> with TickerProviderStateMixin {
  final _flights = <_Flight>[];

  static const _curve = Cubic(0.215, 0.61, 0.355, 1); // power3.out

  void launch(
    String letter,
    Offset from,
    Offset to,
    TextStyle style,
    VoidCallback landed,
  ) {
    final c = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 380),
    );
    final f = _Flight(letter, from, to, style, c);
    c.addStatusListener((s) {
      if (s != AnimationStatus.completed) return;
      if (mounted) setState(() => _flights.remove(f));
      c.dispose();
      landed();
    });
    setState(() => _flights.add(f));
    c.forward();
  }

  @override
  void dispose() {
    for (final f in _flights) {
      f.controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_flights.isEmpty) return const SizedBox.shrink();
    return IgnorePointer(
      child: Stack(
        children: [
          for (final f in _flights)
            AnimatedBuilder(
              animation: f.controller,
              builder: (context, child) {
                final t = _curve.transform(f.controller.value);
                final p = Offset.lerp(f.from, f.to, t)!;
                return Positioned(
                  left: p.dx,
                  top: p.dy,
                  child: Transform.scale(scale: 1.2 - .2 * t, child: child),
                );
              },
              child: Text(f.letter, style: f.style),
            ),
        ],
      ),
    );
  }
}
