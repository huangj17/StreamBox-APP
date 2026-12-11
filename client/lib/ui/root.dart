import 'package:flutter/cupertino.dart' show CupertinoPage;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../data/private_media/runtime.dart';
import 'appearance.dart';
import 'backdrop.dart';
import 'design_canvas.dart';
import 'focus.dart';
import 'launch.dart';
import 'nav.dart';
import 'overlays.dart';
import 'tokens.dart';

/// 应用根：外观、设计画布、焦点策略、全局按键、舞台背景和顶层浮层。
///
/// 放在 `MaterialApp.router(builder: …)` 里，包住路由的 Navigator：
///
/// ```
/// SbAppearance → StageBlurScope → DesignCanvas → 焦点策略 / 全局按键
///   └ Stack [舞台背景, Navigator(页面), 卡片放大层, Toast, 启动提示]
/// ```
class SbRoot extends ConsumerStatefulWidget {
  const SbRoot({
    super.key,
    required this.child,
    this.router,
    this.startHint = true,
    this.mobile,
  });

  final Widget child;

  /// 用来按当前路由切换背景模式、Toast 位置。测试里可不传。
  final GoRouter? router;

  /// 启动后右下角的按键提示
  final bool startHint;

  /// 强制按手机 / 电视缩放（测试用）
  final bool? mobile;

  /// 每个路由的背景模式（README「页面背景」表）
  static BackdropMode modeFor(String path) => switch (path) {
    '/' => BackdropMode.crisp,
    '/live' => BackdropMode.crisp,
    '/detail' || '/aggregate-detail' => BackdropMode.crisp,
    '/player' ||
    '/private-player' ||
    '/magnet-player' ||
    '/cast-receiver' => BackdropMode.none,
    _ => BackdropMode.soft,
  };

  @override
  ConsumerState<SbRoot> createState() => _SbRootState();
}

class _SbRootState extends ConsumerState<SbRoot> {
  final _blur = StageBlur();
  // Lite glass must not sample a cached public backdrop while browsing a NAS.
  final _privateBlur = StageBlur();
  LogicalKeyboardKey? _backDown;

  @override
  void initState() {
    super.initState();
    widget.router?.routerDelegate.addListener(_onRoute);
    WidgetsBinding.instance.addPostFrameCallback((_) => _onRoute());
  }

  @override
  void didUpdateWidget(SbRoot old) {
    super.didUpdateWidget(old);
    if (old.router != widget.router) {
      old.router?.routerDelegate.removeListener(_onRoute);
      widget.router?.routerDelegate.addListener(_onRoute);
    }
  }

  @override
  void dispose() {
    widget.router?.routerDelegate.removeListener(_onRoute);
    _blur.dispose();
    _privateBlur.dispose();
    super.dispose();
  }

