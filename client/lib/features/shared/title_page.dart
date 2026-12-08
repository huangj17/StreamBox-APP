import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import '../../core/platform/platform_service.dart';
import '../../ui/appearance.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/layout.dart';
import '../../ui/tokens.dart';

/// 片子详情页的骨架，公共片源（`DetailScreen`）和私人服务器（`_TitlePage`）
/// 共用：整页竖向滚动，第一屏是主推区（左下角片名、元信息、简介、按钮），
/// 往下是一行行分区（选集、演职人员、相似内容……）。各页只管填数据。

/// 主推区下面内容的底色：舞台背景还透出一点
const kTitleSheet = Color(0xEB030509);

/// 主推区和下面内容区交界处的颜色（不透明：两边的背景不一样，半透明会
/// 看出接缝）
const kTitleSeam = Color(0xFF030509);

/// 主推区文字的阴影：背景图上亮的地方字也看得清
const kTitleLift = [Shadow(color: Color(0xA6000000), blurRadius: 16)];

/// 卡片里的文字：行高固定为 字号 × [height]。中文用的回退字体行高比西文
/// 大，不固定的话按西文算好的卡片高度会溢出。
Text titleCardText(
  String text,
  TextStyle style, {
  double height = 1.3,
  int maxLines = 1,
  TextAlign? textAlign,
}) => Text(
  text,
  maxLines: maxLines,
  overflow: TextOverflow.ellipsis,
  textAlign: textAlign,
  style: style.copyWith(height: height),
  strutStyle: StrutStyle(
    fontSize: style.fontSize,
    height: height,
    forceStrutHeight: true,
  ),
);

// ═══════════════ 行 ═══════════════

/// 详情页从上到下的一行行：遥控器上下键在行之间走，回到一行时落在上次停留的
/// 位置（没去过时落在默认的那一项：正在看的那一集、选中的季）；焦点进入一行
/// 时滚动到可见，第一行（主推区）回到顶部。
///
/// 每次 build 先调 [begin]，再用 [row] / [section] 按从上到下的顺序包住每一行，
/// 最后交给 [TitlePageBody]。
class TitleRows<R extends Object> {
  TitleRows({required String labelPrefix}) : _labelPrefix = labelPrefix;

  final String _labelPrefix;

  /// 整页的竖向滚动
  final scroll = ScrollController();

  final _groups = <R, FocusNode>{};

  /// 本次构建里出现的行（从上到下），以及进入每一行时默认落在哪
  final _order = <R>[];
  final _entries = <R, FocusNode? Function()>{};

  /// 不记位置的行：每次都落在默认的那一项（选中的分段）
  final _fixed = <R>{};

  /// 每一行上次停留的位置
  final _memory = <R, FocusNode>{};

  /// 这一行暂时不能进（比如分集还在换）：上下键停在原来的行，不越过去
  bool Function(R row)? hold;

  FocusNode _group(R row) => _groups.putIfAbsent(
    row,
    () => FocusNode(
      debugLabel: '$_labelPrefix${row is Enum ? row.name : row}',
      canRequestFocus: false,
      skipTraversal: true,
    ),
  );

  /// 每次构建开始时调用：重新登记这一次出现的行
  void begin() {
    _order.clear();
    _entries.clear();
    _fixed.clear();
  }

  /// 忘掉 [row] 上次停留的位置（换了季、换了分段）
  void forget(R row) => _memory.remove(row);

  FocusNode? entryOf(R row) {
    final group = _group(row);
    bool usable(FocusNode? n) =>
        sbNodeAlive(n) &&
        n!.canRequestFocus &&
        group.traversalDescendants.contains(n);
    if (!_fixed.contains(row)) {
      final remembered = _memory[row];
      if (usable(remembered)) return remembered;
    }
    final preferred = _entries[row]?.call();
    if (usable(preferred)) return preferred;
    return group.traversalDescendants
        .where((n) => n.canRequestFocus)
        .firstOrNull;
  }

