import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hive/hive.dart';
import 'package:streambox/data/magnet/magnet_settings.dart';

void main() {
  group('MagnetSettings', () {
    test('新安装和已有配置默认看完就删，关闭后重启仍保留选择', () async {
      expect(MagnetSettings.memory().deleteAfterPlayback, isTrue);
      final tmp = await Directory.systemTemp.createTemp('magnet_settings_');
      Hive.init(tmp.path);
      addTearDown(() async {
        await Hive.close();
        await tmp.delete(recursive: true);
      });
      final box = await Hive.openBox(MagnetSettings.boxName);
      await box.put('cache_gib', 20);
      final settings = await MagnetSettings.open();
      expect(settings.deleteAfterPlayback, isTrue);
      settings.deleteAfterPlayback = false;
      await box.close();
      final reopened = await MagnetSettings.open();
      expect(reopened.deleteAfterPlayback, isFalse);
      expect(reopened.cacheLimitGiB, 20);
    });

    test('缓存上限默认 10 GB，只接受给定的几档', () {
      final s = MagnetSettings.memory();
      expect(s.cacheLimitGiB, 10);
      expect(s.cacheLimitBytes, 10 << 30);
      s.cacheLimitGiB = 20;
      expect(s.cacheLimitGiB, 20);
      s.cacheLimitGiB = 7;
      expect(s.cacheLimitGiB, 10);
    });

    test('只有 macOS 和 Windows 支持', () {
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      for (final p in TargetPlatform.values) {
        debugDefaultTargetPlatformOverride = p;
        expect(
          MagnetSupport.platformSupported,
          p == TargetPlatform.macOS || p == TargetPlatform.windows,
          reason: p.name,
        );
      }
    });
  });
}
