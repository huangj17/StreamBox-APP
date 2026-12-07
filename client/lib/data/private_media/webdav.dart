import 'dart:async';
import 'dart:collection';
import 'dart:convert';

import 'package:xml/xml.dart';

import 'models.dart';
import 'transport.dart';

const _dav = 'DAV:';
const _properties = '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/>
<d:getcontenttype/><d:getcontentlength/></d:prop></d:propfind>''';
final _videoExtension = RegExp(
  r'\.(?:mkv|mk3d|webm|mp4|m4v|mov|avi|wmv|flv|mpg|mpeg|m2v|vob|ts|m2ts|mts|ogv|3gp|3g2|rm|rmvb|asf|f4v)$',
  caseSensitive: false,
);
final _imageExtension = RegExp(r'\.(?:jpe?g|png|webp)$', caseSensitive: false);
final _okStatus = RegExp(r'^HTTP/\S+\s+2\d\d(?:\s|$)', caseSensitive: false);

/// 封面图片的大小上限（再大的图不取，换下一个候选）
const privateImageMaxBytes = 8 << 20;

const _artworkScheme = 'webdav-artwork';

/// WebDAV 条目封面的占位地址。WebDAV 没有图片接口，封面是和视频放在一起的
/// 图片文件，要列出目录才知道是哪个；取图前由 [WebDavAdapter.artwork] 换成
/// 真正的文件地址。只由条目路径决定，本机播放记录、收藏里的条目也能用。
///
/// [wide]：横版背景（舞台背景、继续观看卡片），没有时用竖版海报。
Uri webDavArtwork(PrivateItem item, {required bool wide}) => Uri(
  scheme: _artworkScheme,
  path:
      '${item.kind == MediaKind.folder ? 'folder' : 'file'}/'
      '${wide ? 'wide' : 'poster'}',
  queryParameters: {'id': item.id},
);

List<String> _parts(Uri uri) {
  final parts = uri.pathSegments.toList();
  if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();
  return parts;
}

bool _safePart(String part) =>
    part.isNotEmpty &&
    part != '.' &&
    part != '..' &&
    !part.contains(RegExp(r'[/\\\x00-\x1f\x7f]'));

class WebDavAdapter
    implements PrivateAdapter, PrivateArtworkLookup, PrivateDanmakuSource {
  WebDavAdapter(this._connection, this._password)
    : _transport = PrivateTransport(
        privateApiRoot(_connection.kind, _connection.base),
      );

  final PrivateConnection _connection;
  final PrivateTransport _transport;
  String _password;

  /// 列过的目录里的封面图片（键是目录的条目 ID，根目录为空串）。只在这个会话
  /// 的内存里；再次浏览目录时更新。
  final _artwork = <String, Future<_Artwork>>{};

  // 只为找封面列目录时，同时最多发几个 PROPFIND（一屏卡片同时出现）
  static const _maxLookups = 4;
  int _lookups = 0;
  final _waiting = Queue<Completer<void>>();

  @override
  Uri get requestRoot => _transport.base;

  Map<String, String> _auth(String password) => {
    if (_connection.username.isNotEmpty)
      'Authorization':
          'Basic ${base64Encode(utf8.encode('${_connection.username}:$password'))}',
  };

  @override
  Map<String, String> get headers => _auth(_password);

  Uri _resource(String? id, {bool directory = false}) {
    final parts = id == null
        ? <String>[]
        : id.split('/').map(Uri.decodeComponent).toList();
    if (!parts.every(_safePart)) throw const FormatException('WebDAV 路径无效');
    // Keep the server's escaped octets. Rebuilding with pathSegments changes
    // e.g. "%26" to "&", which need not identify the same DAV resource.
    return requestRoot.replace(
      path:
          '${requestRoot.path}${id ?? ''}${directory && id != null ? '/' : ''}',
    );
  }

  @override
  Future<(String, String)> login(String password) async {
    final (isDirectory, _, _) = await _list(null, '0', _auth(password));
    if (!isDirectory) throw const FormatException('所选 WebDAV 地址不是目录');
    _password = password;
    return ('', password);
  }

  /// 目录是否存在、目录里的视频和子目录、可当封面的图片
  Future<(bool, List<PrivateItem>, _Artwork)> _list(
    String? parent,
    String depth,
    Map<String, String> auth,
  ) async {
    final directory = _resource(parent, directory: true);
    final (status, data) = await _transport.request(
      'PROPFIND',
      directory,
      headers: {
        ...auth,
        'Depth': depth,
        'Content-Type': 'application/xml; charset=utf-8',
      },
      body: utf8.encode(_properties),
    );
    if (status != 207) throw StateError('WebDAV 目录请求失败（HTTP $status）');
    final XmlElement root;
    try {
      root = XmlDocument.parse(utf8.decode(data)).rootElement;
    } on XmlException {
      throw const FormatException('WebDAV 未返回有效 XML');
    } on FormatException {
      throw const FormatException('WebDAV 未返回有效 XML');
    }
    if (root.name.local != 'multistatus' || root.name.namespaceUri != _dav) {
      throw const FormatException('WebDAV 未返回 DAV:multistatus');
    }

    final prefix = _parts(directory);
    final rootLength = _parts(_connection.base).length;
    final entries = <String, PrivateItem>{};
    final images = <String, Uri>{};
    final videos = <String>{};
    var isDirectory = false;
    for (final response in root.findElements('response', namespace: _dav)) {
      final href = response
          .getElement('href', namespace: _dav)
          ?.innerText
          .trim();
      if (href == null || href.isEmpty) continue;
      final ref = Uri.tryParse(href);
      if (ref == null) continue;
      final url = directory.resolveUri(ref);
      if (url.scheme != directory.scheme ||
          url.host != directory.host ||
          url.port != directory.port ||
          url.userInfo.isNotEmpty ||
          url.hasQuery ||
          url.hasFragment) {
        continue;
      }
      List<String> parts;
      try {
        parts = _parts(url);
      } on FormatException {
        continue;
      }
      if (parts.length < prefix.length ||
          parts.length > prefix.length + 1 ||
          !parts.every(_safePart) ||
          !prefix.indexed.every((e) => e.$2 == parts[e.$1])) {
        continue;
      }

      final props = response
          .findElements('propstat', namespace: _dav)
          .where(
            (p) => _okStatus.hasMatch(
              p.getElement('status', namespace: _dav)?.innerText.trim() ?? '',
            ),
          )
          .expand((p) => p.findElements('prop', namespace: _dav))
          .toList();
      if (props.isEmpty) {
        if (parts.length == prefix.length) {
          throw const FormatException('无法读取 WebDAV 目录属性');
        }
        continue;
      }
      XmlElement? property(String name) => props
          .expand((p) => p.findElements(name, namespace: _dav))
          .firstOrNull;
      final folder =
          property('resourcetype')?.getElement('collection', namespace: _dav) !=
          null;
      if (parts.length == prefix.length) {
        isDirectory = folder;
        continue;
      }
      final mime = property('getcontenttype')?.innerText.trim().toLowerCase();
      if (!folder &&
          (_imageExtension.hasMatch(parts.last) ||
              const {'image/jpeg', 'image/png', 'image/webp'}.contains(mime))) {
        final size = int.tryParse(
          property('getcontentlength')?.innerText.trim() ?? '',
        );
        if (size == null || size <= privateImageMaxBytes) {
          images.putIfAbsent(_stem(parts.last), () => url);
        }
        continue;
      }
      if (!folder &&
          !(mime?.startsWith('video/') ?? false) &&
          !_videoExtension.hasMatch(parts.last)) {
        continue;
      }
      if (!folder) videos.add(_stem(parts.last));
      final name = property('displayname')?.innerText.trim();
      final id = url.path
          .split('/')
          .skip(1 + rootLength)
          .take(parts.length - rootLength)
          .join('/');
      entries[id] = PrivateItem(
        id: id,
        title: name == null || name.isEmpty ? parts.last : name,
        kind: folder ? MediaKind.folder : MediaKind.file,
      );
    }
    return (
      isDirectory,
      entries.values.toList(),
      _Artwork(images, videos.toList()),
    );
  }

  @override
  Future<List<PrivateItem>> browse(String? parent) async {
    final (_, items, artwork) = await _list(parent, '1', headers);
    // 卡片的封面多半就在刚列出的这个目录里，取图时不用再列一次
    _artwork[parent ?? ''] = Future.value(artwork);
    return items;
  }

  // WebDAV has no interoperable full-text search. Keep this to one Depth: 1
  // request at the configured root; never recursively enumerate a NAS.
  @override
  Future<List<PrivateItem>> search(String query) async {
    final term = query.trim().toLowerCase();
    if (term.isEmpty) return [];
    return (await browse(null))
        .where(
          (e) =>
              e.playable &&
              (e.title.toLowerCase().contains(term) ||
                  Uri.decodeComponent(
                    e.id.split('/').last,
                  ).toLowerCase().contains(term)),
        )
        .toList();
  }

  @override
  Future<List<PrivateItem>> resume() async => [];

  @override
  Future<PrivateStream> resolve(PrivateItem item) async {
    if (!item.playable) throw StateError('不能播放 WebDAV 目录');
    return PrivateStream(_resource(item.id), position: item.position);
  }

  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async {}

  /// 视频旁边的同名弹幕文件（`片名.mkv` → `片名.xml`）；没有时为 null
  @override
  Future<String?> danmakuXml(PrivateItem item) async {
    if (!item.playable) return null;
    final id = item.id.replaceFirst(RegExp(r'\.[^./]*$'), '.xml');
    if (id == item.id) return null;
    try {
      final (_, bytes) = await _transport.request(
        'GET',
        _resource(id),
        headers: headers,
        maxBytes: privateDanmakuMaxBytes,
      );
      final text = utf8.decode(bytes, allowMalformed: true);
      return text.trim().isEmpty ? null : text;
    } catch (e) {
      if (PrivateTransport.notFound(e)) return null;
      rethrow;
    }
  }

  /// 把 [webDavArtwork] 的占位地址换成目录里的图片文件；没有封面时为 null。
  /// 按 Kodi / Jellyfin / Emby 本地图片的命名找：
  ///
  /// - 视频文件：同名的 `片名-poster.jpg`、`片名.jpg`；横版 `片名-fanart.jpg`、
  ///   `片名-landscape.jpg`，单集截图 `片名-thumb.jpg`。目录里只有这一个视频
  ///   时（一部电影一个目录）也认 `poster.jpg`、`fanart.jpg`。
  /// - 目录：里面的 `poster.jpg`、`folder.jpg`、`cover.jpg`，横版 `fanart.jpg`、
  ///   `backdrop.jpg`、`landscape.jpg`；里面只有一个视频时也认它的同名图片；
  ///   都没有时看上一级目录里的 `目录名-poster.jpg`、季封面 `season01-poster.jpg`。
  ///
  /// 横版找不到时用竖版海报。
  @override
  Future<Uri?> artwork(Uri image) async {
    if (image.scheme != _artworkScheme) return image;
    final id = image.queryParameters['id'];
    final [type, role] = image.pathSegments.length == 2
        ? image.pathSegments
        : const ['', ''];
    if (id == null || id.isEmpty || role != 'poster' && role != 'wide') {
      return null;
    }
    final wide = role == 'wide';
    final parts = id.split('/');
    final parent = parts.take(parts.length - 1).join('/');
    final String name;
    try {
      name = Uri.decodeComponent(parts.last).toLowerCase();
    } on ArgumentError {
      return null;
    }
    Uri? find(_Artwork art, Iterable<String> names) =>
        names.map((n) => art.images[n]).nonNulls.firstOrNull;
    List<String> own(String stem, {required bool wide}) => wide
        ? ['$stem-fanart', '$stem-backdrop', '$stem-landscape']
        : ['$stem-poster', stem, '$stem-cover'];

    switch (type) {
      case 'file':
        final art = await _artworkIn(parent);
        final stem = _stem(name);
        final only = art.videos.length == 1 && art.videos.single == stem;
        final poster =
            find(art, own(stem, wide: false)) ??
            (only ? find(art, _posters) : null) ??
            find(art, ['$stem-thumb']);
        if (!wide) return poster;
        return find(art, [...own(stem, wide: true), '$stem-thumb']) ??
            (only ? find(art, _wides) : null) ??
            poster;
      case 'folder':
        final art = await _artworkIn(id);
        final single = art.videos.length == 1 ? art.videos.single : null;
        Uri? inside(bool wide) =>
            find(art, wide ? _wides : _posters) ??
            (single == null ? null : find(art, own(single, wide: wide)));
        Future<Uri?> beside(bool wide) async {
          final season = _seasonOf(name);
          return find(await _artworkIn(parent), [
            ...own(name, wide: wide),
            if (season != null)
              for (final s in season) '$s-${wide ? 'fanart' : 'poster'}',
          ]);
        }

        Future<Uri?> poster() async => inside(false) ?? await beside(false);
        if (!wide) return poster();
        return inside(true) ?? await beside(true) ?? await poster();
    }
    return null;
  }

  static const _posters = [
    'poster',
    'folder',
    'cover',
    'default',
    'movie',
    'show',
  ];
  static const _wides = ['fanart', 'backdrop', 'background', 'landscape'];
  static final _season = RegExp(
    r'^(?:season|series|s)[\s._-]*(\d{1,3})$|^第\s*(\d{1,3})\s*季$',
  );

  /// 季目录（Season 1、S01、第 1 季、Specials）在剧集目录里的封面文件名
  static List<String>? _seasonOf(String folder) {
    if (folder == 'specials') return const ['season-specials', 'season00'];
    final m = _season.firstMatch(folder);
    if (m == null) return null;
    final n = int.parse(m[1] ?? m[2]!);
    return [
      if (n == 0) 'season-specials',
      'season${n.toString().padLeft(2, '0')}',
    ];
  }

  Future<_Artwork> _artworkIn(String directory) {
    final cached = _artwork[directory];
    if (cached != null) return cached;
    final pending = _limited(
      () => _list(directory.isEmpty ? null : directory, '1', headers),
    ).then((r) => r.$3);
    _artwork[directory] = pending;
    // 列失败（网络、权限）不记下来，下次再试
    pending.then<void>(
      (_) {},
      onError: (Object _) {
        if (identical(_artwork[directory], pending)) {
          _artwork.remove(directory);
        }
      },
    );
    return pending;
  }

  Future<T> _limited<T>(Future<T> Function() task) async {
    if (_lookups < _maxLookups) {
      _lookups++;
    } else {
      final turn = Completer<void>();
      _waiting.add(turn);
      await turn.future; // 前一个让出的名额
    }
    try {
      return await task();
    } finally {
      if (_waiting.isNotEmpty) {
        _waiting.removeFirst().complete();
      } else {
        _lookups--;
      }
    }
  }

  @override
  void close() => _transport.close();
}

/// 小写、去掉扩展名的文件名
String _stem(String filename) {
  final name = filename.toLowerCase();
  final dot = name.lastIndexOf('.');
  return dot > 0 ? name.substring(0, dot) : name;
}

/// 一个目录里能当封面的图片和视频
final class _Artwork {
  const _Artwork(this.images, this.videos);

  /// 小写、去掉扩展名的文件名 → 地址
  final Map<String, Uri> images;

  /// 视频小写、去掉扩展名的文件名
  final List<String> videos;
}