  /// 上下键：在行之间走（行里的左右由默认的方向键处理）。第一行再往上交给
  /// 外面（一级页面里进顶部导航）。
  KeyEventResult onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    final down = key == LogicalKeyboardKey.arrowDown;
    if (!down && key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    final at = _order.indexWhere((r) => _groups[r]?.hasFocus ?? false);
    if (at < 0) return KeyEventResult.ignored;
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null) {
      // 同一行里上下还有别的（手机上按钮放不下换了行）：交给默认的方向键
      if (_stacked(_groups[_order[at]]!, focus, down: down)) {
        return KeyEventResult.ignored;
      }
      _memory[_order[at]] = focus;
    }
    for (
      var i = at + (down ? 1 : -1);
      i >= 0 && i < _order.length;
      i += down ? 1 : -1
    ) {
      if (hold?.call(_order[i]) ?? false) return KeyEventResult.handled;
      final target = entryOf(_order[i]);
      if (target != null) {
        target.requestFocus();
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  static bool _stacked(FocusNode group, FocusNode focus, {required bool down}) {
    final a = focus.rect;
    return group.traversalDescendants.any((n) {
      if (identical(n, focus) || !n.canRequestFocus) return false;
      final b = n.rect;
      return down ? b.top >= a.bottom - 1 : b.bottom <= a.top + 1;
    });
  }

  /// 焦点进入一行：第一行回到顶部，其他行最小滚动到导航下面
  void _reveal(BuildContext context, R row) {
    if (SbPointerFocus.active || !scroll.hasClients) return;
    if (_order.isNotEmpty && row == _order.first) {
      if (scroll.offset <= 0) return;
      if (context.sbReduceMotion) {
        scroll.jumpTo(0);
      } else {
        scroll.animateTo(0, duration: SbMotion.page, curve: SbMotion.expoOut);
      }
      return;
    }
    final ctx = _groups[row]?.context;
    if (ctx != null) sbReveal(ctx, padStart: context.sbPageTop, padEnd: 60);
  }

  /// 一行：登记顺序和默认落点（[entry]），焦点进来时滚动到可见。[remember]
  /// 为 false 时回到这一行总是落在 [entry] 上。
  Widget row(
    R row,
    Widget child, {
    FocusNode? Function()? entry,
    bool remember = true,
  }) {
    _order.add(row);
    if (entry != null) _entries[row] = entry;
    if (!remember) _fixed.add(row);
    return KeyedSubtree(
      key: ValueKey(row),
      child: Builder(
        builder: (context) => Focus(
          focusNode: _group(row),
          onFocusChange: (f) {
            if (f) _reveal(context, row);
          },
          child: child,
        ),
      ),
    );
  }

  /// 一个分区：标题 + 内容，作为一行
  Widget section(
    R row, {
    required double pad,
    required String title,
    String? note,
    required Widget child,
    FocusNode? Function()? entry,
  }) => Padding(
    key: ValueKey(('section', row)),
    padding: const EdgeInsets.only(top: TitlePageBody.gap),
    child: this.row(
      row,
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TitleSectionTitle(pad: pad, title: title, note: note),
          const SizedBox(height: 26),
          child,
        ],
      ),
      entry: entry,
    ),
  );

  void dispose() {
    scroll.dispose();
    for (final n in _groups.values) {
      n.dispose();
    }
  }
}

// ═══════════════ 页面 ═══════════════

/// 整页：主推区 + 下面的分区（深色底，顶部从主推区的不透明色慢慢过渡）
class TitlePageBody extends StatelessWidget {
  const TitlePageBody({
    super.key,
    required this.rows,
    required this.hero,
    required this.sections,
  });

  final TitleRows rows;
  final Widget hero;
  final List<Widget> sections;

