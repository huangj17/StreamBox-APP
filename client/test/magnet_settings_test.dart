import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/core/network/url_policy.dart';
import 'package:streambox/data/magnet/magnet_settings.dart';

void main() {
  group('UrlPolicy.requireMagnetIndexUrl', () {
    String ok(String raw) => UrlPolicy.requireMagnetIndexUrl(raw).toString();

    test('HTTPS 地址原样接受，去掉末尾斜杠和 /api/v1', () {
      expect(ok('https://video.example'), 'https://video.example');
      expect(ok('https://video.example/'), 'https://video.example');
      expect(ok('https://video.example/api/v1'), 'https://video.example');
      expect(ok('https://video.example/api/v1/'), 'https://video.example');
      expect(ok(' https://video.example/idx/ '), 'https://video.example/idx');
      expect(ok('https://video.example:8443'), 'https://video.example:8443');
    });

    test('本机调试允许 HTTP', () {
      expect(ok('http://localhost:4000'), 'http://localhost:4000');
      expect(ok('http://127.0.0.1:4000/api/v1'), 'http://127.0.0.1:4000');
      expect(ok('http://[::1]:4000'), 'http://[::1]:4000');
    });

    test('拒绝远程 HTTP、局域网、账号密码、查询参数和其他协议', () {
      for (final raw in [
        'http://video.example',
        'https://192.168.1.10',
        'https://10.0.0.2:4000',
        'http://192.168.1.10:4000',
        'https://user:pass@video.example',
        'https://video.example/?token=1',
        'https://video.example/#x',
        'ftp://video.example',
        'video.example',
        '',
      ]) {
        expect(
          () => UrlPolicy.requireMagnetIndexUrl(raw),
          throwsFormatException,
          reason: raw,
        );
      }
    });
  });

  group('MagnetSettings', () {
    test('默认不启用，缓存上限 10 GB；无效地址没有 indexBase', () {
      final s = MagnetSettings.memory();
      expect(s.indexUrl, '');
      expect(s.indexBase, isNull);
      expect(s.enabled, isTrue);
      expect(s.cacheLimitGiB, 10);
      expect(s.cacheLimitBytes, 10 << 30);
      s.indexUrl = 'http://video.example';
      expect(s.indexBase, isNull);
      s.indexUrl = '  https://video.example/api/v1 ';
      expect(s.indexUrl, 'https://video.example/api/v1');
      expect(s.indexBase.toString(), 'https://video.example');
      s.cacheLimitGiB = 7;
      expect(s.cacheLimitGiB, 10);
    });

    test('平台支持、开关打开、地址有效时才启用', () {
      final settings = MagnetSettings.memory()
        ..indexUrl = 'https://video.example';
      ProviderContainer container({required bool supported}) {
        final c = ProviderContainer(
          overrides: [
            magnetSupportedProvider.overrideWithValue(supported),
            magnetSettingsProvider.overrideWith((_) => settings),
          ],
        );
        addTearDown(c.dispose);
        return c;
      }

      final desktop = container(supported: true);
      expect(desktop.read(magnetEnabledProvider), isTrue);
      expect(
        desktop.read(magnetIndexBaseProvider).toString(),
        'https://video.example',
      );
      settings.enabled = false;
      expect(desktop.read(magnetEnabledProvider), isFalse);
      settings.enabled = true;
      settings.indexUrl = 'http://video.example';
      expect(desktop.read(magnetEnabledProvider), isFalse);
      settings.indexUrl = 'https://video.example';
      expect(desktop.read(magnetEnabledProvider), isTrue);

      expect(container(supported: false).read(magnetEnabledProvider), isFalse);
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
