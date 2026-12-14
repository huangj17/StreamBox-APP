// 「我的」v3：遥控器操作（继续观看 / 收藏 / 播放记录、移除后的焦点、空状态）
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/models/favorite_item.dart';
import 'package:streambox/data/models/watch_history.dart';
import 'package:streambox/features/mine/mine_screen.dart';
import 'package:streambox/ui/overlays.dart';

import 'library_tv_test.dart'
    show
        FakeFavorites,
        FakeHistory,
        fav,
        focused,
        hist,
        press,
        pumpShell,
        testOverrides,
        topLocation;

String? toast() => SbToast.current.value?.message;

String contFocus(String id) => 'mine-cont:${WatchHistory.keyFor(id, 'a')}';
String favFocus(String id) => 'mine-fav:${FavoriteItem.keyFor(id, 'a')}';

/// 快捷菜单里往下走到 [title] 再按 OK
Future<void> pickMenu(WidgetTester tester, String debugLabel) async {
  for (var i = 0; i < 6 && focused() != debugLabel; i++) {
    await press(tester, LogicalKeyboardKey.arrowDown);
  }
  expect(focused(), debugLabel);
  await press(tester, LogicalKeyboardKey.enter);
}

FakeHistory threeHistories() => FakeHistory([
  hist('1', '星海来信', p: .55, ep: 5, ago: const Duration(minutes: 20)),
  hist('2', '北境来客', p: .32, ago: const Duration(hours: 3)),
  hist('3', '远山', p: .41, ago: const Duration(days: 2)),
  hist('4', '看完了的电影', p: .99, ago: const Duration(days: 9)),
]);

FakeFavorites threeFavorites() => FakeFavorites([
  for (var i = 0; i < 3; i++) fav('f$i', '收藏的片子 $i', order: i),
]);

void main() {
  testWidgets('三个分区：初始焦点在继续观看第一张，左右在行内移动，下键进收藏', (tester) async {
    await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(
        history: threeHistories(),
        favorites: threeFavorites(),
      ),
    );
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.text('我的收藏'), findsOneWidget);
    expect(find.text('播放记录'), findsOneWidget);
    // 看完的不在继续观看里，但在播放记录里
    expect(find.text('3 部'), findsWidgets);
    expect(find.text('4 条'), findsOneWidget);
    expect(find.text('第6集  剩 27 分钟'), findsOneWidget);

    expect(focused(), contFocus('1'));
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focused(), contFocus('2'));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), startsWith('mine-fav:'));
    await press(tester, LogicalKeyboardKey.arrowDown);
    expect(focused(), startsWith('mine-hist:'));
    await press(tester, LogicalKeyboardKey.arrowUp);
    expect(focused(), startsWith('mine-fav:'));
  });

  testWidgets('从继续观看中移除：卡片收起，焦点移到后一张，提示已移除', (tester) async {
    final history = threeHistories();
    await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(history: history, favorites: threeFavorites()),
    );
    expect(focused(), contFocus('1'));

    await press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('从继续观看中移除'), findsOneWidget);
    await pickMenu(tester, 'menu-drop');

    expect(toast(), '已从继续观看中移除');
    expect(history.items.map((h) => h.videoId), isNot(contains('1')));
    expect(focused(), contFocus('2'));
    expect(find.text('第6集  剩 27 分钟'), findsNothing);
    expect(find.text('2 部'), findsOneWidget);
    expect(find.text('3 条'), findsOneWidget);

    // 移除最后一张：焦点回到前一张
    await press(tester, LogicalKeyboardKey.arrowRight);
    expect(focused(), contFocus('3'));
    await press(tester, LogicalKeyboardKey.contextMenu);
    await pickMenu(tester, 'menu-drop');
    expect(focused(), contFocus('2'));
    expect(find.text('1 部'), findsOneWidget);
  });

  testWidgets('取消收藏：海报收起，焦点移到相邻的收藏，提示已移除', (tester) async {
    final favorites = threeFavorites();
    await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(history: threeHistories(), favorites: favorites),
    );
    await press(tester, LogicalKeyboardKey.arrowDown);
    // 收藏按时间倒序：f2 在最前
    expect(focused(), favFocus('f2'));

    await press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('取消收藏'), findsOneWidget);
    await pickMenu(tester, 'menu-fav');

    expect(toast(), '已从收藏移除');
    expect(favorites.isFavorited('f2', 'a'), isFalse);
    expect(find.text('收藏的片子 2'), findsNothing);
    expect(focused(), favFocus('f1'));
  });

  testWidgets('播放记录：移除一行后焦点留在播放记录里', (tester) async {
    final history = threeHistories();
    await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(history: history, favorites: threeFavorites()),
    );
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.arrowDown);
    final first = 'mine-hist:${WatchHistory.keyFor('1', 'a')}';
    expect(focused(), first);
    await press(tester, LogicalKeyboardKey.contextMenu);
    await pickMenu(tester, 'menu-drop');
    expect(history.items, hasLength(3));
    expect(focused(), startsWith('mine-hist:'));
    expect(focused(), isNot(first));
    expect(find.text('3 条'), findsOneWidget);
  });

  testWidgets('OK：继续观看拿不到剧集时回退到详情', (tester) async {
    final router = await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(
        history: threeHistories(),
        favorites: threeFavorites(),
      ),
    );
    await press(tester, LogicalKeyboardKey.enter);
    expect(topLocation(router), '/detail');
    expect(find.text('详情 1'), findsOneWidget);
  });

  testWidgets('OK：收藏进详情', (tester) async {
    final router = await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(
        history: threeHistories(),
        favorites: threeFavorites(),
      ),
    );
    await press(tester, LogicalKeyboardKey.arrowDown);
    await press(tester, LogicalKeyboardKey.enter);
    expect(topLocation(router), '/detail');
    expect(find.text('详情 f2'), findsOneWidget);
  });

  testWidgets('没有任何记录：三个分区都显示空状态，没有管理区', (tester) async {
    await pumpShell(tester, initial: '/mine');
    expect(find.text(mineEmptyCont), findsOneWidget);
    expect(find.text(mineEmptyFav), findsOneWidget);
    expect(find.text(mineEmptyHist), findsOneWidget);
    expect(find.text('管理'), findsNothing);
    expect(focused(), isNot(startsWith('mine-')));
  });

  testWidgets('页面菜单键：清空播放记录（确认后），焦点落到收藏', (tester) async {
    final history = threeHistories();
    await pumpShell(
      tester,
      initial: '/mine',
      overrides: testOverrides(history: history, favorites: threeFavorites()),
    );
    // 一直往下走到管理区的按钮
    for (var i = 0; i < 6 && !focused()!.startsWith('mine-clear-'); i++) {
      await press(tester, LogicalKeyboardKey.arrowDown);
    }
    if (focused() == 'mine-clear-fav') {
      await press(tester, LogicalKeyboardKey.arrowLeft);
    }
    expect(focused(), 'mine-clear-hist');
    await press(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('管理记录'), findsOneWidget);
    expect(focused(), 'mine-menu-clear-hist');
    await press(tester, LogicalKeyboardKey.enter);
    expect(find.text('清空播放记录？'), findsOneWidget);
    await tester.tap(find.text('清空').last);
    await tester.pumpAndSettle();

    expect(history.items, isEmpty);
    expect(toast(), '已清空播放记录');
    expect(find.text(mineEmptyCont), findsOneWidget);
    expect(find.text(mineEmptyHist), findsOneWidget);
    expect(focused(), startsWith('mine-fav:'));
  });
}
