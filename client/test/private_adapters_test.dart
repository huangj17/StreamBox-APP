import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/adapters.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:xml/xml.dart';

typedef Json = Map<String, dynamic>;
typedef Handler = Future<void> Function(HttpRequest request);

Future<Uri> _server(Handler handler) async {
  final socket = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final failures = <Object>[];
  socket.listen((request) async {
    try {
      await handler(request);
    } catch (e, stack) {
      failures.add('$e\n$stack');
      request.response.statusCode = 500;
    } finally {
      await request.response.close();
    }
  });
  addTearDown(() async {
    await socket.close(force: true);
    expect(failures, isEmpty);
  });
  return Uri.parse('http://127.0.0.1:${socket.port}/');
}

PrivateConnection _connection(
  PrivateKind kind,
  Uri base, {
  String user = 'streambox',
  String userId = '',
}) => PrivateConnection(
  id: 'device1',
  name: 'test',
  kind: kind,
  base: base,
  username: user,
  userId: userId,
);

void _json(HttpRequest req, Object value) {
  req.response.headers.contentType = ContentType.json;
  req.response.write(jsonEncode(value));
}

Future<Json> _body(HttpRequest req) async =>
    jsonDecode(await utf8.decoder.bind(req).join()) as Json;

void main() {
  group('WebDAV', () {
    const root = '/dav/%E6%88%91%20%26%20TV/';
    const video = '%E7%89%87%20%23%20100%25%3F.MKV';
    const filename = '片 # 100%?.MKV';
    const basic = 'Basic c3RyZWFtYm94OnM6cA==';
    String row(
      String href, {
      bool folder = false,
      String? mime,
      String? title,
    }) =>
        '''<D:response><D:href>$href</D:href>
<D:propstat><D:prop><D:resourcetype>${folder ? '<D:collection/>' : ''}</D:resourcetype>
${title == null ? '' : '<D:displayname>$title</D:displayname>'}
${mime == null ? '' : '<D:getcontenttype>$mime</D:getcontenttype>'}</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat>
<D:propstat><D:prop><D:displayname>ignored</D:displayname><D:getcontenttype>video/mp4</D:getcontenttype></D:prop><D:status>HTTP/1.1 404 Not Found</D:status></D:propstat></D:response>''';
    for (final anonymous in [false, true]) {
      test('${anonymous ? "匿名" : "Basic"}：根目录、编码、Depth 1 与搜索范围', () async {
        final calls = <String>[];
        final base = await _server((req) async {
          expect(req.method, 'PROPFIND');
          expect(req.headers.value('Authorization'), anonymous ? null : basic);
          final depth = req.headers.value('Depth')!;
          final xml = XmlDocument.parse(await utf8.decoder.bind(req).join());
          final props = xml.findAllElements('prop', namespace: 'DAV:').single;
          expect(
            props.childElements.map((p) => p.name.local),
            containsAll(['resourcetype', 'displayname', 'getcontenttype']),
          );
          final path = req.uri.path;
          calls.add('$depth $path');
          final rows = <String>[row(path, folder: true)];
          if (depth == '1' && path == root) {
            rows.addAll([
              row('${root}Box/', folder: true),
              row(video), // Relative href, encoded literal '#', '%' and '?'.
              row('${root}no-ext', mime: 'video/mp4', title: 'Camera'),
              row('${root}cover.jpg', mime: 'image/jpeg'),
              row(
                '${root}bad.txt',
              ), // 404 propstat's video MIME must not count.
              row('https://elsewhere.invalid$root$video'),
              row('/outside.mov'), row('${root}Box/deep.mp4'),
              row(video), // Same file returned twice.
            ]);
          } else if (depth == '1' && path == '${root}Box/') {
            rows.add(row('deep.mp4'));
          }
          req.response.statusCode = 207;
          req.response.write(
            '<D:multistatus xmlns:D="DAV:">${rows.join()}</D:multistatus>',
          );
        });
        final adapter = createPrivateAdapter(
          _connection(
            PrivateKind.webdav,
            base.resolve(root.substring(0, root.length - 1)),
            user: anonymous ? '' : 'streambox',
          ),
          'old',
        );
        addTearDown(adapter.close);
        expect(await adapter.login(anonymous ? '' : 's:p'), (
          '',
          anonymous ? '' : 's:p',
        ));
        final items = await adapter.browse(null);
        expect(items.map((e) => e.title), ['Box', filename, 'Camera']);
        final stream = await adapter.resolve(
          items[1].at(const Duration(seconds: 3), Duration.zero),
        );
        expect(stream.url.pathSegments.last, filename);
        expect(stream.url.hasQuery || stream.url.hasFragment, false);
        expect(stream.position, const Duration(seconds: 3));
        expect((await adapter.browse(items.first.id)).single.title, 'deep.mp4');
        expect((await adapter.search('片 #')).single.id, items[1].id);
        expect((await adapter.search('no-ext')).single.title, 'Camera');
        expect(await adapter.search('deep'), isEmpty);
        expect(await adapter.resume(), isEmpty);
        await adapter.report(
          items[1],
          stream,
          ReportEvent.progress,
          Duration.zero,
          false,
        );
        expect(calls, [
          '0 $root',
          '1 $root',
          '1 ${root}Box/',
          '1 $root',
          '1 $root',
          '1 $root',
        ]);
      });
    }
    test('拒绝鉴权失败或非 207 结果', () async {
      var status = 401;
      final base = await _server((r) async {
        r.response.statusCode = status;
      });
      final adapter = createPrivateAdapter(
        _connection(PrivateKind.webdav, base),
        '',
      );
      addTearDown(adapter.close);
      await expectLater(adapter.login('bad'), throwsA(isA<Exception>()));
      status = 200;
      await expectLater(adapter.browse(null), throwsStateError);
    });
  });

  for (final fixture in [_jellyfin, _emby]) {
    test('${fixture.kind.name}：独立 REST 契约及原播、上报和拒绝转码', () async {
      final seenOffsets = <String>[];
      final reports = <String>[];
      var transcodeOnly = false;
      var useBadLogin = false;
      final id = fixture.item['Id'] as String;
      final uid = fixture.login['User']['Id'] as String;
      final token = fixture.login['AccessToken'] as String;
      final base = await _server((r) async {
        final auth = r.headers.value(fixture.authHeader)!;
        expect(auth, startsWith('MediaBrowser '));
        final q = r.uri.queryParameters;
        expect(r.uri.toString(), isNot(contains(token)));
        expect(r.uri.path, startsWith('${fixture.rest}/'));
        final path = r.uri.path.substring(fixture.rest.length);
        if (path == '/Users/AuthenticateByName') {
          expect(r.method, 'POST');
          expect(auth, isNot(contains(token)));
          expect(await _body(r), {
            'Username': 'streambox',
            'Pw': useBadLogin ? 'wrong' : 'test-pass',
          });
          if (useBadLogin) {
            r.response.statusCode = 401;
            return;
          }
          return _json(r, fixture.login);
        }
        if (fixture.kind == PrivateKind.jellyfin) {
          expect(auth, contains('Token="$token"'));
        } else {
          expect(r.headers.value('X-Emby-Token'), token);
        }
        if (r.method == 'GET' &&
            [
              fixture.views,
              fixture.items,
              fixture.resume,
              '${fixture.items}/$id',
            ].contains(path)) {
          expect(path, startsWith('/Users/$uid/'));
          expect(q, isNot(contains('UserId')));
        }
        if (path == fixture.views && r.method == 'GET') {
          return _json(r, fixture.root);
        }
        if (path == fixture.items && r.method == 'GET') {
          if (q['SearchTerm'] != null) {
            expect(q['Recursive'], 'true');
            expect(q['SearchTerm'], '片 & #');
            return _json(r, {
              'Items': [fixture.item],
              'TotalRecordCount': 1,
            });
          }
          expect(q['Recursive'], 'false');
          expect(int.parse(q['Limit']!), isPositive);
          if (q['ParentId'] == fixture.root['Items'][0]['Id']) {
            seenOffsets.add(q['StartIndex']!);
            return _json(r, {
              'Items': q['StartIndex'] == '0'
                  ? [fixture.series]
                  : [fixture.item],
              'TotalRecordCount': 2,
            });
          }
          if (q['ParentId'] == fixture.series['Id']) {
            return _json(r, {
              'Items': [fixture.season],
              'TotalRecordCount': 1,
            });
          }
          if (q['ParentId'] == fixture.season['Id']) {
            return _json(r, {
              'Items': [fixture.item],
              'TotalRecordCount': 1,
            });
          }
        }
        if (path == fixture.resume && r.method == 'GET') {
          return _json(r, fixture.continueWatching);
        }
        if (path == '${fixture.items}/$id' && r.method == 'GET') {
          return _json(r, fixture.detail);
        }
        if (path == '/Items/$id/PlaybackInfo' && r.method == 'POST') {
          expect(q['UserId'], uid);
          final body = await _body(r);
          expect(body['EnableTranscoding'], false);
          expect(body['EnableDirectStream'], false);
          expect(body['EnableDirectPlay'], true);
          expect(body['StartTimeTicks'], 123400000);
          expect(body['DeviceProfile']['TranscodingProfiles'], isEmpty);
          return _json(r, transcodeOnly ? fixture.transcode : fixture.play);
        }
        if (path == '/Videos/$id/stream' && r.method == 'GET') {
          expect(q['Static'], 'true');
          expect(q['MediaSourceId'], fixture.sourceId);
          expect(r.headers.value('Range'), 'bytes=0-5');
          r.response.statusCode = 206;
          r.response.add([0, 1, 2, 3, 4, 5]);
          return;
        }
        if (path.startsWith('/Sessions/') && r.method == 'POST') {
          reports.add(path);
          final body = await _body(r);
          expect(body['PlaySessionId'], fixture.play['PlaySessionId']);
          expect(body['MediaSourceId'], fixture.sourceId);
          expect(body['ItemId'], id);
          expect(body['PositionTicks'], 120000000);
          if (!path.endsWith('Stopped')) {
            expect(body['IsPaused'], path.endsWith('Progress'));
            expect(body['PlayMethod'], 'DirectPlay');
          }
          r.response.statusCode = 204;
          return;
        }
        fail('Unexpected: ${r.method} $path');
      });
      final connection = _connection(fixture.kind, base.resolve(fixture.base));
      final adapter = createPrivateAdapter(connection, '');
      addTearDown(adapter.close);
      useBadLogin = true;
      await expectLater(adapter.login('wrong'), throwsA(isA<Exception>()));
      useBadLogin = false;
      expect(await adapter.login('test-pass'), (uid, token));
      final library = (await adapter.browse(null)).single;
      final children = await adapter.browse(library.id);
      expect(seenOffsets, ['0', '1']);
      expect(children.map((e) => e.kind), [
        MediaKind.series,
        MediaKind.episode,
      ]);
      final season = (await adapter.browse(children.first.id)).single;
      expect(season.kind, MediaKind.season);
      final episode = (await adapter.browse(season.id)).single;
      expect(episode.id, id);
      expect(
        episode.image!.path,
        '${fixture.rest}/Items/${fixture.imageOwner}/Images/Primary',
      );
      expect(episode.image!.hasFragment, false);
      expect(episode.image.toString(), isNot(contains(token)));
      expect((await adapter.search(' 片 & # ')).single.id, id);
      expect(
        (await adapter.resume()).single.position,
        const Duration(seconds: 4),
      );
      final stream = await adapter.resolve(episode);
      expect(
        stream.position,
        const Duration(milliseconds: 12340),
      ); // fresh detail, not cached 4s
      expect(stream.url.origin, base.origin);
      expect(stream.url.path, '${fixture.rest}/Videos/$id/stream');
      await _getRange(stream.url, adapter.headers);
      for (final event in ReportEvent.values) {
        await adapter.report(
          episode,
          stream,
          event,
          const Duration(seconds: 12),
          event == ReportEvent.progress,
        );
      }
      expect(reports, [
        '/Sessions/Playing',
        '/Sessions/Playing/Progress',
        '/Sessions/Playing/Stopped',
      ]);
      transcodeOnly = true;
      await expectLater(adapter.resolve(episode), throwsUnsupportedError);
      // Re-open with persisted user/token, including Emby's full API prefix.
      final restored = createPrivateAdapter(
        _connection(
          fixture.kind,
          base.resolve('${fixture.rest}/'),
          userId: uid,
        ),
        token,
      );
      addTearDown(restored.close);
      expect((await restored.browse(null)).single.id, library.id);
    });
  }

  test('Jellyfin：用户路由只请求一次，鉴权、条目和服务器错误原样传出', () async {
    final paths = <String>[];
    var status = 200;
    final base = await _server((r) async {
      paths.add(r.uri.path);
      r.response.statusCode = status;
    });
    final adapter = createPrivateAdapter(
      _connection(PrivateKind.jellyfin, base.resolve('/nas/jf'), userId: 'u1'),
      'saved-token',
    );
    addTearDown(adapter.close);
    const item = PrivateItem(id: 'i1', title: '剧集', kind: MediaKind.episode);
    for (final value in [401, 403, 404, 500]) {
      status = value;
      final error = throwsA(
        isA<HttpException>().having(
          (e) => e.message,
          'status',
          contains('HTTP $value'),
        ),
      );
      await expectLater(adapter.browse(null), error);
      await expectLater(adapter.resume(), error);
      await expectLater(adapter.resolve(item), error);
      expect(paths, [
        '/nas/jf/Users/u1/Views',
        '/nas/jf/Users/u1/Items/Resume',
        '/nas/jf/Users/u1/Items/i1',
      ]);
      paths.clear();
    }
  });

  // Optional smoke path for isolated real servers with the same synthetic
  // ten-minute "StreamBox Contract" movie and its sidecar poster. This changes
  // that test user's progress.
  for (final kind in PrivateKind.values) {
    final url =
        Platform.environment['STREAMBOX_SMOKE_${kind.name.toUpperCase()}'];
    if (url == null || url.isEmpty) continue;
    test('本地实服 ${kind.name}：登录、片库、Range 和续播', () async {
      final adapter = createPrivateAdapter(
        _connection(kind, Uri.parse(url)),
        '',
      );
      addTearDown(adapter.close);
      await adapter.login(Platform.environment['STREAMBOX_SMOKE_PASSWORD']!);
      final root = await adapter.browse(null);
      final items = kind == PrivateKind.webdav
          ? root
          : await adapter.browse(root.single.id);
      final item = items.singleWhere(
        (i) => i.title.startsWith('StreamBox Contract'),
      );
      expect(
        (await adapter.search('StreamBox Contract')).map((i) => i.id),
        contains(item.id),
      );
      final stream = await adapter.resolve(item);
      await _getRange(stream.url, adapter.headers);
      if (kind == PrivateKind.webdav) {
        expect(await adapter.resume(), isEmpty);
        return;
      }
      final poster = HttpClient()..findProxy = (_) => 'DIRECT';
      try {
        final req = await poster.getUrl(item.image!);
        req.followRedirects = false;
        adapter.headers.forEach(req.headers.set);
        final res = await req.close();
        expect(res.statusCode, 200);
        expect(res.headers.contentType?.primaryType, 'image');
        expect(await res.fold<int>(0, (n, b) => n + b.length), isPositive);
      } finally {
        poster.close(force: true);
      }
      final position = stream.position == const Duration(minutes: 3)
          ? const Duration(minutes: 4)
          : const Duration(minutes: 3);
      await adapter.report(
        item,
        stream,
        ReportEvent.start,
        stream.position,
        false,
      );
      await adapter.report(item, stream, ReportEvent.progress, position, true);
      await adapter.report(item, stream, ReportEvent.stop, position, true);
      final resumed = (await adapter.resume()).singleWhere(
        (i) => i.id == item.id,
      );
      expect(resumed.position, position);
      expect((await adapter.resolve(item)).position, position);
    });
  }
}

