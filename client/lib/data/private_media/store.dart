import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart' show mapEquals;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hive/hive.dart';

import '../local/storage_key.dart';
import 'models.dart';

part 'store_history.dart';

/// The new slot may already own the account, but the durable pointer could
/// not be verified. Neither server session may be logged out on this result.
class PrivateCommitUncertain implements Exception {
  const PrivateCommitUncertain();
  @override
  String toString() => '无法确认凭证是否已保存，请重新打开应用';
}

Future<Box<Map>> _openPrivateBox() => Hive.openBox<Map>('private_media_v1');

/// One local identity per connection. Never recycle an ID: a player may still
/// deliver a checkpoint after the account that opened it was disconnected.
class PrivateStore {
  PrivateStore({
    Future<Box<Map>> Function() openBox = _openPrivateBox,
    FlutterSecureStorage secureStorage = const FlutterSecureStorage(
      aOptions: AndroidOptions(resetOnError: false),
      iOptions: IOSOptions(
        accountName: 'com.streambox.streambox.private-media',
        accessibility: KeychainAccessibility.unlocked_this_device,
      ),
      // Desktop builds are also distributed ad-hoc signed. The login keychain
      // works there without an Apple developer team or provisioning profile.
      mOptions: MacOsOptions(
        accountName: 'com.streambox.streambox.private-media',
        usesDataProtectionKeychain: false,
      ),
    ),
  }) : _openBox = openBox,
       _secrets = secureStorage;

  final Future<Box<Map>> Function() _openBox;
  final FlutterSecureStorage _secrets;
  Box<Map>? _box;
  Map<String, _Account> _accounts = {};
  Set<String> _retired = {}, _garbage = {};
  bool _scrubbed = false;
  bool _needsReopen = false, _hasModernState = false;
  _Publication? _inDoubt;
  String? _active;
  Future<void> _tail = Future.value();
  _Checkpoint? _queued;
  int _historyOrder = 0;
  bool _hasInlineHistory = false;

  static String newId() {
    final random = Random.secure();
    return base64UrlEncode(List.generate(18, (_) => random.nextInt(256)));
  }

  static bool sameAccount(PrivateConnection a, PrivateConnection b) =>
      a.kind == b.kind &&
      privateApiRoot(a.kind, a.base) == privateApiRoot(b.kind, b.base) &&
      a.username == b.username &&
      a.userId == b.userId;

  // User-entered LAN hosts are valid. Never persist embedded passwords,
  // bearer query parameters or fragments as ordinary connection metadata.
  static bool validBase(Uri uri) {
    try {
      return (uri.scheme == 'https' || uri.scheme == 'http') &&
          uri.hasAuthority &&
          uri.host.isNotEmpty &&
          !uri.authority.contains('@') &&
          !uri.hasQuery &&
          !uri.hasFragment &&
          uri.port > 0 &&
          uri.port <= 65535;
    } on FormatException {
      return false;
    }
  }

  List<PrivateConnection> get connections =>
      List.unmodifiable(_accounts.values.map((e) => e.connection));
  String? get activeId => _active;
  List<PrivateItem> history(String id) =>
      List.unmodifiable(_accounts[id]?.history ?? const <PrivateItem>[]);
  List<PrivateItem> favorites(String id) =>
      List.unmodifiable(_accounts[id]?.favorites ?? const <PrivateItem>[]);

  // Serialize reads of credentials as well as mutations. A failed operation
  // must not poison the queue or expose Hive's optimistic (not durable) puts.
  Future<T> _run<T>(Future<T> Function() body, {_Checkpoint? checkpoint}) {
    // Only adjacent checkpoints can merge. Selection, removal and credential
    // operations must always observe the writes queued before them.
    _queued = checkpoint;
    final result = _tail.then((_) async {
      if (identical(_queued, checkpoint)) _queued = null;
      // Never use stale garbage/metadata after an unreadable publication.
      // If the failure was temporary, recover before the next operation.
      if (_needsReopen) await _load();
      return body();
    });
    _tail = result.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    return result;
  }

