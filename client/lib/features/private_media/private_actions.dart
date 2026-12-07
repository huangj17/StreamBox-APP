part of 'private_section.dart';

/// 私人服务器的目录栈（[PrivateSection] 提供）：首页、片库里的剧集、季和文件夹
/// 在当前分区里一层层打开，返回键逐层退回到原来的卡片。
class PrivateBrowserScope extends InheritedWidget {
  const PrivateBrowserScope({
    super.key,
    required this.openFolder,
    required super.child,
  });

  final void Function(PrivateItem item, [FocusNode? from]) openFolder;

  static PrivateBrowserScope? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PrivateBrowserScope>();

  @override
  bool updateShouldNotify(PrivateBrowserScope oldWidget) => false;
}

void _openFolderFrom(BuildContext context, PrivateItem item, FocusNode? from) {
  final scope = PrivateBrowserScope.maybeOf(context);
  if (scope != null) {
    scope.openFolder(item, from);
  } else if (context.mounted) {
    // 不在私人分区里（比如从别的页面推进来）：去片库找
    context.go('/library');
  }
}

/// 播放结束回来后焦点还在原来的卡片上（期间用户已经移走的不管）
void _restoreFocus(FocusNode? origin) {
  sbAfterFrame((_) {
    final current = FocusManager.instance.primaryFocus;
    if (sbNodeAlive(current) && current is! FocusScopeNode) return;
    if (sbNodeAlive(origin) && origin!.canRequestFocus) origin.requestFocus();
  });
}

Future<void> _playFrom(
  BuildContext context,
  PrivateConnection connection,
  PrivateItem item,
  FocusNode? origin, {
  List<PrivateItem> episodes = const [],
}) async {
  if (PrivatePlayerScreen.showing) return;
  final PrivatePlayback target = (
    connection: connection,
    item: item,
    episodes: episodes,
  );
  await context.push('/private-player', extra: target);
  _restoreFocus(origin);
}

/// OK（首页、片库的私人片子）：在当前分区里打开下一层，目录是海报网格，其他
/// 都是详情页。不在私人分区里时（没有目录栈）能播放的打开详情浮层。
Future<void> openPrivateTitle(
  BuildContext context,
  WidgetRef ref,
  PrivateTitle title,
) async {
  final origin = FocusManager.instance.primaryFocus;
  if (!title.item.playable || PrivateBrowserScope.maybeOf(context) != null) {
    _openFolderFrom(context, title.item, origin);
    return;
  }
  await showPrivateDetails(context, ref, title);
}

/// 播放键：直接播放（有进度从服务器记录的位置续播）；目录打开下一层
Future<void> playPrivateTitle(
  BuildContext context,
  WidgetRef ref,
  PrivateTitle title,
) async {
  final origin = FocusManager.instance.primaryFocus;
  if (!title.item.playable) {
    _openFolderFrom(context, title.item, origin);
    return;
  }
  await _playFrom(context, title.connection, title.item, origin);
}

/// 收藏 / 取消收藏当前账号的这部片子。返回新的状态，保存失败返回 null。
Future<bool?> togglePrivateFavorite(
  WidgetRef ref,
  PrivateConnection connection,
  PrivateItem item,
) async {
  final store = ref.read(privateStoreProvider);
  final liked = store.favorites(connection.id).any((x) => x.id == item.id);
  try {
    await store.toggleFavorite(connection.id, item);
    ref.read(privateFavoriteRevisionProvider(connection.id).notifier).state++;
    SbToast.show(
      liked ? '已取消收藏' : '已加入当前账号的收藏',
      icon: Icons.favorite_border_rounded,
    );
    return !liked;
  } catch (_) {
    SbToast.show('收藏未保存，请重试', icon: Icons.error_outline, tone: SbTone.bad);
    return null;
  }
}

/// 详情浮层：海报、简介，「播放 / 继续播放」或「打开目录」，「收藏」。只在
/// 私人分区外面用（分区里打开详情页）。
Future<void> showPrivateDetails(
  BuildContext context,
  WidgetRef ref,
  PrivateTitle title, {
  bool? resume,
}) async {
  final origin = FocusManager.instance.primaryFocus;
  final (:connection, :item) = title;
  // 私人分区里每样东西都有自己的详情页（快捷菜单的「查看详情」也去那里）
  if (PrivateBrowserScope.maybeOf(context) != null) {
    _openFolderFrom(context, item, origin);
    return;
  }
  final liked = ref
      .read(privateStoreProvider)
      .favorites(connection.id)
      .any((x) => x.id == item.id);
  ModalRoute<dynamic>? sheet;
  final action = await showSbSheet<_ItemAction>(
    context,
    width: 700,
    builder: (ctx) {
      sheet = ModalRoute.of(ctx);
      return _ItemSheet(
        connection: connection,
        item: item,
        liked: liked,
        resume: resume ?? (item.position > Duration.zero && !item.isFinished()),
      );
    },
  );
  // 等浮层把焦点交还后再推播放器或进下一层，不然路由会把焦点交给已卸载的卡片
  await sheet?.completed;
  if (!context.mounted || action == null) return;
  if (action == _ItemAction.open) {
    if (item.playable) {
      await _playFrom(context, connection, item, origin);
    } else {
      _openFolderFrom(context, item, origin);
    }
    return;
  }
  await togglePrivateFavorite(ref, connection, item);
  _restoreFocus(origin);
}

/// 长按 OK / 菜单键：和公共片子同一个快捷菜单
Future<void> showPrivateTitleMenu(
  BuildContext context,
  WidgetRef ref,
  PrivateTitle title, {
  BuildContext? from,
}) {
  final (:connection, :item) = title;
  final liked = ref
      .read(privateStoreProvider)
      .favorites(connection.id)
      .any((x) => x.id == item.id);
  final resume = item.position > Duration.zero && !item.isFinished();
  return showSbQuickMenu(
    context,
    from: from,
    title: item.title,
    meta: _description(item, continuing: resume),
    image: PrivateArtwork(
      connection: connection,
      item: item,
      letter: true,
      radius: 0,
    ),
    items: [
      if (item.playable) ...[
        SbMenuItem(
          icon: Icons.play_arrow_rounded,
          filled: true,
          title: resume ? '继续播放' : '播放',
          debugLabel: 'menu-play',
          onSelected: () => playPrivateTitle(context, ref, title),
        ),
        SbMenuItem(
          icon: Icons.info_outline_rounded,
          title: '查看详情',
          debugLabel: 'menu-info',
          onSelected: () => showPrivateDetails(context, ref, title),
        ),
      ] else
        SbMenuItem(
          icon: Icons.folder_open_rounded,
          filled: true,
          title: '打开',
          debugLabel: 'menu-open',
          onSelected: () => openPrivateTitle(context, ref, title),
        ),
      SbMenuItem(
        icon: liked ? Icons.favorite_rounded : Icons.favorite_border_rounded,
        filled: liked,
        title: liked ? '取消收藏' : '加入收藏',
        debugLabel: 'menu-fav',
        onSelected: () => togglePrivateFavorite(ref, connection, item),
      ),
    ],
  );
}
