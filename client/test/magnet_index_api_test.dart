import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/magnet/magnet_index_api.dart';
import 'package:streambox/data/magnet/magnet_link.dart';
import 'package:streambox/data/magnet/magnet_models.dart';
import 'package:streambox/data/magnet/magnet_query.dart';
import 'package:streambox/data/models/video_aggregation.dart';
import 'package:streambox/data/models/video_item.dart';

/// 假的索引站：按路径回 JSON，记下每个请求
class _Index implements HttpClientAdapter {
  final routes = <String, (int, Object) Function(RequestOptions)>{};
  final requests = <RequestOptions>[];
  final bodies = <String>[];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (requestStream != null) {
      final bytes = await requestStream.expand((c) => c).toList();
      bodies.add(utf8.decode(bytes));
    }
    final handler = routes[options.uri.path];
    final (status, body) = handler == null
        ? (404, <String, Object>{'error': '没有这个接口'})
        : handler(options);
    return ResponseBody.fromString(
      jsonEncode(body),
      status,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

const _hash = '0123456789abcdef0123456789abcdef01234567';

Map<String, Object?> _media({String kind = 'tv'}) => {
  'id': 'm1',
  'mediaType': 'TV',
  'tmdbId': 1,
  'tmdbKind': kind,
  'imdbId': null,
  'title': '漫长的季节',
  'originalTitle': null,
  'year': 2023,
  'posterUrl': 'https://img.example/p.jpg',
  'backdropUrl': null,
  'posterPath': null,
  'backdropPath': null,
  'rating': 9,
  'seasonCount': 1,
  'status': 'Ended',
  'episodeCount': 12,
  'airedEpisodes': 12,
  'magnetCount': 30,
};

void main() {
  late _Index index;
  late MagnetIndexApi api;

  setUp(() {
    index = _Index();
    api = MagnetIndexApi(
      Uri.parse('https://video.example/idx'),
      dio: Dio()..httpClientAdapter = index,
    );
  });

  group('MagnetLookupQuery', () {
    test('从详情片名和作品信息生成，空参数不带', () {
      final work = VideoWorkFacts(
        const VideoItem(
          id: '1',
          title: '漫长的季节',
          cover: '',
          siteKey: 's',
          year: '2023',
          mediaType: '国产剧',
        ),
      );
      final q = MagnetLookupQuery.fromWork('漫长的季节 国语', work);
      expect(q.params, {'title': '漫长的季节', 'year': '2023', 'type': 'TV'});
      expect(q, MagnetLookupQuery.fromWork('漫长的季节 国语', work));

      final bare = MagnetLookupQuery.fromWork(
        '某片',
        VideoWorkFacts(
          const VideoItem(id: '1', title: '某片', cover: '', siteKey: 's'),
        ),
      );
      expect(bare.params, {'title': '某片'});
    });
  });

  group('MagnetIndexApi', () {
    test('lookup 带 remote=1，命中时缓存；score 是整数也能解析', () async {
      index.routes['/idx/api/v1/media/lookup'] = (_) => (
        200,
        {
          'match': _media(),
          'score': 1,
          'seasonHint': 2,
          'candidates': [],
          'backfill': {
            'state': 'running',
            'ahead': 0,
            'lastSearchedAt': null,
            'retryAt': null,
            'paused': false,
          },
          'via': 'title',
          'remote': null,
        },
      );
      const q = MagnetLookupQuery(title: '漫长的季节', year: 2023, type: 'TV');
      final r = await api.lookup(q);
      expect(r.match!.id, 'm1');
      expect(r.match!.movie, isFalse);
      expect(r.match!.rating, 9.0);
      expect(r.seasonHint, 2);
      expect(r.backfill!.searching, isTrue);
      expect(index.requests.single.uri.queryParameters, {
        'title': '漫长的季节',
        'year': '2023',
        'type': 'TV',
        'remote': '1',
      });
      await api.lookup(q);
      expect(index.requests, hasLength(1));
      await api.lookup(q, refresh: true);
      expect(index.requests, hasLength(2));
    });

    test('TMDB 超时没命中不缓存，候选照样解析', () async {
      index.routes['/idx/api/v1/media/lookup'] = (_) => (
        200,
        {
          'match': null,
          'score': null,
          'seasonHint': null,
          'candidates': [
            {..._media(kind: 'movie'), 'score': 0.4},
          ],
          'backfill': null,
          'via': 'title',
          'remote': 'timeout',
        },
      );
      const q = MagnetLookupQuery(title: '某片');
      final r = await api.lookup(q);
      expect(r.match, isNull);
      expect(r.remote, MagnetRemote.timeout);
      expect(r.candidates.single.movie, isTrue);
      await api.lookup(q);
      expect(index.requests, hasLength(2));
    });

    test('episodes 按季、按集排序；电影是空列表', () async {
      index.routes['/idx/api/v1/media/m1/episodes'] = (_) => (
        200,
        {
          'seasons': [
            {
              'season': 2,
              'name': '第二季',
              'episodes': [
                {'episode': 3, 'sources': 2, 'best': '1080P', 'hasCnSub': true},
                {'episode': 1, 'sources': 5, 'best': '4K', 'hasCnSub': false},
              ],
              'packs': 1,
            },
            {'season': 1, 'name': '', 'episodes': [], 'packs': 0},
          ],
        },
      );
      final seasons = await api.episodes('m1');
      expect(seasons.map((s) => s.season), [1, 2]);
      expect(seasons.first.name, '第 1 季');
      expect(seasons.last.episodes.map((e) => e.episode), [1, 3]);
      expect(seasons.last.episodes.last.hasCnSub, isTrue);

      index.routes['/idx/api/v1/media/m2/episodes'] = (_) =>
          (200, {'seasons': []});
      expect(await api.episodes('m2'), isEmpty);
    });

    test('play-sources 带 device=desktop，pending 资源没有文件', () async {
      index.routes['/idx/api/v1/media/m1/play-sources'] = (_) => (
        200,
        {
          'media': {'id': 'm1', 'title': '漫长的季节', 'mediaType': 'TV'},
          'season': 1,
          'episode': 5,
          'items': [
            {
              'resourceId': 'r1',
              'infoHash': _hash.toUpperCase(),
              'magnet': 'magnet:?xt=urn:btih:$_hash',
              'title': 'S01E05 1080p',
              'group': 'XX字幕组',
              'resolution': '1080P',
              'hasCnSub': true,
              'isPack': false,
              'season': 1,
              'episodeStart': 5,
              'episodeEnd': 5,
              'sizeBytes': 1500000000,
              'codecs': {
                'video': 'h265',
                'bitDepth': 10,
                'hdr': null,
                'audio': ['aac'],
              },
              'meta': 'ok',
              'file': {
                'index': 2,
                'path': 'a/S01E05.mkv',
                'sizeBytes': 1400000000,
              },
              'subtitles': [
                {'index': 3, 'path': 'a/S01E05.ass'},
              ],
              'disc': false,
              'health': {'seeders': 40, 'peers': 50, 'peersAt': null},
              'score': 1,
            },
            {
              'resourceId': 'r2',
              'infoHash': _hash.replaceFirst('0', 'f'),
              'magnet': 'magnet:?xt=urn:btih:x',
              'title': '全集',
              'resolution': 'OTHER',
              'season': 1,
              'codecs': {
                'video': null,
                'bitDepth': null,
                'hdr': null,
                'audio': [],
              },
              'meta': 'pending',
              'file': null,
              'subtitles': [],
              'disc': false,
              'health': {'seeders': null, 'peers': null, 'peersAt': null},
              'score': 0.25,
            },
            {'infoHash': 'bad', 'magnet': 'x', 'title': '坏的'},
          ],
        },
      );
      final r = await api.playSources('m1', season: 1, episode: 5);
      expect(index.requests.single.uri.queryParameters, {
        'season': '1',
        'episode': '5',
        'device': 'desktop',
        'limit': '20',
      });
      expect(r.items, hasLength(2));
      final first = r.items.first;
      expect(first.infoHash, _hash);
      expect(first.file!.index, 2);
      expect(first.file!.size, 1400000000);
      expect(first.subtitles.single.index, 3);
      expect(first.videoCodec, 'h265');
      expect(first.bitDepth, 10);
      expect(first.seeders, 40);
      expect(first.score, 1.0);
      expect(first.metaReady, isTrue);
      expect(r.items.last.metaReady, isFalse);
      expect(r.items.last.file, isNull);
    });

    test('错误信息用索引站的中文；429 标成繁忙', () async {
      index.routes['/idx/api/v1/media/zz/episodes'] = (_) =>
          (404, {'error': '未找到该影视条目'});
      index.routes['/idx/api/v1/media/busy/episodes'] = (_) =>
          (429, {'error': 'Too Many Requests'});
      await expectLater(
        api.episodes('zz'),
        throwsA(
          isA<MagnetIndexException>()
              .having((e) => e.message, 'message', '未找到该影视条目')
              .having((e) => e.status, 'status', 404),
        ),
      );
      await expectLater(
        api.episodes('busy'),
        throwsA(
          isA<MagnetIndexException>()
              .having((e) => e.busy, 'busy', isTrue)
              .having((e) => e.message, 'message', '索引服务器繁忙，稍后再试'),
        ),
      );
    });

    test('backfill 带回资源总数', () async {
      index.routes['/idx/api/v1/media/m1/backfill'] = (_) => (
        200,
        {
          'backfill': {
            'state': 'cooldown',
            'ahead': null,
            'lastSearchedAt': null,
            'retryAt': null,
            'paused': false,
          },
          'stats': {'magnet': 12, 'pan': 0, 'byQuality': {}},
        },
      );
      final s = await api.backfill('m1');
      expect(s.backfill!.state, MagnetBackfillState.cooldown);
      expect(s.backfill!.searching, isFalse);
      expect(s.magnets, 12);
    });

    test('播放回传发 JSON；404 / 429 不抛错', () async {
      var status = 201;
      index.routes['/idx/api/v1/playback-reports'] = (_) =>
          (status, {'ok': true});
      final ok = await api.report(
        const MagnetPlaybackReport(
          infoHash: _hash,
          outcome: MagnetOutcome.started,
          platform: 'macos',
          fileIndex: 2,
          startupMs: 4200,
          appVersion: '1.2.3',
        ),
      );
      expect(ok, isTrue);
      expect(jsonDecode(index.bodies.single), {
        'infoHash': _hash,
        'fileIndex': 2,
        'outcome': 'started',
        'startupMs': 4200,
        'platform': 'macos',
        'engine': 'rqbit',
        'appVersion': '1.2.3',
      });
      status = 429;
      expect(
        await api.report(
          const MagnetPlaybackReport(
            infoHash: _hash,
            outcome: MagnetOutcome.noMetadata,
            platform: 'windows',
          ),
        ),
        isFalse,
      );
      expect(jsonDecode(index.bodies.last), {
        'infoHash': _hash,
        'outcome': 'no_metadata',
        'platform': 'windows',
        'engine': 'rqbit',
      });
    });
  });

  group('MagnetLink.sanitize', () {
    test('只留片名和公网 tracker，infohash 用索引给的', () {
      final raw =
          'magnet:?xt=urn:btih:${_hash.toUpperCase()}&dn=Some%20Show'
          '&tr=udp%3A%2F%2Ftracker.example%3A1337%2Fannounce'
          '&tr=http%3A%2F%2F192.168.1.2%3A80%2Fannounce'
          '&tr=http%3A%2F%2Flocalhost%2Fannounce'
          '&tr=wss%3A%2F%2Ftracker.example'
          '&tr=udp%3A%2F%2Ftracker.example%3A1337%2Fannounce'
          '&ws=http%3A%2F%2F10.0.0.1%2Ffile&x.pe=10.0.0.1:6881';
      final clean = MagnetLink.sanitize(raw, _hash)!;
      final params = Uri.parse(clean).queryParametersAll;
      expect(params['xt'], ['urn:btih:$_hash']);
      expect(params['dn'], ['Some Show']);
      expect(params['tr'], ['udp://tracker.example:1337/announce']);
      expect(params.keys, unorderedEquals(['xt', 'dn', 'tr']));
    });

    test('infohash 格式不对或和链接对不上时拒绝；base32 写法不比较', () {
      expect(MagnetLink.sanitize('magnet:?xt=urn:btih:$_hash', 'abc'), isNull);
      expect(
        MagnetLink.sanitize('magnet:?xt=urn:btih:${'f' * 40}', _hash),
        isNull,
      );
      expect(MagnetLink.sanitize('http://x/$_hash', _hash), isNull);
      expect(
        MagnetLink.sanitize(
          'magnet:?xt=urn:btih:ABCDEFGHIJKLMNOPQRSTUVWXYZ234567',
          _hash,
        ),
        'magnet:?xt=urn:btih:$_hash',
      );
    });

    test('tracker 数量封顶', () {
      final many = [
        for (var i = 0; i < 40; i++)
          'tr=${Uri.encodeQueryComponent('udp://t$i.example:80')}',
      ].join('&');
      final clean = MagnetLink.sanitize(
        'magnet:?xt=urn:btih:$_hash&$many',
        _hash,
      )!;
      expect(
        Uri.parse(clean).queryParametersAll['tr'],
        hasLength(MagnetLink.maxTrackers),
      );
    });
  });
}
