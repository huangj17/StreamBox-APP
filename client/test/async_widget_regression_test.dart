import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/cover/cover_resolver.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/models/video_item.dart';
import 'package:streambox/features/home/widgets/home_feature.dart';
import 'package:streambox/widgets/resolvable_cover.dart';

void main() {
  testWidgets('home feature swaps to a replacement title without errors', (
    tester,
  ) async {
    final item = ValueNotifier<VideoItem?>(_video('0'));
    addTearDown(item.dispose);
    final nodes = List.generate(3, (_) => FocusNode());
    addTearDown(() {
      for (final n in nodes) {
        n.dispose();
      }
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [coverResolverProvider.overrideWithValue(_NoCover())],
        child: MaterialApp(
          home: Material(
            child: ValueListenableBuilder<VideoItem?>(
              valueListenable: item,
              builder: (context, value, _) => HomeFeature(
                video: value,
                playNode: nodes[0],
                infoNode: nodes[1],
                favNode: nodes[2],
                onPlay: () {},
                onInfo: () {},
                onFavorite: () {},
                onMenu: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Title 0'), findsOneWidget);

    // 快速连换：旧标题淡出时又换了一次，最后停在最新的那部
    item.value = _video('1');
    await tester.pump(const Duration(milliseconds: 40));
    item.value = _video('replacement');
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('Title replacement'), findsOneWidget);
    expect(find.text('Title 0'), findsNothing);
    expect(find.text('Title 1'), findsNothing);

    // 数据没了：回到骨架，按钮收起
    item.value = null;
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('播放'), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an old cover lookup cannot replace a newer title cover', (
    tester,
  ) async {
    final resolver = _ControlledCoverResolver();
    final title = ValueNotifier<String>('old');
    addTearDown(title.dispose);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [coverResolverProvider.overrideWithValue(resolver)],
        child: MaterialApp(
          home: ValueListenableBuilder<String>(
            valueListenable: title,
            builder: (context, value, _) =>
                ResolvableCover(directUrl: '', title: value, seed: value),
          ),
        ),
      ),
    );
    title.value = 'new';
    await tester.pump();

    resolver.complete('new', 'https://images.example/new.jpg');
    await tester.pump();
    await tester.pump();
    expect(
      tester
          .widget<CachedNetworkImage>(find.byType(CachedNetworkImage))
          .imageUrl,
      'https://images.example/new.jpg',
    );

    resolver.complete('old', 'https://images.example/old.jpg');
    await tester.pump();
    await tester.pump();
    expect(
      tester
          .widget<CachedNetworkImage>(find.byType(CachedNetworkImage))
          .imageUrl,
      'https://images.example/new.jpg',
    );
  });
}

VideoItem _video(String id) => VideoItem(
  id: id,
  title: 'Title $id',
  cover: 'https://images.example/$id.jpg',
  siteKey: 'site',
);

class _ControlledCoverResolver implements CoverResolver {
  final _completers = <String, Completer<ResolvedCover?>>{};

  @override
  Future<ResolvedCover?> resolve(String title, String? year) =>
      (_completers[title] ??= Completer<ResolvedCover?>()).future;

  void complete(String title, String url) {
    _completers[title]!.complete(ResolvedCover(url, 'test'));
  }
}

class _NoCover extends CoverResolver {
  @override
  Future<ResolvedCover?> resolve(String title, String? year) async => null;
}
