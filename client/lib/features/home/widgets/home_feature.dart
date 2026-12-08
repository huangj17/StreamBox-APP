import 'package:flutter/material.dart';

import '../../../data/models/video_item.dart';
import '../../../data/models/watch_history.dart';
import '../../../ui/appearance.dart';
import '../../../ui/cards.dart';
import '../../../ui/controls.dart';
import '../../../ui/design_canvas.dart';
import '../../../ui/layout.dart';
import '../../../ui/tokens.dart';
import '../../shared/title_actions.dart';

/// 首页顶部主推区（原型 `.feature`）：焦点在哪部片子上，这里就显示哪部。
///
/// - 焦点在顶部按钮上时，「播放 / 详情 / 收藏」作用于当前展示的片子；
/// - 焦点进入下面的内容行（[browsing]）后只做预览：按钮收起、不能点，
///   原位置换成操作提示（[resumeHint] 为继续观看行的提示）。
class HomeFeature extends StatefulWidget {
  const HomeFeature({
    super.key,
    required this.video,
    this.history,
    this.kicker = const [],
    this.favorite = false,
    this.browsing = false,
    this.hint = true,
    this.resumeHint = false,
    this.compact = false,
    this.autofocus = false,
    required this.playNode,
    required this.infoNode,
    required this.favNode,
    required this.onPlay,
    required this.onInfo,
    required this.onFavorite,
    required this.onMenu,
  });

  /// 当前展示的片子；为空时显示骨架
  final VideoItem? video;

  /// 这部片子的观看记录（有记录时「播放」变成「继续播放」）
  final WatchHistory? history;

  /// 标题上方的小字（类型、片源等）
  final List<String> kicker;
  final bool favorite;
  final bool browsing;

  /// 按钮收起后是否显示操作提示（焦点在「首页片源」行时不显示）
  final bool hint;
  final bool resumeHint;

  /// 手机紧凑布局：字号缩小、按钮常驻
  final bool compact;
  final bool autofocus;
  final FocusNode playNode;
  final FocusNode infoNode;
  final FocusNode favNode;
  final VoidCallback onPlay;
  final VoidCallback onInfo;
  final VoidCallback onFavorite;

  /// 菜单键 / 长按 OK：[from] 是触发的按钮
  final void Function(BuildContext from) onMenu;

  @override
  State<HomeFeature> createState() => _HomeFeatureState();
}

