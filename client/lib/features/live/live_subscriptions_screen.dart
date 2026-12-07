import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/network/url_policy.dart';
import '../../data/models/live_channel.dart';
import '../../ui/controls.dart';
import '../../ui/design_canvas.dart';
import '../../ui/glass.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';
import '../settings/settings_kit.dart';
import 'live_widgets.dart';
import 'providers/live_provider.dart';

/// 直播设置（推入页面）：直播页上的「直播设置」。visionOS 式的深色玻璃窗口，
/// 里面是 [LiveSourcesPanel]；「使用」一个订阅后、或按返回键，回到直播。
class LiveSubscriptionsScreen extends StatelessWidget {
  const LiveSubscriptionsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final design = context.design;
    final compact = design.compact;
    final side = compact ? 24.0 : SbSize.safeX;
    final width = (design.size.width - side * 2).clamp(0, 1500).toDouble();
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Padding(
        padding: EdgeInsets.fromLTRB(
          0,
          compact ? 24 : SbSize.safeY + 6,
          0,
          compact ? 24 : 60,
        ),
        child: Center(
          child: Glass(
            width: width,
            height: double.infinity,
            dark: true,
            radius: compact ? 36 : 52,
            child: SingleChildScrollView(
              clipBehavior: Clip.hardEdge,
              padding: EdgeInsets.fromLTRB(
                compact ? 28 : 56,
                compact ? 32 : 44,
                compact ? 28 : 56,
                compact ? 60 : 120,
              ),
              child: const LiveSourcesPanel(),
            ),
          ),
        ),
      ),
    );
  }
}

/// 直播源：添加、切换、刷新、移除 M3U 订阅，更新服务器下发的直播配置。
///
/// 直播源和点播片源（公共片源、WebDAV / Emby / Jellyfin）分开，换点播片源不影响
/// 这里。两个入口共用这一块：
/// - 直播页的「直播设置」（[LiveSubscriptionsScreen]）：「使用」切换后回到直播。
/// - 设置 › 直播源（[embedded]）：设置分区的内容，「使用」只切换订阅、留在原地；
///   没有「返回直播」，焦点由设置页带进来（不自动聚焦）。
class LiveSourcesPanel extends ConsumerStatefulWidget {
  const LiveSourcesPanel({super.key, this.embedded = false});

  final bool embedded;

  @override
  ConsumerState<LiveSourcesPanel> createState() => _LiveSourcesPanelState();
}

class _LiveSourcesPanelState extends ConsumerState<LiveSourcesPanel> {
  final _addFocus = FocusNode(debugLabel: 'live:add');
  final _catalogFocus = FocusNode(debugLabel: 'live:catalogRefresh');
  bool _adding = false;

  @override
  void initState() {
    super.initState();
    liveAfterFrame((_) {
      if (mounted) unawaited(ref.read(liveProvider.notifier).syncCatalog());
    });
  }

  @override
  void dispose() {
    _addFocus.dispose();
    _catalogFocus.dispose();
    super.dispose();
  }

  Future<void> _add() async {
    if (_adding) return;
    final value = await showSbSheet<(String, String)>(
      context,
      width: 900,
      builder: (_) => const _AddLiveSheet(),
    );
    if (!mounted) return;
    _addFocus.requestFocus();
    if (value == null) return;
    setState(() => _adding = true);
    try {
      await ref.read(liveProvider.notifier).add(value.$1, value.$2);
      SbToast.show('已添加“${value.$1}”', icon: Icons.add_rounded);
    } catch (error) {
      SbToast.show(
        error is FormatException ? error.message : '保存订阅失败，请重试',
        icon: Icons.error_outline_rounded,
        tone: SbTone.bad,
      );
    } finally {
      if (mounted) setState(() => _adding = false);
    }
  }

  Future<void> _remove(String name, String url) async {
    final remove = await showSbConfirm(
      context,
      title: '移除直播订阅',
      lead: '移除“$name”及其缓存频道？服务器下发的订阅可以用“恢复预置订阅”找回。',
      confirmLabel: '移除',
      destructive: true,
    );
    if (!mounted) return;
    if (remove) {
      await ref.read(liveProvider.notifier).remove(url);
      SbToast.show(
        '已移除“$name”',
        icon: Icons.delete_outline_rounded,
        tone: SbTone.neutral,
      );
    }
    if (mounted) _addFocus.requestFocus();
  }

