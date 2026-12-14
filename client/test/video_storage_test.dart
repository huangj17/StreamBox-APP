import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:streambox/data/local/favorite_storage.dart';
import 'package:streambox/data/local/history_storage.dart';
import 'package:streambox/data/models/favorite_item.dart';
import 'package:streambox/data/models/watch_history.dart';

FavoriteItem _favorite(String id, String site, {int time = 1}) => FavoriteItem(
  videoId: id,
  siteKey: site,
  title: '影片 $time',
  cover: '',
  createdAt: DateTime.fromMillisecondsSinceEpoch(time),
);

WatchHistory _history(String id, String site, {int time = 1}) => WatchHistory(
  videoId: id,
  siteKey: site,
  title: '影片 $time',
  cover: '',
  episodeName: '第一集',
  episodeIndex: 0,
  positionMs: time,
  durationMs: 100,
  updatedAt: DateTime.fromMillisecondsSinceEpoch(time),
);

void main() {
  late Directory directory;
  final favorites = FavoriteStorage();
  final history = HistoryStorage();

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('video-storage-test-');
    Hive.init(directory.path);
  });

  tearDown(() async {
    await Hive.close();
    await directory.delete(recursive: true);
  });

  Future<void> reopen() async {
    await Hive.close();
    await favorites.init();
    await history.init();
  }

  test('按记录字段迁移 255 字节旧键；旧拼接冲突的两部影片可独立读写、删除', () async {
    final a = '影' * 83;
    final id = '${a}_bc';
    const site = 'de';
    final oldKey = '${id}_$site';
    expect(utf8.encode(oldKey), hasLength(255));
    final oldFavorite = _favorite(id, site);
    final oldHistory = _history(id, site);
    final favBox = await Hive.openBox<Map>('favorites');
    final histBox = await Hive.openBox<Map>('watch_history');
    await favBox.put(oldKey, oldFavorite.toMap());
    await histBox.put(oldKey, oldHistory.toMap()..remove('groupIndex'));
    await reopen();
    expect(favorites.isFavorited(id, site), isTrue);
    expect(favorites.isFavorited(a, 'bc_de'), isFalse);
    expect(favorites.getAll().single.toMap(), oldFavorite.toMap());
    expect(history.getAllUnfiltered().single.toMap(), oldHistory.toMap());
    await favorites.add(_favorite(a, 'bc_de'));
    await history.save(_history(a, 'bc_de'));
    await reopen();
    expect(favorites.getAll(), hasLength(2));
    expect(history.getAllUnfiltered(), hasLength(2));
    await favorites.remove(oldFavorite.storageKey);
    await history.delete(oldHistory.storageKey);
    await reopen();
    expect(favorites.isFavorited(id, site), isFalse);
    expect(favorites.isFavorited(a, 'bc_de'), isTrue);
    expect(favorites.getAll().single.videoId, a);
    expect(history.getAllUnfiltered().single.videoId, a);
  });

  test('迁移中断重启不会覆盖新收藏或播放进度，重复初始化不生成副本', () async {
    const id = 'a_b';
    const site = 'c_d';
    await reopen();
    await favorites.add(_favorite(id, site, time: 2));
    await history.save(_history(id, site, time: 2));
    await Hive.box<Map>(
      'favorites',
    ).put('a_b_c_d', _favorite(id, site).toMap());
    await Hive.box<Map>(
      'watch_history',
    ).put('a_b_c_d', _history(id, site).toMap());
    for (var i = 0; i < 2; i++) {
      await reopen();
      expect(favorites.getAll().single.title, '影片 2');
      expect(history.getAllUnfiltered().single.positionMs, 2);
    }
  });

  test('超长 ID 和多字节站点键可更新、重开和删除，Hive 键固定长度', () async {
    final id = '片' * 100;
    final site = 'https://example.org/${'a' * 300}';
    await reopen();
    for (var i = 1; i <= 2; i++) {
      await favorites.add(_favorite(id, site, time: i));
      await history.save(_history(id, site, time: i));
    }
    await reopen();
    for (final name in ['favorites', 'watch_history']) {
      final key = Hive.box<Map>(name).keys.single as String;
      expect(utf8.encode(key), hasLength(67));
    }
    expect(favorites.getAll().single.title, '影片 2');
    expect((await history.getAll()).single.positionMs, 2);
    await favorites.remove(FavoriteItem.keyFor(id, site));
    await history.delete(WatchHistory.keyFor(id, site));
    await reopen();
    expect(favorites.getAll(), isEmpty);
    expect(history.getAllUnfiltered(), isEmpty);
  });
}
