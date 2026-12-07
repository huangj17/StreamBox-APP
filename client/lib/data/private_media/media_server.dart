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

class MediaServerAdapter implements PrivateAdapter, RevocableMediaSession {
  MediaServerAdapter(this._connection, this._token)
    : _transport = PrivateTransport(
        privateApiRoot(_connection.kind, _connection.base),
      ),
      _user = _connection.userId;

  final PrivateConnection _connection;
  final PrivateTransport _transport;
  String _token, _user;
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
    if (emptyResponse) return {};
    try {
      final result = jsonDecode(utf8.decode(bytes));
      if (result is _Json) return result;
    } on FormatException {
      // Do not surface raw server responses (may include credentials).
    }
    throw const FormatException('媒体服务器未返回有效 JSON 对象');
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
    return (id, token);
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
        const {
          'music',
          'books',
          'photos',
          'livetv',
        }.contains(data['CollectionType'])) {
      return null;
    }
    final tags = data['ImageTags'];
    String? tag = tags is _Json ? _text(tags['Primary']) : null;
    String? owner = id;
    if (tag == null || tag.isEmpty) {
      tag = _text(data['SeriesPrimaryImageTag']);
      owner = _text(data['SeriesId']);
      if (tag == null || owner == null) {
        tag = _text(data['ParentPrimaryImageTag']);
        owner = _text(data['ParentPrimaryImageItemId']);
      }
    }
    final userData = data['UserData'];
    return PrivateItem(
      id: id,
      title: title,
      kind: kind,
      image: tag == null || owner == null
          ? null
          : _url(
              ['Items', owner, 'Images', 'Primary'],
              {'tag': tag, 'maxWidth': '480'},
            ),
      position: _duration(
        userData is _Json ? userData['PlaybackPositionTicks'] : null,
      ),
      duration: _duration(data['RunTimeTicks']),
    );
  }

  static const _listParams = {
    'EnableUserData': 'true',
    'Fields': 'PrimaryImageAspectRatio',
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
      for (final row in rows.whereType<_Json>()) {
        final id = _text(row['Id']);
        if (id == null || !seen.add(id)) continue;
        final item = _item(row);
        if (item != null) result.add(item);
      }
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

  @override
  Future<List<PrivateItem>> browse(String? parent) => parent == null
      ? _list([..._userPath, 'Views'], {}, paged: false)
      : _list(_itemsPath, {
          ..._listParams,
          'ParentId': parent,
          'Recursive': 'false',
          'SortBy': 'SortName',
          'SortOrder': 'Ascending',
        });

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
      for (final src in sources.whereType<_Json>()) {
        final source = _text(src['Id']);
        if (source == null ||
            src['SupportsDirectPlay'] != true ||
            src['Protocol'] != 'File' ||
            const {
              'm3u8',
              'm3u',
              'hls',
              'dash',
              'mpd',
              'strm',
            }.contains(_text(src['Container'])?.toLowerCase()) ||
            src['RequiresOpening'] == true ||
            src['IsInfiniteStream'] == true) {
          continue;
        }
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
    throw UnsupportedError('服务器未提供可直接播放的静态原文件（不支持转码或封装转换）');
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