Future<void> _getRange(Uri url, Map<String, String> headers) async {
  final client = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final req = await client.getUrl(url);
    req.followRedirects = false;
    headers.forEach(req.headers.set);
    req.headers.set('Range', 'bytes=0-5');
    final res = await req.close();
    expect(res.statusCode, 206);
    expect(await res.fold<int>(0, (n, b) => n + b.length), 6);
  } finally {
    client.close(force: true);
  }
}

// Independently authored, reduced DTO fixtures, not production captures.
// Jellyfin uses GUID-shaped IDs/ItemId in UserData; Emby's media source ID is
// distinct from the numerical item ID and its inherited poster can differ.
class _Fixture {
  const _Fixture(
    this.kind,
    this.base,
    this.rest,
    this.authHeader,
    this.views,
    this.items,
    this.resume,
    this.login,
    this.root,
    this.series,
    this.season,
    this.item,
    this.continueWatching,
    this.detail,
    this.play,
    this.transcode,
    this.sourceId,
    this.imageOwner,
  );
  final PrivateKind kind;
  final String base,
      rest,
      authHeader,
      views,
      items,
      resume,
      sourceId,
      imageOwner;
  final Json login,
      root,
      series,
      season,
      item,
      continueWatching,
      detail,
      play,
      transcode;
}