  Future<void> init() async {
    await _run(() async {
      if (_box == null) await _load();
      // Never rewrite the old frame, even to journal a new slot. It remains
      // the recovery copy for any users whose vault has not yet been unlocked.
      if (!_hasModernState || _hasInlineHistory) {
        await _commit(_accounts, _active);
      }
    });
    // On a normal launch this does no vault I/O. During an upgrade a locked
    // or interactive platform keychain must not hold up the public catalog.
    // The operation itself stays serialized and is NOT cancelled on timeout.
    await _run(
      _maintain,
    ).timeout(const Duration(milliseconds: 250), onTimeout: () {});
  }

  Future<Map?> _load() async {
    final box = await _openBox();
    try {
      // Flush the newly reopened file before treating its pointer as durable.
      await box.flush();
      final modern = box.get('state2');
      if (_hasModernState && modern == null) {
        throw StateError('无法确认本机连接数据');
      }
      final data = modern ?? box.get('state') ?? const {};
      final accounts = <String, _Account>{};
      final pending = _inDoubt;
      for (final m in (data['accounts'] as List? ?? const []).cast<Map>()) {
        final a = _Account.fromMap(m, legacy: modern == null);
        final id = a.connection.id;
        // A failed save must leave the *same* snapshot editable. Conversely
        // even a password-only committed rotation must retire the old snapshot.
        final known = pending?.next.slot == a.slot
            ? pending!.next
            : _accounts[id];
        accounts[id] =
            known != null && known.slot == a.slot && known.connection.id == id
            ? known.withRecords(a.history, a.favorites)
            : a;
      }
      final garbage = Set<String>.from(data['garbage'] ?? const []);
      if (accounts.values.any((a) => garbage.contains(a.slot))) {
        throw StateError('无法确认本机凭证归属');
      }
      if (pending != null) {
        final old = pending.old, next = pending.next;
        final owner = accounts[next.connection.id]?.slot;
        final published =
            owner == next.slot &&
            (old == null || !accounts.values.any((a) => a.slot == old.slot));
        final staged =
            garbage.contains(next.slot) &&
            (old == null || accounts[old.connection.id]?.slot == old.slot) &&
            (old?.connection.id == next.connection.id || owner == null);
        if (!published && !staged) throw StateError('无法确认本机凭证归属');
      }
      final active = data['active'] as String?;
      final retired = Set<String>.from(data['retired'] ?? const []);
      final inline = accounts.values.any((a) => a.history.isNotEmpty);
      _historyOrder = await _restoreHistory(box, accounts);
      _hasInlineHistory = inline;
      _accounts = accounts;
      _active = accounts.containsKey(active) ? active : null;
      _retired = retired;
      _garbage = garbage;
      _scrubbed = modern?['scrubbed'] == true;
      _hasModernState = modern != null;
      _box = box;
      _needsReopen = false;
      _inDoubt = null;
      return modern;
    } catch (_) {
      await _invalidate(box);
      rethrow;
    }
  }

  _Account _current(PrivateConnection snapshot) {
    final a = _accounts[snapshot.id];
    if (_box?.isOpen != true ||
        a == null ||
        !identical(a.connection, snapshot)) {
      throw StateError('连接已变更，请重新打开');
    }
    return a;
  }

  /// Also works when a vault slot was lost and the user re-enters the URL.
  /// Never compare a real endpoint to the origin-only display snapshot.
  bool matchesAccount(PrivateConnection snapshot, PrivateConnection candidate) {
    final a = _current(snapshot);
    return snapshot.kind == candidate.kind &&
        snapshot.username == candidate.username &&
        snapshot.userId == candidate.userId &&
        a.rootId == _rootId(snapshot.id, candidate.kind, candidate.base);
  }

  Future<(PrivateConnection, String)> access(PrivateConnection snapshot) =>
      _run(() => _access(_current(snapshot)));

  Future<String> secret(String id) => _run(() async {
    final a = _accounts[id];
    return a == null ? '' : (await _access(a)).$2;
  });

  Future<(PrivateConnection, String)> _access(_Account a) async {
    final entry = await _entry(a);
    if (entry == null || entry.$2 == null) {
      throw StateError('凭证不可用，请重新认证');
    }
    return (entry.$1, entry.$2!);
  }

  /// Returns a known, full URL even if a legacy password was lost. Null means
  /// the whole envelope is missing: require explicit URL input. Vault errors
  /// (including a locked Keychain) are not treated as missing credentials.
  Future<(PrivateConnection, String?)?> accessForEdit(
    PrivateConnection snapshot,
  ) => _run(() => _entry(_current(snapshot)));

