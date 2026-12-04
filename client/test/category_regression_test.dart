import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/models/category.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/video_list_result.dart';
import 'package:streambox/data/sources/cms_api.dart';
import 'package:streambox/features/home/category_detail_screen.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';

void main() {
  testWidgets('category load failures show an explicit retry action', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [cmsApiProvider.overrideWithValue(_FailingCmsApi())],
        child: const MaterialApp(
          home: CategoryDetailScreen(
            category: Category(
              id: 'movies',
              name: '电影',
              siteKey: 'site',
              type: CategoryType.dynamic,
            ),
            site: Site(
              key: 'site',
              name: 'Site',
              type: 3,
              api: 'https://cms.example/api',
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    // 失败页写明站点和原因（原型「{站点} 连接超时…」）
    expect(find.text('Site  无法加载片源，请稍后重试或查看错误详情'), findsOneWidget);
    expect(find.text('重试'), findsOneWidget);
    expect(find.text('暂无内容'), findsNothing);
  });
}

class _FailingCmsApi extends CmsApi {
  _FailingCmsApi() : super(Dio());

  @override
  Future<VideoListResult> fetchVideoList({
    required Site site,
    required String categoryId,
    int page = 1,
    String? year,
  }) => Future.error(StateError('offline'));
}
