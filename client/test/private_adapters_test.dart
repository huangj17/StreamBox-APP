import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/adapters.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/data/private_media/webdav.dart';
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

class _WebDavStore extends PrivateStore {
  _WebDavStore(this.display, this.root);
  final PrivateConnection display;
  final Uri root;
  @override
  String? get activeId => display.id;
  @override
  List<PrivateConnection> get connections => [display];
  @override
  Future<(PrivateConnection, String)> access(PrivateConnection c) async => (
    PrivateConnection.fromMap({...c.toMap(), 'base': root.toString()}),
    's:p',
  );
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

    group('封面', () {
      // 目录（解码后的路径）→ 子项：名称、是否目录、大小
      final tree = <String, List<(String, bool, int?)>>{
        '/dav/': [
          ('Movies', true, null),
          ('Shows', true, null),
          ('Many', true, null),
          ('Flat.mkv', false, null),
          ('Flat-poster.jpg', false, 1000),
          ('Flat-fanart.JPG', false, 1000),
          ('Other.mp4', false, null),
          ('folder.jpg', false, 1000), // 媒体库自己的图，不是哪部片子的
          ('Big.mkv', false, null),
          ('Big-poster.jpg', false, 9 << 20), // 太大，换下一个
          ('Big.png', false, 1000),
          ('notes.txt', false, 10),
        ],
        '/dav/Movies/': [
          ('A (2020)', true, null),
          ('B', true, null),
          ('B-poster.jpg', false, null),
        ],
        '/dav/Movies/A (2020)/': [
          ('A (2020).mkv', false, null),
          ('poster.jpg', false, null),
          ('A (2020)-fanart.jpg', false, null),
        ],
        '/dav/Movies/B/': [('B.mkv', false, null)],
        '/dav/Shows/': [('Show', true, null)],
        '/dav/Shows/Show/': [
          ('Season 1', true, null),
          ('poster.jpg', false, null),
          ('fanart.jpg', false, null),
          ('season01-poster.jpg', false, null),
        ],
        '/dav/Shows/Show/Season 1/': [
          ('S01E01.mkv', false, null),
          ('S01E01-thumb.jpg', false, null),
          ('S01E02.mkv', false, null),
        ],
        '/dav/Many/': [for (var i = 1; i <= 6; i++) ('M$i', true, null)],
        for (var i = 1; i <= 6; i++)
          '/dav/Many/M$i/': [('cover.webp', false, null)],
      };
      String href(String path) =>
          path.split('/').map(Uri.encodeComponent).join('/');

      late List<String> listed;
      late List<String> fetched;
      late int inFlight, maxInFlight;
      late WebDavAdapter adapter;
      late Uri davRoot;
      setUp(() async {
        listed = [];
        fetched = [];
        inFlight = maxInFlight = 0;
        final base = await _server((req) async {
          expect(req.headers.value('Authorization'), basic);
          final path = Uri.decodeFull(req.uri.path);
          if (req.method == 'GET') {
            fetched.add(path);
            req.response.add(utf8.encode(path));
            return;
          }
          expect(req.method, 'PROPFIND');
          final children = tree[path];
          if (children == null) {
            req.response.statusCode = 404;
            return;
          }
          listed.add(path);
          inFlight++;
          if (inFlight > maxInFlight) maxInFlight = inFlight;
          await Future<void>.delayed(const Duration(milliseconds: 20));
          inFlight--;
          final rows = [
            row(href(path), folder: true),
            for (final (name, folder, size) in children)
              '''<D:response><D:href>${href('$path$name')}${folder ? '/' : ''}</D:href>
<D:propstat><D:prop><D:resourcetype>${folder ? '<D:collection/>' : ''}</D:resourcetype>
${size == null ? '' : '<D:getcontentlength>$size</D:getcontentlength>'}</D:prop><D:status>HTTP/1.1 200 OK</D:status></D:propstat></D:response>''',
          ];
          req.response.statusCode = 207;
          req.response.write(
            '<D:multistatus xmlns:D="DAV:">${rows.join()}</D:multistatus>',
          );
        });
        davRoot = base.resolve('/dav');
        adapter = WebDavAdapter(
          _connection(PrivateKind.webdav, davRoot),
          's:p',
        );
        addTearDown(adapter.close);
      });

      Future<String?> art(PrivateItem item, {bool wide = false}) async {
        final url = await adapter.artwork(webDavArtwork(item, wide: wide));
        return url == null ? null : Uri.decodeFull(url.path);
      }

      PrivateItem byTitle(List<PrivateItem> items, String title) =>
          items.singleWhere((e) => e.title == title);

      test('视频文件用同目录的同名图片，媒体库自己的图不算', () async {
        final root = await adapter.browse(null);
        expect(root.map((e) => e.title), [
          'Movies',
          'Shows',
          'Many',
          'Flat.mkv',
          'Other.mp4',
          'Big.mkv',
        ]);
        expect(await art(byTitle(root, 'Flat.mkv')), '/dav/Flat-poster.jpg');
        expect(
          await art(byTitle(root, 'Flat.mkv'), wide: true),
          '/dav/Flat-fanart.JPG',
        );
        expect(await art(byTitle(root, 'Other.mp4')), isNull);
        expect(await art(byTitle(root, 'Other.mp4'), wide: true), isNull);
        expect(await art(byTitle(root, 'Big.mkv')), '/dav/Big.png');
        // 刚浏览过的目录不再列一次
        expect(listed, ['/dav/']);
      });

      test('目录用里面的 poster / fanart，或上一级的同名图片和季封面', () async {
        final root = await adapter.browse(null);
        final movies = await adapter.browse(byTitle(root, 'Movies').id);
        final a = byTitle(movies, 'A (2020)');
        expect(await art(a), '/dav/Movies/A (2020)/poster.jpg');
        expect(
          await art(a, wide: true),
          '/dav/Movies/A (2020)/A (2020)-fanart.jpg',
        );
        final b = byTitle(movies, 'B');
        expect(await art(b), '/dav/Movies/B-poster.jpg');
        expect(await art(b, wide: true), '/dav/Movies/B-poster.jpg');
        expect(await art(byTitle(root, 'Movies')), isNull);

        final shows = await adapter.browse(byTitle(root, 'Shows').id);
        final show = byTitle(shows, 'Show');
        final season = byTitle(await adapter.browse(show.id), 'Season 1');
        expect(await art(show), '/dav/Shows/Show/poster.jpg');
        expect(await art(show, wide: true), '/dav/Shows/Show/fanart.jpg');
        expect(await art(season), '/dav/Shows/Show/season01-poster.jpg');
        expect(
          await art(season, wide: true),
          '/dav/Shows/Show/season01-poster.jpg',
        );
        // 每个目录只列一次
        expect(listed.toSet().length, listed.length);
      });

      test('本机播放记录里的单集（没浏览过目录）也能找到截图', () async {
        PrivateItem episode(String name) => PrivateItem.fromMap({
          'id': 'Shows/Show/Season%201/$name',
          'title': name,
          'kind': 'file',
        });
        expect(
          await art(episode('S01E01.mkv')),
          '/dav/Shows/Show/Season 1/S01E01-thumb.jpg',
        );
        expect(
          await art(episode('S01E01.mkv'), wide: true),
          '/dav/Shows/Show/Season 1/S01E01-thumb.jpg',
        );
        // 同一季有好几集：不拿季目录的图当某一集的封面
        expect(await art(episode('S01E02.mkv')), isNull);
        expect(listed, ['/dav/Shows/Show/Season 1/']);
      });

      test('一屏卡片同时找封面时最多同时列 4 个目录；只取图片本身', () async {
        final many = await adapter.browse('Many');
        expect(many, hasLength(6));
        final found = await Future.wait(many.map(art));
        expect(found, [
          for (var i = 1; i <= 6; i++) '/dav/Many/M$i/cover.webp',
        ]);
        expect(maxInFlight, 4);
        expect(listed, hasLength(7));
        // 通过运行时取图：先换成真正的文件，再用连接自己的凭据下载
        final bytes = await fetchPrivateImage(
          adapter,
          webDavArtwork(many.first, wide: true),
        );
        expect(utf8.decode(bytes), '/dav/Many/M1/cover.webp');
        expect(fetched, ['/dav/Many/M1/cover.webp']);
        await expectLater(
          fetchPrivateImage(adapter, webDavArtwork(many.first, wide: false)),
          completion(isNotEmpty),
        );
        final none = PrivateItem.fromMap({
          'id': 'Other.mp4',
          'title': 'Other.mp4',
          'kind': 'file',
        });
        await expectLater(
          fetchPrivateImage(adapter, webDavArtwork(none, wide: false)),
          throwsStateError,
        );
        expect(fetched, hasLength(2));
      });

      test('界面取图：账号会话按占位地址找到文件，下载过的图留在内存里', () async {
        // 导航里的连接只有域名；取图用钥匙串里的完整地址和密码
        final display = _connection(
          PrivateKind.webdav,
          Uri.parse(davRoot.origin),
        );
        final store = _WebDavStore(display, davRoot);
        final c = ProviderContainer(
          overrides: [privateStoreProvider.overrideWithValue(store)],
        );
        addTearDown(c.dispose);
        final owner = c.listen(currentPrivateAdapterProvider, (_, _) {});
        addTearDown(owner.close);
        final session = c.read(privateAdapterProvider(display));
        final flat = PrivateItem.fromMap({
          'id': 'Flat.mkv',
          'title': 'Flat.mkv',
          'kind': 'file',
        });
        final url = privateImageOf(display, flat, wide: true)!;
        final image = privateImageProvider((connection: display, url: url));
        final art = c.listen(image, (_, _) {});
        expect(utf8.decode(await c.read(image.future)), '/dav/Flat-fanart.JPG');
        art.close();
        await c.pump();
        expect(cachedPrivateImage(session, url), isNotNull);
        final again = c.listen(image, (_, _) {});
        addTearDown(again.close);
        expect(utf8.decode(await c.read(image.future)), '/dav/Flat-fanart.JPG');
        expect(fetched, ['/dav/Flat-fanart.JPG']);
        expect(listed, ['/dav/']);
      });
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
        if (path == '/System/Info/Public' && r.method == 'GET') {
          return _json(r, {
            'ServerName': ' 客厅\n${fixture.kind.name}  服务器 ',
            'Version': '10.10.7',
          });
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
      // 服务器名称用作新连接的默认名：控制字符和多余空白去掉
      expect(
        (adapter as NamedPrivateServer).serverName,
        '客厅 ${fixture.kind.name} 服务器',
      );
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
      // 卡片只按 250 像素宽显示：不下载更大的图。单集自己的图是横版剧照，
      // 详情页的分集卡片按 420 宽显示，取 640；借剧集的海报时仍是 320。
      expect(
        episode.image!.queryParameters,
        containsPair('maxWidth', fixture.imageOwner == id ? '640' : '320'),
      );
      expect(episode.image!.queryParameters, containsPair('quality', '80'));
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

  for (final kind in [PrivateKind.emby, PrivateKind.jellyfin]) {
    test('${kind.name}：取不到服务器名称不影响登录', () async {
      final paths = <String>[];
      final base = await _server((r) async {
        final path = r.uri.path;
        paths.add(path);
        if (path.endsWith('/Users/AuthenticateByName')) {
          return _json(r, {
            'User': {'Id': 'u1'},
            'AccessToken': 'token1',
          });
        }
        r.response.statusCode = 404;
      });
      final adapter = createPrivateAdapter(_connection(kind, base), '');
      addTearDown(adapter.close);
      expect(await adapter.login('pw'), ('u1', 'token1'));
      expect((adapter as NamedPrivateServer).serverName, isNull);
      expect(paths.last, endsWith('/System/Info/Public'));
    });
  }

  for (final kind in [PrivateKind.emby, PrivateKind.jellyfin]) {
    test('${kind.name}：详情页的完整信息（图、演职人员、文件和流）和相似内容', () async {
      Map<String, String>? similarQuery;
      final base = await _server((r) async {
        final path = r.uri.path;
        expect(r.method, 'GET');
        if (path.endsWith('/Users/u1/Items/m1')) {
          return _json(r, {
            'Id': 'm1',
            'Name': '归途',
            'Type': 'Movie',
            'RunTimeTicks': 70800000000,
            'CommunityRating': 8.6,
            'PremiereDate': '2025-07-18T00:00:00.0000000Z',
            'Status': 'Ended',
            'EndDate': '0001-01-01T00:00:00.0000000Z',
            'OfficialRating': 'PG-13',
            'CriticRating': 84,
            'Taglines': ['', ' 路的尽头是家 '],
            'Studios': [
              {'Name': '某影业', 'Id': 'st'},
            ],
            'ImageTags': {'Primary': 'p', 'Logo': 'l'},
            'BackdropImageTags': ['b0', 'b1'],
            'People': [
              {
                'Name': '主角甲',
                'Id': 'pa',
                'Role': '阿远',
                'Type': 'Actor',
                'PrimaryImageTag': 'pt',
              },
              {'Name': '导演乙', 'Id': 'pd', 'Type': 'Director'},
              {'Name': ' ', 'Type': 'Actor'},
            ],
            'MediaSources': [
              {
                'Id': 'src',
                'Name': '归途 2160p',
                'Path': '/mnt/media/电影/归途.2025.2160p.mkv',
                'Protocol': 'File',
                'Container': 'mkv',
                'Size': 18006650000,
                'Bitrate': 18800000,
                'MediaStreams': [
                  {
                    'Type': 'Video',
                    'Codec': 'hevc',
                    'Profile': 'Main 10',
                    'Width': 3840,
                    'Height': 1600,
                    'BitDepth': 10,
                    'RealFrameRate': 23.976,
                    'VideoRange': 'HDR',
                    if (kind == PrivateKind.emby)
                      'ExtendedVideoType': 'Hdr10'
                    else
                      'VideoRangeType': 'HDR10',
                  },
                  {
                    'Type': 'Audio',
                    'Codec': 'eac3',
                    'Language': 'chi',
                    'Channels': 6,
                    'DisplayTitle': '国语 - EAC3 - 5.1',
                    'IsDefault': true,
                  },
                  {
                    'Type': 'Subtitle',
                    'Codec': 'subrip',
                    'DisplayTitle': '简体中文',
                    'IsExternal': true,
                  },
                  {'Type': 'EmbeddedImage', 'Codec': 'mjpeg'},
                ],
              },
              {
                'Id': 'remote',
                'Path': 'https://cdn.example/v.mkv?sig=secret',
                'Protocol': 'Http',
              },
            ],
          });
        }
        if (path.endsWith('/Users/u1/Items/e7')) {
          return _json(r, {
            'Id': 'e7',
            'Name': '归来',
            'Type': 'Episode',
            'SeriesName': '星际旅行',
            'SeriesId': 's9',
            'SeasonId': 'z2',
            'ParentIndexNumber': 2,
            'IndexNumber': 7,
          });
        }
        if (path.endsWith('/Items/m1/Similar')) {
          similarQuery = r.uri.queryParameters;
          return _json(r, {
            'Items': [
              {'Id': 'm1', 'Name': '归途', 'Type': 'Movie'},
              {'Id': 'm2', 'Name': '另一部', 'Type': 'Movie'},
              {
                'Id': 'e5',
                'Name': '第五集',
                'Type': 'Episode',
                'ImageTags': {'Primary': 'ep'},
              },
            ],
            'TotalRecordCount': 3,
          });
        }
        fail('Unexpected: ${r.method} $path');
      });
      final adapter = createPrivateAdapter(
        _connection(kind, base, userId: 'u1'),
        'token1',
      );
      addTearDown(adapter.close);
      final source = adapter as PrivateDetailSource;

      // 单集带上所属的剧集和季（打开整部剧、播放时带上这一季的分集）
      final ep = (await source.fullDetails('e7'))!;
      expect(ep.item.kind, MediaKind.episode);
      expect(ep.seriesId, 's9');
      expect(ep.seasonId, 'z2');

      final d = (await source.fullDetails('m1'))!;
      expect(d.item.title, '归途');
      expect(d.item.duration, const Duration(minutes: 118));
      expect(d.item.rating, 8.6);
      expect(d.logo!.path, endsWith('/Items/m1/Images/Logo'));
      expect(d.logo!.queryParameters['tag'], 'l');
      expect(d.poster!.path, endsWith('/Items/m1/Images/Primary'));
      expect(d.poster!.queryParameters['maxWidth'], '900');
      expect(d.seriesId, isNull);
      // 主推区铺满整屏的背景图要高清的
      expect(d.backdrop!.path, endsWith('/Items/m1/Images/Backdrop/0'));
      expect(d.backdrop!.queryParameters['maxWidth'], '1920');
      expect(d.stills, hasLength(2));
      expect(d.stills[1].path, endsWith('/Items/m1/Images/Backdrop/1'));
      expect(d.stills[1].queryParameters['tag'], 'b1');
      expect(d.premiere, DateTime(2025, 7, 18));
      // 0001 年是服务器的占位日期
      expect(d.ended, isNull);
      expect(d.officialRating, 'PG-13');
      expect(d.criticRating, 84);
      expect(d.tagline, '路的尽头是家');
      expect(d.studios, ['某影业']);

      expect([for (final p in d.people) p.name], ['主角甲', '导演乙']);
      expect(d.people[0].role, '阿远');
      expect(d.people[0].type, PrivatePersonType.actor);
      expect(d.people[0].image!.path, endsWith('/Items/pa/Images/Primary'));
      expect(d.people[1].type, PrivatePersonType.director);
      expect(d.people[1].image, isNull);

      expect(d.sources, hasLength(2));
      final file = d.sources.first;
      expect(file.fileName, '归途.2025.2160p.mkv');
      expect(file.container, 'mkv');
      expect(file.size, 18006650000);
      expect(file.bitrate, 18800000);
      // 封面图流不算
      expect(file.streams, hasLength(3));
      final video = file.video!;
      expect((video.codec, video.profile), ('hevc', 'Main 10'));
      expect((video.width, video.height, video.bitDepth), (3840, 1600, 10));
      expect(video.range, 'HDR10');
      expect(video.frameRate, 23.976);
      expect(file.audio.single.channels, 6);
      expect(file.audio.single.isDefault, isTrue);
      expect(file.audio.single.title, '国语 - EAC3 - 5.1');
      expect(file.subtitles.single.external, isTrue);
      // 远程来源的路径是网址（可能带签名）：不显示
      expect(d.sources.last.fileName, isNull);

      final similar = await source.similar('m1');
      expect(similarQuery, containsPair('UserId', 'u1'));
      expect(similarQuery, containsPair('Limit', '20'));
      // 不含它自己
      expect([for (final i in similar) i.id], ['m2', 'e5']);
      // 单集自己的图是横版剧照，取大一点给详情页的分集卡片
      expect(similar.last.image!.queryParameters['maxWidth'], '640');
    });
  }

  for (final kind in [PrivateKind.emby, PrivateKind.jellyfin]) {
    test('${kind.name}：首页最近添加、片库分页排序，隐藏播放列表，单集按集号排', () async {
      final queries = <Map<String, String>>[];
      Json episode(String id, String name, int? index) => {
        'Id': id,
        'Name': name,
        'Type': 'Episode',
        'ParentIndexNumber': ?index == null ? null : 1,
        'IndexNumber': ?index,
      };
      final base = await _server((r) async {
        final path = r.uri.path;
        final q = r.uri.queryParameters;
        expect(r.method, 'GET');
        if (path.endsWith('/Users/u1/Views')) {
          return _json(r, {
            'Items': [
              {
                'Id': 'pl',
                'Name': '播放列表',
                'Type': 'CollectionFolder',
                'CollectionType': 'playlists',
              },
              {
                'Id': 'tv',
                'Name': '国产剧',
                'Type': 'CollectionFolder',
                'CollectionType': 'tvshows',
              },
            ],
            'TotalRecordCount': 2,
          });
        }
        if (path.endsWith('/Users/u1/Items/Latest')) {
          queries.add(q);
          // 最近添加是数组，不是 {Items: [...]}
          return _json(r, [
            {
              'Id': 's1',
              'Name': '三体',
              'Type': 'Series',
              'ProductionYear': 2023,
              'CommunityRating': 8.46,
              'Genres': ['剧情', '科幻', '', '悬疑'],
              'Overview': ' 地球往事 ',
              'ImageTags': {'Primary': 'p1'},
              'BackdropImageTags': ['b1'],
            },
            {
              'Id': 'e9',
              'Name': '再见',
              'Type': 'Episode',
              'SeriesName': '漫长的季节',
              'SeriesId': 's2',
              'ParentIndexNumber': 1,
              'IndexNumber': 9,
              'ParentBackdropItemId': 's2',
              'ParentBackdropImageTags': ['b2'],
            },
          ]);
        }
        if (path.endsWith('/Users/u1/Items')) {
          queries.add(q);
          if (q['ParentId'] == 'tv') {
            return _json(r, {
              'Items': [
                {'Id': 's3', 'Name': '繁花', 'Type': 'Series'},
              ],
              'TotalRecordCount': 61,
            });
          }
          if (q['ParentId'] == 'season') {
            // Emby 单集的 SortName 不带集号：服务器按名称排出来是乱的
            return _json(r, {
              'Items': [
                episode('e3', '三', 3),
                episode('x', '花絮', null),
                {
                  ...episode('e1', '一', 1),
                  // 看完后服务器把进度清零，只留「已看过」标记
                  'UserData': {'PlaybackPositionTicks': 0, 'Played': true},
                },
                episode('e2', '二', 2),
              ],
              'TotalRecordCount': 4,
            });
          }
        }
        if (path.endsWith('/Users/u1/Items/s3')) {
          queries.add(q);
          return _json(r, {
            'Id': 's3',
            'Name': '繁花',
            'Type': 'Series',
            'ProductionYear': 2023,
            'Overview': '沪上往事',
          });
        }
        fail('Unexpected: ${r.method} $path');
      });
      final adapter = createPrivateAdapter(
        _connection(kind, base, userId: 'u1'),
        'token1',
      );
      addTearDown(adapter.close);
      final catalog = adapter as PrivateCatalog;

      // 播放列表里是 Playlist 条目（不支持），整个媒体库只会是空的
      expect([for (final v in await adapter.browse(null)) v.title], ['国产剧']);

      final latest = await catalog.latest('tv', limit: 12);
      expect(queries.last, containsPair('ParentId', 'tv'));
      expect(queries.last, containsPair('Limit', '12'));
      expect(queries.last, containsPair('GroupItems', 'true'));
      expect(queries.last['Fields'], contains('Overview'));
      final series = latest.first;
      expect(series.kind, MediaKind.series);
      expect(series.year, 2023);
      expect(series.rating, 8.46);
      expect(series.genres, ['剧情', '科幻', '悬疑']);
      expect(series.overview, '地球往事');
      expect(series.image!.path, endsWith('/Items/s1/Images/Primary'));
      expect(series.backdrop!.path, endsWith('/Items/s1/Images/Backdrop/0'));
      expect(series.backdrop!.queryParameters['tag'], 'b1');
      final ep = latest.last;
      expect(ep.kind, MediaKind.episode);
      expect(ep.seriesName, '漫长的季节');
      expect((ep.season, ep.episode), (1, 9));
      // 单集没有自己的背景图：用剧集的
      expect(ep.backdrop!.path, endsWith('/Items/s2/Images/Backdrop/0'));

      final page = await catalog.page(
        'tv',
        start: 60,
        limit: 60,
        sort: PrivateSort.rating,
      );
      expect([for (final i in page.items) i.title], ['繁花']);
      expect(page.total, 61);
      expect(queries.last, containsPair('StartIndex', '60'));
      expect(queries.last, containsPair('Limit', '60'));
      expect(queries.last, containsPair('Recursive', 'false'));
      expect(queries.last, containsPair('SortBy', 'CommunityRating,SortName'));
      expect(queries.last, containsPair('SortOrder', 'Descending'));
      expect(queries.last, containsPair('EnableTotalRecordCount', 'true'));

      // 详情页要的完整信息（片库列表里的条目可能缺简介）
      final full = await catalog.details('s3');
      expect(full!.overview, '沪上往事');
      expect(full.year, 2023);
      expect(queries.last['Fields'], contains('Overview'));

      final episodes = await adapter.browse('season');
      expect([for (final e in episodes) e.title], ['一', '二', '三', '花絮']);
      expect(
        [for (final e in episodes) e.watched],
        [true, false, false, false],
      );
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

  for (final kind in [PrivateKind.emby, PrivateKind.jellyfin]) {
    test('${kind.name}：只有远程 Http 片源（strm / 网盘）时仍走服务器静态流，不跟随片源地址', () async {
      final rest = kind == PrivateKind.emby ? '/nas/emby' : '/nas/jf';
      final base = await _server((r) async {
        final path = r.uri.path.substring(rest.length);
        if (path == '/Users/u1/Items/i1' && r.method == 'GET') {
          return _json(r, {'Id': 'i1', 'Name': '远程剧集', 'Type': 'Episode'});
        }
        if (path == '/Items/i1/PlaybackInfo' && r.method == 'POST') {
          return _json(r, {
            'PlaySessionId': 'remote-session',
            'MediaSources': [
              {
                'Id': 'hls-remote',
                'Protocol': 'Http',
                'Container': 'm3u8',
                'SupportsDirectPlay': true,
              },
              {
                'Id': 'needs-opening',
                'Protocol': 'Http',
                'Container': 'mkv',
                'SupportsDirectPlay': true,
                'RequiresOpening': true,
              },
              {
                'Id': 'cloud',
                'Protocol': 'Http',
                'IsRemote': true,
                'Container': 'mkv',
                'Path': 'https://cloud.invalid/show.mkv?sign=secret',
                'SupportsDirectPlay': true,
                'SupportsDirectStream': false,
                'SupportsTranscoding': false,
              },
            ],
          });
        }
        fail('Unexpected: ${r.method} $path');
      });
      final adapter = createPrivateAdapter(
        _connection(kind, base.resolve('$rest/'), userId: 'u1'),
        'saved-token',
      );
      addTearDown(adapter.close);
      final stream = await adapter.resolve(
        const PrivateItem(id: 'i1', title: '远程剧集', kind: MediaKind.episode),
      );
      expect(stream.sourceId, 'cloud');
      expect(stream.sessionId, 'remote-session');
      expect(stream.url.origin, base.origin);
      expect(stream.url.path, '$rest/Videos/i1/stream');
      expect(stream.url.queryParameters, {
        'Static': 'true',
        'MediaSourceId': 'cloud',
        'PlaySessionId': 'remote-session',
      });
    });
  }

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
