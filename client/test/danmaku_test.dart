import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/danmaku/danmaku_api.dart';
import 'package:streambox/data/local/danmaku_settings.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/features/player/danmaku/danmaku_controller.dart';
import 'package:streambox/features/player/danmaku/danmaku_layer.dart';
import 'package:streambox/features/private_media/private_player_screen.dart';

/// 假的弹幕服务器：按路径回 JSON，记下每个请求
class _Server implements HttpClientAdapter {
  final routes = <String, (int, Object) Function(RequestOptions)>{};
  final requests = <RequestOptions>[];

  List<String> get paths => [for (final r in requests) r.uri.path];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final handler = routes[options.uri.path];
    final (status, body) = handler == null
        ? (404, <String, Object>{})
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

DanmakuComment _c(
  double time,
  String text, [
  DanmakuMode mode = DanmakuMode.scroll,
]) => DanmakuComment(
  time: time,
  text: text,
  mode: mode,
  color: const Color(0xFFFFFFFF),
);

class _FakeApi extends DanmakuApi {
  _FakeApi() : super(DanmakuServer.parse('http://nas:9321')!);

  final calls = <(String, bool)>[];
  Object? fail;
  DanmakuResult? result = DanmakuResult(
    const DanmakuMatch(episodeId: '1', animeTitle: '狂飙', episodeTitle: '第5集'),
    [_c(1, 'a'), _c(2, 'b')],
  );