  /// 分区之间的距离
  static const gap = 56.0;

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: rows.onKey,
    child: SingleChildScrollView(
      controller: rows.scroll,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          hero,
          DecoratedBox(
            decoration: const BoxDecoration(color: kTitleSheet),
            child: Stack(
              children: [
                // 从主推区底部的不透明色慢慢过渡到半透明的底色
                const Positioned(
                  left: 0,
                  right: 0,
                  top: 0,
                  height: 240,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [kTitleSeam, Color(0x00030509)],
                        ),
                      ),
                    ),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.only(bottom: 140),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: sections,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

// ═══════════════ 主推区 ═══════════════

/// 主推区：铺满第一屏（下面留出下一行的标题，提示还能往下翻）。[pictures]
/// 是背景图（没有时透出舞台背景），上面盖三层遮罩：左边压暗给文字、底部接
/// 下面的内容区、顶部给导航。
class TitleHero extends StatelessWidget {
  const TitleHero({
    super.key,
    required this.pad,
    required this.child,
    this.pictures = const [],
    this.back,
  });

  final double pad;
  final Widget child;
  final List<Widget> pictures;

  /// 左上角的返回按钮（电视上不显示）
  final Widget? back;

  /// 主推区的高度
  static double heightOf(BuildContext context) => math.max(
    context.design.compact ? 720.0 : 800.0,
    context.design.size.height - 150,
  );

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    return SizedBox(
      height: heightOf(context),
      child: Stack(
        children: [
          Positioned.fill(
            child: IgnorePointer(
              child: Stack(
                fit: StackFit.expand,
                children: [...pictures, const _HeroShade()],
              ),
            ),
          ),
          if (back != null)
            Positioned(left: pad, top: context.sbPageTop - 40, child: back!),
          Positioned(
            left: pad,
            right: pad,
            bottom: compact ? 28 : 44,
            child: child,
          ),
        ],
      ),
    );
  }
}

class _HeroShade extends StatelessWidget {
  const _HeroShade();

  @override
  Widget build(BuildContext context) => const Stack(
    fit: StackFit.expand,
    children: [
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            colors: [
              Color(0xF0030509),
              Color(0xB8030509),
              Color(0x52030509),
              Color(0x00030509),
            ],
            stops: [0, .3, .55, .8],
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [
              Color(0x00030509),
              Color(0x66030509),
              Color(0xD9030509),
              kTitleSeam,
            ],
            stops: [.3, .55, .84, 1],
          ),
        ),
      ),
      DecoratedBox(
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0x99030509), Color(0x00030509)],
            stops: [0, .22],
          ),
        ),
      ),
    ],
  );
}

/// 主推区左下角的文字：类型、片名（或片名图）、副标题、元信息、规格标签、
/// 简介（最多 3 行）、导演主演（一行）、按钮
class TitleHeroText extends StatelessWidget {
  const TitleHeroText({
    super.key,
    required this.kicker,
    required this.heading,
    required this.actions,
    this.subtitle,
    this.tagline,
    this.scores = const [],
    this.facts = const [],
    this.pills = const [],
    this.overview,
    this.directors = '',
    this.actors = '',
  });

  /// 最上面一行小字（「剧集   家里的 Emby」「国产剧   大陆」）
  final String kicker;

  /// 片名：[TitleHeroText.title] 或片名图
  final Widget heading;

  /// 片名下面一行（单集：「第 2 季 第 3 集 · 集名」）
  final String? subtitle;
  final String? tagline;

  /// 评分（[TitleScore]、分级 [TitlePill]），排在元信息前面
  final List<Widget> scores;

  /// 元信息：年份、类型、片长 / 集数……
  final List<String> facts;

  /// 规格小标签：「1080P」「16.77 GB」「MKV」
  final List<String> pills;
  final String? overview;
  final String directors, actors;
  final Widget actions;

