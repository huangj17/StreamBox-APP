import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/ui/appearance.dart';
import 'package:streambox/ui/glass.dart';
import 'package:streambox/widgets/tv_focus.dart';

import 'support/sb_harness.dart';

class _Probe extends StatefulWidget {
  const _Probe();
  @override
  State<_Probe> createState() => _ProbeState();
  static int created = 0;
}

class _ProbeState extends State<_Probe> {
  @override
  void initState() {
    super.initState();
    _Probe.created++;
  }

  @override
  Widget build(BuildContext context) => TvFocusable(
    autofocus: true,
    debugLabel: 'probe',
    onActivate: () {},
    builder: (_, f) => SizedBox(width: 100, height: 40, child: Text('$f')),
  );
}

void main() {
  testWidgets('glass keeps its content across fx and lit changes', (t) async {
    useTvScreen(t);
    final lit = ValueNotifier(false);
    await t.pumpWidget(
      ProviderScope(
        overrides: sbTestOverrides(fx: FxSetting.full),
        child: sbTestApp(
          home: Scaffold(
            body: Center(
              child: ValueListenableBuilder<bool>(
                valueListenable: lit,
                builder: (_, l, _) => Glass(
                  lit: l,
                  width: 300,
                  height: 100,
                  child: const _Probe(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await t.pump(const Duration(milliseconds: 500));
    expect(_Probe.created, 1);
    final c = ProviderScope.containerOf(t.element(find.byType(Scaffold)));
    // 换档（含进出「流畅」档）、点亮 / 熄灭都不能重建玻璃里的内容，否则焦点会丢
    for (final fx in [FxSetting.mid, FxSetting.lite, FxSetting.full]) {
      c.read(appearanceProvider.notifier).setFx(fx);
      await t.pump(const Duration(milliseconds: 500));
      expect(_Probe.created, 1, reason: '切到 $fx');
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'probe');
    }
    for (final l in [true, false]) {
      lit.value = l;
      await t.pump(const Duration(milliseconds: 500));
      expect(_Probe.created, 1, reason: 'lit=$l');
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'probe');
    }
  });
}
