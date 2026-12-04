import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/favorite_item.dart';
import '../../data/models/video_item.dart';
import '../../data/models/watch_history.dart';
import '../../ui/backdrop.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../home/providers/categories_provider.dart';
import '../../ui/page_keys.dart';
import '../shared/title_actions.dart';
import 'mine_widgets.dart';

/// 设计稿 `MINE_EMPTY`
const mineEmptyCont = '看到一半的片子会出现在这里，下次从这里接着看。';
const mineEmptyFav = '在详情页点“收藏”，片子会出现在这里。';
const mineEmptyHist = '还没有播放记录。';

/// 我的（v3）：继续观看（横版卡片 + 进度）、我的收藏（海报行）、播放记录
/// （两列行）。
///
/// - 继续观看、播放记录：OK 从上次的位置续播（看完的记录 OK 进详情）；
///   收藏：OK 进详情。播放键直接播放，长按 OK / 菜单键打开快捷菜单。
/// - 从继续观看中移除 / 取消收藏后，卡片先缩小淡出再收起位置，焦点移到相邻项。
/// - 焦点不在片子上时按菜单键：清空播放记录 / 清空收藏。
class MineScreen extends ConsumerStatefulWidget {
  const MineScreen({super.key});

  @override
  ConsumerState<MineScreen> createState() => _MineScreenState();
}

typedef _Data = ({
  List<WatchHistory> cont,
  List<WatchHistory> hist,
  List<FavoriteItem> favs,
});

class _MineScreenState extends ConsumerState<MineScreen> {
  final _scroll = ScrollController();
  final _contScroll = ScrollController();
  final _favScroll = ScrollController();
  final _nodes = <String, FocusNode>{};
  final _gone = <String>{};
  final _clearHistKey = GlobalKey();
  final _clearFavKey = GlobalKey();
  List<WatchHistory> _cont = const [];
  List<WatchHistory> _hist = const [];
  List<FavoriteItem> _favs = const [];
  Listenable? _toTop;

  static const _sections = ['cont', 'fav', 'hist'];

  @override
  void initState() {
    super.initState();
    final d = _read();
    _cont = d.cont;
    _hist = d.hist;
    _favs = d.favs;
    ref.listenManual(watchHistoryProvider, (_, _) => _sync());
    ref.listenManual(favoritesProvider, (_, _) => _sync());
    WidgetsBinding.instance.addPostFrameCallback((_) => _enter());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final t = SbShellScope.maybeOf(context)?.toTop;
    if (t != _toTop) {
      _toTop?.removeListener(_onToTop);
      _toTop = t?..addListener(_onToTop);
    }
  }

