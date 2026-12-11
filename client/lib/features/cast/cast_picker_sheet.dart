import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/cast/cast_settings.dart';
import '../../data/cast/dlna_device.dart';
import '../../data/cast/ssdp_discovery.dart';
import '../../ui/controls.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';

/// 找设备用的搜索（测试里换成假的）
final castDiscoveryFactoryProvider = Provider<CastDiscovery Function()>(
  (_) => CastDiscovery.new,
);

/// 「投屏」：在局域网里找电视，选好返回那台设备（同时记住它，下次先问它）。
/// 没选时返回 null。
Future<DlnaRenderer?> showCastPicker(BuildContext context) =>
    showSbSheet<DlnaRenderer>(
      context,
      width: 860,
      builder: (_) => const _CastPicker(),
    );

class _CastPicker extends ConsumerStatefulWidget {
  const _CastPicker();

  @override
  ConsumerState<_CastPicker> createState() => _CastPickerState();
}

class _CastPickerState extends ConsumerState<_CastPicker> {
  late final CastDiscovery _discovery;

  @override
  void initState() {
    super.initState();
    _discovery = ref.read(castDiscoveryFactoryProvider)();
    _discovery.addListener(_changed);
    _discovery.start(remembered: ref.read(castSettingsProvider).lastDevice);
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _discovery.removeListener(_changed);
    _discovery.dispose();
    super.dispose();
  }

  void _pick(DlnaRenderer r) {
    ref.read(castSettingsProvider).rememberDevice(r.location, r.name);
    Navigator.of(context, rootNavigator: true).pop(r);
  }

  @override
  Widget build(BuildContext context) {
    final found = _discovery.renderers;
    final searching = _discovery.searching;
    final last = ref.read(castSettingsProvider).lastDevice;
    Widget text(String s) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Text(s, style: SbText.sub.copyWith(height: 1.5)),
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(
          title: '投屏到电视',
          lead: '电视要和这台设备连在同一个 Wi-Fi 上。电视上打开 StreamBox，或者用电视自带的投屏接收。',
          trailing: searching
              ? const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(strokeWidth: 3),
                )
              : null,
        ),
        if (found.isEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                text(searching ? '正在找设备…' : '还没有找到可以投屏的设备。'),
                if (!searching) ...[
                  text('· 电视上的 StreamBox 要开着（设置 › 播放 › 允许投屏到这台电视）'),
                  text('· 电视自带投屏一般叫「无线投屏」「多屏互动」或 DLNA，打开后再试'),
                  if (defaultTargetPlatform == TargetPlatform.windows)
                    text('· Windows 弹出防火墙询问时，允许 StreamBox 访问专用网络'),
                  if (defaultTargetPlatform == TargetPlatform.iOS)
                    text('· iPhone 要在「设置 › 隐私与安全性 › 本地网络」里打开 StreamBox'),
                ],
              ],
            ),
          )
        else
          SbOptionList(
            scroll: true,
            children: [
              for (final (i, r) in found.indexed)
                SbOptionRow(
                  key: ValueKey('cast-device-${r.udn}'),
                  autofocus: i == 0,
                  icon: r.isStreamBox ? Icons.tv_rounded : Icons.cast_rounded,
                  title: r.name,
                  subtitle: _subtitle(r, last),
                  debugLabel: 'cast-device-$i',
                  showCheck: false,
                  onPressed: () => _pick(r),
                ),
            ],
          ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerLeft,
          child: SbButton(
            key: const ValueKey('cast-refresh'),
            icon: Icons.refresh_rounded,
            label: '重新搜索',
            autofocus: found.isEmpty,
            onPressed: searching ? null : _discovery.refresh,
          ),
        ),
      ],
    );
  }

  static String _subtitle(DlnaRenderer r, Uri? last) {
    final parts = <String>[
      if (r.isStreamBox)
        'StreamBox 接收端，格式支持最全'
      else if ('${r.manufacturer} ${r.model}'.trim().isNotEmpty)
        '${r.manufacturer} ${r.model}'.trim(),
      r.host,
      if (r.location == last) '上次投过',
    ];
    return parts.join(' · ');
  }
}
