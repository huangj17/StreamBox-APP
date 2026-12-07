import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/video_item.dart';
import '../../data/models/watch_history.dart';
import '../../data/private_media/models.dart';
import '../../data/private_media/playback_sync.dart';
import '../../data/private_media/runtime.dart';
import '../../ui/backdrop.dart';
import '../../ui/tokens.dart';
import '../../widgets/letter_poster.dart';

/// 私人服务器的片子在首页、片库里借用公共片子的卡片和主推区显示：先映射成
/// [VideoItem]，原条目和连接挂在 [privateTitleOf] 上。打开、播放、菜单、收藏
/// 由 `title_actions` 按私人服务器分发；封面和舞台背景只用连接自己的凭据取图，
/// 不会拿片名去查第三方封面。
typedef PrivateTitle = ({PrivateConnection connection, PrivateItem item});

/// 映射出来的 [VideoItem.siteKey] 前缀（不会和公共站点的 key 撞上）
const privateSitePrefix = 'private:';

final _titles = Expando<PrivateTitle>('private-title');

/// 这部片子来自私人服务器时返回原条目和连接
PrivateTitle? privateTitleOf(VideoItem video) => _titles[video];

extension MediaKindDisplay on MediaKind {
  (String, IconData) get display => switch (this) {
    MediaKind.folder => ('文件夹', Icons.folder_outlined),
    MediaKind.series => ('剧集', Icons.video_library_outlined),
    MediaKind.season => ('季', Icons.collections_bookmark_outlined),
    MediaKind.movie => ('电影', Icons.movie_outlined),
    MediaKind.episode => ('单集', Icons.ondemand_video_outlined),
    MediaKind.file => ('视频文件', Icons.video_file_outlined),
  };
}

/// 单集：「第 3 集」「第 2 季 第 3 集」（第 1 季不写季）；季：「第 2 季」；
/// 没有编号或其他类型时为空
String privateEpisodeLabel(PrivateItem item) {
  final season = item.season, episode = item.episode;
  if (item.kind == MediaKind.season) {
    return episode == null ? '' : '第 $episode 季';
  }
  if (item.kind != MediaKind.episode) return '';
  if (episode == null) return season == null ? '' : '第 $season 季';
  return [
    if (season != null && season > 1) '第 $season 季',
    '第 $episode 集',
  ].join(' ');
}

String _clock(Duration d) =>
    '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

VideoItem privateVideo(PrivateConnection c, PrivateItem item) {
  final episode = item.kind == MediaKind.episode;
  final ep = privateEpisodeLabel(item);
  final v = VideoItem(
    id: item.id,
    // 单集用剧名做大标题，集名、集数放在下面
    title: episode && (item.seriesName ?? '').isNotEmpty
        ? item.seriesName!
        : item.title,
    cover: '',
    year: item.year?.toString(),
    category: item.genres.isEmpty ? null : item.genres.take(3).join(' / '),
    remarks: episode
        ? [
            if (ep.isNotEmpty) ep,
            if ((item.seriesName ?? '').isNotEmpty) item.title,
          ].join(' · ')
        : null,
    description: item.overview,
    score: item.rating?.toStringAsFixed(1),
    siteKey: '$privateSitePrefix${c.id}',
    // 单集挂在剧集下面显示（大标题是剧名）
    mediaType: episode ? MediaKind.series.display.$1 : item.kind.display.$1,
  );
  _titles[v] = (connection: c, item: item);
  return v;
}

/// 继续观看卡片和主推区要的观看记录（只用来显示进度，不写进公共记录）
WatchHistory privateHistory(PrivateConnection c, PrivateItem item) {
  final ep = privateEpisodeLabel(item);
  return WatchHistory(
    videoId: item.id,
    siteKey: '$privateSitePrefix${c.id}',
    title: item.title,
    cover: '',
    episodeName: ep.isNotEmpty ? ep : '看到 ${_clock(item.position)}',
    episodeIndex: 0,
    positionMs: item.position.inMilliseconds,
    durationMs: item.duration.inMilliseconds,
    updatedAt: DateTime.fromMillisecondsSinceEpoch(0),
  );
}

