import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/store.dart';

class _Vault extends Fake implements FlutterSecureStorage {
  final values = <String, String>{};
  Iterable<String?> get secrets =>
      values.values.map((raw) => jsonDecode(raw)['secret'] as String?);
  Future<void> Function()? afterWrite;
  Future<void> Function(String key)? beforeRead;
  final reads = <String>[];
  bool locked = false;
  @override
  Future<void> write({
    required key,
    required value,
    iOptions,
    aOptions,
    lOptions,
    webOptions,
    mOptions,
    wOptions,
  }) async {
    values[key] = value!;
    await afterWrite?.call();
  }

  @override
  Future<String?> read({
    required key,
    iOptions,
    aOptions,
    lOptions,
    webOptions,
    mOptions,
    wOptions,
  }) async {
    reads.add(key);
    await beforeRead?.call(key);
    return values[key];
  }

  @override
  Future<void> delete({
    required key,
    iOptions,
    aOptions,
    lOptions,
    webOptions,
    mOptions,
    wOptions,
  }) async {
    if (locked) throw StateError('locked');
    values.remove(key);
  }
}

// Real Hive frames/file handles, with a one-shot failure just before put or
// just after put (flush reports failure). Reopens can be independently denied.
class _Disk {
  bool Function(Map frame)? failWhen;
  bool putReachedDisk = true, blockReopenOnError = false, unreadable = false;
  final writes = <String>[];
  int flushes = 0;
  bool failHistory = false, failDelete = false;

  Future<Box<Map>> open() async {
    if (unreadable) throw StateError('disk unavailable');
    return _FaultBox(await Hive.openBox<Map>('private_media_v1'), this);
  }
}

class _FaultBox extends Fake implements Box<Map> {
  _FaultBox(this.box, this.disk);
  final Box<Map> box;
  final _Disk disk;
  bool failFlush = false;
  @override
  bool get isOpen => box.isOpen;
  @override
  Iterable<dynamic> get keys => box.keys;
  @override
  Map? get(dynamic key, {Map? defaultValue}) =>
      box.get(key, defaultValue: defaultValue);
  @override
  Future<void> putAll(Map<dynamic, Map> entries) => box.putAll(entries);
  @override
  Future<void> put(dynamic key, Map value) async {
    disk.writes.add(key as String);
    if (key != 'state2' && disk.failHistory) {
      disk.failHistory = false;
      if (disk.putReachedDisk) await box.put(key, value);
      throw StateError('history put failed');
    }
    if (key == 'state2' && disk.failWhen?.call(value) == true) {
      disk.failWhen = null;
      disk.unreadable = disk.blockReopenOnError;
      if (!disk.putReachedDisk) throw StateError('put failed');
      failFlush = true;
    }
    await box.put(key, value);
  }

  @override
  Future<void> flush() async {
    disk.flushes++;
    if (failFlush) {
      failFlush = false;
      throw StateError('flush failed');
    }
    await box.flush();
  }

  @override
  Future<void> close() => box.close();
  @override
  Future<void> compact() => box.compact();
  @override
  Future<void> delete(dynamic key) => box.delete(key);
  @override
  Future<void> deleteAll(Iterable<dynamic> keys) async {
    if (disk.failDelete) throw StateError('delete failed');
    await box.deleteAll(keys);
  }
}

PrivateConnection _account(
  String id, {
  String username = 'alice',
  String? url,
  PrivateKind kind = PrivateKind.jellyfin,
  String? authDeviceId,
}) => PrivateConnection(
  id: id,
  name: 'NAS',
  kind: kind,
  base: Uri.parse(url ?? 'http://192.168.1.3:8096/media'),
  username: username,
  userId: 'srv:$username',
  authDeviceId: authDeviceId,
);

const _movie = PrivateItem(id: '1', title: '电影', kind: MediaKind.movie);
const _episode = PrivateItem(id: '2', title: '单集', kind: MediaKind.episode);

// Only legacy fixtures serialize the original (potentially secret) path.
extension on PrivateConnection {
  Map<String, dynamic> get fullFields => {...toMap(), 'base': base.toString()};
}

