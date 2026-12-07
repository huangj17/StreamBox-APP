import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:integration_test/integration_test.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/store.dart';

// Use the real platform credential plugin, without touching saved app profiles.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'native vault round trip, credential rotation and scoped deletion',
    (tester) async {
      final dir = await Directory.systemTemp.createTemp('private-vault-test-');
      Hive.init(dir.path);
      final id = PrivateStore.newId();
      var store = PrivateStore();
      await store.init();
      try {
        final c = PrivateConnection(
          id: id,
          name: 'test',
          kind: PrivateKind.jellyfin,
          base: Uri.parse('https://nas.example/prefix'),
          userId: 'user',
        );
        await store.add(c, 'mock-server-token');
        await store.select(id);
        expect(await store.secret(id), 'mock-server-token');
        await store.replace(c, c, 'rotated-token');
        await Hive.close();
        store = PrivateStore();
        await store.init();
        expect(store.activeId, id);
        expect(await store.secret(id), 'rotated-token');
        await store.remove(id);
        expect(await store.secret(id), '');
        expect(store.activeId, isNull);
      } finally {
        await store.remove(id);
        await Hive.close();
        await dir.delete(recursive: true);
      }
    },
  );
}