  /// 文字片名（放不下先缩小，再换两行）
  static Widget title(String text, {required bool compact}) => ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 1240),
    child: titleText(text, compact: compact),
  );

  /// 不限宽的文字片名（片名图加载前的占位）
  static Widget titleText(String text, {required bool compact}) => SbFitTitle(
    text,
    style: SbText.detailTitle.copyWith(
      fontSize: compact ? 72 : 100,
      letterSpacing: compact ? -2.4 : -4,
      shadows: const [
        Shadow(color: Color(0x66000000), offset: Offset(0, 8), blurRadius: 40),
      ],
    ),
    minSize: compact ? 48 : 68,
  );

  static const _crewLabel = TextStyle(
    color: SbColors.text,
    fontWeight: FontWeight.w600,
  );

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final meta = <Widget>[];
    for (final w in scores) {
      meta
        ..add(w)
        ..add(const SizedBox(width: 22));
    }
    if (facts.isNotEmpty) {
      meta.add(
        Flexible(
          child: Text(
            facts.join('  ·  '),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.meta.copyWith(fontSize: 24, shadows: kTitleLift),
          ),
        ),
      );
    } else if (meta.isNotEmpty) {
      meta.removeLast();
    }
    final text = overview?.trim() ?? '';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          kicker,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: SbText.meta.copyWith(fontSize: 24, shadows: kTitleLift),
        ),
        const SizedBox(height: 12),
        heading,
        if (subtitle != null && subtitle!.isNotEmpty) ...[
          const SizedBox(height: 14),
          Text(
            subtitle!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.h3.copyWith(
              fontSize: compact ? 28 : 34,
              shadows: kTitleLift,
            ),
          ),
        ],
        if (tagline != null) ...[
          const SizedBox(height: 10),
          Text(
            tagline!,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.h3.copyWith(
              fontSize: compact ? 24 : 28,
              fontWeight: FontWeight.w500,
              color: SbColors.text2,
              shadows: kTitleLift,
            ),
          ),
        ],
        if (meta.isNotEmpty) ...[
          const SizedBox(height: 22),
          SizedBox(height: 40, child: Row(children: meta)),
        ],
        if (pills.isNotEmpty) ...[
          const SizedBox(height: 14),
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [for (final t in pills) TitlePill(t)],
          ),
        ],
        if (text.isNotEmpty) ...[
          const SizedBox(height: 22),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Text(
              text,
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              style: SbText.body.copyWith(
                fontSize: 25,
                height: 1.6,
                color: SbColors.text2,
                shadows: kTitleLift,
              ),
            ),
          ),
        ],
        if (directors.isNotEmpty || actors.isNotEmpty) ...[
          const SizedBox(height: 14),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1080),
            child: Text.rich(
              TextSpan(
                children: [
                  if (directors.isNotEmpty) ...[
                    const TextSpan(text: '导演  ', style: _crewLabel),
                    TextSpan(text: directors),
                    if (actors.isNotEmpty) const TextSpan(text: '      '),
                  ],
                  if (actors.isNotEmpty) ...[
                    const TextSpan(text: '主演  ', style: _crewLabel),
                    TextSpan(text: actors),
                  ],
                ],
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SbText.meta.copyWith(fontSize: 23, shadows: kTitleLift),
            ),
          ),
        ],
        const SizedBox(height: 34),
        actions,
      ],
    );
  }
}

/// 主推区的按钮：电视、电脑上排成一行；手机上放不下时换行。包在 [Flexible]
/// 里的按钮在一行放不下时缩短（里面的文字要能省略）。
class TitleActions extends StatelessWidget {
  const TitleActions({super.key, required this.children});
  final List<Widget> children;

  static const _gap = 18.0;

  @override
  Widget build(BuildContext context) {
    if (context.design.compact) {
      return Wrap(
        spacing: _gap,
        runSpacing: _gap,
        children: [for (final c in children) c is Flexible ? c.child : c],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final (i, c) in children.indexed) ...[
          if (i > 0) const SizedBox(width: _gap),
          c,
        ],
      ],
    );
  }
}

/// 左上角的返回按钮：电视上用遥控器的返回键，不显示；不参与方向键
class TitleBackChip extends StatelessWidget {
  const TitleBackChip({
    super.key,
    required this.onPressed,
    required this.debugLabel,
    this.tooltip = '返回',
  });
  final VoidCallback onPressed;
  final String debugLabel;
  final String tooltip;

