import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../widgets/resolvable_cover.dart';
import 'appearance.dart';
import 'tokens.dart';

/// 转场按键锁：锁住期间按下的键直接丢掉（不排队），免得转场结束后焦点连跳好几格。
///
/// 只丢按下 / 连发事件；松开事件照常放行，按下发生在锁之前的控件才能收到
/// 配对的松开（[TvFocusable] 只在同一个键先按下再松开时才激活，所以松开不会
/// 误触发新页面上的控件）。
class SbKeyLock {
  SbKeyLock._();

  static Duration _until = Duration.zero;
  static bool _installed = false;

  // 用帧时间戳：转场期间一直在出帧；测试里也随 pump 前进
  static Duration get _now =>
      SchedulerBinding.instance.currentSystemFrameTimeStamp;

  static bool get locked => _now < _until;

  static void lock(Duration d) {
    _install();
    final t = _now + d;
    if (t > _until) _until = t;
  }

  static void unlock() => _until = Duration.zero;

  static void _install() {
    if (_installed) return;
    _installed = true;
    FocusManager.instance.addEarlyKeyEventHandler(_handler);
  }

  static KeyEventResult _handler(KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    return locked ? KeyEventResult.handled : KeyEventResult.ignored;
  }
}

/// 共享元素转场：卡片的海报从它在屏幕上的位置放大成整屏，然后淡出露出新页面。
///
/// 卡片被激活时调用 [remember] 记下自己的位置和图片；随后 0.5 秒内推入
/// 详情页 / 播放页（由 [SbLaunchObserver] 发现）就播放放大动画，同时锁住
/// 按键 420ms（放大期间旧页面还在屏幕上，按键会落到它上面）。
class SbLaunch extends ChangeNotifier {
  SbLaunch._();
  static final SbLaunch instance = SbLaunch._();

  /// 会触发放大的路由（GoRouter 页面名 = 路径）
  static const routes = {'/detail', '/aggregate-detail', '/player'};

  SbLaunchFrom? _pending;
  SbLaunchFrom? _flying;
  int _serial = 0;

  SbLaunchFrom? get flying => _flying;
  int get serial => _serial;

  /// 记下卡片位置和它的图片。
  static void remember(
    BuildContext context, {
    required String? imageUrl,
    required String title,
    String? year,
  }) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached || !box.hasSize) return;
    final topLeft = box.localToGlobal(Offset.zero);
    final bottomRight = box.localToGlobal(box.size.bottomRight(Offset.zero));
    instance._pending = SbLaunchFrom(
      rect: Rect.fromPoints(topLeft, bottomRight),
      imageUrl: imageUrl,
      title: title,
      year: year,
      at: DateTime.now(),
    );
  }

  /// 没有新页面推入时丢掉记下的位置（打开浮层等）
  void clear() => _pending = null;

  void _maybeFly(String? routeName) {
    final p = _pending;
    _pending = null;
    if (p == null || !routes.contains(routeName)) return;
    if (DateTime.now().difference(p.at) > const Duration(milliseconds: 500)) {
      return;
    }
    _flying = p;
    _serial++;
    notifyListeners();
  }

  void _landed(int serial) {
    if (serial != _serial) return;
    _flying = null;
    notifyListeners();
  }
}

@immutable
class SbLaunchFrom {
  const SbLaunchFrom({
    required this.rect,
    required this.imageUrl,
    required this.title,
    required this.year,
    required this.at,
  });

  /// 全局（屏幕逻辑像素）坐标
  final Rect rect;
  final String? imageUrl;
  final String title;
  final String? year;
  final DateTime at;
}

/// 推入详情页 / 播放页时通知 [SbLaunch]
class SbLaunchObserver extends NavigatorObserver {
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! PageRoute) return;
    SbLaunch.instance._maybeFly(route.settings.name);
  }
}

/// 放大动画层，放在 Navigator 之上、[DesignCanvas] 之内。
class SbLaunchLayer extends StatefulWidget {
  const SbLaunchLayer({super.key});

  @override
  State<SbLaunchLayer> createState() => _SbLaunchLayerState();
}

class _SbLaunchLayerState extends State<SbLaunchLayer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 670),
  );
  SbLaunchFrom? _from;
  int _serial = 0;
  Rect? _local;

  @override
  void initState() {
    super.initState();
    SbLaunch.instance.addListener(_onLaunch);
  }

  @override
  void dispose() {
    SbLaunch.instance.removeListener(_onLaunch);
    _c.dispose();
    super.dispose();
  }

  void _onLaunch() {
    // GoRouter 在 Navigator 重建时才推入页面，didPush 正好落在构建阶段；
    // 本层和 Navigator 是兄弟节点，这时 setState 会触发断言，挪到这一帧结束后。
    // 新页面第一帧还是透明的，晚一帧开始放大看不出来。
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) _start();
      });
      return;
    }
    _start();
  }

  void _start() {
    final f = SbLaunch.instance.flying;
    if (f == null || SbLaunch.instance.serial == _serial) return;
    _serial = SbLaunch.instance.serial;
    if (context.sbReduceMotion) {
      SbLaunch.instance._landed(_serial);
      return;
    }
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    final a = box.globalToLocal(f.rect.topLeft);
    final b = box.globalToLocal(f.rect.bottomRight);
    setState(() {
      _from = f;
      _local = Rect.fromPoints(a, b);
    });
    SbKeyLock.lock(const Duration(milliseconds: 420));
    final serial = _serial;
    _c.forward(from: 0).whenComplete(() {
      if (!mounted || serial != _serial) return;
      setState(() => _from = null);
      SbLaunch.instance._landed(serial);
    });
  }

  @override
  Widget build(BuildContext context) {
    final f = _from;
    final from = _local;
    if (f == null || from == null) return const SizedBox.shrink();
    return IgnorePointer(
      child: LayoutBuilder(
        builder: (context, box) {
          final full = Offset.zero & box.biggest;
          return AnimatedBuilder(
            animation: _c,
            builder: (context, child) {
              // 0–420ms 放大（expo.inOut），420–670ms 淡出
              final ms = _c.value * 670;
              final grow = SbMotion.expoInOut.transform((ms / 420).clamp(0, 1));
              final fade = ms <= 420 ? 1.0 : 1 - ((ms - 420) / 250).clamp(0, 1);
              final r = Rect.lerp(from, full, grow)!;
              return Positioned.fromRect(
                rect: r,
                child: Opacity(
                  opacity: fade.toDouble(),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(
                      SbSize.cardRadius * (1 - grow),
                    ),
                    child: child,
                  ),
                ),
              );
            },
            child: ResolvableCover(
              directUrl: f.imageUrl,
              title: f.title,
              year: f.year,
              seed: f.title,
              fit: BoxFit.cover,
            ),
          ).wrapStack();
        },
      ),
    );
  }
}

extension on Widget {
  Widget wrapStack() => Stack(fit: StackFit.expand, children: [this]);
}
