import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:streambox/data/live/live_repository.dart';
import 'package:streambox/data/live/m3u_parser.dart';
import 'package:streambox/data/live/xmltv.dart';
import 'package:streambox/data/local/live_storage.dart';
import 'package:streambox/data/models/live_channel.dart';
import 'package:streambox/data/models/live_source_catalog.dart';
import 'package:streambox/features/live/providers/live_epg_provider.dart';
import 'package:streambox/features/live/providers/live_provider.dart';

import 'support/fake_live.dart';

/// 19:30（+0800）
final now = DateTime.utc(2026, 12, 4, 11, 30);

const xmltv = '''<?xml version='1.0' encoding='utf-8'?>
<!DOCTYPE tv SYSTEM "xmltv.dtd">
<tv date="20261204120000 +0800">
  <channel id="CCTV-1"><display-name lang="zh">CCTV-1 综合</display-name></channel>
  <channel id="hunan">
    <display-name>湖南卫视</display-name>
    <display-name>Hunan TV</display-name>
  </channel>
  <channel id="cctv5p"><display-name>CCTV5+</display-name></channel>
  <channel id="empty"><display-name>没有节目</display-name></channel>
  <programme channel="CCTV-1" start="20261204150000 +0800" stop="20261204160000 +0800"><title>太早</title></programme>
  <programme channel="CCTV-1" start="20261204200000 +0800" stop="20261204210000 +0800"><title><![CDATA[焦点访谈]]></title></programme>
  <programme channel="CCTV-1" start="20261204190000 +0800" stop="20261204200000 +0800">
    <title lang="zh">新闻联播 &amp; 天气</title><title lang="en">News</title>
    <desc>不是标题</desc>
  </programme>
  <programme channel="CCTV-1" start="20261204210000 +0800" stop="20261204220000 +0800"><title>晚间剧场</title></programme>
  <programme channel="CCTV-1" start="20261206190000 +0800" stop="20261206200000 +0800"><title>太晚</title></programme>
  <programme channel="hunan" start="20261204063000 -0500" stop="20261204073000 -0500"><title>快乐大本营</title></programme>
  <programme channel="hunan" start="20261204123000Z"><title>天天向上</title></programme>
  <programme channel="hunan" start="20261204140000 +0000" stop="20261204150000 +0000"><title>深夜剧场</title></programme>
  <programme channel="cctv5p" start="20261204190000 +0800" stop="20261204213000 +0800"><title>足球之夜</title></programme>
  <programme channel="only-programmes" start="20261204190000 +0800" stop="20261204200000 +0800"><title>没有 channel 声明</title></programme>
  <programme channel="CCTV-1" start="20261204220000 +0800" stop="20261204210000 +0800"><title>结束早于开始</title></programme>
</tv>
''';

LiveChannel channel(String name, {String? tvgId, String? tvgName}) =>
    LiveChannel(
      name: name,
      group: '测试',
      url: 'https://video.example/${name.hashCode}.m3u8',
      tvgId: tvgId,
      tvgName: tvgName,
    );

List<String> titles(LiveEpg epg, LiveChannel c) => [
  for (final p in epg.of(c)) p.title,
];