class _HomeFeatureState extends State<HomeFeature>
    with TickerProviderStateMixin {
  // 0 = 按钮在，1 = 收起（换成操作提示）
  late final AnimationController _buttons = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 160),
    reverseDuration: const Duration(milliseconds: 280),
    value: widget.browsing ? 1 : 0,
  );
  late final AnimationController _hint = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 340),
    reverseDuration: const Duration(milliseconds: 140),
    value: widget.browsing ? 1 : 0,
  );
  late final Animation<double> _buttonsT = CurvedAnimation(
    parent: _buttons,
    curve: Curves.easeIn,
    // back.out(1.6)：按钮弹回时轻微越过再回到原位（反向播放，所以翻转）
    reverseCurve: const Cubic(0.34, 1.6, 0.64, 1).flipped,
  );
  late final Animation<double> _hintT = CurvedAnimation(
    parent: _hint,
    curve: const Interval(80 / 340, 1, curve: SbMotion.expoOut),
    reverseCurve: Curves.easeIn,
  );

  @override
  void didUpdateWidget(HomeFeature old) {
    super.didUpdateWidget(old);
    if (old.browsing != widget.browsing) _syncBrowsing();
  }

  void _syncBrowsing() {
    if (context.sbReduceMotion) {
      _buttons.value = widget.browsing ? 1 : 0;
      _hint.value = widget.browsing ? 1 : 0;
      return;
    }
    if (widget.browsing) {
      _buttons.forward();
      _hint.forward();
    } else {
      _buttons.reverse();
      _hint.reverse();
    }
  }

  @override
  void dispose() {
    _buttons.dispose();
    _hint.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = widget.video;
    final compact = widget.compact;
    final info = v == null
        ? const _FeatureSkeleton(key: ValueKey('feature-skeleton'))
        : _FeatureInfo(
            key: ValueKey('feature-${v.siteKey}-${v.id}'),
            video: v,
            history: widget.history,
            kicker: widget.kicker,
            compact: compact,
            stretch: _stretch,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        AnimatedSize(
          duration: context.sbDur(const Duration(milliseconds: 260)),
          curve: SbMotion.expoOut,
          alignment: Alignment.topLeft,
          child: _FeatureSwap(child: info),
        ),
        SizedBox(height: compact ? 28 : 38),
        SizedBox(
          height: compact ? 56 : SbSize.button,
          child: v == null
              ? null
              : Stack(
                  clipBehavior: Clip.none,
                  children: [
                    if (!compact)
                      Positioned(
                        left: 0,
                        top: 0,
                        bottom: 0,
                        child: IgnorePointer(
                          child: AnimatedBuilder(
                            animation: _hintT,
                            builder: (context, child) {
                              final t = _hintT.value;
                              if (t <= 0) return const SizedBox.shrink();
                              final dy = widget.browsing
                                  ? 12 * (1 - t)
                                  : -8 * (1 - t);
                              return Opacity(
                                opacity: t.clamp(0.0, 1.0),
                                child: Transform.translate(
                                  offset: Offset(0, dy),
                                  child: child,
                                ),
                              );
                            },
                            child: AnimatedOpacity(
                              opacity: widget.hint ? 1 : 0,
                              duration: context.sbDur(SbMotion.fast),
                              child: _PeekHint(resume: widget.resumeHint),
                            ),
                          ),
                        ),
                      ),
                    AnimatedBuilder(
                      animation: _buttonsT,
                      builder: (context, child) {
                        final t = _buttonsT.value;
                        if (t >= 1) {
                          // 收起后不能被鼠标点到（方向键由首页拦截，到不了这里）
                          return IgnorePointer(
                            child: Opacity(opacity: 0, child: child),
                          );
                        }
                        if (t == 0) return child!;
                        return IgnorePointer(
                          ignoring: widget.browsing,
                          child: Opacity(
                            opacity: (1 - t).clamp(0.0, 1.0),
                            child: Transform.translate(
                              offset: Offset(0, 14 * t),
                              child: Transform.scale(
                                scale: 1 - .1 * t,
                                alignment: Alignment.centerLeft,
                                child: child,
                              ),
                            ),
                          ),
                        );
                      },
                      child: _actions(v),
                    ),
                  ],
                ),
        ),
      ],
    );
  }

  /// 手机竖屏：信息区用满屏宽（进度条拉满一行、两个按钮平分一行）
  bool get _stretch => widget.compact && context.design.portrait;

  Widget _actions(VideoItem v) {
    final compact = widget.compact;
    final stretch = _stretch;
    final h = compact ? 56.0 : SbSize.button;
    Widget grow(Widget button) => stretch ? Expanded(child: button) : button;
    return Row(
      mainAxisSize: stretch ? MainAxisSize.max : MainAxisSize.min,
      children: [
        grow(
          Builder(
            builder: (ctx) => SbButton(
              label: widget.history != null ? '继续播放' : '播放',
              icon: Icons.play_arrow_rounded,
              primary: true,
              height: h,
              expand: stretch,
              focusNode: widget.playNode,
              autofocus: widget.autofocus,
              debugLabel: 'home-play',
              ensureVisible: false,
              onPressed: widget.onPlay,
              onMenu: () => widget.onMenu(ctx),
            ),
          ),
        ),
        SizedBox(width: compact ? 16 : 20),
        grow(
          Builder(
            builder: (ctx) => SbButton(
              label: '详情',
              icon: Icons.info_outline_rounded,
              height: h,
              expand: stretch,
              focusNode: widget.infoNode,
              debugLabel: 'home-info',
              ensureVisible: false,
              onPressed: widget.onInfo,
              onMenu: () => widget.onMenu(ctx),
            ),
          ),
        ),
        SizedBox(width: compact ? 16 : 20),
        Builder(
          builder: (ctx) => SbRoundButton(
            icon: widget.favorite
                ? Icons.favorite_rounded
                : Icons.favorite_border_rounded,
            active: widget.favorite,
            size: compact ? 56 : SbSize.round,
            tooltip: widget.favorite ? '取消收藏' : '收藏',
            focusNode: widget.favNode,
            debugLabel: 'home-fav',
            ensureVisible: false,
            onPressed: widget.onFavorite,
            onMenu: () => widget.onMenu(ctx),
          ),
        ),
      ],
    );
  }
}