const _jId = 'c0d8c4de6a554112b2e6856d23cc347b';
const _jItem = {
  'Id': _jId,
  'Type': 'Episode',
  'Name': 'S01E01',
  'SeriesName': 'Sample',
  'MediaType': 'Video',
  'RunTimeTicks': 6000000000,
  'ImageTags': {'Primary': '3a38f023'},
  'UserData': {
    'PlaybackPositionTicks': 40000000,
    'Played': false,
    'ItemId': _jId,
  },
};
final _jellyfin = _Fixture(
  PrivateKind.jellyfin,
  '/proxy%26nas/jellyfin/',
  '/proxy%26nas/jellyfin',
  'Authorization',
  '/Users/587ff20a6617422aa7282581e302903b/Views',
  '/Users/587ff20a6617422aa7282581e302903b/Items',
  '/Users/587ff20a6617422aa7282581e302903b/Items/Resume',
  {
    'User': {'Name': 'streambox', 'Id': '587ff20a6617422aa7282581e302903b'},
    'AccessToken': 'jelly-test-token',
    'SessionInfo': {'Client': 'StreamBox'},
  },
  {
    'Items': [
      {
        'Name': 'Shows',
        'Id': '7dc82479aa044c04a3f16da55806fdf2',
        'CollectionType': 'tvshows',
        'Type': 'CollectionFolder',
        'IsFolder': true,
      },
    ],
    'TotalRecordCount': 1,
    'StartIndex': 0,
  },
  {
    'Id': '46dd09b9cbbd4dc0a3713a4ab617a8b2',
    'Name': 'Sample',
    'Type': 'Series',
    'IsFolder': true,
  },
  {
    'Id': '0c5baeb90baf4494a410fdccfa270ea2',
    'Name': 'Season 1',
    'Type': 'Season',
    'IsFolder': true,
  },
  _jItem,
  {
    'Items': [_jItem],
    'TotalRecordCount': 1,
    'StartIndex': 0,
  },
  {
    ..._jItem,
    'UserData': {
      'PlaybackPositionTicks': 123400000,
      'Played': false,
      'ItemId': _jId,
    },
  },
  {
    'PlaySessionId': '3a28b356',
    'MediaSources': [
      {
        'Id': 'remux',
        'Protocol': 'File',
        'SupportsDirectPlay': false,
        'SupportsDirectStream': true,
      },
      {
        'Id': 'remote-source',
        'Protocol': 'Http',
        'SupportsDirectPlay': true,
        'Path': 'https://elsewhere.invalid/video.mp4',
      },
      {
        'Id': 'playlist',
        'Protocol': 'File',
        'Container': 'hls',
        'SupportsDirectPlay': true,
      },
      {
        'Id': _jId,
        'Container': 'mkv',
        'Path': '/srv/private/show.mkv',
        'Protocol': 'File',
        'SupportsDirectPlay': true,
        'SupportsDirectStream': true,
        'SupportsTranscoding': false,
      },
    ],
  },
  {
    'PlaySessionId': 'j-transcode',
    'MediaSources': [
      {
        'Id': _jId,
        'Path': '/srv/private/show.mkv',
        'SupportsDirectPlay': false,
        'SupportsDirectStream': false,
        'SupportsTranscoding': true,
        'TranscodingUrl': '/videos/hls/master.m3u8',
      },
    ],
  },
  _jId,
  _jId,
);

