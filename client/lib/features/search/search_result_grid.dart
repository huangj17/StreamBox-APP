part of 'search_screen.dart';

typedef _VideoIdentity = ({String site, String id});
_VideoIdentity _videoIdentity(VideoItem video) => video.aggregateKey == null
    ? (site: video.siteKey, id: video.id)
    : (site: 'aggregate', id: video.aggregateKey!);

/// 搜索结果网格（`#sGrid`）：按片子合并，结果陆续到达时只追加、不重建已有
/// 卡片，焦点不会因此丢失；新到的卡片上浮、放大、淡入（原型 `resultsPaint`）。
/// 方向键按行列走，懒加载外的行也能到达。
class _SearchResultGrid extends StatefulWidget {
  const _SearchResultGrid({
    super.key,
    required this.items,
    required this.query,
    required this.columns,
    required this.cardWidth,
    required this.cardHeight,
    required this.colGap,
    required this.rowGap,
    required this.padding,
    required this.badgeOf,
    required this.onOpen,
    required this.onPlay,
    required this.onMenu,
    required this.onFocused,
    required this.onTop,
  });

  final List<VideoItem> items;
  final String query;
  final int columns;
  final double cardWidth;
  final double cardHeight;
  final double colGap;
  final double rowGap;
  final EdgeInsets padding;
  final String? Function(VideoItem video) badgeOf;
  final ValueChanged<VideoItem> onOpen;
  final ValueChanged<VideoItem> onPlay;

  /// 菜单键 / 长按 OK：[from] 是卡片的 context，菜单从卡片放大出来
  final void Function(VideoItem video, BuildContext from) onMenu;
  final ValueChanged<VideoItem> onFocused;

  /// 第一行按上键
  final VoidCallback onTop;

  @override
  State<_SearchResultGrid> createState() => _SearchResultGridState();
}

class _SearchResultGridState extends State<_SearchResultGrid> {
  final _scroll = ScrollController();
  final _nodes = <_VideoIdentity, FocusNode>{};
  late List<VideoItem> _items;
  _VideoIdentity? _current;
  int _focusEpoch = 0;

  /// 这一批新到、还没播过入场的卡片 → 在这一批里的序号（错开 15ms）
  final _fresh = <_VideoIdentity, int>{};

  bool get hasItems => _items.isNotEmpty;

  void _readItems() {
    final seen = <_VideoIdentity>{};
    _items = widget.items.where((v) => seen.add(_videoIdentity(v))).toList();
  }

  /// 记下新到的卡片；上一批没建出来（在屏幕外）的不再补播
  void _markFresh(Set<_VideoIdentity> before) {
    _fresh.clear();
    for (final v in _items) {
      final id = _videoIdentity(v);
      if (!before.contains(id)) _fresh[id] = _fresh.length;
    }
  }

  @override
  void initState() {
    super.initState();
    _readItems();
    _markFresh(const {});
  }

