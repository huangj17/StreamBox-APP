import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/source_config.dart';
import 'package:streambox/data/sources/android_spider_client.dart';
import 'package:streambox/data/sources/builtin_spider.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/data/sources/jianpian_spider.dart';

const _configUrl = 'https://config.example/box.json';

SourceConfig _config() => SourceConfig.fromJson({
  'sites': [
    {
      'key': 'jianpian',
      'name': '荐片',
      'type': 3,
      'api': 'csp_Jianpian',
      'searchable': 1,
    },
    {'key': 'other', 'name': 'Other', 'type': 3, 'api': 'csp_Other'},
  ],
}, configUrl: _configUrl);

/// Fails the test if a built-in site ever reaches the Android plugin host.
class _NoAndroidSpider extends AndroidSpiderClient {
  @override
  Future<Map<String, dynamic>> invoke(
    Site site,
    String method, {
    Map<String, dynamic> params = const {},
    CancelToken? cancelToken,
  }) => fail('内置插件不应调用 Android 宿主：${site.api}.$method');
}

class _JianpianServer implements HttpClientAdapter {
  List<String> mirrors = ['dead.example', 'live.example'];
  Set<String> reachable = {'live.example'};
  final requests = <RequestOptions>[];

  Uri get lastData => requests
      .lastWhere(
        (r) =>
            r.uri.host != 'dns.alidns.com' &&
            !r.uri.path.endsWith('appAuthConfig'),
      )
      .uri;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final uri = options.uri;
    if (uri.host == 'dns.alidns.com') {
      return _json({
        'Status': 0,
        'Answer': [
          {'type': 16, 'data': '"${mirrors.join(',')}"'},
        ],
      });
    }
    final mirror = uri.host.replaceFirst('wangerniu.', '');
    if (!reachable.contains(mirror)) {
      throw DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: 'unreachable',
      );
    }
    return switch (uri.path) {
      '/api/appAuthConfig' => _json({
        'code': 1,
        'data': {'imgDomain': 'img.$mirror'},
      }),
      '/api/crumb/list' => _json({
        'code': 1,
        'data': [
          {
            'id': 11,
            'title': '影片一',
            'thumbnail': '/upload/a.jpg',
            'mask': '更新至5集',
          },
          {
            'id': 12,
            'title': '影片二',
            'path': '/upload/b.jpg',
            'tvimg': '/upload/b-tv.jpg',
            'playlist': {'title': 'HD'},
          },
        ],
      }),
      '/api/dyTag/list' => _json({
        'code': 1,
        'data': [
          {
            'dataList': [
              {'id': 21, 'title': '纪录一'},
            ],
          },
          {
            'dataList': [
              {'id': 22, 'title': '纪录二'},
            ],
          },
        ],
      }),
      '/api/v2/search/videoV2' => _json({
        'code': 1,
        'data': [
          {
            'id': 24506,
            'title': '流浪地球',
            'thumbnail': '/upload/w.jpg',
            'mask': 'BD',
            'years': [
              {'year': '2019'},
            ],
          },
          {'id': 30001, 'title': '流浪地球花絮', 'years': []},
        ],
      }),
      '/api/video/detailv2' => _json({
        'code': 1,
        'data': {
          'id': 24506,
          'title': '流浪地球',
          'thumbnail': '/upload/w.jpg',
          'year': '2019',
          'area': '中国大陆',
          'description': '　　太阳即将毁灭。',
          'types': [
            {'name': '科幻'},
            {'name': '灾难'},
          ],
          'actors': [
            {'name': '吴京'},
          ],
          'directors': [
            {'name': '郭帆'},
          ],
          'source_list_source': [
            {
              'name': 'P2P',
              'source_list': [
                {'source_name': 'BD', 'url': 'ftp://a.example:20320/x.mp4'},
              ],
            },
            {
              'name': 'VIP#线路',
              'source_list': [
                {
                  'source_name': '第1集',
                  'url': 'https://media.example/1/index.m3u8',
                },
                {'source_name': '坏链接', 'url': 'ftp://a.example/2.mp4'},
                {
                  'source_name': r'特别$版',
                  'url': 'https://media.example/2/index.m3u8#t=1',
                },
              ],
            },
          ],
        },
      }),
      _ => ResponseBody.fromString('not found', 404),
    };
  }

  ResponseBody _json(Object body) => ResponseBody.fromString(
    jsonEncode(body),
    200,
    headers: {
      Headers.contentTypeHeader: ['application/json'],
    },
  );

  @override
  void close({bool force = false}) {}
}