const _eItem = {
  'Name': 'Pilot',
  'Id': '111',
  'Type': 'Episode',
  'MediaType': 'Video',
  'IndexNumber': 1,
  'RunTimeTicks': 18000000000,
  'SeriesId': '101',
  'SeriesPrimaryImageTag': 'e0fc12',
  'ImageTags': <String, String>{},
  'UserData': {
    'PlaybackPositionTicks': 40000000,
    'PlayCount': 1,
    'IsFavorite': false,
    'Played': false,
  },
};
final _emby = _Fixture(
  PrivateKind.emby,
  '/nas',
  '/nas/emby',
  'X-Emby-Authorization',
  '/Users/abe577/Views',
  '/Users/abe577/Items',
  '/Users/abe577/Items/Resume',
  {
    'AccessToken': 'emby-test-token',
    'ServerId': 'de3811',
    'User': {'Name': 'streambox', 'Id': 'abe577', 'HasPassword': true},
  },
  {
    'Items': [
      {
        'Id': '4',
        'Type': 'CollectionFolder',
        'Name': 'TV',
        'CollectionType': 'tvshows',
        'IsFolder': true,
      },
    ],
    'TotalRecordCount': 1,
  },
  {'Type': 'Series', 'Id': '101', 'Name': 'TV Show', 'ChildCount': 1},
  {
    'Type': 'Season',
    'Id': '105',
    'Name': 'Season 1',
    'SeriesId': '101',
    'IndexNumber': 1,
  },
  _eItem,
  {
    'Items': [_eItem],
    'TotalRecordCount': 1,
  },
  {
    ..._eItem,
    'UserData': {'PlaybackPositionTicks': 123400000, 'Played': false},
  },
  {
    'MediaSources': [
      {
        'Protocol': 'File',
        'Id': 'mediasource_111',
        'Path': r'Z:\media\Pilot.mp4',
        'Container': 'mp4',
        'SupportsDirectPlay': true,
        'SupportsDirectStream': false,
        'SupportsTranscoding': false,
        'RequiresOpening': false,
      },
    ],
    'PlaySessionId': '8d1c15f7',
  },
  {
    'MediaSources': [
      {
        'Protocol': 'File',
        'Id': 'mediasource_111',
        'Path': r'Z:\media\Pilot.mp4',
        'Container': 'mp4',
        'SupportsDirectPlay': false,
        'SupportsDirectStream': false,
        'SupportsTranscoding': true,
        'TranscodingUrl': '/emby/videos/hls/master.m3u8',
      },
    ],
    'PlaySessionId': 'e-transcode',
  },
  'mediasource_111',
  '101',
);
