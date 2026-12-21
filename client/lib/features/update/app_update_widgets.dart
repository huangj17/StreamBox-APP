import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../ui/cards.dart' show SbProgressBar;
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../../widgets/tv_focus.dart';
import 'app_update_controller.dart';

/// 设置 › 关于 › 应用更新 的入口行。只在设置里出现，不会在启动或播放时弹出
/// 打断操作；OK 打开更新面板（必要时先检查一次）。
class AppUpdateCard extends ConsumerStatefulWidget {
  const AppUpdateCard({super.key});

  @override
  ConsumerState<AppUpdateCard> createState() => _AppUpdateCardState();
}

class _AppUpdateCardState extends ConsumerState<AppUpdateCard> {
  final _entry = FocusNode(debugLabel: 'app-update-entry');

  @override
  void dispose() {
    _entry.dispose();
    super.dispose();
  }

  Future<void> _open() async {
    final state = ref.read(appUpdateProvider);
    final controller = ref.read(appUpdateProvider.notifier);
    if (state.apkPath == null && !state.busy) unawaited(controller.check());
    await showAppUpdateSheet(context);
    if (mounted) _entry.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appUpdateProvider);
    if (!state.supported) return const SizedBox.shrink();
    final release = state.release;
    final downloading =
        state.phase == UpdatePhase.downloading && release != null;
    final value = release == null
        ? '检查更新'
        : state.apkPath != null
        ? '安装'
        : 'v${release.versionName}';
    return SbSettingRow(
      focusNode: _entry,
      leading: const SetUpdateIcon(),
      title: '软件更新',
      subtitle: downloading
          ? '${state.status} ${(100 * state.received / release.size).toStringAsFixed(0)}%'
          : state.status,
      trailing: SbValueTrailing(value),
      onPressed: _open,
    );
  }
}

/// 更新入口的图标块（和设置行的彩色图标一致）
class SetUpdateIcon extends StatelessWidget {
  const SetUpdateIcon({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 52,
    height: 52,
    decoration: BoxDecoration(
      gradient: const LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [Color(0xFF6AA8FF), Color(0xFF7A5CFF)],
      ),
      borderRadius: BorderRadius.circular(15),
    ),
    child: const Icon(
      Icons.system_update_alt_rounded,
      size: 26,
      color: Colors.white,
    ),
  );
}

/// 打开更新面板（从当前焦点所在的行放大出来）
Future<void> showAppUpdateSheet(BuildContext context) => showSbSheet<void>(
  context,
  width: math.min(820, context.design.size.width - 48),
  builder: (_) => const AppUpdateDialog(),
);

/// 更新面板：版本、说明（可用方向键滚动）、下载进度，以及「下载 / 安装」和
/// 「稍后」两个按钮；系统没有放行安装时中间多一个「再次安装」。下载过程中按钮
/// 位置不变。电脑版不在 App 里下载，主按钮是「前往下载」，用浏览器打开发布页面。
class AppUpdateDialog extends ConsumerStatefulWidget {
  const AppUpdateDialog({super.key});

  @override
  ConsumerState<AppUpdateDialog> createState() => _AppUpdateDialogState();
}