/// 私人片子的封面（公共片子返回 null，照常用图片地址）
Widget? privateArtworkOf(VideoItem video, {bool wide = false}) {
  final t = privateTitleOf(video);
  if (t == null) return null;
  return PrivateArtwork(
    connection: t.connection,
    item: t.item,
    wide: wide,
    letter: true,
  );
}

/// 私人片子的舞台背景（公共片子返回 null）。只用连接自己的凭据取图，取不到
/// 时用片名生成的颜色渐变，不查第三方封面。
BackdropSpec? privateBackdropOf(WidgetRef ref, VideoItem video) {
  final t = privateTitleOf(video);
  if (t == null) return null;
  final url = privateImageOf(t.connection, t.item, wide: true);
  PrivateImage? image;
  if (url != null) {
    try {
      final session = ref.read(privateAdapterProvider(t.connection));
      image = PrivateImage(
        '${t.connection.id}|$url',
        () => fetchPrivateImage(session, url),
      );
    } catch (_) {
      // 片源已经切换：只显示颜色渐变
    }
  }
  return BackdropSpec(
    title: '',
    seed: video.title,
    lookup: false,
    image: image,
    imageKey: image?.cacheKey,
  );
}

/// 用连接自己的凭据取图的 [ImageProvider]（舞台背景用）。只在内存的
/// ImageCache 里，不落盘。
@immutable
class PrivateImage extends ImageProvider<PrivateImage> {
  const PrivateImage(this.cacheKey, this._load);

  /// 连接 + 图片地址
  final String cacheKey;
  final Future<Uint8List> Function() _load;

  @override
  Future<PrivateImage> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(this);

  @override
  ImageStreamCompleter loadImage(
    PrivateImage key,
    ImageDecoderCallback decode,
  ) => MultiFrameImageStreamCompleter(codec: _codec(decode), scale: 1);

  Future<ui.Codec> _codec(ImageDecoderCallback decode) async {
    final bytes = await _load();
    return decode(await ui.ImmutableBuffer.fromUint8List(bytes));
  }

  @override
  bool operator ==(Object other) =>
      other is PrivateImage && other.cacheKey == cacheKey;

  @override
  int get hashCode => cacheKey.hashCode;

  @override
  String toString() => 'PrivateImage';
}

/// 私源封面只从本连接的图片接口读取；即使解码失败也不会拿片名查询外部服务。
///
/// [wide]：横版卡片优先用背景图。[letter]：没有图时显示片名字母海报（和公共
/// 片子没有封面时一样），否则显示类型图标。
class PrivateArtwork extends ConsumerWidget {
  const PrivateArtwork({
    super.key,
    required this.connection,
    required this.item,
    this.wide = false,
    this.letter = false,
    this.radius = 12,
    this.cacheWidth = 250,
  });
  final PrivateConnection connection;
  final PrivateItem item;
  final bool wide;
  final bool letter;
  final double radius;
  final int cacheWidth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final url = privateImageOf(connection, item, wide: wide);
    final bytes = _watchImage(ref, connection, url);
    final fallback = letter
        ? LetterPoster(title: item.title, seed: item.title)
        : Center(
            child: Icon(item.kind.display.$2, size: 38, color: SbColors.text2),
          );
    final body = ColoredBox(
      color: SbColors.darkGlass,
      child: bytes == null
          ? fallback
          : Image.memory(
              bytes,
              fit: BoxFit.cover,
              width: double.infinity,
              height: double.infinity,
              cacheWidth: wide ? cacheWidth * 2 : cacheWidth,
              errorBuilder: (_, _, _) => fallback,
            ),
    );
    if (radius <= 0) return body;
    return ClipRRect(borderRadius: BorderRadius.circular(radius), child: body);
  }
}

