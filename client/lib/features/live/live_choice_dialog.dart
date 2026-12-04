import 'package:flutter/material.dart';

import '../../ui/controls.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';

/// 播放器里的单选抽屉（线路等）：右侧滑入，已选的一项带勾并先获得焦点，
/// 返回键关闭。返回选中的下标，取消返回 null。
Future<int?> showLiveChoice(
  BuildContext context, {
  required String title,
  String? note,
  required List<String> labels,
  List<String?>? subtitles,
  int selected = 0,
  String? tip,
}) => showSbDrawer<int>(
  context,
  builder: (ctx) => LiveChoiceList(
    title: title,
    note: note,
    labels: labels,
    subtitles: subtitles,
    selected: selected,
    tip: tip,
  ),
);

class LiveChoiceList extends StatelessWidget {
  const LiveChoiceList({
    super.key,
    required this.title,
    required this.labels,
    this.note,
    this.subtitles,
    this.selected = 0,
    this.tip,
  });

  final String title;
  final String? note;
  final List<String> labels;
  final List<String?>? subtitles;
  final int selected;
  final String? tip;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      SbDrawerHeader(title: title, note: note),
      Expanded(
        child: SingleChildScrollView(
          clipBehavior: Clip.none,
          padding: const EdgeInsets.symmetric(vertical: 6),
          child: SbOptionList(
            children: [
              for (var i = 0; i < labels.length; i++)
                SbOptionRow(
                  title: labels[i],
                  subtitle: subtitles?[i],
                  selected: i == selected,
                  autofocus: i == selected.clamp(0, labels.length - 1),
                  debugLabel: 'live:choice:$i',
                  onPressed: () => Navigator.of(context).pop(i),
                ),
            ],
          ),
        ),
      ),
      if (tip != null)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 18, 8, 0),
          child: Text(tip!, style: SbText.sub),
        ),
    ],
  );
}