  /// 使用这个订阅。直播页进来的：把地址交还给直播页并回去（切换是异步的，
  /// 直播页等选中的订阅真正生效后再继续播放）。设置里：只切换，留在原地。
  void _use(LiveSubscription item) {
    final live = ref.read(liveProvider.notifier);
    if (!widget.embedded) {
      unawaited(live.select(item.url));
      _leave(item.url);
      return;
    }
    if (ref.read(liveProvider).selectedUrl == item.url) return;
    unawaited(live.select(item.url));
    SbToast.show('直播改用“${item.name}”');
  }

  /// 回到直播（直接打开本页时没有上一页，切到直播页）
  void _leave([String? chosen]) {
    if (context.canPop()) {
      context.pop(chosen);
    } else {
      context.go('/live');
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(liveProvider);
    // 服务器配置更新后订阅可能被删掉：焦点在被删的那一行上时，落到“更新直播配置”
    ref.listen(liveProvider, (previous, next) {
      if (previous?.catalogSyncedAt == next.catalogSyncedAt) return;
      final node = FocusManager.instance.primaryFocus;
      final label = node?.debugLabel ?? '';
      if (![
        'live:use:',
        'live:subscriptionRefresh:',
        'live:remove:',
      ].any(label.startsWith)) {
        return;
      }
      liveAfterFrame((_) {
        if (!mounted) return;
        final anchor = node?.context;
        if (anchor == null || !anchor.mounted) {
          _catalogFocus.requestFocus();
        } else {
          Scrollable.ensureVisible(anchor, alignment: 0.5);
        }
      });
    });
    final embedded = widget.embedded;
    final compact = context.design.compact;
    final status = state.catalogLoading
        ? '正在同步服务器直播订阅…'
        : state.catalogError ??
              (state.catalogSyncedAt == null
                  ? '尚未获取服务器直播配置'
                  : '直播配置已同步 · 自定义订阅单独保留');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (embedded)
          const SetHeader(
            title: '直播源',
            lead:
                '直播频道来自这里的 M3U 订阅，和首页、片库用的点播片源分开：'
                '点播换成 Emby 等私人服务器也照常能看直播。IPv6 频道需要当前网络支持 IPv6。',
          )
        else ...[
          Text('直播设置', style: SbText.h1),
          const SizedBox(height: 8),
          Text('支持 M3U 频道列表订阅。IPv6 频道需要当前网络支持 IPv6。', style: SbText.body),
          const SizedBox(height: 28),
        ],
        Wrap(
          spacing: 18,
          runSpacing: 18,
          children: [
            SbButton(
              label: _adding ? '正在添加' : '添加订阅',
              icon: Icons.add_rounded,
              primary: true,
              autofocus: !embedded,
              over: GlassOver.content,
              focusNode: _addFocus,
              onPressed: _add,
            ),
            if (!embedded)
              SbButton(
                label: '返回直播',
                icon: Icons.chevron_left_rounded,
                over: GlassOver.content,
                onPressed: () => _leave(),
              ),
            SbButton(
              label: state.catalogLoading ? '正在更新配置' : '更新直播配置',
              icon: Icons.sync_rounded,
              over: GlassOver.content,
              focusNode: _catalogFocus,
              onPressed: () => unawaited(
                ref.read(liveProvider.notifier).syncCatalog(force: true),
              ),
            ),
            if (state.hiddenOfficialCount > 0)
              SbButton(
                label: '恢复预置订阅',
                icon: Icons.restore_rounded,
                over: GlassOver.content,
                onPressed: () {
                  _catalogFocus.requestFocus();
                  unawaited(ref.read(liveProvider.notifier).restoreOfficial());
                },
              ),
          ],
        ),
        const SizedBox(height: 22),
        // 固定高度：同步状态变化时下面的列表不跳动
        SizedBox(
          height: MediaQuery.textScalerOf(context).scale(22) * 3 + 8,
          child: Align(
            alignment: Alignment.centerLeft,
            child: Row(
              children: [
                SbDot(
                  tone: state.catalogLoading
                      ? SbDotTone.warn
                      : state.catalogError != null
                      ? SbDotTone.bad
                      : SbDotTone.ok,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    status,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: SbText.sub.copyWith(
                      color: state.catalogError == null
                          ? SbColors.text2
                          : SbColors.warn,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(22, 20, 22, 12),
          child: Text(
            '订阅',
            style: SbText.sub.copyWith(fontWeight: FontWeight.w600),
          ),
        ),
        _Group(
          children: [
            if (state.subscriptions.isEmpty)
              Padding(
                padding: const EdgeInsets.all(24),
                child: Text('暂无订阅，请添加 M3U 地址', style: SbText.label),
              ),
            for (final (i, item) in state.subscriptions.indexed)
              _SubscriptionRow(
                key: ValueKey(item.id ?? item.url),
                index: i,
                item: item,
                state: state,
                compact: compact,
                onUse: () => _use(item),
                onRefresh: () => unawaited(
                  ref.read(liveProvider.notifier).refresh(item.url),
                ),
                onRemove: () => _remove(item.name, item.url),
              ),
          ],
        ),
      ],
    );
  }
}

/// 设置分组（`.group`）：淡底 + 细描边，行间距 2
class _Group extends StatelessWidget {
  const _Group({required this.children});
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.all(6),
    decoration: BoxDecoration(
      color: SbColors.faint,
      borderRadius: BorderRadius.circular(30),
      border: Border.all(color: const Color(0x14FFFFFF)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (var i = 0; i < children.length; i++) ...[
          if (i > 0) const SizedBox(height: 2),
          children[i],
        ],
      ],
    ),
  );
}

/// 一个订阅：整行 OK 使用这个订阅；右边是刷新、移除
class _SubscriptionRow extends StatelessWidget {
  const _SubscriptionRow({
    super.key,
    required this.index,
    required this.item,
    required this.state,
    required this.compact,
    required this.onUse,
    required this.onRefresh,
    required this.onRemove,
  });

  final int index;
  final LiveSubscription item;
  final LiveState state;
  final bool compact;
  final VoidCallback onUse;
  final VoidCallback onRefresh;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final selected = state.selectedUrl == item.url;
    final loading = state.loading.contains(item.url);
    final error = state.errors[item.url];
    final count = state.playlists[item.url]?.channels.length ?? 0;
    final (tone, text) = loading
        ? (SbDotTone.warn, '正在刷新频道…')
        : error != null
        ? (SbDotTone.bad, error)
        : (SbDotTone.ok, '$count 个缓存频道');
    return Row(
      children: [
        Expanded(
          child: SbSettingRow(
            title: item.name,
            debugLabel: 'live:use:$index',
            onPressed: onUse,
            subtitleWidget: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(item.url, maxLines: 1, overflow: TextOverflow.ellipsis),
                const SizedBox(height: 6),
                Row(
                  children: [
                    SbDot(tone: tone),
                    const SizedBox(width: 10),
                    Flexible(
                      child: Text(
                        text,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ],
            ),
            trailing: selected
                ? const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.check_rounded, size: 28),
                      SizedBox(width: 8),
                      Text('当前订阅'),
                    ],
                  )
                : SbValueTrailing(compact ? '使用' : '使用这个订阅'),
          ),
        ),
        const SizedBox(width: 12),
        SbRoundButton(
          icon: Icons.refresh_rounded,
          size: 56,
          tooltip: '刷新',
          over: GlassOver.content,
          debugLabel: 'live:subscriptionRefresh:$index',
          onPressed: onRefresh,
        ),
        const SizedBox(width: 12),
        SbRoundButton(
          icon: Icons.delete_outline_rounded,
          size: 56,
          tooltip: '移除',
          over: GlassOver.content,
          debugLabel: 'live:remove:$index',
          onPressed: onRemove,
        ),
        const SizedBox(width: 6),
      ],
    );
  }
}

/// 添加订阅面板：订阅名称、M3U 地址，上下键在输入框和按钮之间移动
class _AddLiveSheet extends StatefulWidget {
  const _AddLiveSheet();
  @override
  State<_AddLiveSheet> createState() => _AddLiveSheetState();
}

class _AddLiveSheetState extends State<_AddLiveSheet> {
  final _name = TextEditingController();
  final _url = TextEditingController();
  final _nameFocus = FocusNode(debugLabel: 'live:inputName');
  final _urlFocus = FocusNode(debugLabel: 'live:inputUrl');
  final _saveFocus = FocusNode(debugLabel: 'live:inputSave');
  final _cancelFocus = FocusNode(debugLabel: 'live:inputCancel');
  String? _error;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    for (final node in [_nameFocus, _urlFocus, _saveFocus, _cancelFocus]) {
      node.dispose();
    }
    super.dispose();
  }

