import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/local/search_history_storage.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/search/providers/search_provider.dart';

void main() {
  test('站点重排保留在途结果，换源取消旧查询并重搜当前关键词，清空后不再重搜', () async {
    const a = Site(key: 'a', name: '甲', type: 3, api: 'https://a.example/api');
    const b = Site(key: 'b', name: '乙', type: 3, api: 'https://b.example/api');
    const c = Site(key: 'c', name: '丙', type: 3, api: 'https://c.example/api');
    final sites = StateProvider<List<Site>>((_) => [a, b]);
    final api = _ControlledSearchApi();
    final history = _MemorySearchHistory();
    final container = ProviderContainer(
      overrides: [
        cmsApiProvider.overrideWithValue(api),
        sitesProvider.overrideWith((ref) => ref.watch(sites)),
        searchSitesProvider.overrideWith((ref) => ref.watch(sitesProvider)),
        searchHistoryStorageProvider.overrideWithValue(history),
      ],
    );
    addTearDown(container.dispose);
    container.listen(searchProvider, (_, _) {});
    await container.read(searchProvider.future);
    final notifier = container.read(searchProvider.notifier);
    final old = notifier.search('  电影  ');
    api.complete('a', title: '旧结果');
    await container.pump();
    final update = container.read(sites.notifier);
    update.state = [b, a, c.copyWith(isEnabled: false)];
    await container.pump();
    expect(api.calls, [('a', '电影'), ('b', '电影')]);
    expect(api.tokens['b']!.isCancelled, isFalse);
    expect(container.read(searchProvider).requireValue.single.title, '旧结果');
    expect(container.read(searchProgressProvider), (completed: 1, total: 2));

    history._items.clear();
    update.state = [c];
    await container.pump();
    expect(api.tokens['b']!.isCancelled, isTrue);
    expect(api.calls.last, ('c', '电影'));
    expect(container.read(searchProvider).isLoading, isTrue);
    expect(container.read(searchProgressProvider), (completed: 0, total: 1));
    expect(container.read(searchSiteStatusProvider).single.key, 'c');
    api.complete('c', title: '新结果');
    api.complete('b', title: '迟到的旧结果');
    await old;
    await container.pump();
    expect(container.read(searchProvider).requireValue.single.title, '新结果');
    expect(history.getAll(), isEmpty);
    notifier.clear();
    update.state = [a];
    await container.pump();
    expect(api.calls, [('a', '电影'), ('b', '电影'), ('c', '电影')]);
    expect(container.read(searchProvider).requireValue, isEmpty);
  });

  test('跨源同一影片合并，迟到的推荐不改变卡片身份', () async {
    final api = _ControlledSearchApi();
    final container = _container(api, const [
      Site(key: 'slow', name: '慢源', type: 3, api: 'https://slow.example/api'),
      Site(key: 'fast', name: '快源', type: 3, api: 'https://fast.example/api'),
    ]);
    addTearDown(container.dispose);
    await container.read(searchProvider.future);
    final running = container.read(searchProvider.notifier).search('电影');
    api.complete('fast', year: '2026');
    await Future<void>.delayed(Duration.zero);
    final identity = container
        .read(searchProvider)
        .requireValue
        .single
        .aggregateKey;
    api.complete('slow', year: '2026');
    await running;
    final group = container.read(searchProvider).requireValue.single;
    expect(group.sources.map((v) => v.siteKey), ['slow', 'fast']);
    expect(group.siteKey, 'slow');
    expect(group.aggregateKey, identity);
    expect(container.read(searchProgressProvider), (completed: 2, total: 2));
  });
  test('快源先展示，慢源随后追加，保留来源身份和进度', () async {
    final api = _ControlledSearchApi();
    final container = _container(api, const [
      Site(key: 'fast', name: '快源', type: 3, api: 'https://fast.example/api'),
      Site(key: 'slow', name: '慢源', type: 3, api: 'https://slow.example/api'),
    ]);
    addTearDown(container.dispose);
    await container.read(searchProvider.future);
    final running = container.read(searchProvider.notifier).search('电影');
    api.complete('fast');
    await Future<void>.delayed(Duration.zero);
    expect(container.read(searchProvider).requireValue.single.siteKey, 'fast');
    expect(container.read(searchProgressProvider), (completed: 1, total: 2));
    api.complete('slow');
    await running;
    expect(container.read(searchProvider).requireValue.map((v) => v.siteKey), [
      'fast',
      'slow',
    ]);
    expect(container.read(searchProgressProvider), (completed: 2, total: 2));
  });

  test('离开搜索后迟到的响应不会写入已销毁状态', () async {
    final api = _ControlledSearchApi();
    final container = _container(api, const [
      Site(key: 'slow', name: '慢源', type: 3, api: 'https://slow.example/api'),
    ]);
    await container.read(searchProvider.future);
    final running = container.read(searchProvider.notifier).search('电影');
    container.dispose();
    api.complete('slow');
    await running;
  });

  test('搜索页不再监听时取消进行中的请求', () async {
    final api = _ControlledSearchApi();
    final container = _container(api, const [
      Site(key: 'a', name: 'A', type: 3, api: 'https://a.example/api'),
      Site(key: 'b', name: 'B', type: 3, api: 'https://b.example/api'),
    ], keepAlive: false);
    addTearDown(container.dispose);
    final screen = container.listen(searchProvider, (_, _) {});
    await container.read(searchProvider.future);
    final running = container.read(searchProvider.notifier).search('电影');
    await Future<void>.delayed(Duration.zero);
    expect(api.tokens.values.every((t) => t?.isCancelled == false), isTrue);
    screen.close();
    await Future<void>.delayed(Duration.zero);
    expect(api.tokens.values.every((t) => t?.isCancelled == true), isTrue);
    api.complete('a');
    api.complete('b');
    await running;
  });

  test('首批结果立即展示，随后完成的片源合并刷新', () async {
    final api = _ControlledSearchApi();
    final container = _container(api, const [
      Site(key: 'a', name: 'A', type: 3, api: 'https://a.example/api'),
      Site(key: 'b', name: 'B', type: 3, api: 'https://b.example/api'),
      Site(key: 'c', name: 'C', type: 3, api: 'https://c.example/api'),
    ]);
    addTearDown(container.dispose);
    await container.read(searchProvider.future);
    final running = container.read(searchProvider.notifier).search('电影');
    await Future<void>.delayed(Duration.zero);
    api.complete('a', title: '甲');
    await Future<void>.delayed(Duration.zero);
    expect(container.read(searchProvider).requireValue, hasLength(1));
    api.complete('b', title: '乙');
    await Future<void>.delayed(Duration.zero);
    expect(container.read(searchProvider).requireValue, hasLength(1));
    expect(container.read(searchProgressProvider), (completed: 2, total: 3));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(container.read(searchProvider).requireValue, hasLength(2));
    api.complete('c', title: '丙');
    await running;
    expect(container.read(searchProvider).requireValue.map((v) => v.title), [
      '甲',
      '乙',
      '丙',
    ]);
  });

  test('a superseded search cannot overwrite the latest results', () async {
    final api = _FakeSearchApi();
    final container = _container(api, const [
      Site(
        key: 'searchable',
        name: 'Searchable',
        type: 3,
        api: 'https://search.example/api',
      ),
    ]);
    addTearDown(container.dispose);
    await container.read(searchProvider.future);

    final notifier = container.read(searchProvider.notifier);
    final slow = notifier.search('slow');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final fast = notifier.search('fast');
    await Future.wait([slow, fast]);

    final state = container.read(searchProvider).requireValue;
    expect(state.single.title, 'fast');
  });

  test('search skips sites marked as non-searchable', () async {
    final api = _FakeSearchApi();
    final container = _container(api, const [
      Site(
        key: 'enabled',
        name: 'Enabled',
        type: 3,
        api: 'https://enabled.example/api',
      ),
      Site(
        key: 'disabled',
        name: 'Disabled',
        type: 3,
        api: 'https://disabled.example/api',
        searchable: false,
      ),
    ]);
    addTearDown(container.dispose);
    await container.read(searchProvider.future);

    await container.read(searchProvider.notifier).search('query');

    expect(api.calledSites, ['enabled']);
  });
}