void main() {
  late Directory dir;
  late _Vault vault;
  late PrivateStore store;
  const boxName = 'private_media_v1';
  Future<_Disk> faultDisk() async {
    await Hive.close();
    final disk = _Disk();
    store = PrivateStore(secureStorage: vault, openBox: disk.open);
    await store.init();
    return disk;
  }

  bool Function(Map) publicationOf(String id, {String? previousSlot}) =>
      (frame) => (frame['accounts'] as List).any(
        (a) => a['id'] == id && a['slot'] != previousSlot,
      );

  Future<void> restart() async {
    await Hive.close();
    store = PrivateStore(secureStorage: vault);
    await store.init();
  }

  Map legacyRow(PrivateConnection c) => {
    ...c.fullFields,
    'slot': 'old:${c.id}',
    'history': [_movie.toMap()],
    'favorites': [_movie.toMap()],
  };

  Future<Box<Map>> legacyBox(List<PrivateConnection> connections) async {
    await Hive.deleteBoxFromDisk(boxName);
    final box = await Hive.openBox<Map>(boxName);
    await box.put('state', {
      'accounts': connections.map(legacyRow).toList(),
      'active': connections.firstOrNull?.id,
      'retired': ['retired'],
      'garbage': [],
    });
    return box;
  }

  // Inspect bytes, not just live Hive values: obsolete frames (or temporary
  // compaction files) must not retain an address after the scrub completes.
  Future<String> hiveBytes() async {
    final bytes = <int>[];
    await for (final entity in dir.list()) {
      if (entity is File && RegExp(r'\.hivec?$').hasMatch(entity.path)) {
        bytes.addAll(await entity.readAsBytes());
      }
    }
    expect(bytes, isNotEmpty);
    return latin1.decode(bytes);
  }

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('streambox-vault-');
    Hive.init(dir.path);
    vault = _Vault();
    store = PrivateStore(secureStorage: vault);
    await store.init();
  });
  tearDown(() async {
    await Hive.close();
    await dir.delete(recursive: true);
  });

  test(
    'an uninitialized widget gets empty safe reads without touching plugins',
    () async {
      final empty = PrivateStore();
      expect(empty.connections, isEmpty);
      expect(empty.activeId, isNull);
      expect(empty.history('missing'), isEmpty);
      expect(empty.favorites('missing'), isEmpty);
      expect(await empty.secret('missing'), '');
    },
  );

  test(
    'queued progress coalesces into one bounded row without metadata or flush',
    () async {
      final disk = await faultDisk();
      final a = _account('账号:一' * 40), b = _account('账号:二' * 40);
      final item = PrivateItem(
        id: '/目录/🎬' * 80,
        title: '长路径',
        kind: MediaKind.file,
      );
      await store.add(a, 'A');
      await store.add(b, 'B');
      await store.toggleFavorite(b.id, _movie);
      final box = Hive.box<Map>(boxName);
      final metadata = box.get('state2');
      disk.writes.clear();
      final flushes = disk.flushes;
      final end = item.at(
        const Duration(milliseconds: 12345),
        const Duration(minutes: 5),
      );
      await Future.wait([
        store.checkpoint(a.id, item),
        store.checkpoint(a.id, end),
      ]);
      await store.checkpoint(a.id, PrivateItem.fromMap(end.toMap()));
      final key = disk.writes.single;
      expect(utf8.encode(key).length, lessThan(256));
      expect(box.get(key)?['position'], 12345);
      await store.checkpoint(b.id, item);
      await store.checkpoint(a.id, _episode);
      await store.checkpoint(a.id, end);
      expect(disk.writes.toSet(), hasLength(3));
      expect(disk.writes, hasLength(4));
      expect(disk.writes.last, key);
      expect(disk.flushes, flushes);
      expect(box.get('state2'), same(metadata));
      await restart();
      expect(store.history(a.id).map((i) => i.id), [item.id, _episode.id]);
      expect(store.history(a.id).first.position, end.position);
      expect(store.history(b.id).single.position, Duration.zero);
      expect(store.favorites(b.id).single.id, _movie.id);
    },
  );

  test(
    'same-position source changes and the final backwards seek survive restart',
    () async {
      final disk = await faultDisk();
      await store.add(_account('a'), 'A');
      const duration = Duration(minutes: 10);
      final started = _movie.at(const Duration(minutes: 3), duration);
      await store.checkpoint('a', started);
      final snapshot = store.history('a');
      final switched = PrivateItem.fromMap({...started.toMap(), 'source': 'B'});
      disk.writes.clear();
      await store.checkpoint('a', switched);
      await Future.wait([
        store.checkpoint(
          'a',
          switched.at(const Duration(minutes: 4), duration),
        ),
        store.checkpoint(
          'a',
          switched.at(const Duration(seconds: 45), duration),
        ),
      ]);
      expect(disk.writes, hasLength(2));
      expect(snapshot.single, same(started));
      await restart();
      expect(store.history('a').single.source, 'B');
      expect(store.history('a').single.position, const Duration(seconds: 45));
    },
  );

  test(
    'state2 migration retries after copying rows without reverting progress',
    () async {
      await store.add(_account('a'), 'A');
      await store.select('a');
      await store.toggleFavorite('a', _episode);
      final latest = _movie.at(
        const Duration(seconds: 25),
        const Duration(minutes: 2),
      );
      await store.checkpoint('a', latest);
      final box = Hive.box<Map>(boxName);
      final frame = box.get('state2')!;
      final account = (frame['accounts'] as List).single as Map;
      const file = PrivateItem(id: '3', title: '文件', kind: MediaKind.file);
      await box.put('state2', {
        ...frame,
        'accounts': [
          {
            ...account,
            'history': [_episode.toMap(), file.toMap(), _movie.toMap()],
          },
        ],
      });
      await Hive.close();
      final disk = _Disk()
        ..putReachedDisk = false
        ..failWhen = (_) => true;
      store = PrivateStore(secureStorage: vault, openBox: disk.open);
      await expectLater(store.init(), throwsStateError);
      await restart();
      expect(store.activeId, 'a');
      expect(store.favorites('a').single.id, _episode.id);
      expect(store.history('a').map((i) => i.id), ['1', '2', '3']);
      expect(store.history('a').first.position, latest.position);
      final migrated = Hive.box<Map>(boxName).get('state2')!;
      expect((migrated['accounts'] as List).single, isNot(contains('history')));
      await store.checkpoint('a', file);
      await restart();
      expect(store.history('a').map((i) => i.id), ['3', '1', '2']);
      expect(await store.secret('a'), 'A');
    },
  );

  test(
    'failed history put reloads the durable row and preserves the snapshot',
    () async {
      final disk = await faultDisk();
      final a = _account('a');
      await store.add(a, 'A');
      await store.checkpoint('a', _movie);
      disk
        ..failHistory = true
        ..putReachedDisk = false;
      await expectLater(store.checkpoint('a', _episode), throwsStateError);
      expect(store.history('a').single.id, _movie.id);
      disk
        ..failHistory = true
        ..putReachedDisk = true;
      await store.checkpoint('a', _episode);
      expect(store.connections.single, same(a));
      expect(store.history('a').map((i) => i.id), ['2', '1']);
      await store.checkpoint('a', _movie);
      await restart();
      expect(store.history('a').map((i) => i.id), ['1', '2']);
    },
  );

  test(
    'history cleanup follows publication and retries after deletion failure',
    () async {
      final disk = await faultDisk();
      final a = _account('a'), b = _account('b');
      await store.add(a, 'A');
      await store.add(_account('other'), 'other');
      await store.checkpoint('other', _movie);
      disk.failDelete = true;
      await Future.wait([
        store.checkpoint('a', _movie),
        store.replace(a, b, 'B'),
      ]);
      expect(store.matchesAccount(store.connections.last, b), isTrue);
      await store.checkpoint('a', _episode);
      expect(store.history('a'), isEmpty);
      expect(store.history('b'), isEmpty);
      await restart();
      expect(Hive.box<Map>(boxName).length, 2); // state2 and the other account
      expect(store.history('other').single.id, _movie.id);
      await store.checkpoint('b', _movie);
      await store.remove('other');
      await restart();
      expect(Hive.box<Map>(boxName).length, 2);
      expect(store.history('b').single.id, _movie.id);
    },
  );

  test(
    'credentials and private records stay scoped through selection, rotation and restart',
    () async {
      final a = _account('a'), b = _account('b', username: 'bob');
      await Future.wait([
        store.add(a, 'secret:alice'),
        store.add(b, 'secret:bob'),
      ]);
      await store.select(a.id);
      await Future.wait([
        store.checkpoint(a.id, _movie),
        store.checkpoint(
          a.id,
          _movie.at(const Duration(seconds: 30), const Duration(minutes: 2)),
        ),
        store.toggleFavorite(b.id, _movie),
      ]);
      final a2 = _account('a');
      await store.replace(a, a2, 'secret:rotated');
      await expectLater(
        store.replace(a, a2, 'secret:obsolete'),
        throwsStateError,
      );
      expect(vault.secrets, unorderedEquals(['secret:rotated', 'secret:bob']));

      await Hive.close();
      store = PrivateStore(secureStorage: vault);
      await store.init();
      expect(store.activeId, a.id);
      expect(await store.secret(a.id), 'secret:rotated');
      expect(store.history(a.id).single.position, const Duration(seconds: 30));
      expect(store.history(b.id), isEmpty);
      expect(store.favorites(a.id), isEmpty);
      expect(store.favorites(b.id).single.id, _movie.id);
      final raw = await File('${dir.path}/private_media_v1.hive').readAsBytes();
      expect(latin1.decode(raw), isNot(contains('secret:')));
      await store.select(null);
      expect(store.activeId, isNull);
      expect(store.connections.length, 2);
    },
  );

  test(
    'new identity replaces atomically; a stale player/login cannot bring back deleted data',
    () async {
      final a = _account('a'), b = _account('b', username: 'bob');
      await store.add(a, 'alice-key');
      await store.select('a');
      await store.checkpoint('a', _movie);
      await store.toggleFavorite('a', _movie);
      await expectLater(
        store.add(_account('a', username: 'bob'), 'bad'),
        throwsStateError,
      );
      await store.replace(a, b, 'bob-key');
      await Future.wait([
        store.checkpoint('a', _movie),
        store.toggleFavorite('a', _movie),
      ]);
      await expectLater(store.replace(a, a, 'late'), throwsStateError);
      await expectLater(store.add(a, 'late'), throwsStateError);
      expect(store.connections.single.id, 'b');
      expect(store.activeId, 'b');
      expect(await store.secret('a'), '');
      expect(store.history('b'), isEmpty);
      expect(store.favorites('b'), isEmpty);
      expect(vault.secrets.single, 'bob-key');
      await store.remove('b');
      await expectLater(store.select('b'), throwsStateError);
      expect(store.activeId, isNull);
      expect(vault.values, isEmpty);
    },
  );

  test(
    'an ambiguous vault write failure rolls back only the unpublished key',
    () async {
      final a = _account('a');
      await store.add(a, 'original');
      vault.afterWrite = () async => throw StateError('write reported failure');
      await expectLater(store.replace(a, a, 'unpublished'), throwsStateError);
      expect(await store.secret('a'), 'original');
      expect(vault.secrets.single, 'original');
      vault.afterWrite = null;
      await store.add(_account('b'), 'other');
      expect(await store.secret('b'), 'other');
    },
  );

  test(
    'failed Hive publication leaves the previous credential usable after restart',
    () async {
      final a = _account('a');
      await store.add(a, 'original');
      await store.select('a');
      vault.afterWrite = () => Hive.close();
      await expectLater(
        store.replace(a, a, 'unpublished'),
        throwsA(isA<HiveError>()),
      );
      // Publication definitely failed; the same form snapshot is retryable
      // immediately, without restarting or calling init().
      expect((await store.accessForEdit(a))?.$2, 'original');
      vault.afterWrite = null;
      await store.replace(a, a, 'retry-token');
      store = PrivateStore(secureStorage: vault);
      await store.init();
      expect(store.activeId, 'a');
      expect(await store.secret('a'), 'retry-token');
      expect(vault.secrets.single, 'retry-token');
    },
  );

  test(
    'published add and identity change succeed despite flush errors',
    () async {
      final disk = await faultDisk();
      final a = _account('a'), b = _account('b', username: 'bob');
      final other = _account('other');
      disk.failWhen = publicationOf('a');
      await store.add(a, 'A');
      expect(store.connections.single, same(a));
      await store.select('a');
      await store.add(other, 'other');
      disk.failWhen = publicationOf('b');
      await store.replace(a, b, 'B');
      expect(store.activeId, 'b');
      await expectLater(store.access(a), throwsStateError);
      expect((await store.access(other)).$2, 'other');
      expect(await store.secret('b'), 'B');
      expect(vault.secrets, unorderedEquals(['B', 'other']));
      await restart();
      expect(store.activeId, 'b');
      expect(await store.secret('b'), 'B');
    },
  );

  test(
    'readable staging journal proves failure and permits same-form retry',
    () async {
      final disk = await faultDisk();
      final a = _account('a'), b = _account('b', username: 'bob');
      await store.add(a, 'A');
      await store.select('a');
      await store.checkpoint('a', _movie);
      disk
        ..failWhen = publicationOf('b')
        ..putReachedDisk = false;
      await expectLater(store.replace(a, b, 'bad'), throwsStateError);
      expect(store.activeId, 'a');
      expect(store.history('a').single.id, _movie.id);
      expect((await store.accessForEdit(a))?.$2, 'A');
      expect(vault.secrets.single, 'A');
      await store.replace(a, b, 'retry');
      expect(store.activeId, 'b');
      expect(vault.secrets.single, 'retry');
    },
  );

  for (final persisted in [false, true]) {
    test(
      'unverifiable publication quarantines both tokens; new pointer persisted=$persisted',
      () async {
        final disk = await faultDisk();
        final a = _account('a', authDeviceId: 'generation-1');
        final a2 = _account('a', authDeviceId: 'generation-2');
        await store.add(a, 'A1');
        final original = vault.values.keys.single;
        disk
          ..failWhen = publicationOf('a', previousSlot: original)
          ..putReachedDisk = persisted
          ..blockReopenOnError = true;
        await expectLater(
          store.replace(a, a2, 'A2'),
          throwsA(isA<PrivateCommitUncertain>()),
        );
        expect(vault.secrets, unorderedEquals(['A1', 'A2']));
        // Queued or subsequent operations cannot read the old pointer, overwrite
        // the disk state, or collect either slot while its owner is unknown.
        await expectLater(store.accessForEdit(a), throwsStateError);
        await expectLater(store.remove('a'), throwsStateError);
        await expectLater(
          store.add(_account('other'), 'other'),
          throwsStateError,
        );
        expect(vault.secrets, unorderedEquals(['A1', 'A2']));
        disk.unreadable = false;
        expect(await store.secret('a'), persisted ? 'A2' : 'A1');
        if (persisted) {
          await expectLater(store.access(a), throwsStateError);
          expect(store.connections.single.authDeviceId, 'generation-2');
        } else {
          expect(store.connections.single, same(a));
          expect((await store.accessForEdit(a))?.$2, 'A1');
        }
        await store.init();
        expect(vault.secrets.single, persisted ? 'A2' : 'A1');
        await restart();
        expect(await store.secret('a'), persisted ? 'A2' : 'A1');
      },
    );
  }

  test('failed staging is never an uncertain token publication', () async {
    final disk = await faultDisk();
    final a = _account('a');
    await store.add(a, 'old');
    disk.blockReopenOnError = true;
    disk.failWhen = (frame) => (frame['garbage'] as List).isNotEmpty;
    await expectLater(store.replace(a, a, 'never-published'), throwsStateError);
    expect(vault.secrets.single, 'old');
    disk.unreadable = false;
    await store.replace(a, a, 'retry');
    expect(await store.secret('a'), 'retry');
  });

  test(
    'a failed post-publication cleanup does not take down the account',
    () async {
      final disk = await faultDisk();
      final a = _account('a');
      await store.add(a, 'old');
      disk
        ..putReachedDisk = false
        ..blockReopenOnError = true;
      disk.failWhen = (frame) => (frame['garbage'] as List).isEmpty;
      await store.replace(a, a, 'published'); // cleanup failed, NOT publication
      final published = store.connections.single;
      expect(vault.secrets.single, 'published');
      disk.unreadable = false;
      expect((await store.accessForEdit(published))?.$2, 'published');
      await expectLater(store.access(a), throwsStateError);
      await store.checkpoint('a', _movie);
      expect(store.history('a').single.id, _movie.id);
    },
  );

  test(
    'disconnect while Keychain is locked cannot resurrect credentials; cleanup is retried',
    () async {
      await store.add(_account('a'), 'delete-me');
      await store.add(_account('b'), 'keep-me');
      vault.locked = true;
      await store.remove('a');
      expect(await store.secret('a'), '');
      expect(vault.secrets, contains('delete-me'));
      await Hive.close();
      vault.locked = false;
      store = PrivateStore(secureStorage: vault);
      await store.init();
      expect(store.connections.single.id, 'b');
      expect(vault.secrets.single, 'keep-me');
    },
  );

  test('credential-bearing URLs cannot enter ordinary metadata', () async {
    for (final url in [
      'https://u:pass@nas.example/dav',
      'https://nas.example/dav?key=abc',
      'file:///video',
      'https://nas.example/#secret',
    ]) {
      await expectLater(
        store.add(_account('a', url: url), 'key'),
        throwsFormatException,
      );
    }
    expect(vault.values, isEmpty);
  });

  test('only the current snapshot opens one complete vault envelope', () async {
    const url = 'https://nas.example:8443/share/DAV-PATH-TOKEN/private/';
    final a = _account(
      'a',
      url: url,
      kind: PrivateKind.webdav,
      authDeviceId: 'deviceA',
    );
    await store.add(a, 'secret:first');
    await store.select('a');
    await store.checkpoint('a', _movie);
    expect(identical(store.connections.single, a), isTrue);
    expect(await hiveBytes(), isNot(contains('DAV-PATH-TOKEN')));
    final slot = vault.values.keys.single;
    expect(jsonDecode(vault.values[slot]!), {
      'v': 2,
      'base': url,
      'secret': 'secret:first',
    });
    await restart();
    expect(
      vault.reads,
      isEmpty,
      reason: 'public startup does not open a v2 slot',
    );
    final snapshot = store.connections.single;
    expect(snapshot.base.toString(), 'https://nas.example:8443');
    expect(snapshot.authDeviceId, 'deviceA');
    await expectLater(store.access(a), throwsStateError);
    await expectLater(
      store.access(PrivateConnection.fromMap(snapshot.toMap())),
      throwsStateError,
    );
    expect(vault.reads, isEmpty);
    final (full, password) = await store.access(snapshot);
    expect(vault.reads, [slot]);
    expect(full.fullFields, a.fullFields);
    expect(full.toMap()['base'], a.base.origin);
    expect(password, 'secret:first');
    final forged = PrivateConnection.fromMap({
      ...full.fullFields,
      'base': '$url/other',
    });
    await expectLater(store.replace(snapshot, forged, 'bad'), throwsStateError);
    await expectLater(
      store.replace(snapshot, snapshot, 'bad'),
      throwsStateError,
    );
    final rotated = PrivateConnection.fromMap({
      ...full.fullFields,
      'authDeviceId': 'deviceB',
    });
    await store.replace(snapshot, rotated, 'secret:new');
    await expectLater(store.access(snapshot), throwsStateError);
    await expectLater(store.accessForEdit(snapshot), throwsStateError);
    await restart();
    final (reloaded, freshSecret) = await store.access(
      store.connections.single,
    );
    expect(reloaded.fullFields, rotated.fullFields);
    expect(freshSecret, 'secret:new');
    expect(store.history('a').single.id, _movie.id);
    final raw = await hiveBytes();
    expect(raw, isNot(contains('DAV-PATH-TOKEN')));
    expect(raw, isNot(contains('secret:')));
  });

  test('a read racing rotation never mixes generations', () async {
    final old = _account('a', authDeviceId: 'old-device');
    final next = _account('a', authDeviceId: 'new-device');
    await store.add(old, 'old-password');
    final reading = Completer<void>(), release = Completer<void>();
    vault.beforeRead = (_) async {
      if (!reading.isCompleted) reading.complete();
      await release.future;
    };
    final firstRead = store.access(old);
    await reading.future;
    final rotation = store.replace(old, next, 'new-password');
    final lateRead = expectLater(store.access(old), throwsStateError);
    release.complete();
    final (original, oldPassword) = await firstRead;
    expect(original.authDeviceId, 'old-device');
    expect(oldPassword, 'old-password');
    await rotation;
    await lateRead;
    final (updated, newPassword) = await store.access(store.connections.single);
    expect(updated.authDeviceId, 'new-device');
    expect(newPassword, 'new-password');
  });

  test('canonical adapter roots keep proxy directory boundaries', () async {
    const host = 'http://nas.example';
    for (final (kind, path, equivalent) in [
      (PrivateKind.webdav, '/Dav/a%2Fb', '/Dav/a%2Fb/'),
      (PrivateKind.jellyfin, '/Jelly', '/Jelly/'),
      (PrivateKind.emby, '/proxy', '/proxy/emby/'),
    ]) {
      final a = _account(kind.name, url: '$host$path', kind: kind);
      final b = _account(kind.name, url: '$host$equivalent', kind: kind);
      expect(PrivateStore.sameAccount(a, b), isTrue);
      await store.add(a, 'one');
      await restart();
      final snapshot = store.connections.last;
      expect(store.matchesAccount(snapshot, b), isTrue);
      for (final other in ['/dav/a/b/', '/other', '$path//']) {
        final wrong = _account(a.id, url: '$host$other', kind: kind);
        expect(PrivateStore.sameAccount(a, wrong), isFalse);
        expect(store.matchesAccount(snapshot, wrong), isFalse);
        await expectLater(
          store.replace(snapshot, wrong, 'bad'),
          throwsStateError,
        );
      }
      await store.replace(snapshot, b, 'two');
      expect((await store.access(store.connections.last)).$1.base, b.base);
    }
  });

  test(
    'missing envelopes can be repaired only with the original root',
    () async {
      final original = _account(
        'a',
        url: 'https://nas.example/shared/root-secret',
      );
      await store.add(original, 'token');
      await store.checkpoint('a', _movie);
      final slot = vault.values.keys.single;
      await restart();
      final snapshot = store.connections.single;
      vault.values[slot] = 'corrupt root-secret';
      await expectLater(
        store.access(snapshot),
        throwsA(
          predicate(
            (e) => e is StateError && !e.toString().contains('root-secret'),
          ),
        ),
      );
      await expectLater(store.accessForEdit(snapshot), throwsStateError);
      vault.values[slot] = jsonEncode({
        'v': 2,
        'base': 'https://nas.example/other',
        'secret': 'bad',
      });
      await expectLater(store.access(snapshot), throwsStateError);
      vault.values.clear();
      await expectLater(store.access(snapshot), throwsStateError);
      expect(await store.accessForEdit(snapshot), isNull);
      expect(store.matchesAccount(snapshot, original), isTrue);
      await expectLater(
        store.replace(snapshot, snapshot, 'bad'),
        throwsStateError,
      );
      await store.replace(snapshot, original, 'repaired');
      expect(await store.secret('a'), 'repaired');
      expect(store.history('a').single.id, _movie.id);
    },
  );

  test(
    'legacy rows migrate independently without re-appending cleartext',
    () async {
      final a = _account(
        'a',
        url: 'https://nas.example/dav/A-PATH-TOKEN',
        kind: PrivateKind.webdav,
      );
      final b = _account(
        'b',
        url: 'https://nas.example/dav/B-PATH-TOKEN',
        kind: PrivateKind.webdav,
      );
      await legacyBox([a, b]);
      vault.values.addAll({
        'old:a': 'old-password-A',
        'old:b': 'old-password-B',
      });
      vault.beforeRead = (key) async {
        if (key == 'old:a') throw StateError('locked');
      };
      await restart();
      expect(
        store.connections.map((c) => c.base.toString()),
        everyElement('https://nas.example'),
      );
      expect(store.activeId, 'a');
      expect(await store.secret('b'), 'old-password-B');
      expect(vault.values['old:a'], 'old-password-A');
      expect(vault.values.containsKey('old:b'), isFalse);
      await expectLater(
        store.accessForEdit(store.connections.first),
        throwsStateError,
      );
      await store.toggleFavorite('b', _movie);
      final pending = await hiveBytes();
      expect('A-PATH-TOKEN'.allMatches(pending), hasLength(1));
      expect('B-PATH-TOKEN'.allMatches(pending), hasLength(1));
      await restart(); // The metadata committed for B must survive A being locked.
      expect(store.favorites('b'), isEmpty);
      expect(store.history('a').single.id, _movie.id);
      vault.beforeRead = null;
      final aSnap = store.connections.first;
      final (full, secret) = await store.access(
        aSnap,
      ); // retry without restarting
      expect(full.fullFields, a.fullFields);
      expect(secret, 'old-password-A');
      expect(store.connections.first, same(aSnap));
      final bytes = await hiveBytes();
      expect(bytes, isNot(contains('PATH-TOKEN')));
      expect(bytes, isNot(contains('old-password')));
      expect(vault.values.containsKey('old:a'), isFalse);
      await restart();
      expect(store.favorites('a').single.id, _movie.id);
      expect(store.activeId, 'a');
      await expectLater(
        store.add(_account('retired'), 'bad'),
        throwsStateError,
      );
      expect(
        (await store.access(store.connections.last)).$1.fullFields,
        b.fullFields,
      );
    },
  );

  test(
    'legacy migration interrupted between vault write and publication retries',
    () async {
      final a = _account(
        'a',
        url: 'https://nas.example/path/INTERRUPTED-TOKEN',
      );
      await legacyBox([a]);
      vault.values['old:a'] = 'kept-password';
      vault.afterWrite = () => Hive.close();
      await restart();
      expect(vault.values['old:a'], 'kept-password');
      expect(await hiveBytes(), contains('INTERRUPTED-TOKEN'));
      vault.afterWrite = null;
      await restart();
      final (full, password) = await store.access(store.connections.single);
      expect(full.fullFields, a.fullFields);
      expect(password, 'kept-password');
      expect(vault.values, hasLength(1));
      expect(await hiveBytes(), isNot(contains('INTERRUPTED-TOKEN')));
      expect(store.activeId, 'a');
    },
  );

  test(
    'legacy missing slot keeps the full URL for safe reauthentication',
    () async {
      final a = _account('a', url: 'https://nas.example/path/LOST-SLOT-TOKEN');
      final b = _account(
        'b',
        url: 'https://nas.example/path/ANONYMOUS',
        kind: PrivateKind.webdav,
      );
      await legacyBox([a, b]);
      vault.values['old:b'] = ''; // valid anonymous WebDAV password
      await restart();
      final snap = store.connections.first;
      await expectLater(store.access(snap), throwsStateError);
      await expectLater(store.secret('a'), throwsStateError);
      final (editable, missingSecret) = (await store.accessForEdit(snap))!;
      expect(editable.fullFields, a.fullFields);
      expect(missingSecret, isNull);
      expect(await store.secret('b'), '');
      expect(await hiveBytes(), isNot(contains('LOST-SLOT-TOKEN')));
      await store.replace(snap, editable, 'signed-in');
      expect(await store.secret('a'), 'signed-in');
      expect(store.favorites('a').single.id, _movie.id);
      expect(store.activeId, 'a');
    },
  );

  test(
    'public startup returns while an old keychain read is pending',
    () async {
      final a = _account('a', url: 'https://nas.example/share/BLOCKED-TOKEN');
      await legacyBox([a]);
      final unlock = Completer<void>();
      vault.values['old:a'] = 'password';
      vault.beforeRead = (_) => unlock.future;
      try {
        await restart().timeout(const Duration(seconds: 3));
        expect(vault.reads, ['old:a']);
        expect(store.connections.single.base.toString(), 'https://nas.example');
        expect(vault.values['old:a'], 'password');
      } finally {
        unlock.complete();
      }
      expect(await store.secret('a'), 'password');
      expect(await hiveBytes(), isNot(contains('BLOCKED-TOKEN')));
    },
  );

  test(
    'retry physical scrub after durable migration but failed compaction',
    () async {
      final a = _account('a', url: 'https://nas.example/RETRY-SCRUB-TOKEN');
      await legacyBox([a]);
      vault.values['old:a'] = 'kept-password';
      // Let publication and the legacy tombstone succeed, but make Hive's
      // compaction output fail to open. Obsolete frames still exist on disk.
      final blocker = Directory('${dir.path}/$boxName.hivec');
      vault.afterWrite = () async {
        await blocker.create();
      };
      await restart();
      expect(await hiveBytes(), contains('RETRY-SCRUB-TOKEN'));
      expect(vault.values['old:a'], 'kept-password');
      final snapshot = store.connections.single;
      expect((await store.accessForEdit(snapshot))?.$2, 'kept-password');
      vault.afterWrite = null;
      await blocker.delete();
      await store.remove('missing'); // regular operation can finish cleanup
      final (full, password) = await store.access(snapshot);
      expect(full.fullFields, a.fullFields);
      expect(password, 'kept-password');
      expect(await hiveBytes(), isNot(contains('RETRY-SCRUB-TOKEN')));
      expect(vault.values, hasLength(1));
    },
  );

  for (final onlyCompactionFile in [false, true]) {
    test(
      'scrub deleted-only v1 frames, hivec-only=$onlyCompactionFile',
      () async {
        final a = _account(
          'deleted',
          url: 'https://nas.example/DELETED-PATH-TOKEN',
        );
        final box = await legacyBox([a]);
        if (onlyCompactionFile) {
          await box.delete('state'); // no live state at all
        } else {
          await box.put('state', {
            'accounts': [],
            'retired': [a.id],
            'garbage': [],
          });
        }
        await Hive.close();
        final file = File('${dir.path}/$boxName.hive');
        if (onlyCompactionFile) {
          await file.rename('${file.path}c');
        } else {
          await file.copy('${file.path}c'); // abandoned compaction next to main
        }
        expect(await hiveBytes(), contains('DELETED-PATH-TOKEN'));
        await restart();
        expect(store.connections, isEmpty);
        expect(await hiveBytes(), isNot(contains('DELETED-PATH-TOKEN')));
        expect(vault.reads, isEmpty);
        if (!onlyCompactionFile) {
          await expectLater(store.add(a, 'late'), throwsStateError);
        }
      },
    );
  }
}
