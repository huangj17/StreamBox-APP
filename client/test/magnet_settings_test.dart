import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/magnet/magnet_settings.dart';

void main() {
  group('MagnetSettings', () {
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
