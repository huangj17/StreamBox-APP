import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/models/category.dart';
import 'package:streambox/data/models/cms_video_detail.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/source_config.dart';
import 'package:streambox/data/repositories/home_repository.dart';
import 'package:streambox/data/sources/cms_api.dart';

void main() {
  group('Android JAR identity', () {
    test('csp entries never masquerade as CMS APIs', () {
      final site = Site.fromJson(
        {'key': 'jar', 'name': 'JAR', 'type': 3, 'api': 'csp_Test'},
        configUrl: 'https://config.example/box.json',
        defaultJar: './test.jar',
      );
      expect(site.isJar, isTrue);
      expect(SourceConfig(sites: [site]).cmsSites, isEmpty);
    });
    test('cached remote Bridge metadata is retired', () {
      final site = Site.fromCache({
        'key': 'old',
        'name': 'Old',
        'type': 3,
        'api': 'https://old.example/api/test',
        'gatewayUrl': 'https://old.example',
      });
      expect(site.isVisible, isFalse);
      expect(site.isSupported, isFalse);
    });
  });

  test('native initialization errors reach the TV retry state', () async {
    final site = Site.fromJson(
      {'key': 'jar', 'name': 'JAR', 'api': 'csp_Test', 'type': 3},
      configUrl: 'https://config.example/box.json',
      defaultJar: './p.jar',
    );
    await expectLater(
      HomeRepository(_FailingApi()).getCategories([site]),
      throwsFormatException,
    );
  });

  group('首页分类加载失败', () {
    final cms = Site.fromUrl('https://cms.example/api.php');
    final category = Category(
      id: '1',
      name: '电影',
      type: CategoryType.dynamic,
      siteKey: cms.key,
    );

    test('第一次失败自动再试一次，成功就照常显示分类', () async {
      final api = _FlakyApi(failures: 1, categories: [category]);
      final categories = await HomeRepository(api).getCategories([cms]);
      expect(api.calls, 2);
      expect(
        categories.where((c) => c.type == CategoryType.dynamic).single.id,
        '1',
      );
    });

    test('两次都失败时报错，不当成「没有可浏览的分类」', () async {
      final api = _FlakyApi(failures: 2, categories: [category]);
      await expectLater(
        HomeRepository(api).getCategories([cms]),
        throwsFormatException,
      );
      expect(api.calls, 2);
    });

    test('片源正常返回空分类时不报错、不重试', () async {
      final api = _FlakyApi(failures: 0, categories: const []);
      final categories = await HomeRepository(api).getCategories([cms]);
      expect(api.calls, 1);
      expect(categories.single.type, CategoryType.fixed);
    });

    test('多个站点里有一个成功就不报错', () async {
      const other = Site(
        key: 'other',
        name: 'Other',
        type: 1,
        api: 'https://other.example/api',
      );
      final api = _FakeCmsApi({
        cms.key: [category],
      });
      final categories = await HomeRepository(
        _OneFailingApi(api, failKey: other.key),
      ).getCategories([other, cms]);
      expect(
        categories.where((c) => c.type == CategoryType.dynamic).single.id,
        '1',
      );
    });
  });

  test('parse flag and source flag stay aligned after quality sorting', () {
    final detail = CmsVideoDetail.fromJson({
      'vod_id': 1,
      'vod_name': 'Test',
      'vod_play_from': '360P\$\$\$1080P',
      'vod_play_url': '低清\$raw-low\$\$\$高清\$raw-high',
      'parse': '0\$\$\$1',
    });

    final high = detail.episodeGroups.first.single;
    final low = detail.episodeGroups.last.single;
    expect(high.sourceFlag, '1080P');
    expect(high.requiresResolve, isTrue);
    expect(low.sourceFlag, '360P');
    expect(low.requiresResolve, isFalse);
  });

  test('same-name categories from different sites are both retained', () async {
    const first = Site(
      key: 'one',
      name: 'One',
      type: 3,
      api: 'https://one.example/api',
    );
    const second = Site(
      key: 'two',
      name: 'Two',
      type: 3,
      api: 'https://two.example/api',
    );
    final api = _FakeCmsApi({
      'one': const [
        Category(
          id: 'parent',
          name: '电影',
          siteKey: 'one',
          type: CategoryType.dynamic,
        ),
        Category(
          id: 'action',
          name: '动作片',
          siteKey: 'one',
          type: CategoryType.dynamic,
          typePid: 1,
        ),
      ],
      'two': const [
        Category(
          id: 'movie',
          name: '动作片',
          siteKey: 'two',
          type: CategoryType.dynamic,
        ),
      ],
    });

    final categories = await HomeRepository(api).getCategories([first, second]);
    final dynamicCategories = categories
        .where((category) => category.type == CategoryType.dynamic)
        .toList();

    expect(dynamicCategories, hasLength(2));
    expect(dynamicCategories.map((category) => category.siteKey).toSet(), {
      'one',
      'two',
    });
  });
}

class _FakeCmsApi extends CmsApi {
  final Map<String, List<Category>> categories;

  _FakeCmsApi(this.categories) : super(Dio());

  @override
  Future<List<Category>> fetchCategories(
    Site site, {
    CancelToken? cancelToken,
  }) async => categories[site.key] ?? const [];
}

class _FailingApi extends CmsApi {
  _FailingApi() : super(Dio());
  @override
  Future<List<Category>> fetchCategories(
    Site site, {
    CancelToken? cancelToken,
  }) async {
    throw const FormatException('插件缺少所需宿主组件');
  }
}

/// 前 [failures] 次请求失败，之后返回 [categories]
class _FlakyApi extends CmsApi {
  _FlakyApi({required this.failures, required this.categories})
    : super(Dio());

  final int failures;
  final List<Category> categories;
  int calls = 0;

  @override
  Future<List<Category>> fetchCategories(
    Site site, {
    CancelToken? cancelToken,
  }) async {
    calls++;
    if (calls <= failures) throw const FormatException('片源暂时没有响应');
    return categories;
  }
}

/// [failKey] 站点一直失败，其他站点交给 [inner]
class _OneFailingApi extends CmsApi {
  _OneFailingApi(this.inner, {required this.failKey}) : super(Dio());

  final CmsApi inner;
  final String failKey;

  @override
  Future<List<Category>> fetchCategories(
    Site site, {
    CancelToken? cancelToken,
  }) async {
    if (site.key == failKey) throw const FormatException('片源暂时没有响应');
    return inner.fetchCategories(site, cancelToken: cancelToken);
  }
}
