import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'models.dart';
import 'transport.dart';

typedef _Json = Map<String, dynamic>;

String? _text(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

Duration _duration(Object? ticks) => ticks is int && ticks > 0
    ? Duration(microseconds: ticks ~/ 10)
    : Duration.zero;

/// Older tokens were issued to the hash of the local connection ID.
String mediaServerDeviceId(PrivateConnection c) =>
    c.authDeviceId ??
    sha256.convert(utf8.encode(c.id)).toString().substring(0, 32);

/// Optional for login adapters. A valid token can be present even when the
/// rest of an authentication response is malformed and login throws.
abstract interface class RevocableMediaSession {
  String get sessionToken;
  Future<void> logout();
}

class MediaServerAdapter
    implements
        PrivateAdapter,
        PrivateCatalog,
        PrivateDetailSource,
        RevocableMediaSession,
        NamedPrivateServer,
        PrivateDanmakuSource {
  MediaServerAdapter(this._connection, this._token)
    : _transport = PrivateTransport(
        privateApiRoot(_connection.kind, _connection.base),
      ),
      _user = _connection.userId;

  final PrivateConnection _connection;
  final PrivateTransport _transport;
  String _token, _user;
  String? _serverName;
  bool get _emby => _connection.kind == PrivateKind.emby;
  late final _device = mediaServerDeviceId(_connection);
  @override
  Uri get requestRoot => _transport.base;

  Uri _url(List<String> tail, [Map<String, String> query = const {}]) {
    final root = _transport.base;
    if (tail.any(
      (p) =>
          p.isEmpty ||
          p == '.' ||
          p == '..' ||
          p.contains(RegExp(r'[/\\\x00-\x1f\x7f]')),
    )) {
      throw const FormatException('媒体服务器条目标识无效');
    }
    return root.replace(
      path: '${root.path}${tail.map(Uri.encodeComponent).join('/')}',
      queryParameters: query.isEmpty ? null : query,
    );
  }

  Map<String, String> _auth({required bool authenticated}) {
    final token = authenticated ? _token : '';
    _checkToken(token);
    _checkToken(_device);
    final identity =
        'MediaBrowser Client="StreamBox", Device="StreamBox", '
        'DeviceId="$_device", Version="1.0"';
    return _emby
        ? {
            'X-Emby-Authorization': identity,
            if (token.isNotEmpty) 'X-Emby-Token': token,
          }
        : {
            'Authorization': token.isEmpty
                ? identity
                : '$identity, Token="$token"',
          };
  }

  static void _checkToken(String token) {
    // Tokens travel in HTTP header values, including quoted attributes.
    if (token.codeUnits.any(
      (c) => c < 0x21 || c > 0x7e || c == 0x22 || c == 0x5c,
    )) {
      throw const FormatException('媒体服务器凭据无效');
    }
  }

  @override
  Map<String, String> get headers => _auth(authenticated: true);

  Future<_Json> _request(
    String method,
    List<String> path, {
    Map<String, String> query = const {},
    _Json? body,
    bool authenticated = true,
    bool emptyResponse = false,
  }) async {
    final result = await _requestAny(
      method,
      path,
      query: query,
      body: body,
      authenticated: authenticated,
      emptyResponse: emptyResponse,
    );
    if (result is _Json) return result;
    throw const FormatException('媒体服务器未返回有效 JSON 对象');
  }

  /// 和 [_request] 一样，但响应可以是数组（「最近添加」直接返回条目数组）
  Future<Object?> _requestAny(
    String method,
    List<String> path, {
    Map<String, String> query = const {},
    _Json? body,
    bool authenticated = true,
    bool emptyResponse = false,
  }) async {
    final (status, bytes) = await _transport.request(
      method,
      _url(path, query),
      headers: {
        ..._auth(authenticated: authenticated),
        'Accept': 'application/json',
        if (body != null) 'Content-Type': 'application/json; charset=utf-8',
      },
      body: body == null ? null : utf8.encode(jsonEncode(body)),
    );
    if (status < 200 || status >= 300) {
      throw StateError('媒体服务器请求失败（HTTP $status）');
    }
    if (emptyResponse) return <String, dynamic>{};
    try {
      final result = jsonDecode(utf8.decode(bytes));
      if (result is _Json || result is List) return result;
    } on FormatException {
      // Do not surface raw server responses (may include credentials).
    }
    throw const FormatException('媒体服务器未返回有效 JSON');
  }

  @override
  Future<(String, String)> login(String password) async {
    final data = await _request(
      'POST',
      ['Users', 'AuthenticateByName'],
      authenticated: false,
      body: {'Username': _connection.username, 'Pw': password},
    );
    final user = data['User'];
    final id = user is _Json ? _text(user['Id']) : null;
    final token = _text(data['AccessToken']);
    if (token == null) throw const FormatException('登录响应缺少令牌');
    _checkToken(token);
    _token = token;
    if (id == null) throw const FormatException('登录响应缺少用户');
    _user = id;
    _serverName = await _fetchServerName();
    return (id, token);
  }

  @override
  String? get serverName => _serverName;

  /// 登录响应里没有服务器名称，另外问一次。只用来起默认名：取不到（旧版本、
  /// 反向代理拦着、超时）就算了，不影响登录。
  Future<String?> _fetchServerName() async {
    try {
      final info = await _request('GET', [
        'System',
        'Info',
        'Public',
      ]).timeout(const Duration(seconds: 5));
      final raw = info['ServerName'];
      if (raw is! String) return null;
      final name = raw
          .replaceAll(RegExp(r'[\x00-\x1f\x7f]'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (name.isEmpty) return null;
      // 按字符截断，不切开 emoji
      return String.fromCharCodes(name.runes.take(60));
    } catch (_) {
      return null;
    }
  }

  @override
  String get sessionToken => _token;

  @override
  Future<void> logout() async {
    if (_token.isEmpty) return;
    await _request('POST', ['Sessions', 'Logout'], emptyResponse: true);
  }

  List<String> get _userPath {
    if (_user.isEmpty) throw StateError('尚未登录媒体服务器');
    return ['Users', _user];
  }

  // Jellyfin 10.8 requires the user in the path for views, resume and detail;
  // 10.10+ retains these routes, and Emby serves them under its own API root.
  List<String> get _itemsPath => [..._userPath, 'Items'];

  PrivateItem? _item(_Json data) {
    final id = _text(data['Id']);
    final title = _text(data['Name']);
    if (id == null || title == null) return null;
    final kind = switch (data['Type']) {
      'Series' => MediaKind.series,
      'Season' => MediaKind.season,
      'Movie' => MediaKind.movie,
      'Episode' => MediaKind.episode,
      'Folder' ||
      'CollectionFolder' ||
      'AggregateFolder' ||
      'UserView' ||
      'BoxSet' => MediaKind.folder,
      _ when data['MediaType'] == 'Video' => MediaKind.file,
      _ => null,
    };
    if (kind == null ||
        // 播放列表里的条目是 Playlist 类型，这里不支持，整个媒体库只会是空的
        const {
          'music',
          'books',
          'photos',
          'livetv',
          'playlists',
        }.contains(data['CollectionType'])) {
      return null;
    }
    final tags = data['ImageTags'];
    String? tag = tags is _Json ? _text(tags['Primary']) : null;
    String? owner = id;
    // 单集自己的图是横版剧照，详情页按横版卡片显示，要大一点
    final still = tag != null && data['Type'] == 'Episode';
    if (tag == null || tag.isEmpty) {
      tag = _text(data['SeriesPrimaryImageTag']);
      owner = _text(data['SeriesId']);
      if (tag == null || owner == null) {
        tag = _text(data['ParentPrimaryImageTag']);
        owner = _text(data['ParentPrimaryImageItemId']);
      }
    }
    final userData = data['UserData'];
    final rating = data['CommunityRating'];
    final year = data['ProductionYear'];
    final genres = data['Genres'];
    int? index(Object? v) => v is int && v >= 0 ? v : null;
    return PrivateItem(
      id: id,
      title: title,
      kind: kind,
      // 卡片按 250 像素宽解码：原来的 480 / 默认质量平均 260KB，这样约 30KB
      image: _image(
        owner,
        'Primary',
        tag,
        maxWidth: still ? 640 : 320,
        quality: 80,
      ),
      position: _duration(
        userData is _Json ? userData['PlaybackPositionTicks'] : null,
      ),
      duration: _duration(data['RunTimeTicks']),
      backdrop: _landscape(data, id),
      overview: _text(data['Overview'])?.trim(),
      year: year is int && year > 0 ? year : null,
      rating: rating is num && rating > 0 ? rating.toDouble() : null,
      genres: genres is List
          ? genres.whereType<String>().where((g) => g.isNotEmpty).toList()
          : const [],
      seriesName: _text(data['SeriesName']),
      season: index(data['ParentIndexNumber']),
      episode: index(data['IndexNumber']),
      played: userData is _Json && userData['Played'] == true,
    );
  }

  /// [owner] 的一张图；没有图（没有 tag）时为 null
  Uri? _image(
    String? owner,
    String type,
    String? tag, {
    String index = '',
    int maxWidth = 1280,
    int? quality,
  }) {
    if (owner == null || tag == null || tag.isEmpty) return null;
    return _url(
      ['Items', owner, 'Images', type, if (index.isNotEmpty) index],
      {
        'tag': tag,
        'maxWidth': '$maxWidth',
        if (quality != null) 'quality': '$quality',
      },
    );
  }

  /// 横版图：自己的背景图 → 上级（剧集）的背景图 → 自己 / 上级的缩略图
  Uri? _landscape(_Json data, String id) {
    String? first(Object? tags) =>
        tags is List ? tags.whereType<String>().firstOrNull : null;
    final thumbs = data['ImageTags'];
    return _image(
          id,
          'Backdrop',
          first(data['BackdropImageTags']),
          index: '0',
        ) ??
        _image(
          _text(data['ParentBackdropItemId']),
          'Backdrop',
          first(data['ParentBackdropImageTags']),
          index: '0',
        ) ??
        _image(id, 'Thumb', thumbs is _Json ? _text(thumbs['Thumb']) : null) ??
        _image(
          _text(data['ParentThumbItemId']),
          'Thumb',
          _text(data['ParentThumbImageTag']),
        ) ??
        _image(
          _text(data['SeriesId']),
          'Thumb',
          _text(data['SeriesThumbImageTag']),
        );
  }

  static const _listParams = {
    'EnableUserData': 'true',
    'Fields': 'PrimaryImageAspectRatio,Overview,Genres',
    'EnableImages': 'true',
    'ImageTypeLimit': '1',
  };
  static const _pageSize = 100;

  Future<List<PrivateItem>> _list(
    List<String> path,
    Map<String, String> params, {
    bool paged = true,
  }) async {
    final result = <PrivateItem>[];
    final seen = <String>{};
    var offset = 0;
    while (true) {
      final page = await _request(
        'GET',
        path,
        query: {
          ...params,
          if (paged) ...{
            'StartIndex': '$offset',
            'Limit': '$_pageSize',
            'EnableTotalRecordCount': 'true',
          },
        },
      );
      final rows = page['Items'];
      if (rows is! List) throw const FormatException('媒体服务器缺少片库列表');
      final before = seen.length;
      _collect(rows, seen, result);
      offset += rows.length;
      final total = page['TotalRecordCount'];
      if (!paged ||
          rows.isEmpty ||
          before == seen.length ||
          (total is int && total > 0
              ? offset >= total
              : rows.length < _pageSize)) {
        break;
      }
    }
    return result;
  }

  void _collect(List rows, Set<String> seen, List<PrivateItem> into) {
    for (final row in rows.whereType<_Json>()) {
      final id = _text(row['Id']);
      if (id == null || !seen.add(id)) continue;
      final item = _item(row);
      if (item != null) into.add(item);
    }
  }

  @override
  Future<PrivateItem?> details(String id) async =>
      _item(await _request('GET', [..._itemsPath, id], query: _listParams));

  /// 单个条目的接口本来就返回全部字段（演职人员、文件和流、全部背景图）
  /// 服务器装了 Danmu 弹幕插件时这一集的弹幕：插件把弹幕存成视频旁边的
  /// B 站格式 XML，Emby 版（fengymi/emby-plugin-danmu）和 Jellyfin 版
  /// （cxfksword/jellyfin-plugin-danmu）都从 `api/danmu/{id}/raw` 给出。
  /// 没装插件、这一集没有弹幕时为 null（Jellyfin 回 404，Emby 回空内容）。
  @override
  Future<String?> danmakuXml(PrivateItem item) async {
    if (!item.playable) return null;
    try {
      final (_, bytes) = await _transport.request(
        'GET',
        _url(['api', 'danmu', item.id, 'raw']),
        headers: {
          ..._auth(authenticated: true),
          'Accept': 'text/xml, application/xml',
        },
        maxBytes: privateDanmakuMaxBytes,
      );
      final text = utf8.decode(bytes, allowMalformed: true);
      return text.trim().isEmpty ? null : text;
    } catch (e) {
      if (PrivateTransport.notFound(e)) return null;
      rethrow;
    }
  }

  @override
  Future<PrivateDetail?> fullDetails(String id) async {
    final data = await _request('GET', [..._itemsPath, id], query: _listParams);
    final item = _item(data);
    if (item == null) return null;
    final tags = data['ImageTags'];
    String? own(String type) => tags is _Json ? _text(tags[type]) : null;
    String? first(Object? tags) =>
        tags is List ? tags.whereType<String>().firstOrNull : null;

    List<Uri> backdrops(String? owner, Object? list) => [
      if (owner != null && list is List)
        for (var i = 0; i < list.length && i < 12; i++)
          ?_image(owner, 'Backdrop', _text(list[i]), index: '$i'),
    ];
    var stills = backdrops(id, data['BackdropImageTags']);
    if (stills.isEmpty) {
      stills = backdrops(
        _text(data['ParentBackdropItemId']),
        data['ParentBackdropImageTags'],
      );
    }

    final people = <PrivatePerson>[];
    final rawPeople = data['People'];
    for (final p
        in rawPeople is List ? rawPeople.whereType<_Json>() : <_Json>[]) {
      final name = _text(p['Name'])?.trim();
      if (name == null || name.isEmpty) continue;
      people.add(
        PrivatePerson(
          name: name,
          role: _text(p['Role'])?.trim(),
          type: switch (p['Type']) {
            'Actor' => PrivatePersonType.actor,
            'GuestStar' => PrivatePersonType.guest,
            'Director' => PrivatePersonType.director,
            'Writer' => PrivatePersonType.writer,
            'Producer' => PrivatePersonType.producer,
            _ => PrivatePersonType.other,
          },
          image: _image(
            _text(p['Id']),
            'Primary',
            _text(p['PrimaryImageTag']),
            maxWidth: 240,
            quality: 80,
          ),
        ),
      );
      if (people.length >= 40) break;
    }

    final critic = data['CriticRating'];
    final taglines = data['Taglines'];
    final studios = data['Studios'];
    final episode = item.kind == MediaKind.episode;
    return PrivateDetail(
      item: item,
      seriesId: episode ? _text(data['SeriesId']) : null,
      seasonId: episode ? _text(data['SeasonId']) : null,
      logo:
          _image(id, 'Logo', own('Logo'), maxWidth: 800) ??
          _image(
            _text(data['ParentLogoItemId']),
            'Logo',
            _text(data['ParentLogoImageTag']),
            maxWidth: 800,
          ),
      backdrop:
          _image(
            id,
            'Backdrop',
            first(data['BackdropImageTags']),
            index: '0',
            maxWidth: 1920,
          ) ??
          _image(
            _text(data['ParentBackdropItemId']),
            'Backdrop',
            first(data['ParentBackdropImageTags']),
            index: '0',
            maxWidth: 1920,
          ),
      poster:
          _image(id, 'Primary', own('Primary'), maxWidth: 900) ??
          _image(
            _text(data['SeriesId']),
            'Primary',
            _text(data['SeriesPrimaryImageTag']),
            maxWidth: 900,
          ),
      stills: stills,
      premiere: _date(data['PremiereDate']),
      ended: data['Status'] == 'Ended' ? _date(data['EndDate']) : null,
      officialRating: _text(data['OfficialRating'])?.trim(),
      criticRating: critic is num && critic > 0 && critic <= 100
          ? critic.round()
          : null,
      tagline: taglines is List
          ? taglines
                .whereType<String>()
                .map((t) => t.trim())
                .where((t) => t.isNotEmpty)
                .firstOrNull
          : null,
      studios: [
        if (studios is List)
          for (final s in studios.whereType<_Json>())
            if (_text(s['Name'])?.trim() case final name? when name.isNotEmpty)
              name,
      ],
      people: people,
      sources: _sources(data['MediaSources']),
    );
  }

  @override
  Future<List<PrivateItem>> similar(String id, {int limit = 20}) async {
    final user = _userPath.last;
    final data = await _request(
      'GET',
      ['Items', id, 'Similar'],
      query: {..._listParams, 'UserId': user, 'Limit': '$limit'},
    );
    final rows = data['Items'];
    if (rows is! List) throw const FormatException('媒体服务器缺少相似内容');
    final items = <PrivateItem>[];
    // 不含它自己
    _collect(rows, {id}, items);
    return items;
  }

  /// 「2025-07-18T00:00:00.0000000Z」只取年月日（按服务器的日期显示，不换算
  /// 时区）；0001 年之类的占位日期不算
  static DateTime? _date(Object? value) {
    final m = value is String
        ? RegExp(r'^(\d{4})-(\d{2})-(\d{2})').firstMatch(value)
        : null;
    if (m == null) return null;
    final year = int.parse(m[1]!);
    if (year < 1850) return null;
    return DateTime(year, int.parse(m[2]!), int.parse(m[3]!));
  }

  static int? _positive(Object? v) => v is num && v > 0 ? v.toInt() : null;

  static List<PrivateMediaSource> _sources(Object? raw) => [
    if (raw is List)
      for (final s in raw.whereType<_Json>())
        if (_text(s['Id']) case final id?)
          PrivateMediaSource(
            id: id,
            name: _text(s['Name'])?.trim(),
            fileName: _fileName(s),
            container: _text(s['Container'])?.trim(),
            size: _positive(s['Size']),
            bitrate: _positive(s['Bitrate']),
            streams: _streams(s['MediaStreams']),
          ),
  ];

  /// 服务器上的路径只取文件名。远程来源（strm、网盘直链）的路径是网址，
  /// 可能带签名，不显示。
  static String? _fileName(_Json source) {
    final path = _text(source['Path']);
    if (path == null || path.contains('://') || source['Protocol'] == 'Http') {
      return null;
    }
    final name = path.split(RegExp(r'[/\\]')).last.trim();
    return name.isEmpty ? null : name;
  }

  static List<PrivateMediaStream> _streams(Object? raw) => [
    if (raw is List)
      for (final m in raw.whereType<_Json>())
        if (switch (m['Type']) {
              'Video' => PrivateStreamKind.video,
              'Audio' => PrivateStreamKind.audio,
              'Subtitle' => PrivateStreamKind.subtitle,
              _ => null,
            }
            case final kind?)
          PrivateMediaStream(
            kind: kind,
            title: _text(m['DisplayTitle'])?.trim(),
            codec: _text(m['Codec'])?.trim(),
            profile: _text(m['Profile'])?.trim(),
            language: _text(m['Language'])?.trim(),
            range: kind == PrivateStreamKind.video ? _range(m) : null,
            width: _positive(m['Width']),
            height: _positive(m['Height']),
            bitrate: _positive(m['BitRate']),
            bitDepth: _positive(m['BitDepth']),
            channels: _positive(m['Channels']),
            frameRate: switch (m['RealFrameRate'] ?? m['AverageFrameRate']) {
              final num r when r > 0 => r.toDouble(),
              _ => null,
            },
            isDefault: m['IsDefault'] == true,
            external: m['IsExternal'] == true,
          ),
  ];

  /// Jellyfin 的 VideoRangeType、Emby 的 ExtendedVideoType / VideoRange
  static String? _range(_Json m) {
    for (final key in const [
      'VideoRangeType',
      'ExtendedVideoSubType',
      'ExtendedVideoType',
      'VideoRange',
    ]) {
      final r = _text(m[key])?.toLowerCase();
      if (r == null) continue;
      if (r.contains('dovi') || r.contains('dolby')) return '杜比视界';
      if (r.contains('hdr10plus') || r.contains('hdr10+')) return 'HDR10+';
      if (r.contains('hdr10')) return 'HDR10';
      if (r.contains('hlg') || r.contains('hyperloggamma')) return 'HLG';
      if (r.contains('hdr')) return 'HDR';
      if (r == 'sdr') return 'SDR';
    }
    return null;
  }

  @override
  Future<List<PrivateItem>> latest(String parent, {int limit = 24}) async {
    final rows = await _requestAny(
      'GET',
      [..._itemsPath, 'Latest'],
      query: {
        ..._listParams,
        'ParentId': parent,
        'Limit': '$limit',
        'GroupItems': 'true',
      },
    );
    if (rows is! List) throw const FormatException('媒体服务器缺少最近添加列表');
    final result = <PrivateItem>[];
    _collect(rows, {}, result);
    return result;
  }

  static Map<String, String> _sortParams(PrivateSort sort) => switch (sort) {
    PrivateSort.added || PrivateSort.updated || PrivateSort.popular => {
      'SortBy': 'DateCreated,SortName',
      'SortOrder': 'Descending',
    },
    PrivateSort.name => {'SortBy': 'SortName', 'SortOrder': 'Ascending'},
    PrivateSort.rating => {
      'SortBy': 'CommunityRating,SortName',
      'SortOrder': 'Descending',
    },
    PrivateSort.year => {
      'SortBy': 'ProductionYear,PremiereDate,SortName',
      'SortOrder': 'Descending',
    },
  };

  @override
  Future<({List<PrivateItem> items, int? total})> page(
    String parent, {
    required int start,
    required int limit,
    PrivateSort sort = PrivateSort.added,
  }) async {
    final data = await _request(
      'GET',
      _itemsPath,
      query: {
        ..._listParams,
        ..._sortParams(sort),
        'ParentId': parent,
        'Recursive': 'false',
        'StartIndex': '$start',
        'Limit': '$limit',
        'EnableTotalRecordCount': 'true',
      },
    );
    final rows = data['Items'];
    if (rows is! List) throw const FormatException('媒体服务器缺少片库列表');
    final items = <PrivateItem>[];
    _collect(rows, {}, items);
    final total = data['TotalRecordCount'];
    return (items: items, total: total is int && total >= 0 ? total : null);
  }

  @override
  Future<List<PrivateItem>> browse(String? parent) async => parent == null
      ? _list([..._userPath, 'Views'], {}, paged: false)
      : _byNumber(
          await _list(_itemsPath, {
            ..._listParams,
            'ParentId': parent,
            'Recursive': 'false',
            'SortBy': 'SortName',
            'SortOrder': 'Ascending',
          }),
        );

  /// 剧集下的季、季下的单集按季号 / 集号排（Emby 单集的 SortName 不带集号，
  /// 按名称排会乱）；没有编号的保持服务器的名称顺序，排在后面。其他目录不动。
  static List<PrivateItem> _byNumber(List<PrivateItem> items) {
    const numbered = {MediaKind.season, MediaKind.episode};
    if (!items.every((x) => numbered.contains(x.kind)) ||
        !items.any((x) => x.episode != null)) {
      return items;
    }
    const none = 1 << 30;
    final indexed = [for (var i = 0; i < items.length; i++) (i, items[i])]
      ..sort((a, b) {
        int cmp(int? x, int? y) => (x ?? none).compareTo(y ?? none);
        final c = cmp(a.$2.season, b.$2.season);
        if (c != 0) return c;
        final e = cmp(a.$2.episode, b.$2.episode);
        return e != 0 ? e : a.$1.compareTo(b.$1);
      });
    return [for (final e in indexed) e.$2];
  }

  @override
  Future<List<PrivateItem>> search(String query) async {
    if (query.trim().isEmpty) return [];
    return _list(_itemsPath, {
      ..._listParams,
      'Recursive': 'true',
      'SearchTerm': query.trim(),
      'IncludeItemTypes': 'Movie,Series,Episode,Video,MusicVideo',
    });
  }

  @override
  Future<List<PrivateItem>> resume() =>
      _list([..._itemsPath, 'Resume'], {..._listParams, 'MediaTypes': 'Video'});

  @override
  Future<PrivateStream> resolve(PrivateItem item) async {
    if (!item.playable) throw StateError('不能播放媒体目录');
    // A cached browse/resume row may be stale after playback on another client.
    final current = await _request('GET', [..._itemsPath, item.id]);
    final data = current['UserData'];
    final position = _duration(
      data is _Json ? data['PlaybackPositionTicks'] : null,
    );
    final info = await _request(
      'POST',
      ['Items', item.id, 'PlaybackInfo'],
      query: {'UserId': _user},
      body: {
        'UserId': _user,
        'StartTimeTicks': position.inMicroseconds * 10,
        'EnableDirectPlay': true,
        'EnableDirectStream': false,
        'EnableTranscoding': false,
        'AutoOpenLiveStream': false,
        'DeviceProfile': {
          'Name': 'StreamBox',
          'DirectPlayProfiles': [
            {'Type': 'Video'},
          ],
          'TranscodingProfiles': [],
          'ContainerProfiles': [],
          'CodecProfiles': [],
          'SubtitleProfiles': [],
        },
      },
    );
    final sources = info['MediaSources'];
    if (info['ErrorCode'] == null && sources is List) {
      final direct = [
        for (final src in sources.whereType<_Json>())
          if (_text(src['Id']) != null &&
              src['SupportsDirectPlay'] == true &&
              const {'File', 'Http'}.contains(src['Protocol']) &&
              !const {
                'm3u8',
                'm3u',
                'hls',
                'dash',
                'mpd',
                'strm',
              }.contains(_text(src['Container'])?.toLowerCase()) &&
              src['RequiresOpening'] != true &&
              src['IsInfiniteStream'] != true)
            src,
      ];
      // Prefer a file on the server's own disk. Remote sources (strm or cloud
      // links, Protocol=Http) are common on shared servers; the server serves
      // them through the same static API, proxied or as a redirect that the
      // media transport follows without credentials (public HTTPS only).
      final src =
          direct.where((s) => s['Protocol'] == 'File').firstOrNull ??
          direct.firstOrNull;
      if (src != null) {
        final source = _text(src['Id'])!;
        final session = _text(info['PlaySessionId']) ?? '';
        // A server-side Path can be a NAS mount or another URL. Never follow
        // it, DirectStreamUrl or TranscodingUrl; use the authenticated static API.
        return PrivateStream(
          _url(
            ['Videos', item.id, 'stream'],
            {
              'Static': 'true',
              'MediaSourceId': source,
              if (session.isNotEmpty) 'PlaySessionId': session,
            },
          ),
          sourceId: source,
          sessionId: session,
          position: position,
        );
      }
    }
    throw UnsupportedError('服务器没有提供可直接播放的原文件（不请求转码或封装转换）');
  }

  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async {
    await _request(
      'POST',
      [
        'Sessions',
        'Playing',
        if (event == ReportEvent.progress)
          'Progress'
        else if (event == ReportEvent.stop)
          'Stopped',
      ],
      body: {
        'ItemId': item.id,
        'MediaSourceId': stream.sourceId,
        if (stream.sessionId.isNotEmpty) 'PlaySessionId': stream.sessionId,
        'PositionTicks': position.isNegative ? 0 : position.inMicroseconds * 10,
        if (event != ReportEvent.stop) ...{
          'IsPaused': paused,
          'CanSeek': true,
          'PlayMethod': 'DirectPlay',
        },
      },
      emptyResponse: true,
    );
  }

  @override
  void close() => _transport.close();
}
