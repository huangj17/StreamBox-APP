import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/data/magnet/magnet_index_api.dart';
import 'package:streambox/data/magnet/magnet_source_adapter.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/private_media/private_section.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'home_tv_test.dart' as home;
import 'support/sb_harness.dart';

final _magnet = PrivateConnection(
  id: 'idx',
  name: '书房索引',
  kind: PrivateKind.magnet,
  base: Uri.parse('http://192.168.1.10:4000'),
);

class _Store extends PrivateStore {
  @override
  String? get activeId => _magnet.id;
  @override
  List<PrivateConnection> get connections => [_magnet];
  @override
  List<PrivateItem> history(String id) => const [];
}

/// 假的索引站
class _Index implements HttpClientAdapter {
  final requests = <Uri>[];

  static Map<String, Object?> card(String id, String title, String type) => {
    'id': id,
    'mediaType': type,
    'title': title,
    'posterPath': null,
    'releaseDate': '2024-01-01',
    'rating': 8.0,
    'status': type == 'MOVIE' ? '已上映' : '连载中',
    'updatedAt': '2026-12-10T00:00:00.000Z',
  };

  Object? _route(Uri uri) {
    final q = uri.queryParameters;
    switch (uri.path) {
      case '/api/v1/home':
        final ranks = {
          for (final t in ['MOVIE', 'TV', 'ANIME'])
            t: {
              'popular': [card('p$t', '热门$t', t)],
              'rating': [card('r$t', '高分$t', t)],
            },
        };
        return {
          'rankings': ranks,
          'calendar': [
            for (var i = 0; i < 7; i++) [card('d$i', '今天的剧', 'TV')],
          ],
        };
      case '/api/v1/media/list':
        final type = q['type']!;
        // 综艺还没有资源：首页这一行不显示
        final items = type == 'VARIETY'
            ? const []
            : [card('${q['sort']}-$type', '${q['sort']}的$type', type)];
        return {'items': items, 'page': 1, 'limit': 24, 'total': items.length};
    }
    return null;
  }

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options.uri);
    final body = _route(options.uri);
    return ResponseBody.fromString(
      jsonEncode(body ?? {'error': 'no'}),
      body == null ? 404 : 200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Future<_Index> _pump(WidgetTester t, {String location = '/'}) async {
  useTvScreen(t);
  final index = _Index();
  Widget section(GoRouterState s) {
    final extra = s.extra;
    return PrivateSection(
      connection: _magnet,
      path: s.uri.path,
      initialView: extra is Map ? extra['privateView'] as String? : null,
      initialSort: extra is Map
          ? PrivateSort.values.asNameMap()[extra['privateSort']]
          : null,
    );
  }

  final router = GoRouter(
    initialLocation: location,
    routes: [
      ShellRoute(
        pageBuilder: (_, s, child) =>
            sbPage(s, SbShell(location: s.uri.path, child: child)),
        routes: [
          for (final path in ['/', '/library'])
            GoRoute(
              path: path,
              pageBuilder: (_, s) => sbSectionPage(s, section(s)),
            ),
        ],
      ),
    ],
  );
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        ...sbTestOverrides(),
        privateStoreProvider.overrideWithValue(_Store()),
        privateAdapterProvider(_magnet).overrideWith(
          (_) => MagnetIndexAdapter(
            _magnet,
            api: MagnetIndexApi(
              magnetIndexRoot(_magnet.base),
              dio: Dio()..httpClientAdapter = index,
            ),
          ),
        ),
        historyStorageProvider.overrideWithValue(home.FakeHistory([])),
        favoriteStorageProvider.overrideWithValue(home.FakeFavorites()),
      ],
      child: sbTestApp(router: router, rootRouter: true),
    ),
  );
  await home.pumpFrames(t);
  await t.pumpAndSettle();
  return index;
}

void main() {
  testWidgets('磁力索引首页：今日更新、各类最近更新、热门、高分，没内容的行不显示', (t) async {
    final index = await _pump(t);
    expect(find.text('今日更新'), findsOneWidget);
    expect(find.text('最近更新 · 剧集'), findsWidgets);
    // 首页几行共用一次 /home
    expect(index.requests.where((u) => u.path == '/api/v1/home').length, 1);
    final list = index.requests.where((u) => u.path == '/api/v1/media/list');
    expect(list.first.queryParameters['has_resources'], '1');

    // 往下走到每一行，让它们都加载出来
    for (var i = 0; i < 12; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await home.pumpFrames(t);
    }
    await t.pumpAndSettle();
    expect(find.text('最近更新 · 综艺'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('片库：「查看全部」带过来的分类和排序；只有索引站支持的三种排序', (t) async {
    // 和首页「查看全部」一样：从首页去片库
    final index = await _pump(t);
    final router = GoRouter.of(t.element(find.byType(PrivateSection).first));
    router.go(
      '/library',
      extra: {'privateView': '@ANIME', 'privateSort': 'popular'},
    );
    await home.pumpFrames(t);
    await t.pumpAndSettle();
    final last = index.requests.lastWhere(
      (u) => u.path == '/api/v1/media/list',
    );
    expect(last.queryParameters['type'], 'ANIME');
    expect(last.queryParameters['sort'], 'popular');
    expect(last.queryParameters.containsKey('has_resources'), isFalse);

    await t.tap(find.byIcon(Icons.filter_list_rounded));
    await t.pumpAndSettle();
    expect(find.text('最近更新'), findsOneWidget);
    expect(find.text('最热门'), findsOneWidget);
    expect(find.text('评分最高'), findsOneWidget);
    expect(find.text('年份最新'), findsNothing);
    expect(find.text('名称'), findsNothing);
    expect(t.takeException(), isNull);
  });
}