  void _onRoute() {
    // 路由可能在构建过程中通知（初始路由）：那时不能改 provider，推到这一帧结束
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      sbAfterFrame((_) => _onRoute());
      return;
    }
    final r = widget.router;
    if (r == null || !mounted) return;
    final config = r.routerDelegate.currentConfiguration;
    if (config.isEmpty) return;
    // 最上面那一页：push 不改 `uri`（还是推入前的一级页面），要看最后一个匹配
    final path = config.last.matchedLocation;
    SbToast.navShown.value = SbSection.ofPath(path) != null;
    ref.read(stageBackdropProvider.notifier).setMode(SbRoot.modeFor(path));
  }

  int _voiceRequests = 0;

  /// 语音键 / 搜索键：在一级页面上（没有推入的页面和浮层）直接去搜索页并
  /// 开始语音识别。播放、详情和浮层里不处理，免得误按打断播放。
  bool _voiceSearch() {
    final r = widget.router;
    if (r == null) return false;
    final config = r.routerDelegate.currentConfiguration;
    if (config.isEmpty || SbSection.ofPath(config.uri.path) == null) {
      return false;
    }
    if (r.routerDelegate.navigatorKey.currentState?.canPop() ?? true) {
      return false;
    }
    r.go('/search', extra: {'voice': ++_voiceRequests});
    return true;
  }

  /// 和系统返回键走同一条路：Router 的返回键分发（BackButtonListener、
  /// PopScope、浮层、页面栈依次处理）
  void _popRoute() {
    final ctx = FocusManager.instance.primaryFocus?.context;
    final dispatcher =
        widget.router?.backButtonDispatcher ??
        (ctx == null ? null : Router.maybeOf(ctx)?.backButtonDispatcher);
    if (dispatcher is RootBackButtonDispatcher) {
      dispatcher.didPopRoute();
      return;
    }
    if (ctx != null) Navigator.maybeOf(ctx)?.maybePop();
  }

  bool get _editingText {
    final ctx = FocusManager.instance.primaryFocus?.context;
    return ctx != null &&
        ctx.mounted &&
        ctx.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  /// 电脑键盘上 M = 菜单键、P = 播放键（原型 `remoteOf`）。页面没用掉的才算；
  /// 正在输入框里打字、按着修饰键时不算。
  LogicalKeyboardKey? _deskRemote(LogicalKeyboardKey key) {
    if (key != LogicalKeyboardKey.keyM && key != LogicalKeyboardKey.keyP) {
      return null;
    }
    final kb = HardwareKeyboard.instance;
    if (kb.isMetaPressed || kb.isControlPressed || kb.isAltPressed) return null;
    if (_editingText) return null;
    return key == LogicalKeyboardKey.keyM
        ? LogicalKeyboardKey.contextMenu
        : LogicalKeyboardKey.mediaPlayPause;
  }

  /// 没有被页面处理的按键最后冒泡到这里
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    // 默认文本编辑快捷键在 SbRoot 的外层；不消费退格，才能由输入框删字或删选区。
    final isBack =
        SbKeys.isBack(key) || (SbKeys.isBackspace(key) && !_editingText);
    if (isBack) {
      if (event is KeyDownEvent) {
        _backDown = key;
        _popRoute();
        return KeyEventResult.handled;
      }
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      if (event is KeyUpEvent && _backDown == key) {
        _backDown = null;
        return KeyEventResult.handled;
      }
      return KeyEventResult.ignored;
    }
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final desk = _deskRemote(key);
    final menu = SbKeys.isMenu(key) || desk == LogicalKeyboardKey.contextMenu;
    final play =
        SbKeys.isPlayPause(key) || desk == LogicalKeyboardKey.mediaPlayPause;
    if (menu || play) {
      // 浮层里：浮层自己没用掉的菜单键、播放键静默吞掉（不回弹、不提示）
      final ctx = FocusManager.instance.primaryFocus?.context;
      if (ctx != null && ctx.mounted && sbInLayer(ctx)) {
        return KeyEventResult.handled;
      }
    }
    if (menu) {
      // 菜单键：焦点上有快捷菜单的已经处理过了；这里没有更多操作时回弹并提示
      if (SbFocusRegistry.dispatch((t) => t.menu())) {
        return KeyEventResult.handled;
      }
      SbFocusRegistry.nudgePrimary(TraversalDirection.down);
      SbToast.show(
        '这里没有更多操作，在片子上按菜单键可以打开快捷菜单',
        icon: Icons.info_outline_rounded,
        tone: SbTone.neutral,
      );
      return KeyEventResult.handled;
    }
    if (SbKeys.isVoice(key) && _voiceSearch()) return KeyEventResult.handled;
    if (play) {
      if (SbFocusRegistry.dispatch((t) => t.play())) {
        return KeyEventResult.handled;
      }
      SbFocusRegistry.nudgePrimary(TraversalDirection.down);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final look = ref.watch(appearanceProvider);
    final privateSource = ref.watch(activePrivateConnectionProvider) != null;
    final reduce =
        look.reduceMotion ||
        (MediaQuery.maybeDisableAnimationsOf(context) ?? false);
    return SbAppearance(
      glass: look.glass,
      tier: look.tier,
      reduceMotion: reduce,
      child: StageBlurScope(
        blur: privateSource ? _privateBlur : _blur,
        child: DesignCanvas(
          mobile: widget.mobile,
          child: Actions(
            actions: {DirectionalFocusIntent: SbDirectionalFocusAction()},
            child: FocusTraversalGroup(
              policy: SbTraversalPolicy(),
              child: Focus(
                debugLabel: 'sb-root',
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _onKey,
                child: Material(
                  // 给导航、Toast 等不在 Scaffold 里的文字一个默认样式
                  color: SbColors.stage,
                  textStyle: Theme.of(context).textTheme.bodyMedium!
                      .merge(SbText.body)
                      .copyWith(color: SbColors.text),
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      // 私人服务器换一个新的背景实例：不带着公共片源的图，
                      // 只显示用连接自己凭据取到的图
                      RepaintBoundary(
                        child: privateSource
                            ? StageBackdrop(
                                key: const ValueKey('private-stage'),
                                blur: _privateBlur,
                                privateOnly: true,
                              )
                            : StageBackdrop(
                                key: const ValueKey('public-stage'),
                                blur: _blur,
                              ),
                      ),
                      widget.child,
                      const SbLaunchLayer(),
                      const SbToastHost(),
                      if (widget.startHint) const SbStartHint(),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// 一级页面之间切换：旧页面先淡出，新页面上浮淡入（0.4s）
Page<T> sbSectionPage<T>(GoRouterState state, Widget child) =>
    CustomTransitionPage<T>(
      key: state.pageKey,
      name: state.uri.path,
      child: child,
      transitionDuration: SbMotion.page,
      reverseTransitionDuration: const Duration(milliseconds: 200),
      transitionsBuilder: (context, animation, secondary, child) =>
          _PageMotion(animation: animation, secondary: secondary, child: child),
    );

/// 详情页 / 播放器等推入的页面：同样的淡入上浮；返回时向下淡出
///
/// iOS 手机上推入的页面（不含外壳）保留系统的右滑返回手势。
Page<T> sbPage<T>(
  GoRouterState state,
  Widget child, {
  bool opaque = true,
  String? name,
}) => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS && name == null
    ? CupertinoPage<T>(key: state.pageKey, name: state.uri.path, child: child)
    : CustomTransitionPage<T>(
        key: state.pageKey,
        name: name ?? state.uri.path,
        child: child,
        opaque: opaque,
        transitionDuration: SbMotion.page,
        reverseTransitionDuration: const Duration(milliseconds: 260),
        transitionsBuilder: (context, animation, secondary, child) =>
            _PageMotion(
              animation: animation,
              secondary: secondary,
              child: child,
            ),
      );

class _PageMotion extends StatelessWidget {
  const _PageMotion({
    required this.animation,
    required this.secondary,
    required this.child,
  });

  final Animation<double> animation;
  final Animation<double> secondary;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (context.sbReduceMotion) {
      return FadeTransition(
        opacity: ReverseAnimation(secondary),
        child: FadeTransition(opacity: animation, child: child),
      );
    }
    return AnimatedBuilder(
      animation: Listenable.merge([animation, secondary]),
      builder: (context, child) {
        final a = animation.value;
        final s = secondary.value;
        final forward = animation.status != AnimationStatus.reverse;
        // 进入：0.08s 后 0.4s expo.out 上浮 24 淡入；离开（被盖住）：0.2s 上移 18 淡出
        final inT = forward
            ? SbMotion.expoOut.transform(((a - .2) / .8).clamp(0.0, 1.0))
            : Curves.easeIn.transform(a);
        final outT = Curves.easeIn.transform((s / .5).clamp(0.0, 1.0));
        final dy = forward ? 24 * (1 - inT) : 24 * (1 - inT);
        final opacity = (inT * (1 - outT)).clamp(0.0, 1.0);
        if (opacity == 1 && dy == 0) return child!;
        return Opacity(
          opacity: opacity,
          child: Transform.translate(
            offset: Offset(0, dy - 18 * outT),
            child: child,
          ),
        );
      },
      child: child,
    );
  }
}