  @override
  Widget build(BuildContext context) {
    if (PlatformService.isTv) return const SizedBox.shrink();
    return ExcludeFocus(
      child: SbRoundButton(
        icon: Icons.arrow_back_rounded,
        tooltip: tooltip,
        debugLabel: debugLabel,
        ensureVisible: false,
        onPressed: onPressed,
      ),
    );
  }
}

/// 评分：「★ 8.8」「影评 84%」
class TitleScore extends StatelessWidget {
  const TitleScore({super.key, this.icon, this.label, required this.text});
  final IconData? icon;
  final String? label;
  final String text;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[
        Icon(icon, size: 28, color: SbColors.text, shadows: kTitleLift),
        const SizedBox(width: 6),
      ],
      if (label != null) ...[
        Text(
          label!,
          style: SbText.meta.copyWith(fontSize: 23, shadows: kTitleLift),
        ),
        const SizedBox(width: 8),
      ],
      Text(
        text,
        style: SbText.label.copyWith(
          fontSize: 26,
          height: 1.2,
          shadows: kTitleLift,
        ),
      ),
    ],
  );
}

/// 细边框小标签（分级、文件规格、画质）
class TitlePill extends StatelessWidget {
  const TitlePill(this.text, {super.key});
  final String text;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
    decoration: BoxDecoration(
      borderRadius: BorderRadius.circular(9),
      color: const Color(0x14FFFFFF),
      border: Border.all(color: const Color(0x66FFFFFF), width: 1.5),
    ),
    child: Text(
      text,
      style: SbText.tiny.copyWith(
        fontSize: 20,
        color: SbColors.text,
        height: 1.2,
      ),
    ),
  );
}

// ═══════════════ 分区 ═══════════════

/// 分区标题：「选集」+ 右边的小字「共 36 集」
class TitleSectionTitle extends StatelessWidget {
  const TitleSectionTitle({
    super.key,
    required this.pad,
    required this.title,
    this.note,
  });
  final double pad;
  final String title;
  final String? note;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.symmetric(horizontal: pad),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.baseline,
      textBaseline: TextBaseline.alphabetic,
      children: [
        Text(title, style: SbText.h3),
        if (note != null) ...[
          const SizedBox(width: 18),
          Flexible(
            child: Text(
              note!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: SbText.sub.copyWith(fontSize: 23),
            ),
          ),
        ],
      ],
    ),
  );
}

/// 横向轨道：左右留 [pad]，焦点到边缘时最小滚动。电视上只跟着焦点滚，电脑和
/// 手机上还能用触控板 / 手指拖。
class TitleTrack extends StatelessWidget {
  const TitleTrack({
    super.key,
    required this.pad,
    required this.height,
    required this.itemCount,
    required this.itemBuilder,
    this.gap = SbSize.cardGap,
    this.controller,
    this.itemExtent,
  });
  final double pad, height, gap;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final ScrollController? controller;

  /// 每一项一样宽时传入：全部预先建好，代码里能直接把焦点放到看不见的那一项
  /// 上（从播放器回来时落到正在看的那一集）
  final double? itemExtent;

  @override
  Widget build(BuildContext context) => SizedBox(
    height: height,
    child: ListView.separated(
      controller: controller,
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      padding: EdgeInsets.symmetric(horizontal: pad),
      physics: PlatformService.isTv
          ? const NeverScrollableScrollPhysics()
          : null,
      scrollCacheExtent: itemExtent == null
          ? null
          : ScrollCacheExtent.pixels((itemExtent! + gap) * itemCount),
      itemCount: itemCount,
      separatorBuilder: (_, _) => SizedBox(width: gap),
      itemBuilder: (context, i) => SbRevealOnFocus(
        axis: Axis.horizontal,
        padStart: pad,
        padEnd: pad,
        child: itemBuilder(context, i),
      ),
    ),
  );
}