/// 换片：旧内容上移淡出（0.1 秒），新内容从下方淡入（0.28 秒）
class _FeatureSwap extends StatelessWidget {
  const _FeatureSwap({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final reduce = context.sbReduceMotion;
    return AnimatedSwitcher(
      duration: reduce ? Duration.zero : const Duration(milliseconds: 380),
      reverseDuration: reduce
          ? Duration.zero
          : const Duration(milliseconds: 100),
      switchInCurve: const Interval(100 / 380, 1, curve: SbMotion.expoOut),
      switchOutCurve: Curves.easeIn,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topLeft,
        clipBehavior: Clip.none,
        children: [
          for (final p in previous)
            Positioned(left: 0, right: 0, top: 0, child: p),
          ?current,
        ],
      ),
      transitionBuilder: (child, animation) {
        final incoming = child.key == this.child.key;
        return AnimatedBuilder(
          animation: animation,
          builder: (context, c) {
            final t = animation.value;
            final dy = incoming ? 16 * (1 - t) : -12 * (1 - t);
            return Opacity(
              opacity: t.clamp(0.0, 1.0),
              child: Transform.translate(offset: Offset(0, dy), child: c),
            );
          },
          child: child,
        );
      },
      child: child,
    );
  }
}

class _FeatureInfo extends StatelessWidget {
  const _FeatureInfo({
    super.key,
    required this.video,
    required this.history,
    required this.kicker,
    required this.compact,
    required this.stretch,
  });

  final VideoItem video;
  final WatchHistory? history;
  final List<String> kicker;
  final bool compact;

  /// 手机竖屏：进度条拉满一行，简介多一行
  final bool stretch;