  @override
  void didUpdateWidget(covariant _SearchResultGrid old) {
    super.didUpdateWidget(old);
    final focused = _nodes[_current]?.hasFocus == true;
    final previous = _items.indexWhere((v) => _videoIdentity(v) == _current);
    final before = {for (final v in _items) _videoIdentity(v)};
    _readItems();
    _markFresh(old.query != widget.query ? const {} : before);
    if (old.query != widget.query) {
      _focusEpoch++;
      _current = null;
      if (_scroll.hasClients) _scroll.jumpTo(0);
      return;
    }
    if (_current == null || !focused) return;
    final next = _items.indexWhere((v) => _videoIdentity(v) == _current);
    if (next == previous) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (next < 0) {
        widget.onTop();
      } else {
        _focusIndex(next);
      }
    });
  }

  @override
  void dispose() {
    _scroll.dispose();
    for (final n in _nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  FocusNode _node(VideoItem video) => _nodes.putIfAbsent(
    _videoIdentity(video),
    () => FocusNode(debugLabel: 'search-video-${video.siteKey}-${video.id}'),
  );

  void scrollToTop() {
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  /// 落在上次的卡片上（默认第一张）
  void focusCurrent() {
    final i = _items.indexWhere((v) => _videoIdentity(v) == _current);
    _focusIndex(i < 0 ? 0 : i);
  }

  void _focusIndex(int index) {
    if (_items.isEmpty) return;
    index = index.clamp(0, _items.length - 1);
    final video = _items[index];
    final node = _node(video);
    _current = _videoIdentity(video);
    final epoch = ++_focusEpoch;
    if (_isLive(node)) {
      node.requestFocus();
      return;
    }
    if (_scroll.hasClients) {
      final row = index ~/ widget.columns;
      final offset = row * (widget.cardHeight + widget.rowGap);
      _scroll.jumpTo(offset.clamp(0, _scroll.position.maxScrollExtent));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && epoch == _focusEpoch && _isLive(node)) {
        node.requestFocus();
      }
    });
  }

  KeyEventResult _move(int index, KeyEvent e) {
    if (e is! KeyDownEvent && e is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final n = widget.columns;
    final key = e.logicalKey;
    if (key == LogicalKeyboardKey.arrowLeft) {
      // 第一列按左交给页面：回到键盘
      if (index % n == 0) return KeyEventResult.ignored;
      _focusIndex(index - 1);
    } else if (key == LogicalKeyboardKey.arrowRight) {
      if (index % n < n - 1 && index + 1 < _items.length) {
        _focusIndex(index + 1);
      } else {
        SbFocusRegistry.nudgePrimary(TraversalDirection.right);
      }
    } else if (key == LogicalKeyboardKey.arrowUp) {
      if (index < n) {
        widget.onTop();
      } else {
        _focusIndex(index - n);
      }
    } else if (key == LogicalKeyboardKey.arrowDown) {
      if (index ~/ n < (_items.length - 1) ~/ n) {
        _focusIndex(math.min(index + n, _items.length - 1));
      } else {
        SbFocusRegistry.nudgePrimary(TraversalDirection.down);
      }
    } else {
      return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  static String? _subtitle(VideoItem v) {
    final parts = [
      v.mediaType ?? v.category,
      v.year,
    ].whereType<String>().map((s) => s.trim()).where((s) => s.isNotEmpty);
    return parts.isEmpty ? null : parts.join('  ');
  }

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      key: const ValueKey('search-result-grid'),
      controller: _scroll,
      padding: widget.padding,
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: widget.columns,
        mainAxisExtent: widget.cardHeight,
        crossAxisSpacing: widget.colGap,
        mainAxisSpacing: widget.rowGap,
      ),
      itemCount: _items.length,
      findChildIndexCallback: (key) {
        if (key is! ValueKey<_VideoIdentity>) return null;
        final i = _items.indexWhere((v) => _videoIdentity(v) == key.value);
        return i < 0 ? null : i;
      },
      itemBuilder: (context, index) {
        final video = _items[index];
        final identity = _videoIdentity(video);
        final badge = widget.badgeOf(video);
        // 只在第一次建出来时播；滚出去再回来不重播
        final order = _fresh.remove(identity);
        return SbRevealOnFocus(
          key: ValueKey(identity),
          padStart: widget.padding.top,
          padEnd: 80,
          child: _ArriveIn(
            play: order != null && !context.sbReduceMotion,
            delay: Duration(milliseconds: math.min(order ?? 0, 6) * 15),
            child: Semantics(
              label: badge == null ? video.title : '${video.title}，$badge',
              child: Align(
                alignment: Alignment.topLeft,
                child: Builder(
                  builder: (cardCtx) => SbPosterCard.poster(
                    title: video.title,
                    imageUrl: video.cover,
                    image: privateArtworkOf(video),
                    year: video.year,
                    subtitle: _subtitle(video),
                    badge: badge,
                    width: widget.cardWidth,
                    height: widget.cardHeight,
                    titleSize: 22,
                    focusNode: _node(video),
                    onPressed: () => widget.onOpen(video),
                    onPlay: () => widget.onPlay(video),
                    onMenu: () => widget.onMenu(video, cardCtx),
                    onFocusChange: (f) {
                      if (!f) return;
                      _current = identity;
                      widget.onFocused(video);
                    },
                    onKeyEvent: (_, e) => _move(index, e),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 新到的结果卡片上浮、放大、淡入（0.3 秒，原型 `gsap.from(c, {y: 30,
/// scale: .9})`）。播不播、等多久在第一次建出来时定下，之后重建不影响。结构
/// 始终不变（不播或播完也包着 Opacity / Transform），子树不会被重建。只用位移、
/// 缩放和透明度，三档效果都保留；减少动态效果时不播。
class _ArriveIn extends StatefulWidget {
  const _ArriveIn({
    required this.play,
    required this.delay,
    required this.child,
  });

  final bool play;
  final Duration delay;
  final Widget child;

  @override
  State<_ArriveIn> createState() => _ArriveInState();
}

class _ArriveInState extends State<_ArriveIn>
    with SingleTickerProviderStateMixin {
  static const _run = 300;
  late final int _wait = widget.delay.inMilliseconds;
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: Duration(milliseconds: _run + _wait),
    value: widget.play ? 0 : 1,
  );

  @override
  void initState() {
    super.initState();
    if (widget.play) _c.forward();
  }

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (context, child) {
      final t = _c.value >= 1
          ? 1.0
          : SbMotion.expoOut.transform(
              ((_c.value * (_run + _wait) - _wait) / _run).clamp(0.0, 1.0),
            );
      return Opacity(
        opacity: t,
        child: Transform.translate(
          offset: Offset(0, 30 * (1 - t)),
          child: Transform.scale(scale: .9 + .1 * t, child: child),
        ),
      );
    },
    child: widget.child,
  );
}