ProviderContainer _container(
  _FakeSearchApi api,
  List<Site> sites, {
  bool keepAlive = true,
}) {
  final container = ProviderContainer(
    overrides: [
      cmsApiProvider.overrideWithValue(api),
      sitesProvider.overrideWith((ref) => sites),
      searchSitesProvider.overrideWith((ref) => ref.watch(sitesProvider)),
      searchHistoryStorageProvider.overrideWithValue(_MemorySearchHistory()),
    ],
  );
  // Stands in for the mounted search screen of the autoDispose provider.
  if (keepAlive) container.listen(searchProvider, (_, _) {});
  return container;
}

class _FakeSearchApi extends CmsApi {
  _FakeSearchApi() : super(Dio());

  final calledSites = <String>[];

  @override
  Future<VideoListResult> search({
    required Site site,
    required String keyword,
    CancelToken? cancelToken,
  }) async {
    calledSites.add(site.key);
    await Future<void>.delayed(
      keyword == 'slow'
          ? const Duration(milliseconds: 80)
          : const Duration(milliseconds: 10),
    );
    return VideoListResult(
      items: [
        VideoItem(id: keyword, title: keyword, cover: '', siteKey: site.key),
      ],
      total: 1,
      pageCount: 1,
    );
  }
}

class _MemorySearchHistory extends SearchHistoryStorage {
  final _items = <String>[];

  @override
  List<String> getAll() => List.unmodifiable(_items);

  @override
  Future<void> add(String keyword) async {
    _items
      ..remove(keyword)
      ..insert(0, keyword);
  }
}

class _ControlledSearchApi extends _FakeSearchApi {
  final pending = <String, Completer<VideoListResult>>{};
  final tokens = <String, CancelToken?>{};
  final calls = <(String, String)>[];
  @override
  Future<VideoListResult> search({
    required Site site,
    required String keyword,
    CancelToken? cancelToken,
  }) {
    calls.add((site.key, keyword));
    tokens[site.key] = cancelToken;
    return (pending[site.key] = Completer<VideoListResult>()).future;
  }

  void complete(String key, {String? year, String title = '同名电影'}) =>
      pending[key]!.complete(
        VideoListResult(
          items: [
            VideoItem(
              id: '1',
              title: title,
              cover: '',
              siteKey: key,
              year: year,
            ),
          ],
          total: 1,
          pageCount: 1,
        ),
      );
}
