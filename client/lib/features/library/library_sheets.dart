import 'package:flutter/material.dart';

import '../../data/models/site.dart';
import '../../ui/controls.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import 'library_data.dart';

/// 排序与筛选（片库的页面菜单，对应原型 `library.act.filter`）
Future<void> showLibraryFilterSheet(
  BuildContext context, {
  BuildContext? from,
  required LibrarySort sort,
  required String? year,
  required ValueChanged<LibrarySort> onSort,
  required ValueChanged<String?> onYear,
}) {
  return showSbSheet<void>(
    context,
    from: from,
    width: 720,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(title: '排序方式', lead: '已经加载的片子会按所选方式重新排列。'),
        SbOptionList(
          children: [
            for (final s in LibrarySort.values)
              SbOptionRow(
                title: s.label,
                selected: s == sort,
                autofocus: s == sort,
                debugLabel: 'sort-${s.name}',
                onPressed: () {
                  closeSbLayers(ctx);
                  if (s == sort) return;
                  onSort(s);
                  SbToast.show(
                    '已按${s.label}排列',
                    icon: Icons.sort_rounded,
                    tone: SbTone.neutral,
                  );
                },
              ),
          ],
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 26, 8, 12),
          child: Text('筛选', style: SbText.sub),
        ),
        Builder(
          builder: (rowCtx) => SbOptionRow(
            icon: Icons.calendar_month_rounded,
            title: '年份',
            showCheck: false,
            debugLabel: 'filter-year',
            trailing: SbValueTrailing(year == null ? '全部年份' : '$year 年'),
            onPressed: () => _showYearSheet(
              rowCtx,
              year: year,
              onYear: (y) {
                closeSbLayers(rowCtx);
                if (y == year) return;
                onYear(y);
                SbToast.show(
                  y == null ? '已显示全部年份' : '只看 $y 年',
                  icon: Icons.calendar_month_rounded,
                  tone: SbTone.neutral,
                );
              },
            ),
          ),
        ),
      ],
    ),
  );
}

Future<void> _showYearSheet(
  BuildContext context, {
  required String? year,
  required ValueChanged<String?> onYear,
}) {
  final years = <String?>[null, ...libraryYears()];
  return showSbSheet<void>(
    context,
    from: context,
    width: 620,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(title: '按年份筛选', lead: '只显示所选年份上映的片子，会重新加载。'),
        SbOptionList(
          scroll: true,
          children: [
            for (final y in years)
              SbOptionRow(
                title: y == null ? '全部年份' : '$y 年',
                selected: y == year,
                autofocus: y == year,
                debugLabel: 'year-${y ?? 'all'}',
                onPressed: () => onYear(y),
              ),
          ],
        ),
      ],
    ),
  );
}

/// 选择片源（启用了多个站点时）
Future<void> showLibrarySiteSheet(
  BuildContext context, {
  BuildContext? from,
  required List<Site> sites,
  required String? current,
  required ValueChanged<Site> onSelected,
}) {
  return showSbSheet<void>(
    context,
    from: from,
    width: 760,
    builder: (ctx) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(title: '选择片源', lead: '片库显示所选站点的分类和片子。'),
        SbOptionList(
          scroll: true,
          children: [
            for (final s in sites)
              SbOptionRow(
                icon: s.isJar ? Icons.extension_rounded : Icons.dns_rounded,
                title: s.name.isEmpty ? s.key : s.name,
                subtitle: s.isJar ? '插件站点' : null,
                selected: s.key == current,
                autofocus: s.key == current,
                debugLabel: 'site-${s.key}',
                onPressed: () {
                  closeSbLayers(ctx);
                  if (s.key != current) onSelected(s);
                },
              ),
          ],
        ),
      ],
    ),
  );
}