void main() {
  final base = Uri.parse('https://playlist.example/folder/channels.m3u');

  group('M3U 头里的节目单地址', () {
    test('x-tvg-url / url-tvg、逗号分隔、相对地址、去重', () {
      final urls = parseLiveM3uEpgUrls(
        '﻿#EXTM3U x-tvg-url="https://epg.example/a.xml.gz, http://epg2.example/b.xml" '
        "url-tvg='https://epg.example/a.xml.gz,e.xml' catchup=\"append\"\r\n"
        '#EXTINF:-1,频道\r\nhttps://video.example/1.m3u8\r\n',
        base: base,
      );
      expect(urls, [
        'https://epg.example/a.xml.gz',
        'http://epg2.example/b.xml',
        'https://playlist.example/folder/e.xml',
      ]);
    });

    test('没有地址、私网地址、不是 HTTP(S) 时没有节目单', () {
      expect(
        parseLiveM3uEpgUrls('#EXTM3U\n#EXTINF:-1,频道\nhttps://a/1', base: base),
        isEmpty,
      );
      expect(
        parseLiveM3uEpgUrls(
          '#EXTM3U x-tvg-url="http://192.168.1.2/e.xml,file:///etc/passwd,'
          'http://127.0.0.1/e.xml"',
          base: base,
        ),
        isEmpty,
      );
      // 头不在第一行（前面是频道）不算
      expect(
        parseLiveM3uEpgUrls(
          '#EXTINF:-1,频道\n#EXTM3U x-tvg-url="https://epg.example/e.xml"',
          base: base,
        ),
        isEmpty,
      );
    });

    test('频道的 tvg-name 单独保留，tvg-id 缺省时仍回落到 tvg-name', () {
      final channels = parseLiveM3u(
        '#EXTM3U\n'
        '#EXTINF:-1 tvg-name="CCTV1" group-title="央视",CCTV-1 综合\n'
        'https://video.example/1.m3u8\n'
        '#EXTINF:-1 tvg-id="cctv-1" tvg-name="CCTV1",CCTV-1\n'
        'https://video.example/2.m3u8\n',
        base: base,
      );
      expect(channels[0].tvgName, 'CCTV1');
      expect(channels[0].tvgId, 'CCTV1');
      expect(channels[1].tvgId, 'cctv-1');
      expect(channels[1].tvgName, 'CCTV1');
      final restored = LiveChannel.fromJson(
        jsonDecode(jsonEncode(channels[1].toJson())),
      );
      expect(restored.tvgName, 'CCTV1');
      // 旧缓存里没有 tvgName
      final legacy = channels[1].toJson()..remove('tvgName');
      expect(LiveChannel.fromJson(legacy).tvgName, isNull);
    });

    test('下载订阅时带上节目单地址', () async {
      final dio = Dio()
        ..httpClientAdapter = _Adapter(
          (_) => ResponseBody.fromString(
            '#EXTM3U url-tvg="https://epg.example/e.xml"\n'
            '#EXTINF:-1,频道\nhttps://video.example/live.m3u8',
            200,
          ),
        );
      addTearDown(dio.close);
      final playlist = await LiveRepository(
        dio,
      ).fetch('https://playlist.example/list', cancelToken: CancelToken());
      expect(playlist.epgUrls, ['https://epg.example/e.xml']);
    });
  });

  group('XMLTV', () {
    test('时间：时区、省略秒、省略时区、无效值', () {
      expect(
        parseXmltvTime('20261204190000 +0800'),
        DateTime.utc(2026, 12, 4, 11),
      );
      expect(
        parseXmltvTime('20261204063000 -0500'),
        DateTime.utc(2026, 12, 4, 11, 30),
      );
      expect(
        parseXmltvTime('20261204190000 +08:00'),
        DateTime.utc(2026, 12, 4, 11),
      );
      expect(parseXmltvTime('20261204110000Z'), DateTime.utc(2026, 12, 4, 11));
      expect(parseXmltvTime('202612041900'), DateTime.utc(2026, 12, 4, 19));
      expect(parseXmltvTime('20261340190000 +0800'), isNull);
      expect(parseXmltvTime('tomorrow'), isNull);
    });

    test('同一份节目单可混用无时区 UTC 与显式偏移，不错判正在播出或预约时间', () {
      final station = channel('CCTV-1');
      final epg = parseXmltv(
        '''<tv>
        <programme channel="CCTV-1" start="20261204110000" stop="20261204120000"><title>新闻</title></programme>
        <programme channel="CCTV-1" start="20261204200000 +0800" stop="20261204210000 +0800"><title>访谈</title></programme>
        </tv>''',
        epgLookupsFor([station]),
        now: now,
      );
      final guide = epg.nowNext(station, now)!;
      expect(guide.now.title, '新闻');
      expect(guide.now.progressAt(now), .5);
      expect(guide.next.single.start, DateTime.utc(2026, 12, 4, 12));
    });

    test('只留下匹配上的频道和时间窗口里的节目，按时间排序、补结束时间', () {
      final cctv1 = channel('CCTV-1', tvgId: 'CCTV-1');
      final hunan = channel('湖南卫视 HD');
      final empty = channel('没有节目');
      final unknown = channel('未知台', tvgId: 'nope');
      final epg = parseXmltv(
        xmltv,
        epgLookupsFor([cctv1, hunan, empty, unknown, cctv1]),
        now: now,
      );
      expect(titles(epg, cctv1), ['新闻联播 & 天气', '焦点访谈', '晚间剧场']);
      expect(titles(epg, hunan), ['快乐大本营', '天天向上', '深夜剧场']);
      // 没写结束时间的节目到下一档开始为止
      expect(epg.of(hunan)[1].stop, DateTime.utc(2026, 12, 4, 14));
      expect(epg.of(empty), isEmpty);
      expect(epg.of(unknown), isEmpty);
      expect(epg.programmes.keys, hasLength(2));

      final guide = epg.nowNext(cctv1, now)!;
      expect(guide.now.title, '新闻联播 & 天气');
      expect(guide.now.progressAt(now), closeTo(.5, .001));
      expect(guide.next.map((p) => p.title), ['焦点访谈', '晚间剧场']);
      // 刚好开始的节目算正在播出
      expect(epg.nowNext(hunan, now)!.now.title, '快乐大本营');
      // 节目单过期：没有正在播出的节目
      expect(epg.nowNext(cctv1, now.add(const Duration(hours: 4))), isNull);
    });

    test('频道匹配：tvg-id → 归一化的 tvg-id / tvg-name / 台名 → 台名第一段', () {
      final byNormalId = channel('央视一套', tvgId: 'CCTV1');
      final byDisplayName = channel('cctv 1 综合');
      final byTvgName = channel('随便', tvgId: 'nope', tvgName: '湖南卫视');
      final byEnglish = channel('HUNAN-TV');
      final byFirstToken = channel('CCTV-5+ 体育赛事');
      final noDigits = channel('湖南 卫视频道');
      final epg = parseXmltv(
        xmltv,
        epgLookupsFor([
          byNormalId,
          byDisplayName,
          byTvgName,
          byEnglish,
          byFirstToken,
          noDigits,
        ]),
        now: now,
      );
      expect(titles(epg, byNormalId).first, '新闻联播 & 天气');
      expect(titles(epg, byDisplayName).first, '新闻联播 & 天气');
      expect(titles(epg, byTvgName).first, '快乐大本营');
      expect(titles(epg, byEnglish).first, '快乐大本营');
      expect(titles(epg, byFirstToken), ['足球之夜']);
      expect(epg.of(noDigits), isEmpty);
      expect(epgNormalize('CCTV-1'), epgNormalize('cctv1'));
      expect(epgNormalize('CCTV 1 HD'), 'cctv1');
      expect(epgNormalize('CCTV-5＋'), 'cctv5+');
    });

    test('没有 <channel> 声明的节目用 id 匹配；坏掉的片段不影响其他节目', () {
      final a = channel('only-programmes', tvgId: 'ONLY-PROGRAMMES');
      final b = channel('CCTV-1', tvgId: 'CCTV-1');
      final broken = xmltv.replaceFirst(
        '<channel id="cctv5p">',
        '<channel id="cctv5p" <<<>',
      );
      final epg = parseXmltv(broken, epgLookupsFor([a, b]), now: now);
      expect(titles(epg, a), ['没有 channel 声明']);
      expect(titles(epg, b), hasLength(3));
    });

    test('gzip：自动识别解压，大文件在后台 isolate 解析，解压后有上限', () async {
      final c = channel('CCTV-1', tvgId: 'CCTV-1');
      final gz = Uint8List.fromList(gzip.encode(utf8.encode(xmltv)));
      expect(decodeEpgBytes(gz), xmltv);
      final background = await parseEpgInBackground(
        gz,
        epgLookupsFor([c]),
        now,
      );
      expect(titles(background, c), ['新闻联播 & 天气', '焦点访谈', '晚间剧场']);
      final plain = await parseEpgInBackground(
        Uint8List.fromList(utf8.encode(xmltv)),
        epgLookupsFor([c]),
        now,
      );
      expect(titles(plain, c), titles(background, c));
      expect(
        () => decodeEpgBytes(gz, maxBytes: 100),
        throwsA(isA<FormatException>()),
      );
    });
  });

  group('下载节目单', () {
    Dio dioFor(ResponseBody Function(RequestOptions) respond) {
      final dio = Dio()..httpClientAdapter = _Adapter(respond);
      addTearDown(dio.close);
      return dio;
    }

    String only(String id) => xmltv
        .split('\n')
        .where((l) => !l.contains('<programme') || l.contains('"$id"'))
        .join('\n');

    test('多个地址：失败的跳过，前面没有的频道到后面的地址里找', () async {
      final requests = <String>[];
      final dio = dioFor((options) {
        requests.add(options.uri.toString());
        return switch (options.uri.host) {
          'down.example' => ResponseBody.fromString('', 500),
          'a.example' => ResponseBody.fromBytes(
            gzip.encode(utf8.encode(only('CCTV-1'))),
            200,
          ),
          _ => ResponseBody.fromString(only('hunan'), 200),
        };
      });
      final cctv1 = channel('CCTV-1', tvgId: 'CCTV-1');
      final hunan = channel('湖南卫视');
      final epg = await LiveRepository(dio).fetchEpg(
        [
          'https://down.example/e.xml',
          'https://a.example/e.xml.gz',
          'http://b.example/e.xml',
        ],
        [cctv1, hunan],
        cancelToken: CancelToken(),
        now: now,
      );
      expect(titles(epg, cctv1), hasLength(3));
      expect(titles(epg, hunan), hasLength(3));
      expect(requests, hasLength(3));

      // 第一个地址就全有了：后面的不再下载
      requests.clear();
      await LiveRepository(dio).fetchEpg(
        ['https://a.example/e.xml.gz', 'http://b.example/e.xml'],
        [cctv1],
        cancelToken: CancelToken(),
        now: now,
      );
      expect(requests, ['https://a.example/e.xml.gz']);
    });

    test('前四个配置地址失效：第五个可用；仅缺台时继续到不重复的 M3U 后备', () async {
      final configured = List.generate(5, (i) => 'https://guide.example/$i');
      final sub = LiveSourceCatalog.fromJson([
        {
          'id': 'test',
          'name': '测试订阅',
          'url': 'https://playlist.example/list.m3u',
          'epgUrls': configured,
        },
      ]).subscriptions.single;
      final headers = List.generate(4, (i) => 'https://fallback.example/$i');
      final requests = <String>[];
      final repo = LiveRepository(
        dioFor((options) {
          final url = options.uri.toString();
          requests.add(url);
          if (url == sub.url) {
            return ResponseBody.fromString(
              '#EXTM3U x-tvg-url="${[configured.first, ...headers].join(',')}"\n'
              '#EXTINF:-1,CCTV-1\nhttps://video.example/1\n'
              '#EXTINF:-1,湖南卫视\nhttps://video.example/2',
              200,
            );
          }
          if (url == configured.last) {
            return ResponseBody.fromString(only('CCTV-1'), 200);
          }
          if (url == headers.first) {
            return ResponseBody.fromString(
              xmltv.replaceAll('焦点访谈', '后备节目'),
              200,
            );
          }
          return ResponseBody.fromString('', 503);
        }),
      );
      final m3u = await repo.fetch(sub.url, cancelToken: CancelToken());
      expect(m3u.epgUrls, [configured.first, ...headers.take(3)]);
      final playlist = m3u.withPreferredEpg(sub.epgUrls);
      expect(playlist.epgUrls, [...configured, ...headers.take(3)]);

      for (final count in [1, 2]) {
        requests.clear();
        final channels = playlist.channels.take(count).toList();
        final epg = await repo.fetchEpg(
          playlist.epgUrls,
          channels,
          cancelToken: CancelToken(),
          now: now,
        );
        expect(requests, [...configured, if (count == 2) headers.first]);
        expect(titles(epg, channels.first), contains('焦点访谈'));
        if (count == 2) {
          expect(titles(epg, channels.last), contains('快乐大本营'));
        }
      }
    });

    test('直接下载超长的候选列表也只尝试前九个不同地址', () async {
      final urls = List.generate(12, (i) => 'https://guide.example/$i');
      final requests = <String>[];
      final repo = LiveRepository(
        dioFor((options) {
          requests.add(options.uri.toString());
          return ResponseBody.fromString('', 503);
        }),
      );
      await expectLater(
        repo.fetchEpg(
          [urls.first, ...urls],
          [channel('CCTV-1')],
          cancelToken: CancelToken(),
          now: now,
        ),
        throwsA(isA<DioException>()),
      );
      expect(requests, urls.take(9));
    });

    test('不能重定向到本机 / 私网；全部失败时抛出错误', () async {
      var requests = 0;
      final dio = dioFor((options) {
        requests++;
        if (options.uri.host == 'redirect.example') {
          return ResponseBody.fromString(
            '',
            302,
            headers: {
              'location': ['https://public.example/e.xml'],
            },
          );
        }
        if (options.uri.host == 'public.example') {
          return ResponseBody.fromString(xmltv, 200);
        }
        return ResponseBody.fromString(
          '',
          302,
          headers: {
            'location': ['http://10.0.0.1/e.xml'],
          },
        );
      });
      final c = channel('CCTV-1', tvgId: 'CCTV-1');
      final epg = await LiveRepository(dio).fetchEpg(
        ['https://redirect.example/e.xml'],
        [c],
        cancelToken: CancelToken(),
        now: now,
      );
      expect(titles(epg, c), hasLength(3));
      requests = 0;
      await expectLater(
        LiveRepository(dio).fetchEpg(
          ['https://evil.example/e.xml'],
          [c],
          cancelToken: CancelToken(),
          now: now,
        ),
        throwsFormatException,
      );
      expect(requests, 1);
    });
  });

  group('存储', () {
    late Directory directory;
    setUp(() async {
      directory = await Directory.systemTemp.createTemp('streambox-live-epg');
      Hive.init(directory.path);
    });
    tearDown(() async {
      await Hive.close();
      await directory.delete(recursive: true);
    });

    test('频道缓存保留节目单地址；旧缓存没有这个字段时没有节目单', () async {
      final storage = LiveStorage();
      await storage.init();
      const url = 'https://playlist.example/a.m3u';
      await storage.cache(
        url,
        LivePlaylist(
          channels: liveChannels(count: 2),
          updatedAt: DateTime.utc(2026, 12, 4),
          epgUrls: const ['https://epg.example/e.xml.gz'],
        ),
      );
      await Hive.close();
      await storage.init();
      expect(storage.cached(url)!.epgUrls, ['https://epg.example/e.xml.gz']);

      final box = Hive.box<String>('live_subscriptions');
      await box.put(
        'cache:$url',
        jsonEncode({
          'updatedAt': DateTime.utc(2026, 1, 1).toIso8601String(),
          'channels': [liveChannels(count: 1).single.toJson()],
        }),
      );
      final legacy = storage.cached(url)!;
      expect(legacy.channels, hasLength(1));
      expect(legacy.epgUrls, isEmpty);
    });

    test('预约按开始时间排序保存，重启后还在', () async {
      final storage = LiveStorage();
      await storage.init();
      expect(storage.reservations, isEmpty);
      final late = LiveReservation(
        channel: 'CCTV-1',
        title: '晚间剧场',
        start: DateTime.utc(2026, 12, 4, 13),
        stop: DateTime.utc(2026, 12, 4, 14),
      );
      final early = LiveReservation(
        channel: '湖南卫视',
        title: '天天向上',
        start: DateTime.utc(2026, 12, 4, 12, 30),
        stop: DateTime.utc(2026, 12, 4, 14),
      );
      await storage.saveReservations([late, early]);
      await Hive.close();
      await storage.init();
      expect(storage.reservations.map((r) => r.title), ['天天向上', '晚间剧场']);
      expect(storage.reservations.first.start, early.start);
    });
  });

  group('Provider', () {
    late FakeLiveStorage storage;
    late FakeLiveRepository repository;
    late DateTime clock;

    ProviderContainer container() {
      final c = ProviderContainer(
        overrides: [
          liveStorageProvider.overrideWithValue(storage),
          liveRepositoryProvider.overrideWithValue(repository),
          liveClockProvider.overrideWithValue(() => clock),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    setUp(() {
      clock = now;
      storage = FakeLiveStorage();
      repository = FakeLiveRepository()
        ..epg = (c) => [
          EpgProgramme(
            title: '${c.name} 的节目',
            start: now.subtract(const Duration(minutes: 30)),
            stop: now.add(const Duration(minutes: 30)),
          ),
        ];
      for (final item in storage.items) {
        storage.cacheData[item.url] = LivePlaylist(
          channels: liveChannels(count: 3),
          updatedAt: DateTime.now(),
          epgUrls: const ['https://epg.example/e.xml'],
        );
      }
    });

    test('跟着当前订阅下载节目单，几小时内用内存缓存，过期后重新下载', () async {
      final other = storage.items.last.url;
      storage.cacheData[other] = LivePlaylist(
        channels: liveChannels(count: 3),
        updatedAt: DateTime.now(),
      );
      final c = container();
      expect(c.read(liveEpgProvider), isNull);
      await pumpEventQueue();
      final epg = c.read(liveEpgProvider)!;
      expect(epg.nowNext(liveChannels().first, now)!.now.title, '测试频道 1 的节目');
      expect(repository.epgRequests, [
        ['https://epg.example/e.xml'],
      ]);
      c.read(liveEpgProvider.notifier).refreshIfStale();
      await pumpEventQueue();
      expect(repository.epgRequests, hasLength(1));
      clock = now.add(const Duration(hours: 5));
      c.read(liveEpgProvider.notifier).refreshIfStale();
      await pumpEventQueue();
      expect(repository.epgRequests, hasLength(2));

      // 换到没有节目单地址的订阅：没有节目单，也不下载
      await c.read(liveProvider.notifier).select(other);
      await pumpEventQueue();
      expect(c.read(liveEpgProvider), isNull);
      expect(repository.epgRequests, hasLength(2));
    });

    test('直播配置里给订阅指定的节目单地址排在 M3U 头里的地址前面', () async {
      storage.items = [
        for (final s in storage.items)
          LiveSubscription(
            id: s.id,
            name: s.name,
            url: s.url,
            fallbackUrls: s.fallbackUrls,
            epgUrls: const [
              'https://guide.example/pp.xml',
              'https://epg.example/e.xml',
            ],
          ),
      ];
      final c = container();
      c.read(liveEpgProvider);
      await pumpEventQueue();
      expect(repository.epgRequests, [
        ['https://guide.example/pp.xml', 'https://epg.example/e.xml'],
      ]);
      expect(c.read(liveEpgProvider), isNotNull);
    });

    test('下载失败不报错、界面没有节目单，过一会儿才重试', () async {
      repository.epgError = const SocketException('offline');
      final c = container();
      c.read(liveEpgProvider);
      await pumpEventQueue();
      expect(c.read(liveEpgProvider), isNull);
      c.read(liveEpgProvider.notifier).refreshIfStale();
      await pumpEventQueue();
      expect(repository.epgRequests, hasLength(1));
      clock = now.add(const Duration(minutes: 31));
      repository.epgError = null;
      c.read(liveEpgProvider.notifier).refreshIfStale();
      await pumpEventQueue();
      expect(repository.epgRequests, hasLength(2));
      expect(c.read(liveEpgProvider), isNotNull);
    });

    test('预约：启动时清掉过期的，切换后持久化', () async {
      storage.reservationItems = [
        LiveReservation(
          channel: '测试频道 1',
          title: '已经开始了',
          start: now.subtract(const Duration(minutes: 1)),
          stop: now.add(const Duration(hours: 1)),
        ),
        LiveReservation(
          channel: '测试频道 2',
          title: '还没开始',
          start: now.add(const Duration(hours: 1)),
          stop: now.add(const Duration(hours: 2)),
        ),
      ];
      final c = container();
      // 直播启动时预约也一起启动
      c.read(liveProvider);
      expect(c.read(liveReservationsProvider).map((r) => r.title), ['还没开始']);
      expect(storage.reservationItems.map((r) => r.title), ['还没开始']);
      final notifier = c.read(liveReservationsProvider.notifier);
      final programme = EpgProgramme(
        title: '晚间剧场',
        start: now.add(const Duration(minutes: 30)),
        stop: now.add(const Duration(minutes: 90)),
      );
      expect(notifier.toggle('测试频道 3', programme), isTrue);
      expect(notifier.has('测试频道 3', programme.start), isTrue);
      expect(storage.reservationItems.map((r) => r.title), ['晚间剧场', '还没开始']);
      expect(notifier.toggle('测试频道 3', programme), isFalse);
      expect(notifier.has('测试频道 3', programme.start), isFalse);
      expect(storage.reservationItems.map((r) => r.title), ['还没开始']);
    });
  });
}

class _Adapter implements HttpClientAdapter {
  _Adapter(this.respond);
  final ResponseBody Function(RequestOptions) respond;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async => respond(options);
  @override
  void close({bool force = false}) {}
}