  @override
  Future<DanmakuResult?> find(DanmakuQuery q, {bool refresh = false}) async {
    calls.add((q.key, refresh));
    if (fail case final Object e) throw e;
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('DanmakuComment.parse', () {
    test('读出时间、位置和颜色，跳过高级弹幕', () {
      final scroll = DanmakuComment.parse({
        'p': '12.5,1,16711680,u1',
        'm': '好',
      });
      expect(scroll!.time, 12.5);
      expect(scroll.mode, DanmakuMode.scroll);
      expect(scroll.color, const Color(0xFFFF0000));
      expect(
        DanmakuComment.parse({'p': '3,4,255,u', 'm': 'x'})!.mode,
        DanmakuMode.bottom,
      );
      expect(
        DanmakuComment.parse({'p': '3,5,255,u', 'm': 'x'})!.mode,
        DanmakuMode.top,
      );
      expect(DanmakuComment.parse({'p': '3,7,0,u', 'm': '[高级]'}), isNull);
      expect(DanmakuComment.parse({'p': 'x,1,0,u', 'm': 'x'}), isNull);
      expect(DanmakuComment.parse({'p': '3,1,0,u', 'm': '  '}), isNull);
    });

    test('加上偏移，太长的截短', () {
      final c = DanmakuComment.parse({
        'p': '10,1,16777215,u',
        'm': '长' * 60,
      }, shift: -1.5)!;
      expect(c.time, 8.5);
      expect(c.text.length, 41);
      expect(c.text.endsWith('…'), isTrue);
    });
  });

  group('弹幕文件', () {
    test('B 站 XML：颜色在第 4 段，跳过高级弹幕，按时间排好', () {
      final list = DanmakuComment.parseXml(
        '''<?xml version="1.0" encoding="UTF-8"?>
<i><chatserver>chat.bilibili.com</chatserver>
<d p="12.5,1,25,16711680,1700000000,0,abc,1">好看</d>
<d p="3,5,25,255,1700000000,0,abc,2">前方&lt;高能&gt;</d>
<d p="4,7,25,0,1700000000,0,abc,3">[高级]</d>
<d p="5,4,25,65280,1700000000,0,abc,4"></d>
</i>''',
      );
      expect([for (final c in list) c.text], ['前方<高能>', '好看']);
      expect(list.first.mode, DanmakuMode.top);
      expect(list.first.color, const Color(0xFF0000FF));
      expect(list.last.color, const Color(0xFFFF0000));
      expect(() => DanmakuComment.parseXml('不是 xml <'), throwsFormatException);
    });

    test('服务器区域格式用逗号当小数点时也认', () {
      final c = DanmakuComment.parseXml(
        '<i><d p="944,95400,5,25,16707842,1657598634,0,ece5c9d1,1,11">喧嚣</d></i>',
      ).single;
      expect(c.time, closeTo(944.954, 1e-6));
      expect(c.mode, DanmakuMode.top);
      expect(c.color, const Color(0xFFFEF102));
    });
  });

  group('DanmakuQuery', () {
    test('从集名里取集数', () {
      expect(DanmakuQuery.episodeOf('第01集'), 1);
      expect(DanmakuQuery.episodeOf('第 5 话'), 5);
      expect(DanmakuQuery.episodeOf('EP3'), 3);
      expect(DanmakuQuery.episodeOf('12'), 12);
      expect(DanmakuQuery.episodeOf('12 预告'), 12);
      expect(DanmakuQuery.episodeOf('正片'), isNull);
      expect(DanmakuQuery.episodeOf('HD中字'), isNull);
    });

    test('片名去掉年份、版本这些尾巴', () {
      expect(DanmakuQuery.cleanTitle('狂飙（2023）'), '狂飙');
      expect(DanmakuQuery.cleanTitle('[HD] 三体'), '三体');
      expect(DanmakuQuery.cleanTitle('繁花 国语版'), '繁花');
      expect(DanmakuQuery.cleanTitle('（2023）'), '（2023）');
    });

    test('只有文件名时用文件名当显示名', () {
      expect(const DanmakuQuery(title: '狂飙').label, '狂飙');
      expect(
        const DanmakuQuery(title: '', fileName: 'a.S01E02.mkv').label,
        'a.S01E02.mkv',
      );
    });
  });

  group('DanmakuServer', () {
    test('补上 http://，去掉末尾的 /api/v2', () {
      expect(
        DanmakuServer.parse('192.168.1.5:9321/87654321/')!.base.toString(),
        'http://192.168.1.5:9321/87654321',
      );
      expect(
        DanmakuServer.parse(
          'https://api.dandanplay.net/api/v2/',
        )!.base.toString(),
        'https://api.dandanplay.net',
      );
      expect(DanmakuServer.parse(''), isNull);
      expect(DanmakuServer.parse('ftp://nas/x'), isNull);
    });

    test('接口地址带上 TOKEN 路径', () {
      final server = DanmakuServer.parse('http://nas:9321/tok')!;
      expect(
        server.endpoint('/api/v2/search/episodes', {'anime': '狂飙'}).toString(),
        'http://nas:9321/tok/api/v2/search/episodes?anime=%E7%8B%82%E9%A3%99',
      );
    });

    test('弹弹play 签名：秒级时间戳，路径不带查询参数', () {
      final server = DanmakuServer.parse(
        'https://api.dandanplay.net',
        appId: 'id',
        appSecret: 'sec',
      )!;
      expect(server.signed, isTrue);
      final uri = server.endpoint('/api/v2/comment/5', {'withRelated': 'true'});
      final at = DateTime.fromMillisecondsSinceEpoch(
        1700000000123,
        isUtc: true,
      );
      final h = server.headersFor(uri, now: at);
      expect(h['X-AppId'], 'id');
      expect(h['X-Timestamp'], '1700000000');
      expect(
        h['X-Signature'],
        base64.encode(
          sha256.convert(utf8.encode('id1700000000/api/v2/comment/5sec')).bytes,
        ),
      );
      expect(DanmakuServer.parse('http://nas')!.headersFor(uri), isEmpty);
    });
  });

  group('DanmakuApi', () {
    late _Server server;
    DanmakuApi api([String url = 'http://nas:9321/tok', String id = '']) =>
        DanmakuApi(
          DanmakuServer.parse(
            url,
            appId: id,
            appSecret: id.isEmpty ? '' : 's',
          )!,
          dio: Dio()..httpClientAdapter = server,
        );

    setUp(() {
      DanmakuApi.clearCache();
      server = _Server();
      server.routes['/tok/api/v2/search/episodes'] = (_) => (
        200,
        {
          'success': true,
          'animes': [
            {
              'animeTitle': '狂飙 第二季',
              'episodes': [
                {'episodeId': 1, 'episodeTitle': '第5集'},
              ],
            },
            {
              'animeTitle': '狂飙',
              'episodes': [
                {'episodeId': 1105, 'episodeTitle': '第5集'},
              ],
            },
          ],
        },
      );
      server.routes['/tok/api/v2/comment/1105'] = (_) => (
        200,
        {
          'count': 3,
          'comments': [
            {'p': '5.0,1,16777215,u', 'm': 'b'},
            {'p': '1.0,5,255,u', 'm': 'a'},
            {'p': '2,7,0,u', 'm': '高级'},
          ],
        },
      );
    });

    test('按片名 + 集数找到同名的那部，弹幕按时间排好', () async {
      final r = await api().find(const DanmakuQuery(title: '狂飙', episode: 5));
      expect(r!.match.episodeId, '1105');
      expect(r.match.label, '狂飙 · 第5集');
      expect([for (final c in r.comments) c.text], ['a', 'b']);
      final search = server.requests.first.uri.queryParameters;
      expect(search['anime'], '狂飙');
      expect(search['episode'], '5');
      final comment = server.requests.last.uri.queryParameters;
      expect(comment['withRelated'], 'true');
      expect(comment['chConvert'], '1');
    });

    test('同一集用缓存，重新查找时不用', () async {
      const q = DanmakuQuery(title: '狂飙', episode: 5);
      await api().find(q);
      await api().find(q);
      expect(server.requests, hasLength(2));
      await api().find(q, refresh: true);
      expect(server.requests, hasLength(4));
    });

    test('有文件名先按文件名认，带上偏移', () async {
      server.routes['/tok/api/v2/match'] = (_) => (
        200,
        {
          'success': true,
          'isMatched': true,
          'matches': [
            {
              'episodeId': 9,
              'animeTitle': '某剧',
              'episodeTitle': '第9话',
              'shift': 1.5,
            },
          ],
        },
      );
      server.routes['/tok/api/v2/comment/9'] = (_) => (
        200,
        {
          'comments': [
            {'p': '1,1,0,u', 'm': 'x'},
          ],
        },
      );
      final r = await api().find(
        const DanmakuQuery(title: '某剧', episode: 9, fileName: '某剧 S02E09.mkv'),
      );
      expect(r!.match.episodeId, '9');
      expect(r.comments.single.time, 2.5);
      expect(server.paths, isNot(contains('/tok/api/v2/search/episodes')));
      final body = jsonDecode(server.requests.first.data as String) as Map;
      expect(body['fileName'], '某剧 S02E09');
      expect(body['matchMode'], 'fileNameOnly');
    });

    test('文件名没认准时改按片名搜', () async {
      server.routes['/tok/api/v2/match'] = (_) => (
        200,
        {
          'success': true,
          'isMatched': false,
          'matches': [
            {'episodeId': 7, 'animeTitle': 'A'},
            {'episodeId': 8, 'animeTitle': 'B'},
          ],
        },
      );
      final r = await api().find(
        const DanmakuQuery(title: '狂飙', episode: 5, fileName: 'x.mkv'),
      );
      expect(r!.match.episodeId, '1105');
    });

    test('认不出时返回空，不抛错', () async {
      server.routes['/tok/api/v2/search/episodes'] = (_) =>
          (200, {'success': true, 'animes': <Object>[]});
      expect(await api().find(const DanmakuQuery(title: '没有的片子')), isNull);
    });

    test('服务器拒绝、报错时给出看得懂的原因', () async {
      server.routes['/tok/api/v2/search/episodes'] = (_) => (401, {});
      await expectLater(
        api().find(const DanmakuQuery(title: '狂飙')),
        throwsA(
          isA<DanmakuException>().having(
            (e) => e.message,
            'message',
            contains('TOKEN'),
          ),
        ),
      );
      server.routes['/tok/api/v2/search/episodes'] = (_) =>
          (200, {'success': false, 'errorMessage': '签名错误'});
      await expectLater(
        api().find(const DanmakuQuery(title: '三体')),
        throwsA(
          isA<DanmakuException>().having(
            (e) => e.message,
            'message',
            '弹幕服务器：签名错误',
          ),
        ),
      );
    });

    test('填了 AppId 时每个请求都带签名', () async {
      await api(
        'http://nas:9321/tok',
        'app',
      ).find(const DanmakuQuery(title: '狂飙', episode: 5));
      for (final r in server.requests) {
        expect(r.headers['X-AppId'], 'app');
        expect(r.headers['X-Signature'], isNotEmpty);
      }
    });
  });

  group('DanmakuField', () {
    const size = Size(1920, 1080);
    DanmakuField field(List<DanmakuComment> comments, {double area = 0.5}) =>
        DanmakuField()..configure(
          comments: comments,
          fontSize: 40,
          opacity: 1,
          area: area,
          duration: 8,
        );

    test('到时间才出现，走完一屏后移走；顶部弹幕停 4 秒', () {
      final f = field([
        _c(0.5, 'a'),
        _c(0.5, 'b'),
        _c(1.0, 'c', DanmakuMode.top),
      ]);
      f.advance(0, size);
      expect(f.visibleTexts, isEmpty);
      f.advance(0.6, size);
      expect(f.visibleTexts, ['a', 'b']);
      f.advance(1.1, size);
      expect(f.visibleTexts, ['a', 'b', 'c']);
      f.advance(2.9, size);
      f.advance(4.7, size);
      f.advance(5.2, size);
      expect(f.visibleTexts, ['a', 'b']);
      for (var t = 6.0; t <= 11; t += 1) {
        f.advance(t, size);
      }
      expect(f.visibleTexts, isEmpty);
    });

    test('拖动进度后从新位置开始，不把跳过的补出来', () {
      final f = field([_c(1, 'a'), _c(3, 'b'), _c(30.2, 'c')]);
      f.advance(1.2, size);
      expect(f.visibleTexts, ['a']);
      f.advance(30, size);
      expect(f.visibleTexts, isEmpty);
      f.advance(30.3, size);
      expect(f.visibleTexts, ['c']);
      // 往回拖
      f.advance(2.9, size);
      f.advance(3.1, size);
      expect(f.visibleTexts, ['b']);
    });

    test('行数按显示区域算，放不下的丢掉；底部最多三行', () {
      final f = field([
        for (var i = 0; i < 20; i++) _c(1, 's$i'),
        for (var i = 0; i < 5; i++) _c(1, 'b$i', DanmakuMode.bottom),
      ], area: 0.25);
      f.advance(0.9, size);
      f.advance(1.0, size);
      final shown = f.visibleTexts;
      // 1080 × 0.25 ÷ (40 × 1.4) = 4 行
      expect(shown.where((t) => t.startsWith('s')), hasLength(4));
      expect(shown.where((t) => t.startsWith('b')), hasLength(3));
    });

    test('换了显示设置从当前时间重新排', () {
      final f = field([_c(1, 'a')]);
      f.advance(1.1, size);
      expect(f.isNotEmpty, isTrue);
      f.configure(
        comments: [_c(1, 'a')],
        fontSize: 50,
        opacity: 1,
        area: 0.5,
        duration: 8,
      );
      expect(f.isNotEmpty, isFalse);
    });
  });

  group('DanmakuClock', () {
    test('暂停时停住，大幅往回是拖动，小幅往回不抖', () {
      final clock = DanmakuClock()
        ..update(position: const Duration(seconds: 10), playing: false);
      expect(clock.seconds, 10);
      clock.update(playing: true, rate: 2);
      final t = clock.seconds;
      expect(t, inInclusiveRange(10, 12));
      clock.update(position: Duration(milliseconds: (t * 1000).round() - 200));
      expect(clock.seconds, greaterThanOrEqualTo(t));
      clock.update(position: const Duration(seconds: 2), playing: false);
      expect(clock.seconds, 2);
    });
  });

  group('DanmakuController', () {
    late DanmakuSettings settings;
    late _FakeApi api;
    setUp(() {
      settings = DanmakuSettings.memory();
      api = _FakeApi();
    });

    test('换集时找这一集；同一集不重复找，重新查找不走缓存', () async {
      final c = DanmakuController(settings: settings, api: api);
      const q = DanmakuQuery(title: '狂飙', episode: 5);
      await c.load(q);
      expect(c.status, DanmakuStatus.ready);
      expect(c.showing, isTrue);
      expect(c.label, '2 条');
      expect(c.detail, '狂飙 · 第5集 · 2 条');
      await c.load(q);
      expect(api.calls, hasLength(1));
      await c.retry();
      expect(api.calls.last, (q.key, true));
      await c.load(const DanmakuQuery(title: '狂飙', episode: 6));
      expect(api.calls, hasLength(3));
      c.dispose();
    });

    test('关着弹幕不找，打开后再找当前这一集', () async {
      settings.enabled = false;
      final c = DanmakuController(settings: settings, api: api);
      await c.load(const DanmakuQuery(title: '狂飙', episode: 5));
      expect(api.calls, isEmpty);
      expect(c.label, '已关闭');
      settings.enabled = true;
      await pumpEventQueue();
      expect(api.calls, hasLength(1));
      expect(c.status, DanmakuStatus.ready);
      c.dispose();
    });

    test('找不到、出错时说明原因', () async {
      final c = DanmakuController(settings: settings, api: api);
      api.result = null;
      await c.load(const DanmakuQuery(title: '没有的片子'));
      expect(c.status, DanmakuStatus.empty);
      expect(c.detail, '没有找到「没有的片子」的弹幕');
      api.fail = const DanmakuException('连不上弹幕服务器');
      await c.retry();
      expect(c.status, DanmakuStatus.failed);
      expect(c.detail, '连不上弹幕服务器');
      expect(c.showing, isFalse);
      c.dispose();
    });

    test('片源服务器有弹幕时不问弹幕服务器，没填地址也出入口', () async {
      final c = DanmakuController(settings: settings, api: null);
      final server = DanmakuResult(
        const DanmakuMatch(
          episodeId: '',
          animeTitle: '服务器上的弹幕',
          episodeTitle: '',
        ),
        [_c(1, 's')],
      );
      var asked = 0;
      await c.load(
        const DanmakuQuery(title: '狂飙', episode: 1),
        local: () async {
          asked++;
          return server;
        },
      );
      expect(c.available, isTrue);
      expect(c.showing, isTrue);
      expect(c.detail, '服务器上的弹幕 · 1 条');
      // 下一集服务器没有：入口还在，说明没找到
      await c.load(
        const DanmakuQuery(title: '狂飙', episode: 2),
        local: () async => null,
      );
      expect(c.available, isTrue);
      expect(c.status, DanmakuStatus.empty);
      expect(c.detail, '没有找到「狂飙」的弹幕');
      expect(asked, 1);
      c.dispose();
    });

    test('片源服务器没有或出错时改问弹幕服务器', () async {
      final c = DanmakuController(settings: settings, api: api);
      await c.load(
        const DanmakuQuery(title: '狂飙', episode: 5),
        local: () async => throw StateError('插件没装'),
      );
      expect(api.calls, hasLength(1));
      expect(c.status, DanmakuStatus.ready);
      expect(c.match!.episodeTitle, '第5集');
      c.dispose();
    });

    test('关着弹幕时照样看片源服务器，打开后直接显示，不再问弹幕服务器', () async {
      settings.enabled = false;
      final c = DanmakuController(settings: settings, api: api);
      await c.load(
        const DanmakuQuery(title: '狂飙'),
        local: () async => DanmakuResult(
          const DanmakuMatch(
            episodeId: '',
            animeTitle: '服务器上的弹幕',
            episodeTitle: '',
          ),
          [_c(1, 's')],
        ),
      );
      expect(c.available, isTrue);
      expect(c.showing, isFalse);
      expect(c.label, '已关闭');
      settings.enabled = true;
      await pumpEventQueue();
      expect(c.showing, isTrue);
      expect(api.calls, isEmpty);
      c.dispose();
    });

    test('没填服务器时不可用', () async {
      final c = DanmakuController(settings: settings, api: null);
      await c.load(const DanmakuQuery(title: '狂飙'));
      expect(c.available, isFalse);
      expect(c.status, DanmakuStatus.off);
      c.dispose();
    });
  });

  group('privateDanmakuQuery', () {
    test('剧集带上剧名和季集，电影按片名，WebDAV 按文件名', () {
      final ep = privateDanmakuQuery(
        const PrivateItem(
          id: 'e',
          title: '第五集',
          kind: MediaKind.episode,
          seriesName: '漫长的季节',
          season: 2,
          episode: 5,
        ),
      );
      expect(ep.title, '漫长的季节');
      expect(ep.episode, 5);
      expect(ep.fileName, '漫长的季节 S02E05');

      final movie = privateDanmakuQuery(
        const PrivateItem(id: 'm', title: '流浪地球（2019）', kind: MediaKind.movie),
      );
      expect(movie.title, '流浪地球');
      expect(movie.fileName, isNull);

      final file = privateDanmakuQuery(
        const PrivateItem(
          id: 'f',
          title: 'Show.S01E03.1080p.mkv',
          kind: MediaKind.file,
        ),
      );
      expect(file.title, isEmpty);
      expect(file.fileName, 'Show.S01E03.1080p.mkv');
    });
  });
}