  Future<(PrivateConnection, String?)?> _entry(_Account a) async {
    if (a.legacy) a = await _migrate(a);
    if (_box?.isOpen != true) throw StateError('私人媒体存储尚未初始化');
    final raw = await _secrets.read(key: a.slot);
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw);
      if (data is Map && data['v'] == _slotVersion && data['base'] is String) {
        final base = Uri.parse(data['base']);
        final secret = data['secret'];
        if (validBase(base) &&
            a.rootId == _rootId(a.connection.id, a.connection.kind, base) &&
            data.containsKey('secret') &&
            (secret == null || secret is String)) {
          return (_withBase(a.connection, base), secret as String?);
        }
      }
    } on FormatException {
      // Do not surface the parser's source string: it may contain a token.
    }
    throw StateError('凭证数据无效，请重新认证');
  }

  Future<void> select(String? id) => _run(() async {
    if (id != null && !_accounts.containsKey(id)) throw StateError('连接已断开');
    if (_active != id) await _commit(_accounts, id);
  });

  Future<void> add(PrivateConnection c, String secret) =>
      _run(() => _save(_accounts[c.id], c, secret));

  /// Compare-and-swap used by the login form: a late login cannot resurrect
  /// a disconnected connection or undo a newer credential rotation.
  Future<void> replace(
    PrivateConnection expected,
    PrivateConnection c,
    String secret,
  ) => _run(() async {
    await _save(_current(expected), c, secret);
  });

  Future<void> _save(_Account? old, PrivateConnection c, String secret) async {
    if (!validBase(c.base)) throw const FormatException('服务器地址无效');
    if (c.id.isEmpty || _retired.contains(c.id)) throw StateError('连接编号已失效');
    final keep = old != null && old.connection.id == c.id;
    if (keep && !matchesAccount(old.connection, c)) {
      throw StateError('新账号需要独立的连接编号');
    }
    if (!keep && _accounts.containsKey(c.id)) throw StateError('连接编号重复');
    // Only the first add may publish the caller's instance. Every edit gets
    // a fresh generation even if the caller supplies a much older snapshot.
    await _publish(old, old == null ? c : _display(c), c.base, secret);
  }

  Future<_Account> _publish(
    _Account? old,
    PrivateConnection snapshot,
    Uri base,
    String? secret,
  ) async {
    final keep = old != null && old.connection.id == snapshot.id;
    final next = _Account(
      snapshot,
      'streambox.private.${newId()}',
      _rootId(snapshot.id, snapshot.kind, base),
      false,
      keep ? old.history : [],
      keep ? old.favorites : const [],
    );

    // Stage a NEW key, never overwrite a published credential. A crash on
    // either side of the Hive commit thus leaves exactly one published owner.
    await _commit(_accounts, _active, garbage: {..._garbage, next.slot});
    try {
      await _secrets.write(
        key: next.slot,
        value: jsonEncode({
          'v': _slotVersion,
          'base': base.toString(),
          'secret': secret,
        }),
      );
      final accounts = Map.of(_accounts);
      if (old != null && !keep) accounts.remove(old.connection.id);
      accounts[snapshot.id] = next;
      await _commit(
        accounts,
        old != null && _active == old.connection.id ? snapshot.id : _active,
        publication: (old: old, next: next),
        retired: {..._retired, if (old != null && !keep) old.connection.id},
        garbage: {
          ..._garbage.where((s) => s != next.slot),
          if (old != null) old.slot,
        },
      );
      return next;
    } finally {
      await _cleanup();
    }
  }

  Future<_Account> _migrate(_Account a) async {
    final rows = _box?.get('state')?['accounts'] as List?;
    final row = rows
        ?.cast<Map>()
        .where((m) => m['id'] == a.connection.id && m['slot'] == a.slot)
        .firstOrNull;
    if (row == null) throw StateError('旧连接数据不可用');
    final base = Uri.tryParse(row['base'] as String);
    if (base == null ||
        !validBase(base) ||
        _rootId(a.connection.id, a.connection.kind, base) != a.rootId) {
      throw StateError('旧连接地址无效');
    }
    // A definite item-not-found is distinct from an empty WebDAV password
    // and from a thrown vault error. Preserve the full URL for reauthentication.
    final secret = await _secrets.read(key: a.slot);
    return _publish(a, a.connection, base, secret);
  }

  Future<void> _maintain() async {
    for (final a in _accounts.values.where((a) => a.legacy).toList()) {
      if (_box == null) return;
      try {
        await _migrate(a);
      } catch (_) {
        // Retry this user on access / next init; others are independent.
      }
    }
    await _cleanup();
  }

  Future<void> remove(String id) => _run(() async {
    final old = _accounts[id];
    if (old != null) {
      await _commit(
        Map.of(_accounts)..remove(id),
        _active == id ? null : _active,
        retired: {..._retired, id},
        garbage: {..._garbage, old.slot},
      );
    }
    await _cleanup();
  });

  Future<void> checkpoint(String id, PrivateItem item) {
    final pending = _queued;
    if (pending != null && pending.id == id && pending.item.id == item.id) {
      pending.item = item;
      return pending.done;
    }
    final next = _Checkpoint(id, item);
    return next.done = _run(
      () => _writeHistory(id, next.item),
      checkpoint: next,
    );
  }

  Future<void> _writeHistory(String id, PrivateItem item) async {
    final history = _accounts[id]?.history;
    if (history == null) return;
    final box = _box!;
    final atFront = history.isNotEmpty && history.first.id == item.id;
    final fields = item.toMap();
    if (atFront && mapEquals(fields, history.first.toMap())) {
      history[0] = item;
      return;
    }
    final key = _historyKey(id, item.id);
    final row = _historyRow(id, _historyOrder + 1, fields);
    try {
      // Await the backend write, including the final checkpoint. No delayed
      // timer or full-box durability barrier on the playback hot path.
      await box.put(key, row);
    } catch (error, stack) {
      await _invalidate(box);
      try {
        await _load();
        if (mapEquals(_box!.get(key), row)) return;
      } catch (_) {
        // The queue will reopen before the next operation if necessary.
      }
      Error.throwWithStackTrace(error, stack);
    }
    _historyOrder++;
    if (atFront) {
      history[0] = item;
    } else {
      history.removeWhere((i) => i.id == item.id);
      history.insert(0, item);
    }
  }

  Future<void> toggleFavorite(String id, PrivateItem item) => _run(() async {
    final old = _accounts[id];
    if (old == null) return;
    final favorites = old.favorites.where((i) => i.id != item.id).toList();
    if (favorites.length == old.favorites.length) favorites.insert(0, item);
    await _commit({
      ..._accounts,
      id: old.withRecords(old.history, favorites),
    }, _active);
  });

  Future<void> _commit(
    Map<String, _Account> accounts,
    String? active, {
    Set<String>? retired,
    Set<String>? garbage,
    bool? scrubbed,
    _Publication? publication,
  }) async {
    final box = _box;
    if (box == null) throw StateError('私人媒体存储尚未初始化');
    final nextRetired = retired ?? _retired, nextGarbage = garbage ?? _garbage;
    final frame = {
      'accounts': accounts.values.map((a) => a.toMap()).toList(),
      'active': active,
      'retired': nextRetired.toList(),
      'garbage': nextGarbage.toList(),
      'scrubbed': scrubbed ?? _scrubbed,
    };
    final mayPublish = publication != null && box.isOpen;
    try {
      await box.put('state2', frame);
      await box.flush();
    } catch (error, stack) {
      if (mayPublish) _inDoubt = publication;
      await _invalidate(box);
      try {
        final disk = await _load();
        if (publication != null) {
          if (_accounts[publication.next.connection.id]?.slot ==
              publication.next.slot) {
            return;
          }
        } else if (jsonEncode(disk) == jsonEncode(frame)) {
          // Non-publication writes (e.g. the staging journal) can be resumed
          // if the exact frame survived. Hive round-trips map insertion order.
          return;
        }
      } catch (_) {
        if (mayPublish) throw const PrivateCommitUncertain();
        // A staging/maintenance write never publishes a new server token.
      }
      Error.throwWithStackTrace(error, stack);
    }
    _accounts = accounts;
    _active = active;
    _retired = nextRetired;
    _garbage = nextGarbage;
    _scrubbed = scrubbed ?? _scrubbed;
    _hasModernState = true;
    _hasInlineHistory = false;
  }

  Future<void> _invalidate(Box<Map> box) async {
    _box = null;
    _needsReopen = true;
    try {
      await box.close();
    } catch (_) {
      // The next open runs Hive's crash recovery with a fresh file handle.
    }
  }

  Future<void> _cleanup() async {
    final box = _box;
    if (box == null || !_hasModernState) return;
    if (!_scrubbed && !_accounts.values.any((a) => a.legacy)) {
      try {
        await box.delete('state');
        // Also required when the last legacy user was deleted BEFORE the
        // upgrade: an empty/live-safe state says nothing about obsolete frames.
        // Hive recovers or removes its .hivec on open. Publish the completion
        // marker only after compaction, so an interruption retries the scrub.
        await box.compact();
        await box.flush();
        await _commit(_accounts, _active, scrubbed: true);
      } catch (_) {
        // Hive may leave its compaction-scheduled flag set after an I/O
        // error. A retry on that handle can report success without compacting.
        // Keep the durable scrub pending and reopen before retrying.
        if (identical(_box, box)) {
          await _invalidate(box);
          try {
            await _load();
          } catch (_) {
            // Retry on the next private operation; publication already succeeded.
          }
        }
        return;
      }
    }
    if (_box != null) await _collect();
    final current = _box;
    if (current != null && _retired.isNotEmpty) {
      try {
        await _deleteRetiredHistory(current, _retired);
      } catch (_) {
        // Retirement was already published. These rows are unreachable and
        // the durable retired IDs will trigger another cleanup on next init.
        await _invalidate(current);
        try {
          await _load();
        } catch (_) {
          // Retry on the next private operation.
        }
      }
    }
  }

  // Only random, unreachable key names are journaled. If Keychain is locked
  // or the process dies, retry the same idempotent deletions on next launch.
  Future<void> _collect() async {
    final remaining = Set.of(_garbage);
    for (final slot in _garbage) {
      try {
        await _secrets.delete(key: slot);
        remaining.remove(slot);
      } catch (_) {
        // Keep the durable cleanup intent; never republish this key.
      }
    }
    if (remaining.length != _garbage.length) {
      try {
        await _commit(_accounts, _active, garbage: remaining);
      } catch (_) {
        // If only cleanup bookkeeping failed, the user operation still committed.
      }
    }
  }
}