/// 本连接的一张图；已经下载过的直接用，回到页面时不先闪一下占位图
Uint8List? _watchImage(WidgetRef ref, PrivateConnection connection, Uri? url) {
  if (url == null) return null;
  try {
    final hit = cachedPrivateImage(
      ref.read(privateAdapterProvider(connection)),
      url,
    );
    if (hit != null) return hit;
  } catch (_) {
    return null; // 片源已经切换
  }
  return ref
      .watch(privateImageProvider((connection: connection, url: url)))
      .valueOrNull;
}

/// 本连接的任意一张图（片名图、演职人员头像、剧照）：没有底色，取不到或还在
/// 下载时显示 [placeholder]。
class PrivatePicture extends ConsumerWidget {
  const PrivatePicture({
    super.key,
    required this.connection,
    required this.url,
    this.fit = BoxFit.cover,
    this.alignment = Alignment.center,
    this.cacheWidth,
    this.placeholder = const SizedBox.shrink(),
  });
  final PrivateConnection connection;
  final Uri? url;
  final BoxFit fit;
  final Alignment alignment;
  final int? cacheWidth;
  final Widget placeholder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bytes = _watchImage(ref, connection, url);
    if (bytes == null) return placeholder;
    return Image.memory(
      bytes,
      fit: fit,
      alignment: alignment,
      cacheWidth: cacheWidth,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => placeholder,
    );
  }
}

/// 详情页主推区的背景图：横图铺满；竖图（WebDAV 没有横版背景时退回的海报、
/// 只有海报的片子）放在右半边，左边缘羽化，和舞台背景的竖版海报一样。
/// 取不到时什么也不画（后面是舞台背景）。
class PrivateHeroPicture extends ConsumerStatefulWidget {
  const PrivateHeroPicture({
    super.key,
    required this.connection,
    required this.url,
    this.alignment = Alignment.center,
  });
  final PrivateConnection connection;
  final Uri? url;

  /// 横图的裁切位置
  final Alignment alignment;

  @override
  ConsumerState<PrivateHeroPicture> createState() => _PrivateHeroPictureState();
}

class _PrivateHeroPictureState extends ConsumerState<PrivateHeroPicture> {
  Uint8List? _bytes;
  MemoryImage? _image;
  ImageStream? _stream;
  ImageStreamListener? _listener;

  /// 解码后才知道横竖（null：还没解码好）
  bool? _portrait;
  bool _building = false;

  void _watch(Uint8List bytes) {
    if (identical(bytes, _bytes)) return;
    _stop();
    _bytes = bytes;
    _portrait = null;
    final image = _image = MemoryImage(bytes);
    final listener = _listener = ImageStreamListener((info, _) {
      final portrait = info.image.height > info.image.width;
      info.dispose();
      if (!identical(image, _image)) return;
      // 已经解码过的图在 addListener 里同步回调：还在 build 里，直接记下
      if (_building) {
        _portrait = portrait;
      } else if (mounted) {
        setState(() => _portrait = portrait);
      }
    }, onError: (_, _) {});
    (_stream = image.resolve(ImageConfiguration.empty)).addListener(listener);
  }

  void _stop() {
    final listener = _listener;
    if (listener != null) _stream?.removeListener(listener);
    _stream = null;
    _listener = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _watchImage(ref, widget.connection, widget.url);
    if (bytes == null) return const SizedBox.shrink();
    _building = true;
    _watch(bytes);
    _building = false;
    final image = _image!;
    return switch (_portrait) {
      null => const SizedBox.shrink(),
      false => Image(
        image: image,
        fit: BoxFit.cover,
        alignment: widget.alignment,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
      ),
      true => Align(
        alignment: Alignment.centerRight,
        child: FractionallySizedBox(
          widthFactor: .5,
          heightFactor: 1,
          child: ShaderMask(
            blendMode: BlendMode.dstIn,
            shaderCallback: (r) => const LinearGradient(
              colors: [Color(0x00000000), Color(0xFF000000)],
              stops: [0, .45],
            ).createShader(r),
            child: Image(
              image: image,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
              gaplessPlayback: true,
              filterQuality: FilterQuality.medium,
            ),
          ),
        ),
      ),
    };
  }
}