void main() {
  late _JianpianServer server;
  late CmsApi api;
  late Site site;

  setUp(() {
    server = _JianpianServer();
    final dio = Dio()..httpClientAdapter = server;
    api = CmsApi(dio, spider: _NoAndroidSpider());
    site = _config().sites.first;
  });

  tearDown(() => debugDefaultTargetPlatformOverride = null);

  test('每个声明为内置的入口都有 Dart 实现', () {
    expect(BuiltinSpiderClient(Dio()).apis, Site.builtinSpiderApis);
  });

  test('内置荐片在非 Android 平台可见，其他 JAR 仍只在 Android 显示', () {
    for (final platform in [TargetPlatform.macOS, TargetPlatform.windows]) {
      debugDefaultTargetPlatformOverride = platform;
      final sites = _config().sites;
      expect(sites.first.isBuiltinSpider, isTrue);
      expect(sites.first.isSupported, isTrue, reason: '不需要 spider JAR');
      expect(sites.last.isVisible, isFalse);
    }
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(_config().sites.first.isSupported, isTrue);
  });

  test('官方荐片配置在桌面端解析为可用的内置片源', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final config = SourceConfig.fromJson(
      jsonDecode(File('../deploy/streambox/jianpian.json').readAsStringSync()),
      configUrl: _configUrl,
    );
    final site = config.sites.single;
    expect(site.api, JianpianSpider.api);
    expect(site.isBuiltinSpider, isTrue);
    expect(site.isSupported, isTrue);
    expect(site.searchable, isTrue);
  });

  test('从 DNS TXT 记录解析镜像域名', () {
    final domains = JianpianSpider.parseTxtDomains(
      jsonEncode({
        'Answer': [
          {'type': 16, 'data': '"A.example, b.example,bad host,a.example"'},
          {'type': 1, 'data': '1.2.3.4'},
        ],
      }),
    );
    expect(domains, ['a.example', 'b.example']);
  });

  test('首页分类不访问网络', () async {
    final categories = await api.fetchCategories(site);
    expect(categories.map((c) => c.name), [
      '电影',
      '电视剧',
      '动漫',
      '综艺',
      '纪录片',
      'Netflix',
    ]);
    expect(server.requests, isEmpty);
  });

  test('分类列表跳过不可达镜像，带上年份、页码和请求头', () async {
    final result = await api.fetchVideoList(
      site: site,
      categoryId: '1',
      page: 2,
      year: '2023',
    );
    final uri = server.lastData;
    expect(uri.host, 'wangerniu.live.example');
    expect(uri.path, '/api/crumb/list');
    expect(uri.queryParameters, containsPair('fcate_pid', '1'));
    expect(uri.queryParameters, containsPair('year', '2023'));
    expect(uri.queryParameters, containsPair('page', '2'));
    expect(uri.queryParameters, containsPair('sort', 'updata'));
    final headers = server.requests.last.headers;
    expect(headers['Referer'], 'https://wangerniu.live.example');
    expect(headers['User-Agent'], JianpianSpider.userAgent);

    expect(result.items.map((v) => v.id), ['11', '12']);
    expect(result.items.map((v) => v.cover), [
      'http://img.live.example/upload/a.jpg',
      'http://img.live.example/upload/b.jpg',
    ], reason: '分类列表的封面字段是 path');
    expect(result.items.map((v) => v.remarks), ['更新至5集', 'HD']);
    expect(result.pageCount, 3, reason: '接口无总页数，非空页继续翻页');
  });

  test('标签分类展开 dataList 且只有一页', () async {
    final result = await api.fetchVideoList(site: site, categoryId: '50');
    expect(server.lastData.path, '/api/dyTag/list');
    expect(result.items.map((v) => v.title), ['纪录一', '纪录二']);
    expect(result.pageCount, 1);
  });

  test('搜索映射为 CMS 列表', () async {
    final result = await api.search(site: site, keyword: '流浪地球');
    expect(server.lastData.queryParameters, containsPair('key', '流浪地球'));
    expect(result.items.map((v) => v.title), ['流浪地球', '流浪地球花絮']);
    expect(result.items.first.remarks, 'BD');
    expect(result.items.map((v) => v.year), [
      '2019',
      null,
    ], reason: '有年份才能与其他片源的同名结果合并');
  });

  test('详情只保留可直接播放的线路，播放时附带荐片请求头', () async {
    final detail = await api.fetchVideoDetail(site: site, videoId: '24506');
    expect(detail, isNotNull);
    expect(detail!.vodYear, '2019');
    expect(detail.vodArea, '中国大陆');
    expect(detail.vodClass, '科幻,灾难');
    expect(detail.vodActor, '吴京');
    expect(detail.vodDirector, '郭帆');
    expect(detail.vodContent, '太阳即将毁灭。');
    expect(detail.vodPlayFrom, 'VIP 线路', reason: 'FTP 线路需要 P2P 引擎');
    final episodes = detail.episodeGroups.single;
    expect(episodes.map((e) => e.name), ['第1集', '特别 版']);
    expect(episodes.map((e) => e.url), [
      'https://media.example/1/index.m3u8',
      'https://media.example/2/index.m3u8',
    ]);
    expect(episodes.every((e) => e.requiresResolve), isTrue);

    final play = await api.resolvePlayUrl(
      site: site,
      flag: detail.vodPlayFrom,
      rawUrl: episodes.first.url,
    );
    expect(play.url, 'https://media.example/1/index.m3u8');
    expect(play.headers, {
      'User-Agent': JianpianSpider.userAgent,
      'Referer': 'https://wangerniu.live.example',
    });
  });

  test('当前镜像失效后重新发现一次再重试', () async {
    await api.search(site: site, keyword: '一');
    expect(server.lastData.host, 'wangerniu.live.example');

    server
      ..mirrors = ['live.example', 'next.example']
      ..reachable = {'next.example'};
    final result = await api.search(site: site, keyword: '二');
    expect(server.lastData.host, 'wangerniu.next.example');
    expect(result.items, isNotEmpty);
  });

  test('所有镜像都不可达时给出可读错误', () async {
    server.reachable = {};
    await expectLater(
      api.search(site: site, keyword: '一'),
      throwsA(
        isA<FormatException>().having(
          (e) => e.message,
          'message',
          contains('荐片服务暂时无法连接'),
        ),
      ),
    );
  });

  test('拒绝非数字的分类与影片 ID', () async {
    await expectLater(
      api.fetchVideoList(site: site, categoryId: '../x'),
      throwsFormatException,
    );
    await expectLater(
      api.fetchVideoDetail(site: site, videoId: '1&x=2'),
      throwsFormatException,
    );
    expect(server.requests, isEmpty);
  });
}