  static final _titleStyle = SbText.display.copyWith(
    shadows: const [
      Shadow(color: Color(0x59000000), offset: Offset(0, 6), blurRadius: 40),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final desc = _plain(video.description);
    final movie = (video.mediaType ?? '').contains('电影');
    final meta = _meta();
    final progress = stretch ? _fullProgress() : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (kicker.isNotEmpty)
          SizedBox(
            height: 30,
            child: Row(
              children: [
                Icon(
                  history != null
                      ? Icons.history_rounded
                      : movie
                      ? Icons.movie_outlined
                      : Icons.video_library_outlined,
                  size: 26,
                  color: SbColors.text2,
                ),
                for (final k in kicker) ...[
                  const SizedBox(width: 14),
                  Flexible(
                    child: Text(
                      k,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: SbText.meta.copyWith(fontSize: 24),
                    ),
                  ),
                ],
              ],
            ),
          ),
        SizedBox(height: compact ? 6 : 10),
        SbFitTitle(
          video.title,
          style: compact
              ? _titleStyle.copyWith(fontSize: 72, letterSpacing: -2)
              : _titleStyle,
          minSize: compact ? 48 : 76,
        ),
        if (progress != null || meta.isNotEmpty) ...[
          SizedBox(height: compact ? 16 : 22),
          progress ??
              Wrap(
                spacing: 22,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: meta,
              ),
        ],
        if (desc.isNotEmpty) ...[
          SizedBox(height: compact ? 16 : 22),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720),
            child: Text(
              desc,
              maxLines: stretch ? 3 : 2,
              overflow: TextOverflow.ellipsis,
              style: SbText.body.copyWith(
                height: 1.62,
                color: const Color(0xD1F4F7FB),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// 只有观看记录的条目：「第几集 剩几分钟」后面的进度条拉满这一行
  Widget? _fullProgress() {
    final h = history;
    if (h == null || h.durationMs <= 0) return null;
    if (video.year != null || video.score != null) return null;
    return Row(
      children: [
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Text(
            progressLabel(h),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.meta,
          ),
        ),
        const SizedBox(width: 22),
        Expanded(child: SbProgressBar(value: h.progress, height: 5)),
      ],
    );
  }

  List<Widget> _meta() {
    final h = history;
    if (h != null && video.year == null && video.score == null) {
      // 继续观看的条目只有观看记录：显示看到哪里
      return [
        Text(progressLabel(h), style: SbText.meta),
        if (h.durationMs > 0)
          SizedBox(
            width: 220,
            child: SbProgressBar(value: h.progress, height: 5),
          ),
      ];
    }
    final score = (video.score ?? '').trim();
    final year = (video.year ?? '').trim();
    final genre = (video.category ?? '')
        .split(RegExp(r'[,，/]'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .take(3)
        .join(' / ');
    final remarks = (video.remarks ?? '').trim();
    return [
      if (score.isNotEmpty && double.tryParse(score) != 0)
        Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            const Icon(Icons.star_rounded, size: 26, color: SbColors.text),
            const SizedBox(width: 6),
            Text(score, style: SbText.label.copyWith(fontSize: 26)),
          ],
        ),
      if (year.isNotEmpty && year != '0') Text(year, style: SbText.meta),
      if (genre.isNotEmpty) Text(genre, style: SbText.meta),
      if (h != null) Text(progressLabel(h), style: SbText.meta),
      if (remarks.isNotEmpty)
        Container(
          constraints: const BoxConstraints(maxWidth: 360),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(9),
            border: Border.all(color: const Color(0x66FFFFFF), width: 1.5),
          ),
          child: Text(
            remarks,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: SbText.tiny.copyWith(fontSize: 20, color: SbColors.text),
          ),
        ),
    ];
  }

  /// CMS 简介常带 HTML 标签和多余空白
  static String _plain(String? s) {
    if (s == null) return '';
    return s
        .replaceAll(RegExp(r'<[^>]*>'), '')
        .replaceAll('&nbsp;', ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }
}

/// 数据还没来时的主推区骨架
class _FeatureSkeleton extends StatelessWidget {
  const _FeatureSkeleton({super.key});

  @override
  Widget build(BuildContext context) => const Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    mainAxisSize: MainAxisSize.min,
    children: [
      SbSkeletonCard(width: 220, height: 30),
      SizedBox(height: 18),
      SbSkeletonCard(width: 560, height: 100),
      SizedBox(height: 26),
      SbSkeletonCard(width: 380, height: 30),
      SizedBox(height: 22),
      SbSkeletonCard(width: 700, height: 26),
      SizedBox(height: 12),
      SbSkeletonCard(width: 520, height: 26),
    ],
  );
}

/// 焦点在内容行时，按钮位置换成操作提示（原型 `peekHint`）。
/// 继续观看行：OK 续播；其他行：OK 进详情、播放键直接播放。
class _PeekHint extends StatelessWidget {
  const _PeekHint({required this.resume});
  final bool resume;

  @override
  Widget build(BuildContext context) {
    final items = resume
        ? const [(_Key.text('OK'), '继续播放'), (_Key.text('长按 OK'), '查看详情等更多操作')]
        : const [
            (_Key.text('OK'), '查看详情'),
            (_Key.playPause(), '直接播放'),
            (_Key.text('长按 OK'), '更多操作'),
          ];
    return AnimatedSwitcher(
      duration: context.sbDur(const Duration(milliseconds: 220)),
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.centerLeft,
        children: [...previous, ?current],
      ),
      child: Row(
        key: ValueKey(resume),
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 0; i < items.length; i++) ...[
            if (i > 0) const SizedBox(width: 30),
            items[i].$1,
            const SizedBox(width: 10),
            Text(
              items[i].$2,
              style: SbText.sub.copyWith(color: SbColors.text2),
            ),
          ],
        ],
      ),
    );
  }
}

/// 提示里的按键帽：文字（OK）或播放 / 暂停图标
class _Key extends StatelessWidget {
  const _Key.text(this.label) : icons = false;
  const _Key.playPause() : label = null, icons = true;

  final String? label;
  final bool icons;

  @override
  Widget build(BuildContext context) {
    if (!icons) return SbKbd(label!);
    return Container(
      height: 40,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: BoxDecoration(
        color: const Color(0x24FFFFFF),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0x38FFFFFF)),
      ),
      alignment: Alignment.center,
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.play_arrow_rounded, size: 20, color: SbColors.text),
          Icon(Icons.pause_rounded, size: 20, color: SbColors.text),
        ],
      ),
    );
  }
}
