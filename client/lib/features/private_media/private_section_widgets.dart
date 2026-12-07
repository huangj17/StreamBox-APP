part of 'private_section.dart';

extension on MediaKind {
  (String, IconData) get display => switch (this) {
    MediaKind.folder => ('文件夹', Icons.folder_outlined),
    MediaKind.series => ('剧集', Icons.video_library_outlined),
    MediaKind.season => ('季', Icons.collections_bookmark_outlined),
    MediaKind.movie => ('电影', Icons.movie_outlined),
    MediaKind.episode => ('单集', Icons.ondemand_video_outlined),
    MediaKind.file => ('视频文件', Icons.video_file_outlined),
  };
}

String _description(PrivateItem item, {bool continuing = false}) {
  final kind = item.kind.display.$1;
  final position = item.position;
  if (!item.playable || position == Duration.zero) return kind;
  if (!continuing && _finished(item)) return '$kind · 已看完';
  return '$kind · 看到 ${position.inMinutes}:${(position.inSeconds % 60).toString().padLeft(2, '0')}';
}

/// 私源封面只从本连接的图片接口读取；即使解码失败也不会拿片名查询外部服务。
class _Artwork extends ConsumerWidget {
  const _Artwork({required this.connection, required this.item});
  final PrivateConnection connection;
  final PrivateItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = item.image;
    final bytes = url == null
        ? null
        : ref
              .watch(privateImageProvider((connection: connection, url: url)))
              .valueOrNull;
    final fallback = Center(
      child: Icon(item.kind.display.$2, size: 38, color: SbColors.text2),
    );
    return ClipRRect(
      borderRadius: BorderRadius.circular(12),
      child: ColoredBox(
        color: SbColors.darkGlass,
        child: bytes == null
            ? fallback
            : Image.memory(
                bytes,
                fit: BoxFit.cover,
                cacheWidth: 250,
                errorBuilder: (_, _, _) => fallback,
              ),
      ),
    );
  }
}

class _ItemTile extends StatelessWidget {
  const _ItemTile({
    super.key,
    required this.connection,
    required this.item,
    required this.continuing,
    required this.onOpen,
    required this.onMenu,
    this.onPlay,
  });
  final PrivateConnection connection;
  final PrivateItem item;
  final bool continuing;
  final VoidCallback onOpen, onMenu;
  final VoidCallback? onPlay;

  @override
  Widget build(BuildContext context) => SbFocusRow(
    debugLabel: 'private-item-${item.id}',
    onPressed: onOpen,
    onMenu: onMenu,
    onPlay: onPlay,
    background: SbColors.faint,
    scale: 1.015,
    padding: const EdgeInsets.all(12),
    builder: (_, focused) => Row(
      children: [
        SizedBox(
          width: 82,
          height: 122,
          child: _Artwork(connection: connection, item: item),
        ),
        const SizedBox(width: 18),
        Expanded(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                item.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: SbText.label.copyWith(
                  color: focused ? SbColors.ink : SbColors.text,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _description(item, continuing: continuing),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: SbText.tiny.copyWith(
                  color: focused ? SbColors.ink2 : SbColors.text2,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

enum _ItemAction { open, favorite }

class _ItemSheet extends StatelessWidget {
  const _ItemSheet({
    required this.connection,
    required this.item,
    required this.liked,
    required this.resume,
  });
  final PrivateConnection connection;
  final PrivateItem item;
  final bool liked, resume;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          SizedBox(
            width: 94,
            height: 140,
            child: _Artwork(connection: connection, item: item),
          ),
          const SizedBox(width: 24),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  item.title,
                  style: SbText.h2,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
                const SizedBox(height: 6),
                Text(
                  _description(item, continuing: resume),
                  style: SbText.meta,
                ),
              ],
            ),
          ),
        ],
      ),
      const SizedBox(height: 24),
      SbOptionRow(
        title: !item.playable
            ? '打开目录'
            : resume && item.position > Duration.zero
            ? '继续播放'
            : '播放',
        icon: item.playable
            ? Icons.play_arrow_rounded
            : Icons.folder_open_rounded,
        autofocus: true,
        showCheck: false,
        onPressed: () => Navigator.pop(context, _ItemAction.open),
      ),
      SbOptionRow(
        title: liked ? '取消收藏' : '加入收藏',
        icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        showCheck: false,
        onPressed: () => Navigator.pop(context, _ItemAction.favorite),
      ),
    ],
  );
}

/// 从遥控器按确认打开系统输入法；未实现 IME action 的设备也可按下到搜索按钮。
class _KeywordSheet extends StatefulWidget {
  const _KeywordSheet({required this.initial});
  final String initial;
  @override
  State<_KeywordSheet> createState() => _KeywordSheetState();
}

class _KeywordSheetState extends State<_KeywordSheet> {
  late final _text = TextEditingController(text: widget.initial)
    ..selection = TextSelection.collapsed(offset: widget.initial.length);
  final _field = FocusNode(debugLabel: 'private-keyword-input');
  final _submit = FocusNode(debugLabel: 'private-keyword-submit');

  @override
  void dispose() {
    _text.dispose();
    _field.dispose();
    _submit.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    onKeyEvent: (_, e) {
      if (e is! KeyDownEvent) return KeyEventResult.ignored;
      if (_field.hasFocus && e.logicalKey == LogicalKeyboardKey.arrowDown) {
        _submit.requestFocus();
      } else if (_submit.hasFocus &&
          e.logicalKey == LogicalKeyboardKey.arrowUp) {
        _field.requestFocus();
      } else {
        return KeyEventResult.ignored;
      }
      return KeyEventResult.handled;
    },
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SbSheetHeader(title: '输入片名', lead: '使用系统输入法搜索这个账号的媒体。'),
        SetTextField(
          controller: _text,
          focusNode: _field,
          autofocus: true,
          hint: '片名或文件名',
          textInputAction: TextInputAction.search,
          onSubmitted: (s) => Navigator.pop(context, s),
        ),
        const SizedBox(height: 20),
        SbButton(
          label: '搜索',
          icon: Icons.search_rounded,
          focusNode: _submit,
          onPressed: () => Navigator.pop(context, _text.text),
        ),
      ],
    ),
  );
}
