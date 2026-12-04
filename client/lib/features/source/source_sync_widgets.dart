part of 'source_manage_page.dart';

String _sourceSyncTime(DateTime? time, {bool compact = false}) {
  if (time == null) return '尚未同步';
  final local = time.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${compact ? '' : '${local.year}-'}'
      '${two(local.month)}-${two(local.day)} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// 官方配置的同步状态（一行弱化说明，失败时变成警告色）
class _SourceSyncSummary extends StatelessWidget {
  final SourceGroup group;
  const _SourceSyncSummary({required this.group});

  @override
  Widget build(BuildContext context) {
    final status = group.loading
        ? '正在同步…'
        : group.error != null
        ? group.needsInitialSync
              ? '同步失败，暂无缓存'
              : '同步失败，沿用缓存'
        : group.needsInitialSync
        ? '尚未同步'
        : group.syncedAt == null
        ? '已缓存 · 自动更新'
        : '已同步 ${_sourceSyncTime(group.syncedAt, compact: true)} · 自动更新';
    return Text.rich(
      TextSpan(
        children: [
          TextSpan(text: status),
          if (!context.design.compact && Uri.parse(group.url).scheme == 'http')
            const TextSpan(
              text: ' · HTTP 未加密',
              style: TextStyle(color: SbColors.warn),
            ),
        ],
      ),
      key: const ValueKey('source-sync-summary'),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: SbText.sub.copyWith(
        color: group.error == null ? SbColors.text2 : SbColors.warn,
      ),
    );
  }
}

/// 同步 / 错误详情：长诊断信息不放在列表里，在面板里用方向键滚动阅读。
class _SourceSyncDetails extends ConsumerStatefulWidget {
  final String url;
  const _SourceSyncDetails({required this.url});

  @override
  ConsumerState<_SourceSyncDetails> createState() => _SourceSyncDetailsState();
}

class _SourceSyncDetailsState extends ConsumerState<_SourceSyncDetails> {
  final _scroll = ScrollController();
  final _closeFocus = FocusNode(debugLabel: 'source-sync-close');

  @override
  void dispose() {
    _scroll.dispose();
    _closeFocus.dispose();
    super.dispose();
  }

  KeyEventResult _readWithRemote(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final down = event.logicalKey == LogicalKeyboardKey.arrowDown;
    final up = event.logicalKey == LogicalKeyboardKey.arrowUp;
    if (!down && !up) return KeyEventResult.ignored;
    if (!_scroll.hasClients) {
      if (down) _closeFocus.requestFocus();
      return KeyEventResult.handled;
    }
    final position = _scroll.position;
    final next = (position.pixels + (down ? 120 : -120))
        .clamp(position.minScrollExtent, position.maxScrollExtent)
        .toDouble();
    if (down && next == position.pixels) {
      _closeFocus.requestFocus();
    } else {
      _scroll.animateTo(
        next,
        duration: const Duration(milliseconds: 120),
        curve: Curves.easeOut,
      );
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final group = ref.watch(sourceLibraryProvider).groups[widget.url];
    final official = SourceStorage.isBuiltIn(widget.url);
    final info = [
      if (official) ...[
        '配置版本：${group?.version ?? '—'}',
        '上次同步：${_sourceSyncTime(group?.syncedAt)}',
        '前台每 30 分钟检查，也可选择「立即更新」。',
      ],
      if (official) '配置源：${group?.name ?? '官方片源'}',
      '配置地址：${official ? SourceStorage.officialUrl : widget.url}',
      if (Uri.parse(widget.url).scheme == 'http')
        'HTTP 明文传输，存在被篡改风险，建议服务器启用 HTTPS。',
      if (group?.error != null) '错误详情：\n${group!.errorDetails ?? group.error}',
    ].join('\n\n');
    final maxHeight = math.min(
      560.0,
      math.max(160.0, context.design.size.height - 520),
    );
    return Column(
      key: const ValueKey('source-sync-sheet'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(
          title: official ? '同步详情' : '错误详情',
          lead: context.design.compact ? '配置状态与错误信息' : '↑↓ 滚动 · 确认或返回关闭',
        ),
        Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _readWithRemote,
          child: TvFocusable(
            debugLabel: 'source-sync-reader',
            autofocus: true,
            ensureVisibleOnFocus: false,
            onActivate: () => Navigator.pop(context),
            builder: (_, focused) => AnimatedContainer(
              duration: SbMotion.fast,
              decoration: BoxDecoration(
                color: const Color(0x0FFFFFFF),
                borderRadius: BorderRadius.circular(24),
                border: Border.all(
                  color: focused ? Colors.white : const Color(0x14FFFFFF),
                  width: focused ? 3 : 1,
                ),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(maxHeight: maxHeight),
                child: SingleChildScrollView(
                  key: const ValueKey('source-sync-scroll'),
                  controller: _scroll,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 26,
                    vertical: 22,
                  ),
                  child: Text(info, style: SbText.body.copyWith(height: 1.5)),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(height: 24),
        Align(
          alignment: Alignment.centerRight,
          child: SbButton(
            label: '关闭',
            focusNode: _closeFocus,
            over: GlassOver.content,
            expand: context.design.compact,
            onPressed: () => Navigator.pop(context),
          ),
        ),
      ],
    );
  }
}
