import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kDebugMode;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/router/locations.dart';
import '../../data/magnet/magnet_models.dart' show MagnetSource;
import '../../data/magnet/magnet_providers.dart';
import '../../data/magnet/magnet_source_adapter.dart';
import '../../data/models/video_item.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/playback_sync.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/appearance.dart';
import '../../ui/backdrop.dart';
import '../../ui/cards.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/focus.dart';
import '../../ui/glass.dart';
import '../../ui/layout.dart';
import '../../ui/overlays.dart';
import '../../ui/shell.dart';
import '../../ui/tokens.dart';
import '../../widgets/tv_focus.dart';
import '../detail/widgets/detail_widgets.dart';
import '../home/home_screen.dart';
import '../library/library_data.dart';
import '../library/library_grid.dart';
import '../magnet/magnet_backfill.dart';
import '../magnet/magnet_play_request.dart';
import '../magnet/magnet_player_screen.dart';
import '../magnet/magnet_sources_sheet.dart';
import '../search/search_screen.dart';
import '../shared/title_page.dart';
import 'private_library_screen.dart';
import 'private_player_screen.dart';
import 'private_titles.dart';

part 'private_actions.dart';
part 'private_detail_pages.dart';
part 'private_section_page.dart';
part 'private_section_widgets.dart';
part 'private_title_page.dart';

/// 私人服务器是首页、片库、我的和搜索的当前点播片源（直播源单独管理，不跟着换）；
/// 目录栈只属于当前账号、当前分区。
class PrivateSection extends StatelessWidget {
  const PrivateSection({
    super.key,
    required this.connection,
    required this.path,
    this.initialKeyword,
    this.voiceRequest,
    this.initialView,
    this.initialSort,
  });

  final PrivateConnection connection;
  final String path;
  final String? initialKeyword;
  final int? voiceRequest;

  /// 片库先选中的媒体库（首页某一行的「查看全部」）
  final String? initialView;

  /// 片库要选中的排序（首页磁力索引热门、高分行的「查看全部」）
  final PrivateSort? initialSort;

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

class _BrowserState extends State<_Browser> with SbTreeAttachment {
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
    if (!attachedToTree) return;
    final from = origin ?? FocusManager.instance.primaryFocus;
    setState(() => _stack.add((item: item, from: from)));
  }

  void _up() {
    if (!attachedToTree || _stack.isEmpty) return;
    final from = _stack.last.from;
    setState(_stack.removeLast);
    final depth = _stack.length;
    sbAfterFrame((_) {
      if (!attachedToTree ||
          _stack.length != depth ||
          !_routeVisible(context)) {
        return;
      }
      if (sbNodeAlive(from) && from!.canRequestFocus) {
        from.requestFocus();
        return;
      }
      // 原来那张卡片已经不在了（比如在详情页里取消了收藏）：落在这一页的入口
      final focus = FocusManager.instance.primaryFocus;
      if (sbNodeAlive(focus) && focus is! FocusScopeNode) return;
      SbShellScope.maybeOf(context)?.focusEntry();
    });
  }

  Future<bool> _back() async {
    // 一级分区在嵌套 Navigator 中：上层有片子菜单、输入框或播放器时必须先退上层。
    if (!attachedToTree || _stack.isEmpty || !_routeVisible(context)) {
      return false;
    }
    _up();
    return true;
  }

  /// 第一层：首页、片库、搜索和公共片源同一套页面；我的是私人服务器自己的
  /// 列表页。直播不在这里：直播源和点播片源分开，路由直接显示直播页
  Widget _root(PrivateSection section, bool active) => switch (section.path) {
    '/' => HomeScreen(private: section.connection),
    '/library' => PrivateLibraryScreen(
      connection: section.connection,
      initialView: section.initialView,
      initialSort: section.initialSort,
    ),
    '/search' => SearchScreen(
      private: section.connection,
      initialKeyword: section.initialKeyword,
      voiceRequest: section.voiceRequest,
    ),
    _ => _CatalogPage(
      section: section,
      active: active,
      openFolder: _openFolder,
    ),
  };

  /// 往下打开的一层：电影、剧集和季是详情页，其他目录是海报网格
  Widget _level(PrivateSection section, PrivateItem item, bool active) =>
      switch (item.kind) {
        MediaKind.folder => _FolderPage(
          key: ValueKey(('folder', item.id)),
          section: section,
          item: item,
          active: active,
          up: _up,
        ),
        _ => _TitlePage(
          key: ValueKey(('series', item.id)),
          section: section,
          item: item,
          active: active,
          up: _up,
        ),
      };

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
              child: i == 0
                  ? _root(section, i == _stack.length)
                  : _level(section, _stack[i - 1].item, i == _stack.length),
            ),
          ),
      ],
    );
    final scoped = PrivateBrowserScope(openFolder: _openFolder, child: pages);
    if (Router.maybeOf(context)?.backButtonDispatcher == null) {
      return PopScope(
        canPop: _stack.isEmpty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _back();
        },
        child: scoped,
      );
    }
    return BackButtonListener(onBackButtonPressed: _back, child: scoped);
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
