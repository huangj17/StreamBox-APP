import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/features/detail/providers/cross_site_provider.dart';

const a = Site(key: 'a', name: 'A', type: 1, api: 'https://a.example/api');
const b = Site(key: 'b', name: 'B', type: 1, api: 'https://b.example/api');
const title = '同名作品';

CmsVideoDetail film(String id, [Map<String, String> fields = const {}]) =>
    CmsVideoDetail.fromJson({
      'vod_id': id,
      'vod_name': title,
      'vod_play_from': 'hls',
      'vod_play_url': r'第1集$https://media.example/first.m3u8',
      ...fields,
    });

class _Cms extends CmsApi {
  _Cms(this.details) : super(Dio());
  final Map<String, CmsVideoDetail> details;
  final fetched = <String>[];

  @override
  Future<VideoListResult> search({
    required Site site,
    required String keyword,
    CancelToken? cancelToken,
  }) async => VideoListResult(
    items: [
      for (final id in details.keys)
        VideoItem(id: id, title: title, cover: '', siteKey: site.key),
    ],
    total: details.length,
    pageCount: 1,
  );

  @override
  Future<CmsVideoDetail?> fetchVideoDetail({
    required Site site,
    required String videoId,
    CancelToken? cancelToken,
  }) async {
    fetched.add(videoId);
    return details[videoId];
  }
}

CrossSiteNotifier _lookup(CrossSiteQuery query, _Cms api) {
  final notifier = CrossSiteNotifier(
    api: api,
    sites: {'a': a, 'b': b},
    scoreSource: (_) => 0,
    searchSites: [b],
    query: query,
  );
  addTearDown(notifier.dispose);
  return notifier;
}

void main() {
  test('列表仅在站点、ID 和原作相符时补充详情；同 ID 的旧别名不污染原作', () async {
    final actual = film('original', {'vod_douban_id': '100'});
    for (final (siteKey, id, listedTitle) in [
      ('a', 'original', '列表里的旧别名'),
      ('b', 'original', title),
      ('a', 'other', title),
    ]) {
      final query = CrossSiteQuery.fromDetail(
        a,
        actual,
        listing: VideoItem(
          id: id,
          title: listedTitle,
          siteKey: siteKey,
          cover: '',
          year: '1998',
        ),
      );
      expect(query.title, title);
      expect(query.originWork.year, isNull);
      final notifier = _lookup(
        query,
        _Cms({
          'backup': film('backup', {
            'vod_year': '2024',
            'vod_douban_id': '100',
          }),
        }),
      );
      expect(
        (await notifier.findEpisode(
          '第1集',
          exclude: {query.identity},
        ))?.source.identity,
        'b:backup',
      );
    }
    final compatible = CrossSiteQuery.fromDetail(
      a,
      actual,
      listing: const VideoItem(
        id: 'original',
        title: '$title（4K）',
        siteKey: 'a',
        cover: '',
        year: '1998',
      ),
    );
    expect(compatible.title, title);
    expect(compatible.originWork.year, '1998');
  });

  test('同一 ID 的旧查询不能覆盖后来取得的详情；详情页与播放器仍可共用完整查询', () {
    final original = film('original', {'vod_year': '1998'});
    const sparse = CrossSiteQuery(
      siteKey: 'a',
      videoId: 'original',
      title: title,
    );
    final full = CrossSiteQuery.fromDetail(a, original);
    expect(sparse, isNot(full));
    expect(CrossSiteQuery.fromDetail(a, original), full);
  });

  for (final (label, original, remake) in [
    ('年份', {'vod_year': '1998'}, {'vod_year': '2024'}),
    ('豆瓣 ID', {'vod_douban_id': '100'}, {'vod_douban_id': '200'}),
    ('类型', {'type_name': '国产剧'}, {'vod_class': '电影'}),
  ]) {
    test('列表与查询缺少$label：详情冲突的同名同集不能手动或故障换源', () async {
      final query = CrossSiteQuery(
        siteKey: a.key,
        videoId: 'original',
        title: title,
        site: a,
        detail: film('original', original),
      );
      final notifier = _lookup(query, _Cms({'remake': film('remake', remake)}));
      expect(
        await notifier.findEpisode('第1集', exclude: {query.identity}),
        isNull,
      );
      final candidate = notifier.state.candidates.last;
      expect(candidate.id, 'remake');
      expect(await notifier.resolve(candidate), isNull);
      expect(notifier.state.failures['b:remake'], contains('原作不匹配'));
      expect(notifier.state.resolvedOf('b:remake'), isNull);
    });
  }

  test('故障换源可跳过重拍版并尝试同站下一 ID；缺失元数据不是冲突', () async {
    final query = CrossSiteQuery.fromDetail(
      a,
      film('original', {'vod_year': '1998'}),
    );
    final api = _Cms({
      'remake': film('remake', {'vod_year': '2024'}),
      'backup': film('backup'),
    });
    final notifier = _lookup(query, api);
    final pick = await notifier.findEpisode('第1集', exclude: {query.identity});
    expect(api.fetched, ['remake', 'backup']);
    expect(pick?.source.identity, 'b:backup');
    expect(
      await notifier.resolve(notifier.state.candidates.last),
      same(pick!.source),
    );
  });

  test('复用聚合候选：当前 ID 的查询与详情缺失时仍使用已有列表字段', () async {
    const original = VideoItem(
      id: 'original',
      title: title,
      siteKey: 'a',
      cover: '',
      year: '1998',
    );
    const alternate = VideoItem(
      id: 'remake',
      title: title,
      siteKey: 'b',
      cover: '',
    );
    final query = CrossSiteQuery(
      siteKey: 'a',
      videoId: 'original',
      title: title,
      site: a,
      detail: film('original'),
      known: const [original, alternate],
    );
    final notifier = _lookup(
      query,
      _Cms({
        'remake': film('remake', {'vod_year': '2024'}),
      }),
    );
    expect(await notifier.resolve(alternate), isNull);
    expect(
      await notifier.findEpisode('第1集', exclude: {query.identity}),
      isNull,
    );
  });
}
