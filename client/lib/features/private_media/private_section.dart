import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/platform/voice_input.dart';
import '../../core/router/locations.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/playback_sync.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/backdrop.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/overlays.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../settings/settings_kit.dart';
import '../source/home_source_picker.dart';

part 'private_section_page.dart';
part 'private_section_widgets.dart';

/// 私人服务器是六栏导航的当前片源；目录栈只属于当前账号、当前分区。
class PrivateSection extends StatelessWidget {
  const PrivateSection({
    super.key,
    required this.connection,
    required this.path,
    this.initialKeyword,
    this.voiceRequest,
  });

  final PrivateConnection connection;
  final String path;
  final String? initialKeyword;
  final int? voiceRequest;

  @override
  Widget build(BuildContext context) =>
      _Browser(key: ValueKey((connection.id, path)), section: this);
}

class _Browser extends StatefulWidget {
  const _Browser({super.key, required this.section});
  final PrivateSection section;

  @override
  State<_Browser> createState() => _BrowserState();
}

class _BrowserState extends State<_Browser> {
  final _stack = <({PrivateItem item, FocusNode? from})>[];

  @override
  void didUpdateWidget(_Browser oldWidget) {
    super.didUpdateWidget(oldWidget);
    final old = oldWidget.section, next = widget.section;
    if (next.path == '/search' &&
        ((next.voiceRequest != null && next.voiceRequest != old.voiceRequest) ||
            (next.initialKeyword != null &&
                next.initialKeyword != old.initialKeyword))) {
      _stack.clear();
    }
  }

  void _openFolder(PrivateItem item, [FocusNode? origin]) {
    final from = origin ?? FocusManager.instance.primaryFocus;
    setState(() => _stack.add((item: item, from: from)));
  }

  void _up() {
    if (_stack.isEmpty) return;
    final from = _stack.last.from;
    setState(_stack.removeLast);
    sbAfterFrame((_) {
      if (mounted && sbNodeAlive(from) && from!.canRequestFocus) {
        from.requestFocus();
      }
    });
  }

  Future<bool> _back() async {
    // 一级分区在嵌套 Navigator 中：上层有片子菜单、输入框或播放器时必须先退上层。
    if (_stack.isEmpty || !_routeVisible(context)) return false;
    _up();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final section = widget.section;
    final pages = IndexedStack(
      index: _stack.length,
      sizing: StackFit.expand,
      children: [
        for (var i = 0; i <= _stack.length; i++)
          ExcludeFocus(
            excluding: i != _stack.length,
            child: TickerMode(
              enabled: i == _stack.length,
              child: _CatalogPage(
                section: section,
                folder: i == 0 ? null : _stack[i - 1].item,
                active: i == _stack.length,
                openFolder: _openFolder,
                up: _up,
              ),
            ),
          ),
      ],
    );
    if (Router.maybeOf(context)?.backButtonDispatcher == null) {
      return PopScope(
        canPop: _stack.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: pages,
      );
    }
    return BackButtonListener(onBackButtonPressed: _back, child: pages);
  }
}

bool _routeVisible(BuildContext context) {
  if (ModalRoute.isCurrentOf(context) == false) return false;
  final navigator = Navigator.maybeOf(context);
  return navigator == null ||
      ModalRoute.isCurrentOf(navigator.context) != false;
}

typedef _Request = ({PrivateConnection connection, String? key});
final _directory = FutureProvider.autoDispose
    .family<List<PrivateItem>, _Request>(
      (ref, r) => ref.watch(privateAdapterProvider(r.connection)).browse(r.key),
    );
final _search = FutureProvider.autoDispose.family<List<PrivateItem>, _Request>(
  (ref, r) => ref.watch(privateAdapterProvider(r.connection)).search(r.key!),
);
final _favoriteRevision = StateProvider.family<int, String>((_, _) => 0);
final _resume = FutureProvider.autoDispose
    .family<List<PrivateItem>, PrivateConnection>((ref, c) async {
      ref.watch(privateCatalogRevisionProvider(c.id));
      final adapter = ref.watch(privateAdapterProvider(c));
      var cancelled = false;
      ref.onDispose(() => cancelled = true);
      await ref.watch(privatePlaybackSyncProvider).settled(c.id);
      return cancelled ? const <PrivateItem>[] : adapter.resume();
    });

bool _finished(PrivateItem item) => item.isFinished();

List<PrivateItem> _localContinue(List<PrivateItem> history) => [
  for (final item in history)
    if (item.playable && item.position > Duration.zero && !_finished(item))
      item,
];