  void _save() {
    try {
      if (_name.text.trim().isEmpty || _name.text.trim().length > 100) {
        throw const FormatException('请输入 1–100 个字符的订阅名称');
      }
      UrlPolicy.requireConfigUrl(_url.text.trim());
      Navigator.pop(context, (_name.text.trim(), _url.text.trim()));
    } on FormatException catch (error) {
      setState(() => _error = error.message);
    }
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.arrowDown &&
        key != LogicalKeyboardKey.arrowUp) {
      return KeyEventResult.ignored;
    }
    if (event is KeyDownEvent) {
      if (key == LogicalKeyboardKey.arrowDown) {
        if (_nameFocus.hasFocus) {
          _urlFocus.requestFocus();
        } else if (_urlFocus.hasFocus) {
          _saveFocus.requestFocus();
        }
      } else {
        if (_urlFocus.hasFocus) {
          _nameFocus.requestFocus();
        } else if (_saveFocus.hasFocus || _cancelFocus.hasFocus) {
          _urlFocus.requestFocus();
        }
      }
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: _key,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(
          title: '添加直播订阅',
          lead: '填写 M3U 频道列表的地址，添加后会自动下载频道。',
        ),
        _LiveField(
          controller: _name,
          focusNode: _nameFocus,
          label: '订阅名称',
          hint: '例如：家里的 IPTV',
          autofocus: true,
          maxLength: 100,
          action: TextInputAction.next,
          onSubmitted: (_) => _urlFocus.requestFocus(),
        ),
        const SizedBox(height: 18),
        _LiveField(
          controller: _url,
          focusNode: _urlFocus,
          label: 'M3U 地址',
          hint: 'https://…/channels.m3u',
          keyboard: TextInputType.url,
          onSubmitted: (_) => _save(),
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Row(
              children: [
                const SbDot(tone: SbDotTone.bad),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    _error!,
                    style: SbText.sub.copyWith(color: SbColors.warn),
                  ),
                ),
              ],
            ),
          ),
        const SizedBox(height: 30),
        Row(
          mainAxisAlignment: MainAxisAlignment.end,
          children: [
            SbButton(
              label: '取消',
              over: GlassOver.content,
              focusNode: _cancelFocus,
              onPressed: () => Navigator.pop(context),
            ),
            const SizedBox(width: 20),
            SbButton(
              label: '添加',
              icon: Icons.add_rounded,
              primary: true,
              over: GlassOver.content,
              focusNode: _saveFocus,
              onPressed: _save,
            ),
          ],
        ),
      ],
    ),
  );
}