class _AppUpdateDialogState extends ConsumerState<AppUpdateDialog>
    with WidgetsBindingObserver {
  final _primary = FocusNode(debugLabel: 'app-update-primary');
  final _retry = FocusNode(debugLabel: 'app-update-retry');
  final _close = FocusNode(debugLabel: 'app-update-close');
  final _notes = FocusNode(debugLabel: 'app-update-notes');
  final _notesScroll = ScrollController();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  void _focusPrimary() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && ModalRoute.of(context)?.isCurrent == true) {
        _primary.requestFocus();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(ref.read(appUpdateProvider.notifier).resumed());
      _focusPrimary();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _primary.dispose();
    _retry.dispose();
    _close.dispose();
    _notes.dispose();
    _notesScroll.dispose();
    super.dispose();
  }

  void _leave() => Navigator.of(context).pop();

  bool get _vertical => context.design.compact;

  KeyEventResult _onKey(FocusNode _, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape ||
        key == LogicalKeyboardKey.goBack ||
        key == LogicalKeyboardKey.browserBack ||
        key == LogicalKeyboardKey.gameButtonB) {
      if (event is KeyDownEvent) _leave();
      return KeyEventResult.handled;
    }
    final directions = {
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
      LogicalKeyboardKey.arrowLeft,
      LogicalKeyboardKey.arrowRight,
    };
    if (!directions.contains(key)) return KeyEventResult.ignored;
    if (_notes.hasFocus && _notesScroll.hasClients) {
      final position = _notesScroll.position;
      if (key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        final down = key == LogicalKeyboardKey.arrowDown;
        if (down && position.pixels >= position.maxScrollExtent - 1) {
          _primary.requestFocus();
        } else {
          _notesScroll.jumpTo(
            (position.pixels +
                    (down ? 1 : -1) *
                        math.min(120, position.viewportDimension * .8))
                .clamp(0.0, position.maxScrollExtent),
          );
        }
      } else {
        (key == LogicalKeyboardKey.arrowRight ? _close : _primary)
            .requestFocus();
      }
      return KeyEventResult.handled;
    }
    final state = ref.read(appUpdateProvider);
    final hasNotes = state.release?.releaseNotes.isNotEmpty ?? false;
    final buttons = [_primary, if (_canRetry(state)) _retry, _close];
    final index = math.max(0, buttons.indexWhere((node) => node.hasFocus));
    final previous = buttons[math.max(0, index - 1)];
    final next = buttons[math.min(buttons.length - 1, index + 1)];
    if (key == LogicalKeyboardKey.arrowUp) {
      if (_vertical && index > 0) {
        previous.requestFocus();
      } else if (hasNotes) {
        _notes.requestFocus();
      }
    } else if (key == LogicalKeyboardKey.arrowDown) {
      if (_vertical) next.requestFocus();
    } else if (!_vertical) {
      (key == LogicalKeyboardKey.arrowLeft ? previous : next).requestFocus();
    }
    return KeyEventResult.handled;
  }

  /// 没有放行时除了去授权，也能直接再请求一次：有的设备只在系统安装界面里询问
  bool _canRetry(AppUpdateState state) =>
      state.phase == UpdatePhase.permissionRequired;

  bool get _installsInApp =>
      ref.read(appUpdateRepositoryProvider).installsInApp;

  String _label(AppUpdateState state) => switch (state.phase) {
    UpdatePhase.checking => '取消检查',
    UpdatePhase.downloading => '取消下载',
    UpdatePhase.verifying => '取消校验',
    UpdatePhase.permissionRequired => '前往授权',
    UpdatePhase.installing => '等待系统安装',
    _ when state.release != null && !_installsInApp => '前往下载',
    _ when state.apkPath != null => '安装更新',
    _ when state.release != null =>
      state.phase == UpdatePhase.error ? '重新下载' : '下载更新',
    _ => '检查更新',
  };

  void _activate(AppUpdateState state) {
    final controller = ref.read(appUpdateProvider.notifier);
    switch (state.phase) {
      case UpdatePhase.checking:
      case UpdatePhase.downloading:
      case UpdatePhase.verifying:
        controller.cancelTransfer();
      case UpdatePhase.permissionRequired:
        unawaited(controller.openPermissionSettings());
      case UpdatePhase.installing:
        break;
      default:
        if (state.release != null && !_installsInApp) {
          unawaited(controller.openDownloadPage());
        } else if (state.apkPath != null) {
          unawaited(controller.install());
        } else if (state.release != null) {
          unawaited(controller.download());
        } else {
          unawaited(controller.check());
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appUpdateProvider);
    ref.listen(appUpdateProvider, (previous, next) {
      if (previous?.phase != next.phase &&
          (next.phase != UpdatePhase.downloading || _notes.hasFocus)) {
        _focusPrimary();
      }
    });
    final release = state.release;
    final inApp = _installsInApp;
    final height = context.design.size.height;
    final tone = state.phase == UpdatePhase.error
        ? SbColors.bad
        : state.phase == UpdatePhase.ready || state.phase == UpdatePhase.current
        ? SbColors.ok
        : null;
    final primary = SbButton(
      focusNode: _primary,
      autofocus: true,
      expand: true,
      primary: true,
      over: GlassOver.content,
      label: _label(state),
      onPressed: () => _activate(state),
    );
    final retry = !_canRetry(state)
        ? null
        : SbButton(
            focusNode: _retry,
            expand: true,
            over: GlassOver.content,
            label: '再次安装',
            onPressed: () =>
                unawaited(ref.read(appUpdateProvider.notifier).install()),
          );
    final close = SbButton(
      focusNode: _close,
      expand: true,
      over: GlassOver.content,
      label:
          state.phase == UpdatePhase.downloading ||
              state.phase == UpdatePhase.verifying
          ? '取消并返回'
          : release == null || state.phase == UpdatePhase.installing
          ? '返回'
          : '稍后',
      onPressed: _leave,
    );
    return PopScope(
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) ref.read(appUpdateProvider.notifier).leaveDialog();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _onKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SbSheetHeader(
              title: '软件更新',
              lead: state.installedVersion == null
                  ? null
                  : '当前版本 v${state.installedVersion}',
            ),
            Row(
              children: [
                if (tone != null) ...[
                  Container(
                    width: 10,
                    height: 10,
                    decoration: BoxDecoration(
                      color: tone,
                      shape: BoxShape.circle,
                      boxShadow: [BoxShadow(color: tone, blurRadius: 12)],
                    ),
                  ),
                  const SizedBox(width: 14),
                ],
                Expanded(child: Text(state.status, style: SbText.rowTitle)),
              ],
            ),
            if (release != null) ...[
              const SizedBox(height: 8),
              Text(
                inApp
                    ? 'v${release.versionName} · ${(release.size / (1024 * 1024)).toStringAsFixed(1)} MB'
                    : 'v${release.versionName} · 在浏览器下载压缩包，解压后替换旧版本',
                style: SbText.meta,
              ),
              if (release.releaseNotes.isNotEmpty) ...[
                const SizedBox(height: 20),
                TvFocusable(
                  focusNode: _notes,
                  handleActivation: false,
                  ensureVisibleOnFocus: false,
                  builder: (_, focused) => AnimatedContainer(
                    duration: SbMotion.fast,
                    padding: const EdgeInsets.symmetric(
                      horizontal: 24,
                      vertical: 18,
                    ),
                    decoration: BoxDecoration(
                      color: focused
                          ? const Color(0x24FFFFFF)
                          : const Color(0x0FFFFFFF),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: focused ? Colors.white : const Color(0x14FFFFFF),
                        width: focused ? 3 : 1,
                      ),
                    ),
                    child: SizedBox(
                      height: math.min(240, math.max(96, height - 700)),
                      child: SingleChildScrollView(
                        controller: _notesScroll,
                        child: Text(release.releaseNotes, style: SbText.body),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Text('↑ 查看更新说明，方向键滚动', style: SbText.sub),
              ],
              // 下载期间始终保留这块空间，进度出现 / 消失时按钮不跳动
              if (inApp) ...[
                const SizedBox(height: 20),
                SizedBox(
                  height: 64,
                  child: state.phase == UpdatePhase.downloading
                      ? Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            SbProgressBar(
                              value: state.received / release.size,
                              height: 8,
                            ),
                            const SizedBox(height: 12),
                            Text(
                              '${(100 * state.received / release.size).toStringAsFixed(0)}% · '
                              '${(state.received / (1024 * 1024)).toStringAsFixed(1)} / '
                              '${(release.size / (1024 * 1024)).toStringAsFixed(1)} MB',
                              style: SbText.meta,
                            ),
                          ],
                        )
                      : null,
                ),
              ],
            ],
            const SizedBox(height: 24),
            if (_vertical)
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  primary,
                  if (retry != null) ...[const SizedBox(height: 16), retry],
                  const SizedBox(height: 16),
                  close,
                ],
              )
            else
              Row(
                children: [
                  Expanded(child: primary),
                  if (retry != null) ...[
                    const SizedBox(width: 20),
                    Expanded(child: retry),
                  ],
                  const SizedBox(width: 20),
                  Expanded(child: close),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