const _slotVersion = 2;
typedef _Publication = ({_Account? old, _Account next});

String _rootId(String id, PrivateKind kind, Uri base) => sha256
    .convert(
      utf8.encode(jsonEncode([id, privateApiRoot(kind, base).toString()])),
    )
    .toString();

PrivateConnection _withBase(PrivateConnection c, Uri base) =>
    PrivateConnection.fromMap({...c.toMap(), 'base': base.toString()});

PrivateConnection _display(PrivateConnection c) =>
    _withBase(c, Uri.parse(c.base.origin));

class _Account {
  const _Account(
    this.connection,
    this.slot,
    this.rootId,
    this.legacy,
    this.history,
    this.favorites,
  );
  final PrivateConnection connection;
  final String slot, rootId;
  final bool legacy;
  final List<PrivateItem> history, favorites;

  _Account withRecords(
    List<PrivateItem> history,
    List<PrivateItem> favorites,
  ) => _Account(connection, slot, rootId, legacy, history, favorites);

  Map<String, dynamic> toMap() => {
    ...connection.toMap(),
    'slot': slot,
    'slotVersion': legacy ? 1 : _slotVersion,
    'rootId': rootId,
    'favorites': favorites.map((i) => i.toMap()).toList(),
  };
  factory _Account.fromMap(Map m, {required bool legacy}) {
    List<PrivateItem> items(String key) => (m[key] as List? ?? const [])
        .cast<Map>()
        .map(PrivateItem.fromMap)
        .toList();
    final c = PrivateConnection.fromMap(m);
    return _Account(
      _display(c),
      m['slot'] as String,
      legacy ? _rootId(c.id, c.kind, c.base) : m['rootId'] as String,
      legacy || m['slotVersion'] == 1,
      items('history'),
      items('favorites'),
    );
  }
}