/// 输入框：深色底，聚焦时白色描边（不用红色焦点）
class _LiveField extends StatelessWidget {
  const _LiveField({
    required this.controller,
    required this.focusNode,
    required this.label,
    this.hint,
    this.autofocus = false,
    this.maxLength,
    this.keyboard,
    this.action,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final String label;
  final String? hint;
  final bool autofocus;
  final int? maxLength;
  final TextInputType? keyboard;
  final TextInputAction? action;
  final ValueChanged<String>? onSubmitted;

  @override
  Widget build(BuildContext context) {
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: BorderRadius.circular(22),
      borderSide: BorderSide(color: color, width: width),
    );
    // 标签放在输入框上面：Material 的浮动标签会缩到 0.75 倍，电视上太小
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 8, bottom: 10),
          child: ListenableBuilder(
            listenable: focusNode,
            builder: (context, _) => Text(
              label,
              style: SbText.sub.copyWith(
                fontWeight: FontWeight.w600,
                color: focusNode.hasFocus ? SbColors.text : SbColors.text2,
              ),
            ),
          ),
        ),
        TextField(
          controller: controller,
          focusNode: focusNode,
          autofocus: autofocus,
          maxLength: maxLength,
          keyboardType: keyboard,
          textInputAction: action,
          onSubmitted: onSubmitted,
          cursorColor: Colors.white,
          style: SbText.label.copyWith(fontWeight: FontWeight.w500),
          decoration: InputDecoration(
            hintText: hint,
            counterText: '',
            filled: true,
            fillColor: const Color(0x14FFFFFF),
            hintStyle: SbText.label.copyWith(
              fontWeight: FontWeight.w400,
              color: SbColors.text3,
            ),
            contentPadding: const EdgeInsets.symmetric(
              horizontal: 26,
              vertical: 22,
            ),
            border: border(SbColors.hairline, 1.5),
            enabledBorder: border(SbColors.hairline, 1.5),
            focusedBorder: border(Colors.white, 3),
          ),
        ),
      ],
    );
  }
}
