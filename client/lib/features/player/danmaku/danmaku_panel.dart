import 'dart:async';

import 'package:flutter/material.dart';

import '../../../data/local/danmaku_settings.dart';
import '../../../ui/controls.dart';
import '../../../ui/overlays.dart';
import '../../../ui/tokens.dart';
import 'danmaku_controller.dart';

/// 播放器底栏、播放设置里的弹幕图标
IconData danmakuIcon(bool on) =>
    on ? Icons.chat_outlined : Icons.speaker_notes_off_outlined;

/// 播放器里的弹幕抽屉（公共播放器和私人服务器播放器共用）：开关、这一集
/// 匹配到的弹幕（没找到、出错时可以重新查找）、显示区域 / 不透明度 / 字号 /
/// 速度。显示方式按一下换下一档，画面上立即生效。
class DanmakuPanel extends StatelessWidget {
  const DanmakuPanel({super.key, required this.controller});

  final DanmakuController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final s = controller.settings;
      final on = s.enabled;
      final status = controller.status;
      final canRetry =
          status == DanmakuStatus.failed || status == DanmakuStatus.empty;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SbDrawerHeader(title: '弹幕', note: '按片名和集数自动匹配'),
          SbOptionList(
            scroll: true,
            children: [
              _DanmakuSwitchRow(
                key: const ValueKey('danmaku-toggle'),
                value: on,
                subtitle: on ? controller.label : '打开后查找这一集的弹幕',
                onPressed: () => s.enabled = !on,
              ),
              if (on) ...[
                SbOptionRow(
                  key: const ValueKey('danmaku-source'),
                  debugLabel: 'danmaku:source',
                  icon: switch (status) {
                    DanmakuStatus.failed => Icons.error_outline_rounded,
                    DanmakuStatus.ready => Icons.movie_filter_outlined,
                    _ => Icons.manage_search_rounded,
                  },
                  title: '这一集的弹幕',
                  subtitle: controller.detail,
                  showCheck: false,
                  trailing: canRetry
                      ? const SbValueTrailing('重新查找', chevron: false)
                      : null,
                  onPressed: canRetry
                      ? () => unawaited(controller.retry())
                      : null,
                ),
                _cycle(
                  'area',
                  Icons.height_rounded,
                  '显示区域',
                  DanmakuSettings.areas,
                  s.area,
                  DanmakuSettings.areaLabel,
                  (v) => s.area = v,
                ),
                _cycle(
                  'opacity',
                  Icons.opacity_rounded,
                  '不透明度',
                  DanmakuSettings.opacities,
                  s.opacity,
                  DanmakuSettings.opacityLabel,
                  (v) => s.opacity = v,
                ),
                _cycle(
                  'size',
                  Icons.format_size_rounded,
                  '字号',
                  DanmakuSettings.sizes,
                  s.size,
                  DanmakuSettings.sizeLabel,
                  (v) => s.size = v,
                ),
                _cycle(
                  'speed',
                  Icons.speed_rounded,
                  '速度',
                  DanmakuSettings.speeds,
                  s.duration,
                  DanmakuSettings.speedLabel,
                  (v) => s.duration = v,
                ),
              ],
            ],
          ),
          if (on)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 18, 8, 0),
              child: Text('显示方式按确认键换下一档', style: SbText.sub),
            ),
        ],
      );
    },
  );

  static Widget _cycle(
    String id,
    IconData icon,
    String title,
    List<double> options,
    double value,
    String Function(double) label,
    ValueChanged<double> apply,
  ) => SbOptionRow(
    key: ValueKey('danmaku-$id'),
    debugLabel: 'danmaku:$id',
    icon: icon,
    title: title,
    showCheck: false,
    trailing: SbValueTrailing(label(value), chevron: false),
    onPressed: () =>
        apply(options[(options.indexOf(value) + 1) % options.length]),
  );
}

/// 「显示弹幕」开关行（打开抽屉时焦点在这里）
class _DanmakuSwitchRow extends StatelessWidget {
  const _DanmakuSwitchRow({
    super.key,
    required this.value,
    required this.subtitle,
    required this.onPressed,
  });

  final bool value;
  final String subtitle;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => SbFocusRow(
    debugLabel: 'danmaku:toggle',
    autofocus: true,
    scale: 1.025,
    onPressed: onPressed,
    builder: (context, focused) => Row(
      children: [
        SizedBox(width: 44, child: Icon(danmakuIcon(value), size: 28)),
        const SizedBox(width: 18),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '显示弹幕',
                  style: SbText.label.copyWith(
                    color: focused ? SbColors.ink : SbColors.text,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  subtitle,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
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
          child: SbSwitch(value: value),
        ),
      ],
    ),
  );
}
