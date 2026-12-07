// Run via run.py --jellyfin-auth against its disposable loopback fixture.
import 'dart:io';

import 'package:streambox/data/private_media/adapters.dart';
import 'package:streambox/data/private_media/media_server.dart';
import 'package:streambox/data/private_media/models.dart';

import 'clients.dart' show check;

Future<void> main() async {
  final legacy = PrivateConnection(
    id: 'auth-fixture-library',
    kind: PrivateKind.jellyfin,
    name: 'Isolated fixture',
    base: Uri.parse(
      'http://127.0.0.1:${Platform.environment['SB_FIXTURE_PORT']!}/jellyfin',
    ),
    username: 'streambox',
  );
  // Every draft retains this same local library ID. Restore from the saved
  // fields and token, never from mutable state left inside the login adapter.
  Future<(PrivateConnection, String)> login(String? device) async {
    final draft = PrivateConnection.fromMap({
      ...legacy.toMap(),
      'base': legacy.base.toString(),
      'authDeviceId': ?device,
    });
    final adapter = createPrivateAdapter(draft, '');
    try {
      final (userId, token) = await adapter.login('streambox-fixture-only');
      return (
        PrivateConnection.fromMap({
          ...draft.toMap(),
          'base': draft.base.toString(),
          'userId': userId,
        }),
        token,
      );
    } finally {
      adapter.close();
    }
  }

  Future<void> checkAccess(
    (PrivateConnection, String) saved, {
    bool revoked = false,
  }) async {
    final adapter = createPrivateAdapter(saved.$1, saved.$2);
    try {
      final views = await adapter.browse(null);
      check(
        !revoked && views.any((v) => v.title == 'StreamBox TV'),
        'Unexpected library access',
      );
    } on HttpException catch (e) {
      if (!revoked || !e.message.contains('HTTP 401')) rethrow;
    } finally {
      adapter.close();
    }
  }

  Future<void> logout((PrivateConnection, String) saved) async {
    final adapter = createPrivateAdapter(saved.$1, saved.$2);
    try {
      await (adapter as RevocableMediaSession).logout();
    } finally {
      adapter.close();
    }
  }

  final old = await login(null);
  final trial = await login('auth-fixture-trial');
  await checkAccess(old);
  await checkAccess(trial);
  await logout(trial); // Cancelled/unpublished; must leave the old token live.
  await checkAccess(trial, revoked: true);
  await checkAccess(old);

  final next = await login('auth-fixture-committed');
  await checkAccess(old);
  await checkAccess(next);
  await logout(old); // Protocol side of the successful local commit.
  await checkAccess(old, revoked: true);
  await checkAccess(next);
  await logout(next);
  await checkAccess(next, revoked: true);
}