  @override
  void dispose() {
    _toTop?.removeListener(_onToTop);
    _scroll.dispose();
    _contScroll.dispose();
    _favScroll.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  // ───────────── 数据 ─────────────

  _Data _read() {
    final all = ref.read(historyStorageProvider).getAllUnfiltered();
    return (
      cont: all.where((h) => !isFinished(h)).take(20).toList(),
      hist: all,
      favs: ref.read(favoritesProvider),
    );
  }

  /// 存储变了（移除、取消收藏、播放器保存进度）：新的列表 + 正在消失的条目
  void _sync({bool animate = true}) {
    if (!mounted) return;
    final d = _read();
    final focusTo = <String>[];
    final cont = _merge(
      'cont',
      _cont,
      d.cont,
      (h) => h.storageKey,
      animate,
      focusTo,
    );
    final favs = _merge(
      'fav',
      _favs,
      d.favs,
      (f) => f.storageKey,
      animate,
      focusTo,
    );
    final hist = _merge(
      'hist',
      _hist,
      d.hist,
      (h) => h.storageKey,
      animate,
      focusTo,
    );
    setState(() {
      _cont = cont;
      _favs = favs;
      _hist = hist;
    });
    for (final id in focusTo) {
      final node = id.isEmpty ? null : _nodes[id];
      if (node != null && node.context != null) {
        node.requestFocus();
      } else {
        _focusFirst();
      }
    }
  }

  List<T> _merge<T>(
    String sec,
    List<T> shown,
    List<T> fresh,
    String Function(T) keyOf,
    bool animate,
    List<String> focusTo,
  ) {
    final freshKeys = {for (final x in fresh) keyOf(x)};
    final out = List<T>.of(fresh);
    for (var i = 0; i < shown.length; i++) {
      final k = keyOf(shown[i]);
      if (freshKeys.contains(k)) continue;
      final id = '$sec:$k';
      if (!animate) {
        _gone.remove(id);
        _retire(id);
        continue;
      }
      if (_gone.add(id)) {
        final node = _nodes[id];
        if (node != null && node.hasFocus) {
          focusTo.add(_neighbor(sec, shown, i, keyOf, freshKeys) ?? '');
        }
      }
      out.insert(i.clamp(0, out.length), shown[i]);
    }
    return out;
  }

  /// 被移除的条目的相邻项：先找后一个，没有再找前一个（原型 `dropProgress`）
  String? _neighbor<T>(
    String sec,
    List<T> shown,
    int i,
    String Function(T) keyOf,
    Set<String> alive,
  ) {
    bool ok(int j) {
      final k = keyOf(shown[j]);
      return alive.contains(k) && !_gone.contains('$sec:$k');
    }

    for (var j = i + 1; j < shown.length; j++) {
      if (ok(j)) return '$sec:${keyOf(shown[j])}';
    }
    for (var j = i - 1; j >= 0; j--) {
      if (ok(j)) return '$sec:${keyOf(shown[j])}';
    }
    return null;
  }

  void _vanished(String sec, String key) {
    if (!mounted) return;
    final id = '$sec:$key';
    if (!_gone.remove(id)) return;
    setState(() {
      switch (sec) {
        case 'cont':
          _cont = _cont.where((h) => h.storageKey != key).toList();
        case 'fav':
          _favs = _favs.where((f) => f.storageKey != key).toList();
        case 'hist':
          _hist = _hist.where((h) => h.storageKey != key).toList();
      }
    });
    _retire(id);
  }

  /// 焦点节点在卡片卸载之后再释放
  void _retire(String id) {
    final node = _nodes.remove(id);
    if (node == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => node.dispose());
  }

  FocusNode _node(String id) =>
      _nodes.putIfAbsent(id, () => FocusNode(debugLabel: 'mine-$id'));

  List<String> _aliveIds(String sec) => switch (sec) {
    'cont' => [for (final h in _cont) 'cont:${h.storageKey}'],
    'fav' => [for (final f in _favs) 'fav:${f.storageKey}'],
    _ => [for (final h in _hist) 'hist:${h.storageKey}'],
  }.where((id) => !_gone.contains(id)).toList();

  /// 焦点落到第一个还在的条目上；什么都没有时交给导航
  void _focusFirst() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      for (final sec in _sections) {
        for (final id in _aliveIds(sec)) {
          final n = _nodes[id];
          if (n != null && n.context != null && n.canRequestFocus) {
            n.requestFocus();
            return;
          }
        }
      }
      SbShellScope.maybeOf(context)?.focusNav();
    });
  }

  // ───────────── 页面 ─────────────

  void _enter() {
    if (!mounted) return;
    if (TickerMode.valuesOf(context).enabled) {
      final h = _cont.firstOrNull ?? _hist.firstOrNull;
      final f = _favs.firstOrNull;
      if (h != null) {
        _backdrop(h.cover, h.title);
      } else if (f != null) {
        _backdrop(f.cover, f.title, f.year);
      }
    }
    if (sbPageHasNoFocus()) {
      for (final sec in _sections) {
        final ids = _aliveIds(sec);
        if (ids.isEmpty) continue;
        _nodes[ids.first]?.requestFocus();
        return;
      }
    }
  }

  void _onToTop() {
    for (final c in [_scroll, _contScroll, _favScroll]) {
      if (c.hasClients) {
        c.animateTo(0, duration: SbMotion.page, curve: SbMotion.expoOut);
      }
    }
  }

  void _backdrop(String url, String title, [String? year]) {
    ref
        .read(stageBackdropProvider.notifier)
        .show(
          BackdropSpec(
            url: url.trim().isEmpty ? null : url,
            title: title,
            year: year,
          ),
        );
  }

  Future<void> _clearHistory([BuildContext? from]) async {
    if (await confirmClearHistory(context, ref, from: from)) {
      _sync(animate: false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && sbPageHasNoFocus()) _focusFirst();
      });
    }
  }

  Future<void> _clearFavorites([BuildContext? from]) async {
    if (await confirmClearFavorites(context, ref, from: from)) {
      _sync(animate: false);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && sbPageHasNoFocus()) _focusFirst();
      });
    }
  }

  bool _pageMenu() {
    final hasHist = _hist.isNotEmpty;
    final hasFav = _favs.isNotEmpty;
    if (!hasHist && !hasFav) return false;
    showSbSheet<void>(
      context,
      width: 720,
      builder: (ctx) => Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const SbSheetHeader(title: '管理记录', lead: '清空后不能恢复。'),
          SbOptionList(
            children: [
              if (hasHist)
                SbOptionRow(
                  icon: Icons.delete_sweep_rounded,
                  title: '清空播放记录',
                  subtitle: '继续观看和播放记录会一起清空',
                  showCheck: false,
                  autofocus: true,
                  debugLabel: 'mine-menu-clear-hist',
                  onPressed: () {
                    closeSbLayers(ctx);
                    _clearHistory();
                  },
                ),
              if (hasFav)
                SbOptionRow(
                  icon: Icons.heart_broken_rounded,
                  title: '清空收藏',
                  subtitle: '共 ${_favs.length} 部',
                  showCheck: false,
                  autofocus: !hasHist,
                  debugLabel: 'mine-menu-clear-fav',
                  onPressed: () {
                    closeSbLayers(ctx);
                    _clearFavorites();
                  },
                ),
            ],
          ),
        ],
      ),
    );
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final compact = context.design.compact;
    final gutter = compact ? 48.0 : SbSize.gutter;
    final siteKeys = {for (final s in ref.watch(sitesProvider)) s.key};
    final contN = _aliveIds('cont').length;
    final favN = _aliveIds('fav').length;
    final histN = _aliveIds('hist').length;

    Widget section({
      required String title,
      String? note,
      required Widget child,
      bool reveal = true,
    }) {
      final body = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(gutter, 0, gutter, 22),
            child: MineSectionTitle(title, note: note),
          ),
          child,
        ],
      );
      return reveal
          ? SbRevealOnFocus(padStart: 170, padEnd: 80, child: body)
          : body;
    }

    Widget empty(String text) => Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: MineEmptyText(text),
    );

    final children = <Widget>[
      section(
        title: '继续观看',
        note: '$contN 部',
        child: _cont.isEmpty
            ? empty(mineEmptyCont)
            : _track(
                controller: _contScroll,
                height: SbSize.wideH + 66,
                gutter: gutter,
                children: [
                  for (var i = 0; i < _cont.length; i++)
                    _contCard(_cont[i], i, gutter, siteKeys),
                ],
              ),
      ),
      const SizedBox(height: 40),
      section(
        title: '我的收藏',
        note: '$favN 部',
        child: _favs.isEmpty
            ? empty(mineEmptyFav)
            : _track(
                controller: _favScroll,
                height: SbSize.posterH,
                gutter: gutter,
                children: [
                  for (var i = 0; i < _favs.length; i++)
                    _favCard(_favs[i], i, gutter, siteKeys),
                ],
              ),
      ),
      const SizedBox(height: 60),
      section(
        title: '播放记录',
        note: histN > 0 ? '$histN 条' : null,
        reveal: false,
        child: _hist.isEmpty
            ? empty(mineEmptyHist)
            : _histGrid(gutter, compact ? 1 : 2, siteKeys),
      ),
      if (_hist.isNotEmpty || _favs.isNotEmpty) ...[
        const SizedBox(height: 60),
        section(
          title: '管理',
          note: '清空后不能恢复',
          child: Padding(
            padding: EdgeInsets.symmetric(horizontal: gutter),
            child: Wrap(
              spacing: 20,
              runSpacing: 16,
              children: [
                if (_hist.isNotEmpty)
                  Builder(
                    key: _clearHistKey,
                    builder: (ctx) => SbButton(
                      label: '清空播放记录',
                      icon: Icons.delete_sweep_rounded,
                      debugLabel: 'mine-clear-hist',
                      ensureVisible: false,
                      onPressed: () => _clearHistory(ctx),
                    ),
                  ),
                if (_favs.isNotEmpty)
                  Builder(
                    key: _clearFavKey,
                    builder: (ctx) => SbButton(
                      label: '清空收藏',
                      icon: Icons.heart_broken_rounded,
                      debugLabel: 'mine-clear-fav',
                      ensureVisible: false,
                      onPressed: () => _clearFavorites(ctx),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ],
    ];

    return SbPageKeys(
      onMenu: _pageMenu,
      child: SingleChildScrollView(
        controller: _scroll,
        padding: const EdgeInsets.only(top: 170, bottom: 100),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: children,
        ),
      ),
    );
  }

  Widget _track({
    required ScrollController controller,
    required double height,
    required double gutter,
    required List<Widget> children,
  }) => SizedBox(
    height: height,
    child: SingleChildScrollView(
      controller: controller,
      scrollDirection: Axis.horizontal,
      clipBehavior: Clip.none,
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    ),
  );

  Widget _contCard(WatchHistory h, int i, double gutter, Set<String> siteKeys) {
    final id = 'cont:${h.storageKey}';
    final v = VideoItem.fromHistory(h);
    return Vanish(
      key: ValueKey(id),
      gone: _gone.contains(id),
      onDone: () => _vanished('cont', h.storageKey),
      child: Padding(
        padding: EdgeInsets.only(left: i == 0 ? 0 : SbSize.cardGap),
        child: SbRevealOnFocus(
          axis: Axis.horizontal,
          padStart: gutter,
          padEnd: gutter,
          child: Builder(
            builder: (ctx) => SbPosterCard.wide(
              title: h.title,
              imageUrl: h.cover,
              progress: h.progress,
              progressLabel: siteKeys.contains(h.siteKey)
                  ? progressLabel(h)
                  : '片源已下架',
              dimmed: !siteKeys.contains(h.siteKey),
              focusNode: _node(id),
              debugLabel: id,
              onPressed: () => playTitle(context, ref, v),
              onPlay: () => playTitle(context, ref, v),
              onMenu: () => showTitleMenu(context, ref, v, from: ctx),
              onFocusChange: (f) {
                if (f) _backdrop(h.cover, h.title);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _favCard(FavoriteItem f, int i, double gutter, Set<String> siteKeys) {
    final id = 'fav:${f.storageKey}';
    final v = VideoItem.fromFavorite(f);
    final stale = !siteKeys.contains(f.siteKey);
    return Vanish(
      key: ValueKey(id),
      gone: _gone.contains(id),
      onDone: () => _vanished('fav', f.storageKey),
      child: Padding(
        padding: EdgeInsets.only(left: i == 0 ? 0 : SbSize.cardGap),
        child: SbRevealOnFocus(
          axis: Axis.horizontal,
          padStart: gutter,
          padEnd: gutter,
          child: Builder(
            builder: (ctx) => SbPosterCard.poster(
              title: f.title,
              imageUrl: f.cover,
              year: f.year,
              subtitle: stale
                  ? '片源已下架'
                  : [f.year, f.remarks]
                        .whereType<String>()
                        .map((s) => s.trim())
                        .where((s) => s.isNotEmpty)
                        .join('  '),
              focusNode: _node(id),
              debugLabel: id,
              onPressed: () => openTitle(context, ref, v),
              onPlay: () => playTitle(context, ref, v),
              onMenu: () => showTitleMenu(context, ref, v, from: ctx),
              onFocusChange: (focused) {
                if (focused) _backdrop(f.cover, f.title, f.year);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _histGrid(double gutter, int cols, Set<String> siteKeys) {
    return Padding(
      padding: EdgeInsets.symmetric(horizontal: gutter),
      child: LayoutBuilder(
        builder: (context, c) {
          const gap = 12.0;
          final w = (c.maxWidth - gap * (cols - 1)) / cols;
          return Wrap(
            spacing: gap,
            runSpacing: gap,
            children: [for (final h in _hist) _histRow(h, w, siteKeys)],
          );
        },
      ),
    );
  }

  Widget _histRow(WatchHistory h, double width, Set<String> siteKeys) {
    final id = 'hist:${h.storageKey}';
    final v = VideoItem.fromHistory(h);
    final stale = !siteKeys.contains(h.siteKey);
    return Vanish(
      key: ValueKey(id),
      axis: Axis.vertical,
      gone: _gone.contains(id),
      onDone: () => _vanished('hist', h.storageKey),
      child: SizedBox(
        width: width,
        child: SbRevealOnFocus(
          padStart: 170,
          padEnd: 80,
          child: Builder(
            builder: (ctx) => MineHistoryRow(
              history: h,
              stale: stale,
              focusNode: _node(id),
              debugLabel: id,
              onPressed: () => isFinished(h)
                  ? openTitle(context, ref, v)
                  : playTitle(context, ref, v),
              onPlay: () => playTitle(context, ref, v),
              onMenu: () => showTitleMenu(context, ref, v, from: ctx),
              onFocusChange: (f) {
                if (f) _backdrop(h.cover, h.title);
              },
            ),
          ),
        ),
      ),
    );
  }
}