// ═══════════════ 数据 ═══════════════

typedef PrivateFolderRequest = ({PrivateConnection connection, String parent});

/// 首页的数据在切到别的分区后再留 5 分钟：切回来直接显示，不重新加载、
/// 不闪骨架（和公共片源的首页行一样）。换账号时随连接一起重建。
void _keepForAWhile(Ref ref) {
  final link = ref.keepAlive();
  final expiry = Timer(const Duration(minutes: 5), link.close);
  ref.onDispose(expiry.cancel);
}

/// 媒体库列表（Emby / Jellyfin 的媒体库，WebDAV 的根目录）
final privateViewsProvider = FutureProvider.autoDispose
    .family<List<PrivateItem>, PrivateConnection>((ref, c) {
      _keepForAWhile(ref);
      return ref.watch(privateAdapterProvider(c)).browse(null);
    });

/// 一个媒体库里最近添加的条目（首页的一行）
final privateLatestProvider = FutureProvider.autoDispose
    .family<List<PrivateItem>, PrivateFolderRequest>((ref, r) {
      _keepForAWhile(ref);
      return privateLatest(
        ref.watch(privateAdapterProvider(r.connection)),
        r.parent,
      );
    });

typedef PrivateSearchRequest = ({PrivateConnection connection, String keyword});

/// 在这个私人服务器里按片名搜索（搜索页用）。结果映射成 [VideoItem]，和首页、
/// 片库同一套卡片；只映射一次，重建时卡片还是同一个对象。
final privateSearchProvider = FutureProvider.autoDispose
    .family<List<VideoItem>, PrivateSearchRequest>((ref, r) async {
      final items = await ref
          .watch(privateAdapterProvider(r.connection))
          .search(r.keyword);
      return [for (final i in items) privateVideo(r.connection, i)];
    });

/// 收藏变了（页面按这个刷新收藏状态）
final privateFavoriteRevisionProvider = StateProvider.family<int, String>(
  (_, _) => 0,
);

/// 服务器的续看清单（WebDAV 没有，用本机记录）
final privateResumeProvider = FutureProvider.autoDispose
    .family<List<PrivateItem>, PrivateConnection>((ref, c) async {
      _keepForAWhile(ref);
      ref.watch(privateCatalogRevisionProvider(c.id));
      final adapter = ref.watch(privateAdapterProvider(c));
      var cancelled = false;
      ref.onDispose(() => cancelled = true);
      await ref.watch(privatePlaybackSyncProvider).settled(c.id);
      return cancelled ? const <PrivateItem>[] : adapter.resume();
    });

List<PrivateItem> _localContinue(List<PrivateItem> history) => [
  for (final item in history)
    if (item.playable && item.position > Duration.zero && !item.isFinished())
      item,
];

/// 继续观看：服务器清单（空清单也是一次成功同步：其他设备可能已看完）；
/// 本机记录只用于 WebDAV 或还没取到最新清单时的回退，不能和服务器清单合并。
({List<PrivateItem> items, bool loading, bool failed}) privateContinue(
  WidgetRef ref,
  PrivateConnection c,
) {
  ref.watch(privateCatalogRevisionProvider(c.id));
  final remote = c.kind == PrivateKind.webdav
      ? null
      : ref.watch(privateResumeProvider(c));
  final items = remote != null && !remote.isLoading && !remote.hasError
      ? remote.requireValue
      : _localContinue(ref.watch(privateStoreProvider).history(c.id));
  return (
    items: items,
    loading: remote?.isLoading ?? false,
    failed: remote != null && remote.hasError && !remote.isLoading,
  );
}

bool privateIsFavorite(WidgetRef ref, PrivateConnection c, String id) {
  ref.watch(privateFavoriteRevisionProvider(c.id));
  return ref.read(privateStoreProvider).favorites(c.id).any((x) => x.id == id);
}
