import 'dart:io';
import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/local/danmaku_settings.dart';
import 'package:streambox/data/magnet/magnet_cache.dart';
import 'package:streambox/data/magnet/magnet_providers.dart';
import 'package:streambox/data/magnet/magnet_settings.dart';
import 'package:streambox/data/magnet/magnet_stream_service.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_process.dart';
import 'package:streambox/features/shared/phone_input_sheet.dart';
import 'package:streambox/data/lan/phone_input_server.dart';
import 'package:go_router/go_router.dart';
import 'package:hive/hive.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/local/app_settings_storage.dart';
import 'package:streambox/data/local/player_settings_storage.dart';
import 'package:streambox/data/local/source_storage.dart';
import 'package:streambox/data/models/official_source_catalog.dart';
import 'package:streambox/data/models/site.dart';
import 'package:streambox/data/models/source_config.dart';
import 'package:streambox/data/models/source_health.dart';
import 'package:streambox/data/sources/source_health_checker.dart';
import 'package:streambox/data/sources/source_parser.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/live/providers/live_provider.dart';
import 'package:streambox/features/settings/settings_screen.dart';
import 'package:streambox/features/source/providers/source_library_provider.dart';
import 'package:streambox/features/source/providers/source_provider.dart';
import 'package:streambox/features/source/source_manage_page.dart';
import 'package:streambox/ui/appearance.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/overlays.dart';
import 'package:streambox/ui/root.dart';
import 'package:streambox/ui/shell.dart';

import 'support/fake_live.dart';
import 'support/fake_phone.dart';
import 'support/sb_harness.dart';

const _collection = 'https://config.example/OuonnkiTV/lite.json';
final _sites = [
  const Site(
    key: 'red',
    name: '红牛资源',
    type: 3,
    api: 'https://www.hongniuzy2.com/api.php/provide/vod',
  ),
  const Site(
    key: 'storm',
    name: '暴风资源',
    type: 3,
    api: 'https://storm.example/api.php',
  ),
  for (var i = 0; i < 15; i++)
    Site(
      key: 'extra-$i',
      name: '测试片源 $i',
      type: 3,
      api: 'https://source$i.example/api.php',
    ),
];

void main() {
  late Directory temp;
  late SourceStorage storage;
  late AppSettingsStorage appSettings;
  late PlayerSettingsStorage playerSettings;
  late _Library library;
  FakePhoneSession? phone;
  late _Health health;
  late Dio dio;
  late FakeLiveStorage liveStorage;
  late FakeLiveRepository liveRepository;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('settings-tv-');
    Hive.init(temp.path);
    storage = SourceStorage();
    await storage.init();
    // 设置项用内存存储：界面操作在测试的假时钟里写 Hive，写入永远等不到完成
    appSettings = _MemoryAppSettings();
    playerSettings = _MemoryPlayerSettings();
    dio = Dio();
    library = _Library(
      storage,
      SourceParser(dio),
      SourceLibrary(
        groups: {
          SourceStorage.officialUrl: SourceGroup(
            url: SourceStorage.officialUrl,
            config: SourceConfig(sites: _sites.take(2).toList()),
          ),
          _collection: SourceGroup(
            url: _collection,
            config: SourceConfig(sites: _sites.skip(2).toList()),
          ),
        },
      ),
    );
    health = _Health()
      ..update({for (final site in _sites) site.api: SourceHealth.available()});
    liveStorage = FakeLiveStorage();
    liveRepository = FakeLiveRepository()
      ..catalogResponse = (() async => liveTestCatalog());
  });

  tearDown(() async {
    dio.close(force: true);
    await Hive.close();
    await temp.delete(recursive: true);
  });

  /// 设置页依赖的存储 + 封面不联网。[persistLook] 时外观走真实存储（测试保存），
  /// 否则固定为「均衡」（测试主机自动档是「完整」，背景动画不会停）。
  List<Override> overrides({bool persistLook = false}) => [
    appSettingsStorageProvider.overrideWithValue(appSettings),
    playerSettingsStorageProvider.overrideWithValue(playerSettings),
    sourceLibraryProvider.overrideWith((ref) => library),
    sourceHealthProvider.overrideWith((ref) => health),
    coverResolverProvider.overrideWithValue(SbNoCover()),
    liveStorageProvider.overrideWithValue(liveStorage),
    liveRepositoryProvider.overrideWithValue(liveRepository),
    phoneInputStarterProvider.overrideWithValue(
      (kind) async => phone = FakePhoneSession(kind),
    ),
    if (!persistLook)
      appearanceProvider.overrideWith(
        (ref) => AppearanceNotifier(null)..setFx(FxSetting.mid),
      ),
  ];

  Future<void> pumpPage(
    WidgetTester tester, {
    Size size = const Size(1280, 720),
    bool settings = true,
    double textScale = 1,
    bool persistLook = false,
    bool privateSources = false,
    List<Override> extra = const [],
  }) async {
    useTvScreen(tester, size: size);
    if (persistLook) appSettings.fx = FxSetting.mid.name;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...overrides(persistLook: persistLook),
          ...extra,
        ],
        child: MaterialApp(
          theme: AppTheme.dark,
          debugShowCheckedModeBanner: false,
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            // 手机宽度按手机画布缩放（单列布局），其余按电视 1920×1080 画布
            child: SbRoot(
              startHint: false,
              mobile: size.width < 900,
              child: child!,
            ),
          ),
          home: settings
              ? SettingsScreen(privateSources: privateSources)
              : const SourceManagePage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> key(WidgetTester tester, LogicalKeyboardKey key) async {
    await tester.sendKeyEvent(key);
    await tester.pumpAndSettle();
  }

  String? focus() => FocusManager.instance.primaryFocus?.debugLabel;

  /// 连按方向键直到焦点落在 [label] 上（最多 [max] 次）
  Future<void> moveTo(
    WidgetTester tester,
    LogicalKeyboardKey direction,
    String label, {
    int max = 8,
  }) async {
    for (var i = 0; i < max && focus() != label; i++) {
      await key(tester, direction);
    }
    expect(focus(), label);
  }

  /// 从左栏进入配置源：先落在「公共片源」分页，再按下键走到当前配置源分组
  Future<void> enterGroups(WidgetTester tester) async {
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'source-tab-public');
    for (var i = 0; i < 6; i++) {
      if (focus()?.startsWith('source-action-') ?? false) break;
      await key(tester, LogicalKeyboardKey.arrowDown);
    }
  }

  /// 在左栏分区上停留超过 400ms
  Future<void> dwell(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 450));
    await tester.pumpAndSettle();
  }

  bool hasFocusOn(WidgetTester tester, String text) =>
      Focus.of(tester.element(find.text(text).first)).hasPrimaryFocus;

  void expectFocusedRowVisible() {
    final context = FocusManager.instance.primaryFocus!.context!;
    final row = context.findRenderObject()! as RenderBox;
    final viewport =
        Scrollable.of(context).context.findRenderObject()! as RenderBox;
    final top = row.localToGlobal(Offset.zero, ancestor: viewport).dy;
    expect(top, greaterThanOrEqualTo(0));
    expect(top + row.size.height, lessThanOrEqualTo(viewport.size.height));
  }

  final siteSheet = find.byKey(const ValueKey('source-site-sheet'));
  final syncSheet = find.byKey(const ValueKey('source-sync-sheet'));

  // ─────────────────────────── 设置窗口：分区与焦点 ───────────────────────────

  testWidgets('TV: 左栏停留 400ms 切换分区，焦点留在左栏', (tester) async {
    await pumpPage(tester);
    expect(focus(), 'settings-nav-source');
    expect(find.text('首页片源'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 200));
    // 还没停够：内容不变
    expect(focus(), 'settings-nav-live');
    expect(find.text('首页片源'), findsOneWidget);
    expect(find.text('添加订阅'), findsNothing);
    await dwell(tester);
    expect(focus(), 'settings-nav-live');
    expect(find.text('添加订阅'), findsOneWidget);
    expect(find.text('首页片源'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await dwell(tester);
    expect(focus(), 'settings-nav-player');
    expect(find.text('硬件解码'), findsOneWidget);
    expect(find.text('添加订阅'), findsNothing);
    // 快速划过的分区不会切换
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 100));
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump(const Duration(milliseconds: 100));
    expect(focus(), 'settings-nav-cover');
    expect(find.text('硬件解码'), findsOneWidget);
    await dwell(tester);
    expect(find.text('TMDB API Key'), findsOneWidget);
    expect(find.text('玻璃材质'), findsNothing);
    // 最后一项按下键原地回弹
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'settings-nav-about');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 左右键在两栏之间移动，回到内容时恢复上次位置', (tester) async {
    await pumpPage(tester);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowDown);
    // OK 立即切换分区
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'settings-nav-player');
    expect(find.text('硬件解码'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'hwdec-toggle');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'speed-row');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'settings-nav-player');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'speed-row');
    // 返回键：内容 → 左栏当前分区
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'settings-nav-player');
    // 直接在别的分区上按右键：先切过去，再进入内容第一项
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('玻璃材质'), findsOneWidget);
    expect(focus(), 'look-glass');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'settings-nav-look');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 直播源单独一个分区，在设置里切换订阅不离开设置', (tester) async {
    await pumpPage(tester);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-live');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'live:add');
    // 设置里没有「返回直播」；订阅来自直播源（打开时同步一次直播配置）
    expect(find.text('返回直播'), findsNothing);
    expect(liveRepository.catalogTokens, hasLength(1));
    expect(find.text(liveTestRecommendation.name), findsOneWidget);
    expect(liveStorage.selection, liveTestSubscriptions.first.url);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'live:use:0');
    await key(tester, LogicalKeyboardKey.select);
    expect(liveStorage.selection, liveTestRecommendation.url);
    // 只切换订阅，留在设置里
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(focus(), 'live:use:0');
    expect(find.text('当前订阅'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'settings-nav-live');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 播放分区的开关和默认速度立即保存', (tester) async {
    await pumpPage(tester);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-player');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'hwdec-toggle');
    expect(playerSettings.hardwareDecode, isTrue);
    await key(tester, LogicalKeyboardKey.select);
    expect(playerSettings.hardwareDecode, isFalse);
    expect(focus(), 'hwdec-toggle');
    await key(tester, LogicalKeyboardKey.select);
    expect(playerSettings.hardwareDecode, isTrue);
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    // 选择浮层：焦点落在当前值上
    expect(focus(), 'speed-1.0×');
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'speed-1.5×');
    await key(tester, LogicalKeyboardKey.select);
    expect(playerSettings.defaultSpeed, 1.5);
    expect(focus(), 'speed-row');
    expect(find.text('speed-1.5×'), findsNothing);
    // 返回键关闭浮层，不改值
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowUp);
    await key(tester, LogicalKeyboardKey.escape);
    expect(playerSettings.defaultSpeed, 1.5);
    expect(focus(), 'speed-row');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 自动下一集、跳过片头和直播上键换台立即保存', (tester) async {
    await pumpPage(tester);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-player');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'hwdec-toggle');
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'auto-next-toggle');
    expect(playerSettings.autoNext, isTrue);
    await key(tester, LogicalKeyboardKey.select);
    expect(playerSettings.autoNext, isFalse);
    expect(focus(), 'auto-next-toggle');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'skip-intro-toggle');
    await key(tester, LogicalKeyboardKey.select);
    expect(playerSettings.skipIntro, isFalse);
    // 「弹幕」分组
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'danmaku-server');
    // 「直播」分组：上键换台方向
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'live-up-row');
    expect(focus(), 'live-up-row');
    expect(find.text('上一台'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'live-up-上一台');
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'live-up-下一台');
    await key(tester, LogicalKeyboardKey.select);
    expect(playerSettings.liveUpNext, isTrue);
    expect(focus(), 'live-up-row');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 外观设置立即生效并保存', (tester) async {
    await pumpPage(tester, persistLook: true);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-look');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'look-glass');
    final page = find.byType(SettingsScreen);
    final container = ProviderScope.containerOf(tester.element(page));
    expect(SbAppearance.of(tester.element(page)).glass, GlassMaterial.std);

    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'glass-标准');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'look-glass');
    expect(container.read(appearanceProvider).glass, GlassMaterial.frost);
    expect(SbAppearance.of(tester.element(page)).glass, GlassMaterial.frost);
    expect(appSettings.glass, 'frost');

    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'look-fx');
    expect(find.text(FxTier.mid.desc), findsOneWidget);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'fx-均衡');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await key(tester, LogicalKeyboardKey.select);
    expect(container.read(appearanceProvider).fx, FxSetting.lite);
    expect(SbAppearance.of(tester.element(page)).tier, FxTier.lite);
    expect(appSettings.fx, 'lite');
    // 副标题跟着当前档位变
    expect(find.text(FxTier.lite.desc), findsOneWidget);

    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'look-reduce');
    await key(tester, LogicalKeyboardKey.select);
    expect(SbAppearance.of(tester.element(page)).reduceMotion, isTrue);
    expect(appSettings.reduceMotion, isTrue);
    expect(focus(), 'look-reduce');

    // 重新读取存储：三项都保留
    final restored = AppearanceNotifier(appSettings).state;
    expect(restored.glass, GlassMaterial.frost);
    expect(restored.fx, FxSetting.lite);
    expect(restored.reduceMotion, isTrue);
    await key(tester, LogicalKeyboardKey.select);
    expect(appSettings.reduceMotion, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: TMDB Key 在浮层里填写，完成后保存并回到这一行', (tester) async {
    await pumpPage(tester);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-cover');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'tmdb-key');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'tmdb-key-input');
    await tester.enterText(find.byType(TextField), 'abcd1234');
    await tester.pumpAndSettle();
    expect(appSettings.tmdbApiKey, 'abcd1234');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'tmdb-key-done');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'tmdb-key');
    expect(find.text('已填写 · 尾号 1234'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 弹幕服务器在浮层里填写，上下键在输入框之间走，完成后回到这一行', (tester) async {
    await pumpPage(tester);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-player');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'danmaku-server');
    expect(find.text('未设置 · 私人服务器装了弹幕插件时不用填'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'danmaku-url-input');
    await tester.enterText(
      find.byType(TextField).first,
      '192.168.1.10:9321/87654321',
    );
    await tester.pumpAndSettle();
    final page = find.byType(SettingsScreen);
    final danmaku = ProviderScope.containerOf(
      tester.element(page),
    ).read(danmakuSettingsProvider);
    expect(
      danmaku.server!.base.toString(),
      'http://192.168.1.10:9321/87654321',
    );
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'danmaku-appid-input');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'danmaku-secret-input');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'danmaku-done');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'danmaku-server');
    // 只显示主机和端口，不把地址里的 TOKEN 露出来
    expect(find.text('192.168.1.10:9321'), findsOneWidget);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'danmaku-toggle');
    await key(tester, LogicalKeyboardKey.select);
    expect(danmaku.enabled, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 磁力分组默认不显示（只在电脑上有）', (tester) async {
    await pumpPage(tester);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-player');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(find.text('磁力'), findsNothing);
    expect(find.text('索引服务器'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('电脑: 磁力索引地址在浮层里填写，没填地址时开关不可用', (tester) async {
    final magnet = MagnetSettings.memory();
    await pumpPage(
      tester,
      extra: [
        magnetSupportedProvider.overrideWithValue(true),
        magnetSettingsProvider.overrideWith((_) => magnet),
      ],
    );
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-player');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'magnet-index', max: 12);
    expect(find.text('未设置 · 填好后详情页会显示磁力资源'), findsOneWidget);
    expect(find.text('先填写索引服务器'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'magnet-index-input');
    await tester.enterText(
      find.byType(TextField).first,
      'http://video.example',
    );
    await tester.pumpAndSettle();
    expect(find.text('索引服务器必须使用 HTTPS；仅本机地址允许 HTTP'), findsOneWidget);
    expect(magnet.indexBase, isNull);
    await tester.enterText(
      find.byType(TextField).first,
      'https://video.example/api/v1/',
    );
    await tester.pumpAndSettle();
    expect(magnet.indexBase.toString(), 'https://video.example');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'magnet-index-done');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'magnet-index');
    expect(find.text('video.example'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'magnet-toggle');
    expect(magnet.enabled, isTrue);
    await key(tester, LogicalKeyboardKey.select);
    expect(magnet.enabled, isFalse);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'magnet-cache-limit');
    await key(tester, LogicalKeyboardKey.select);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'magnet-cache-20 GB');
    await key(tester, LogicalKeyboardKey.select);
    expect(magnet.cacheLimitGiB, 20);
    expect(focus(), 'magnet-cache-limit');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('电脑: 磁力缓存显示占用，播放中不清空，确认后清空', (tester) async {
    final service = _FakeMagnetService();
    addTearDown(() => SbToast.current.value = null);
    var size = 3 << 30;
    await pumpPage(
      tester,
      extra: [
        magnetSupportedProvider.overrideWithValue(true),
        magnetSettingsProvider.overrideWith((_) => MagnetSettings.memory()),
        magnetStreamServiceProvider.overrideWithValue(service),
        magnetCacheSizeProvider.overrideWith((ref) async => size),
      ],
    );
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-player');
    await key(tester, LogicalKeyboardKey.arrowRight);
    await moveTo(
      tester,
      LogicalKeyboardKey.arrowDown,
      'magnet-cache-clear',
      max: 14,
    );
    expect(find.text('已占用 3.0 GB'), findsOneWidget);

    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('清空磁力缓存？'), findsOneWidget);
    expect(focus(), 'confirm-cancel');
    await key(tester, LogicalKeyboardKey.select);
    expect(service.clears, 0);
    expect(focus(), 'magnet-cache-clear');

    await key(tester, LogicalKeyboardKey.select);
    await moveTo(tester, LogicalKeyboardKey.arrowRight, 'confirm-ok');
    await key(tester, LogicalKeyboardKey.select);
    expect(service.clears, 1);
    expect(SbToast.current.value?.message, '正在播放磁力资源，退出播放后再清空');

    service.busy = false;
    size = 0;
    await key(tester, LogicalKeyboardKey.select);
    await moveTo(tester, LogicalKeyboardKey.arrowRight, 'confirm-ok');
    await key(tester, LogicalKeyboardKey.select);
    expect(service.clears, 2);
    expect(SbToast.current.value?.message, '磁力缓存已清空');
    expect(find.text('没有缓存'), findsOneWidget);
    SbToast.current.value = null;
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desktop: 点击左栏立即切换分区，焦点在选中项上', (tester) async {
    await pumpPage(tester);
    await tester.tap(find.text('封面补全'));
    await tester.pumpAndSettle();
    expect(focus(), 'settings-nav-cover');
    expect(find.text('TMDB API Key'), findsOneWidget);
    await tester.tap(find.text('封面补全').first);
    await tester.pumpAndSettle();
    expect(focus(), 'settings-nav-cover');
    expect(find.text('TMDB API Key'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('外壳里：内容 → 左栏 → 导航，导航按下键回到选中的分区', (tester) async {
    useTvScreen(tester, size: const Size(1280, 720));
    final router = GoRouter(
      initialLocation: '/settings',
      routes: [
        ShellRoute(
          pageBuilder: (context, state, child) => sbPage(
            state,
            SbShell(location: state.uri.path, child: child),
            name: 'shell',
          ),
          routes: [
            GoRoute(
              path: '/',
              pageBuilder: (_, state) =>
                  sbSectionPage(state, const Scaffold(body: Text('首页内容'))),
            ),
            GoRoute(
              path: '/settings',
              pageBuilder: (_, state) =>
                  sbSectionPage(state, const SettingsScreen()),
            ),
          ],
        ),
      ],
    );
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: sbTestApp(router: router),
      ),
    );
    await tester.pumpAndSettle();
    expect(focus(), 'settings-nav-source');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'source-tab-public');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'settings-nav-source');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'nav-settings');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'settings-nav-source');
    // 切到「外观」后从导航下来仍落在外观上
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'settings-nav-look');
    await dwell(tester);
    expect(find.text('玻璃材质'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'nav-settings');
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'settings-nav-look');
    // 系统返回键走同一条路
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'look-glass');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focus(), 'settings-nav-look');
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.escape);
    expect(find.text('首页内容'), findsOneWidget);
    expect(find.byType(SettingsScreen), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('compact: 选择封面补全进入内容，系统返回回到分区列表', (tester) async {
    await pumpPage(tester, size: const Size(390, 844));
    await tester.tap(find.text('封面补全'));
    await tester.pumpAndSettle();
    expect(focus(), 'tmdb-key');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(focus(), 'settings-nav-cover');
    expect(find.text('TMDB API Key'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'compact settings: system back returns to the selected menu item',
    (tester) async {
      await pumpPage(tester, size: const Size(390, 844), textScale: 1.3);
      await tester.tap(find.text('配置源'));
      await tester.pumpAndSettle();
      expect(find.text('首页片源'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('首页片源'), findsNothing);
      expect(focus(), 'settings-nav-source');
      // 返回按钮同样回到列表
      await tester.tap(find.text('外观'));
      await tester.pumpAndSettle();
      expect(find.text('玻璃材质'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.arrow_back_rounded));
      await tester.pumpAndSettle();
      expect(find.text('玻璃材质'), findsNothing);
      expect(focus(), 'settings-nav-look');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  // ─────────────────────────── 配置源 ───────────────────────────

  testWidgets('TV: 命名配置源可用遥控器逐组切换，管理后恢复片源焦点', (tester) async {
    library.replace(
      SourceLibrary(
        groups: {
          SourceStorage.officialUrl: SourceGroup(
            url: SourceStorage.officialUrl,
            title: '默认片源',
            config: SourceConfig(sites: _sites.take(2).toList()),
          ),
          _collection: SourceGroup(
            url: _collection,
            title: '第三方片源',
            config: SourceConfig(sites: _sites.skip(2).toList()),
          ),
        },
      ),
    );
    await pumpPage(tester);
    expect(find.text('全部片源'), findsNothing);
    expect(find.text('默认片源'), findsOneWidget);
    expect(find.text('第三方片源'), findsOneWidget);
    expect(find.text('2 个片源'), findsOneWidget);
    expect(find.text('测试片源 0'), findsNothing);
    await enterGroups(tester);
    expect(focus(), 'source-action-默认片源');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('2 个片源'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'source-action-第三方片源');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('15 个片源'), findsOneWidget);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-extra-0');
    expectFocusedRowVisible();
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('配置来源：第三方片源'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'source-row-extra-0');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'settings-nav-source');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('desktop: 仅含 Android 片源的配置显示平台说明，保留更新操作', (tester) async {
    SourceLibrary withError(String? error) => SourceLibrary(
      groups: {
        _collection: SourceGroup(
          url: _collection,
          title: '第三方片源',
          config: SourceConfig.fromJson({
            'spider': 'https://plugin.example/plugin.jar',
            'sites': [
              {
                'key': 'jar',
                'name': 'Android 片源',
                'api': 'csp_Test',
                'type': 3,
              },
            ],
          }, configUrl: _collection),
          error: error,
        ),
      },
    );
    library.replace(withError(null));
    await pumpPage(tester, settings: false);
    expect(find.text('第三方片源'), findsOneWidget);
    expect(find.text('此配置的片源仅支持 Android 手机和 Android TV'), findsOneWidget);
    expect(find.text('0 个片源'), findsOneWidget);
    expect(find.byKey(const ValueKey('source-refresh')), findsOneWidget);

    // 更新失败时报错和平台说明都在：只看报错会以为片源是因为网络才没了
    const failed = '更新失败，保留已保存的片源：无法解析域名 config.example，请检查网络后重试';
    library.replace(withError(failed));
    await tester.pumpAndSettle();
    expect(find.text(failed), findsOneWidget);
    expect(find.text('此配置的片源仅支持 Android 手机和 Android TV'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('TV: 后台重排分组后保持选中组和焦点，侧栏重新进入仍回到该组', (tester) async {
    final original = library.state.groups;
    await pumpPage(tester);
    await enterGroups(tester);
    await key(tester, LogicalKeyboardKey.select);
    library.replace(
      library.state.copyWith(
        groups: {
          _collection: original[_collection]!,
          SourceStorage.officialUrl: original[SourceStorage.officialUrl]!,
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(hasFocusOn(tester, '官方片源'), isTrue);
    expect(find.text('2 个片源'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('15 个片源'), findsOneWidget);
    library.replace(library.state.copyWith(groups: original));
    await tester.pumpAndSettle();
    expect(hasFocusOn(tester, 'OuonnkiTV Lite'), isTrue);
    await key(tester, LogicalKeyboardKey.escape);
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(hasFocusOn(tester, 'OuonnkiTV Lite'), isTrue);
    library.replace(
      library.state.copyWith(
        groups: {
          SourceStorage.officialUrl: original[SourceStorage.officialUrl]!,
        },
      ),
    );
    await tester.pumpAndSettle();
    expect(hasFocusOn(tester, '官方片源'), isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 纯 URL 目录失败只显示错误与重试，更新后恢复配置源焦点', (tester) async {
    library.replace(
      SourceLibrary(
        groups: {_collection: library.state.groups[_collection]!},
        catalogStatus: const SourceGroup(
          url: SourceStorage.officialUrl,
          config: SourceConfig(sites: []),
          error: '更新失败，保留上次成功配置',
        ),
      ),
    );
    library.pendingOfficialUpdate = Completer<void>();
    await pumpPage(tester);
    expect(find.text('官方片源'), findsNothing);
    expect(find.textContaining('配置目录：更新失败'), findsOneWidget);
    await enterGroups(tester);
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'source-catalog-retry');
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('正在更新目录…'), findsOneWidget);
    expect(focus(), 'source-catalog-retry');
    library.pendingOfficialUpdate!.complete();
    await tester.pumpAndSettle();
    expect(library.state.groups.keys, [_collection]);
    expect(find.textContaining('配置目录：'), findsNothing);
    expect(hasFocusOn(tester, 'OuonnkiTV Lite'), isTrue);
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'settings-nav-source');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final width in [320.0, 390.0]) {
    testWidgets('手机纯 URL 目录失败可重试，放大字体无溢出：$width', (tester) async {
      library.replace(
        SourceLibrary(
          groups: {_collection: library.state.groups[_collection]!},
          catalogStatus: const SourceGroup(
            url: SourceStorage.officialUrl,
            config: SourceConfig(sites: []),
            error: '更新失败，保留上次成功配置，请检查网络后重试',
          ),
        ),
      );
      await pumpPage(
        tester,
        settings: false,
        size: Size(width, 844),
        textScale: 2,
      );
      expect(find.text('官方片源'), findsNothing);
      final retry = find.text('重试配置目录');
      await tester.ensureVisible(retry);
      await tester.pumpAndSettle();
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(library.officialUpdateRequests, 1);
      expect(library.state.groups.keys, [_collection]);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('TV: 默认仅显示首个配置源，停用共享片源对所有配置生效', (tester) async {
    library.replace(
      SourceLibrary(
        homeIdentity: _sites[1].identity,
        groups: {
          SourceStorage.officialUrl: SourceGroup(
            url: SourceStorage.officialUrl,
            config: SourceConfig(sites: _sites.take(2).toList()),
          ),
          _collection: SourceGroup(
            url: _collection,
            config: SourceConfig(
              sites: [
                _sites.first.copyWith(key: 'duplicate'),
                ..._sites.skip(2),
              ],
            ),
          ),
        },
      ),
    );
    await pumpPage(tester);
    expect(find.text('全部片源'), findsNothing);
    expect(find.text('2 个片源'), findsOneWidget);
    expect(find.byKey(ValueKey(_sites.first.identity)), findsOneWidget);
    expect(find.text('来自 2 份配置 · 重复已合并'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-red');
    // OK 直接启用 / 停用（原型 srcToggle）
    await tester.runAsync(() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(focus(), 'source-row-red');
    expect(
      library.state.activeSites.any((s) => s.identity == _sites.first.identity),
      isFalse,
    );
    await tester.runAsync(() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(
      library.state.activeSites.any((s) => s.identity == _sites.first.identity),
      isTrue,
    );
    // 菜单键打开管理面板
    await key(tester, LogicalKeyboardKey.contextMenu);
    expect(find.text('配置来源：官方片源、OuonnkiTV Lite'), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowDown);
    expect(focus(), 'source-action-启停');
    await tester.runAsync(() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(
      library.state.activeSites.any((s) => s.identity == _sites.first.identity),
      isFalse,
    );
    await key(tester, LogicalKeyboardKey.gameButtonB);
    expect(focus(), 'source-row-red');
    expect(
      tester
          .widget<SbSwitch>(
            find.descendant(
              of: find.byKey(ValueKey(_sites.first.identity)),
              matching: find.byType(SbSwitch),
            ),
          )
          .value,
      isFalse,
    );
    await tester.runAsync(() => library.remove(_collection));
    await tester.pumpAndSettle();
    expect(library.state.allSites, hasLength(2));
    expect(find.byKey(ValueKey(_sites.first.identity)), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'TV: sidebar, source list, dialog and return keep a continuous focus path',
    (tester) async {
      await pumpPage(tester);
      expect(focus(), 'settings-nav-source');
      expect(
        find.text('http://1.14.171.39/streambox/sources.json'),
        findsNothing,
      );
      expect(find.textContaining('HTTP 未加密'), findsOneWidget);
      await enterGroups(tester);
      expect(focus(), 'source-action-官方片源');
      await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-red');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'source-row-storm');
      await key(tester, LogicalKeyboardKey.contextMenu);
      expect(siteSheet, findsOneWidget);
      expect(focus(), 'source-action-设为首页片源');
      await key(tester, LogicalKeyboardKey.gameButtonB);
      expect(siteSheet, findsNothing);
      expect(focus(), 'source-row-storm');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'settings-nav-source');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'settings-nav-live');
      await key(tester, LogicalKeyboardKey.arrowUp);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'settings-nav-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('TV: 从「管理私人连接」跳过来，还没有私人服务器时焦点落在「新增配置源」', (tester) async {
    await pumpPage(tester, privateSources: true);
    expect(focus(), 'source-tab-add');
    // 用着公共片源，内容仍是公共片源分页
    expect(find.byType(SourceManagePage), findsOneWidget);
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'source-tab-public');
    await key(tester, LogicalKeyboardKey.arrowLeft);
    expect(focus(), 'settings-nav-source');
    // 再次进入按平常的规则落在当前分页上
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'source-tab-public');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('TV: 首页片源行打开选择浮层，选择后立即生效', (tester) async {
    await pumpPage(tester);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-home');
    expect(find.text('红牛资源'), findsNWidgets(2));
    await key(tester, LogicalKeyboardKey.select);
    expect(find.byKey(const ValueKey('home-source-sheet')), findsOneWidget);
    // 已经在配置源里，浮层不再提供「管理私人连接」
    expect(find.byKey(const ValueKey('manage-private')), findsNothing);
    expect(focus(), 'home-source-red');
    await key(tester, LogicalKeyboardKey.arrowDown);
    await tester.runAsync(() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(library.state.homeIdentity, _sites[1].identity);
    expect(find.byKey(const ValueKey('home-source-sheet')), findsNothing);
    expect(focus(), 'source-home');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'TV: array HTTP source stays visible, cannot be activated, and returns focus',
    (tester) async {
      final catalog = OfficialSourceCatalog.fromJson([
        {
          'id': 'http',
          'name': 'HTTP 片源',
          'url': 'http://public.example/api.php',
        },
        {
          'id': 'https',
          'name': 'HTTPS 片源',
          'url': 'https://public.example/api.php',
        },
      ]);
      library.replace(
        SourceLibrary(
          groups: {
            SourceStorage.officialUrl: SourceGroup(
              url: SourceStorage.officialUrl,
              config: catalog.config,
              version: catalog.version,
            ),
          },
        ),
      );
      await pumpPage(tester);
      expect(find.text('暂不兼容'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await moveTo(
        tester,
        LogicalKeyboardKey.arrowDown,
        'source-row-official:http',
      );
      // OK：不能启用的片源原地回弹并说明原因，不打开面板
      await key(tester, LogicalKeyboardKey.select);
      expect(SbToast.current.value?.message, contains('暂不支持'));
      expect(find.text('该接口格式或协议暂不支持'), findsNothing);
      expect(focus(), 'source-row-official:http');
      // 菜单键打开管理面板
      await key(tester, LogicalKeyboardKey.contextMenu);
      expect(find.text('该接口格式或协议暂不支持'), findsOneWidget);
      expect(find.text('暂不支持启用'), findsOneWidget);
      expect(library.state.activeSites.single.name, 'HTTPS 片源');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'source-row-official:http');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'source-row-official:https');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: official update is D-pad reachable and keeps focus through loading and failure',
    (tester) async {
      library.pendingOfficialUpdate = Completer<void>();
      library.refreshError = '更新失败，保留上次成功配置';
      await pumpPage(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-red');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.select);
      expect(library.officialUpdateRequests, 1);
      expect(find.text('更新中…'), findsOneWidget);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.select);
      expect(library.officialUpdateRequests, 1);
      library.pendingOfficialUpdate!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('同步失败，沿用缓存'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'settings-nav-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: uncached official catalog has no built-in rows and can retry with the D-pad',
    (tester) async {
      library.replace(
        const SourceLibrary(
          groups: {
            SourceStorage.officialUrl: SourceGroup(
              url: SourceStorage.officialUrl,
              error: '更新失败，暂无本地缓存：offline',
            ),
          },
        ),
      );
      library.pendingOfficialUpdate = Completer<void>();
      library.refreshError = '更新失败，暂无本地缓存：offline';
      await pumpPage(tester);
      expect(find.text('0 个片源'), findsOneWidget);
      expect(find.text('暴风资源'), findsNothing);
      expect(find.text('红牛资源'), findsNothing);
      expect(find.textContaining('同步失败，暂无缓存'), findsOneWidget);
      expect(find.text('尚未获取官方片源，请选择「立即更新」'), findsOneWidget);

      await enterGroups(tester);
      expect(focus(), 'source-action-官方片源');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'source-sync-details');
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'source-action-检测全部');
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.select);
      expect(library.officialUpdateRequests, 1);
      expect(find.text('正在加载片源…'), findsOneWidget);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.select);
      expect(library.officialUpdateRequests, 1);
      library.pendingOfficialUpdate!.complete();
      await tester.pumpAndSettle();
      expect(find.textContaining('同步失败，暂无缓存'), findsOneWidget);
      expect(find.text('立即更新'), findsOneWidget);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'settings-nav-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: merged Lite is absent and sync details are compact, readable and restore focus',
    (tester) async {
      final catalog = OfficialSourceCatalog.fromJson([
        for (final site in _sites.take(2))
          {'id': site.key, 'name': site.name, 'url': site.api},
      ]);
      await tester.runAsync(() async {
        await storage.add(_collection);
        await storage.cacheConfig(
          _collection,
          SourceConfig(sites: _sites.take(2).toList()),
        );
        await storage.saveOfficialSnapshot(
          OfficialSourceSnapshot(catalog, DateTime(2026, 9, 3, 11, 33)),
        );
        await storage.initDefaultsIfEmpty();
      });
      expect(storage.getAll(), [SourceStorage.officialUrl]);
      library.replace(
        SourceLibrary(
          groups: {
            for (final url in storage.getAll())
              url: SourceGroup(
                url: url,
                config: catalog.config,
                version: catalog.version,
                syncedAt: DateTime(2026, 9, 3, 11, 33),
              ),
          },
        ),
      );
      await pumpPage(tester);
      expect(find.text('OuonnkiTV Lite'), findsNothing);
      expect(find.textContaining('已同步 09-03 11:33 · 自动更新'), findsOneWidget);
      expect(
        tester
            .getSize(find.byKey(const ValueKey('source-sync-summary')))
            .height,
        lessThanOrEqualTo(40),
      );
      expect(find.textContaining('array-'), findsNothing);
      expect(find.textContaining(SourceStorage.officialUrl), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await moveTo(
        tester,
        LogicalKeyboardKey.arrowDown,
        'source-row-official:red',
      );
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.arrowLeft);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'source-sync-details');
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'source-sync-reader');
      expect(find.textContaining(catalog.version), findsOneWidget);
      expect(find.textContaining(SourceStorage.officialUrl), findsOneWidget);
      expect(find.textContaining('被篡改风险'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'source-sync-details');
      await key(tester, LogicalKeyboardKey.select);
      await key(tester, LogicalKeyboardKey.select);
      expect(syncSheet, findsNothing);
      expect(focus(), 'source-sync-details');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'settings-nav-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: verbose sync errors stay in details and scroll with the D-pad without stealing focus',
    (tester) async {
      final error = List.filled(
        30,
        'DioException: Connection reset by peer',
      ).join('\n');
      library.replace(
        SourceLibrary(
          groups: {
            SourceStorage.officialUrl: SourceGroup(
              url: SourceStorage.officialUrl,
              config: SourceConfig(sites: _sites.take(2).toList()),
              error: error,
            ),
          },
        ),
      );
      await pumpPage(tester, size: const Size(960, 540));
      expect(find.textContaining('同步失败，沿用缓存'), findsOneWidget);
      expect(find.textContaining('DioException'), findsNothing);
      await enterGroups(tester);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await moveTo(
        tester,
        LogicalKeyboardKey.arrowLeft,
        'source-sync-details',
        max: 2,
      );
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'source-sync-reader');
      final scroll = tester
          .widget<SingleChildScrollView>(
            find.byKey(const ValueKey('source-sync-scroll')),
          )
          .controller!;
      expect(scroll.position.pixels, 0);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(scroll.position.pixels, greaterThan(0));
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(scroll.position.pixels, 0);
      library.replace(
        library.state.copyWith(enabled: {_sites.first.identity: false}),
      );
      await tester.pumpAndSettle();
      expect(focus(), 'source-sync-reader');
      expect(scroll.position.pixels, 0);
      for (var i = 0; i < 60 && scroll.position.extentAfter > 0; i++) {
        await key(tester, LogicalKeyboardKey.arrowDown);
      }
      expect(scroll.position.extentAfter, 0);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'source-sync-close');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focus(), 'source-sync-reader');
      await key(tester, LogicalKeyboardKey.gameButtonB);
      expect(focus(), 'source-sync-details');
      expect(find.textContaining('DioException'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'compact: sync summary and details remain readable with enlarged text',
    (tester) async {
      await pumpPage(
        tester,
        size: const Size(320, 844),
        settings: false,
        textScale: 1.3,
      );
      await tester.ensureVisible(find.text('同步详情'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('同步详情'));
      await tester.pumpAndSettle();
      expect(syncSheet, findsOneWidget);
      expect(find.textContaining(SourceStorage.officialUrl), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(syncSheet, findsNothing);
      expect(focus(), 'source-sync-details');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: custom source DNS diagnostics support D-pad reading and return focus',
    (tester) async {
      final details = List.filled(
        30,
        'DioException: Failed host lookup: config.example',
      ).join('\n');
      library.replace(
        SourceLibrary(
          groups: {
            _collection: SourceGroup(
              url: _collection,
              error: '加载失败：无法解析域名 config.example，请检查网络后重试',
              errorDetails: details,
            ),
          },
        ),
      );
      await pumpPage(tester, size: const Size(960, 540));
      await enterGroups(tester);
      await key(tester, LogicalKeyboardKey.select);
      expect(find.textContaining('无法解析域名'), findsOneWidget);
      expect(find.textContaining('DioException'), findsNothing);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await moveTo(
        tester,
        LogicalKeyboardKey.arrowLeft,
        'source-sync-details',
        max: 2,
      );
      await key(tester, LogicalKeyboardKey.select);
      expect(focus(), 'source-sync-reader');
      expect(find.textContaining(details), findsOneWidget);
      final scroll = tester
          .widget<SingleChildScrollView>(
            find.byKey(const ValueKey('source-sync-scroll')),
          )
          .controller!;
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(scroll.position.pixels, greaterThan(0));
      await key(tester, LogicalKeyboardKey.gameButtonB);
      expect(focus(), 'source-sync-details');
      await key(tester, LogicalKeyboardKey.select);
      library.replace(
        SourceLibrary(
          groups: {
            _collection: SourceGroup(
              url: _collection,
              config: SourceConfig(sites: []),
            ),
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(focus(), 'source-sync-reader');
      await key(tester, LogicalKeyboardKey.gameButtonB);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'settings-nav-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: remote insertions and reordering keep the focused source visible',
    (tester) async {
      await pumpPage(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-storm');
      expectFocusedRowVisible();

      void replaceSites(List<Site> sites) {
        library.replace(
          library.state.copyWith(
            groups: {
              ...library.state.groups,
              SourceStorage.officialUrl: SourceGroup(
                url: SourceStorage.officialUrl,
                config: SourceConfig(sites: sites),
                version: 'v2',
              ),
            },
          ),
        );
      }

      replaceSites([..._sites.skip(2).take(8), ..._sites.take(2)]);
      await tester.pumpAndSettle();
      expect(focus(), 'source-row-storm');
      expectFocusedRowVisible();

      final position = Scrollable.of(
        FocusManager.instance.primaryFocus!.context!,
      ).position;
      final offset = position.pixels;
      health.update({_sites[1].api: SourceHealth.unavailable(message: '超时')});
      await tester.pumpAndSettle();
      expect(position.pixels, offset);

      replaceSites([_sites[1], ..._sites.skip(2).take(8), _sites[0]]);
      await tester.pumpAndSettle();
      expect(focus(), 'source-row-storm');
      expectFocusedRowVisible();

      await key(tester, LogicalKeyboardKey.contextMenu);
      final dialogFocus = focus();
      final dialogOffset = position.pixels;
      replaceSites([..._sites.skip(2).take(8), ..._sites.take(2)]);
      await tester.pumpAndSettle();
      expect(focus(), dialogFocus);
      expect(position.pixels, dialogOffset);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'source-row-storm');
      expectFocusedRowVisible();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: remote removal of focused source moves focus to update; empty catalog stays operable',
    (tester) async {
      await pumpPage(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-red');
      library.replace(
        SourceLibrary(
          groups: {
            SourceStorage.officialUrl: SourceGroup(
              url: SourceStorage.officialUrl,
              config: const SourceConfig(sites: []),
              version: 'empty-v2',
              syncedAt: DateTime(2026, 9, 2, 20, 10),
            ),
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('已同步 09-02 20:10'), findsOneWidget);
      expect(find.text('这里还没有片源'), findsOneWidget);
      expect(focus(), 'source-update');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'settings-nav-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: removal while action dialog is open provides return to a surviving control',
    (tester) async {
      await pumpPage(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-red');
      await key(tester, LogicalKeyboardKey.contextMenu);
      expect(siteSheet, findsOneWidget);
      library.replace(
        const SourceLibrary(
          groups: {
            SourceStorage.officialUrl: SourceGroup(
              url: SourceStorage.officialUrl,
              config: SourceConfig(sites: []),
            ),
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('片源已移除'), findsOneWidget);
      expect(focus(), 'source-action-返回');
      await key(tester, LogicalKeyboardKey.select);
      expect(siteSheet, findsNothing);
      expect(focus(), 'source-update');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: group switching, offscreen rows and health updates preserve focus',
    (tester) async {
      await pumpPage(tester);
      await enterGroups(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(focus(), 'source-action-OuonnkiTV Lite');
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.text('15 个片源'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(
        focus(),
        anyOf('source-action-检测全部', 'source-update', 'source-action-移除'),
      );
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'source-row-extra-0');
      for (var i = 0; i < 10; i++) {
        await key(tester, LogicalKeyboardKey.arrowDown);
      }
      expect(focus(), 'source-row-extra-10');
      final row = tester.getRect(find.text('测试片源 10'));
      expect(row.top, greaterThan(0));
      expect(row.bottom, lessThan(720));
      health.update({
        _sites[12].api: SourceHealth.unavailable(message: '连接超时'),
      });
      await tester.pumpAndSettle();
      expect(focus(), 'source-row-extra-10');
      await key(tester, LogicalKeyboardKey.contextMenu);
      expect(find.text('连接超时'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'source-row-extra-10');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: source actions persist and focus remains valid while checking',
    (tester) async {
      await pumpPage(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-storm');
      await key(tester, LogicalKeyboardKey.contextMenu);
      await tester.runAsync(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(library.state.homeIdentity, _sites[1].identity);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await tester.runAsync(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(
        library.state.activeSites.any(
          (site) => site.identity == _sites[1].identity,
        ),
        isFalse,
      );
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'source-action-重新检测');
      health.update({_sites[1].api: const SourceHealth.checking()});
      await tester.pumpAndSettle();
      expect(focus(), 'source-action-重新检测');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'source-row-storm');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: add dialog supports D-pad, validation and focus restoration',
    (tester) async {
      await pumpPage(tester);
      await tester.tap(find.text('添加 CMS / TVBox 配置'));
      await tester.pumpAndSettle();
      // 先是扫码弹层，选「在电视上输入地址」才出输入框
      expect(phone?.kind, PhoneInputKind.source);
      expect(focus(), 'phone-fallback');
      await key(tester, LogicalKeyboardKey.select);
      expect(phone!.closed, isTrue);
      expect(focus(), 'add-source-input');
      await key(tester, LogicalKeyboardKey.arrowDown);
      expect(focus(), 'add-source-confirm');
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.text('请输入完整的 http:// 或 https:// 地址'), findsOneWidget);
      expect(focus(), 'add-source-input');
      await key(tester, LogicalKeyboardKey.arrowDown);
      await key(tester, LogicalKeyboardKey.arrowLeft);
      expect(focus(), 'add-source-cancel');
      await key(tester, LogicalKeyboardKey.arrowUp);
      expect(focus(), 'add-source-input');
      // 输入框里的退格只删字，不会关掉浮层
      await tester.enterText(find.byType(TextField), 'ab');
      await tester.pumpAndSettle();
      await key(tester, LogicalKeyboardKey.backspace);
      expect(find.byKey(const ValueKey('source-add-sheet')), findsOneWidget);
      expect(focus(), 'add-source-input');
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'add-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'TV: removing a selected collection restores the surviving group',
    (tester) async {
      await pumpPage(tester);
      await enterGroups(tester);
      await key(tester, LogicalKeyboardKey.arrowRight);
      await key(tester, LogicalKeyboardKey.enter);
      await key(tester, LogicalKeyboardKey.arrowDown);
      await moveTo(
        tester,
        LogicalKeyboardKey.arrowRight,
        'source-action-移除',
        max: 3,
      );
      await key(tester, LogicalKeyboardKey.enter);
      // 确认浮层：默认停在「保留」上
      expect(hasFocusOn(tester, '保留配置源'), isTrue);
      await key(tester, LogicalKeyboardKey.arrowRight);
      expect(hasFocusOn(tester, '确认移除'), isTrue);
      await tester.runAsync(() async {
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpAndSettle();
      expect(library.state.groups.containsKey(_collection), isFalse);
      expect(find.text('2 个片源'), findsOneWidget);
      expect(focus(), 'source-action-官方片源');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets('TV: 移除最后一个配置源后焦点落到添加入口，可继续添加或返回', (tester) async {
    library.replace(
      SourceLibrary(
        groups: {
          _collection: SourceGroup(
            url: _collection,
            title: '唯一配置',
            config: SourceConfig(sites: [_sites.first]),
          ),
        },
      ),
    );
    await pumpPage(tester);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await moveTo(tester, LogicalKeyboardKey.arrowDown, 'source-row-red');
    await key(tester, LogicalKeyboardKey.arrowUp);
    expect(focus(), 'source-update');
    await key(tester, LogicalKeyboardKey.arrowRight);
    expect(focus(), 'source-action-移除');
    await key(tester, LogicalKeyboardKey.select);
    await key(tester, LogicalKeyboardKey.arrowRight);
    await tester.runAsync(() async {
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpAndSettle();
    expect(library.state.groups, isEmpty);
    expect(find.text('全部片源'), findsNothing);
    expect(find.text('唯一配置'), findsNothing);
    expect(focus(), 'add-source');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'phone-fallback');
    await key(tester, LogicalKeyboardKey.select);
    expect(focus(), 'add-source-input');
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'add-source');
    // 手机提交地址：电视直接收到并添加
    await key(tester, LogicalKeyboardKey.select);
    expect(find.text('用手机相机扫描二维码，在手机上粘贴配置地址，电视会自动收到。'), findsOneWidget);
    phone!.controller.add('https://phone.example/tv.json');
    await tester.pumpAndSettle();
    expect(library.added, ['https://phone.example/tv.json']);
    expect(focus(), isNot('phone-fallback'));
    await key(tester, LogicalKeyboardKey.escape);
    expect(focus(), 'settings-nav-source');
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
    'loading, failure and empty groups retain actions and a return path',
    (tester) async {
      library.replace(
        const SourceLibrary(
          groups: {_collection: SourceGroup(url: _collection, loading: true)},
        ),
      );
      await pumpPage(tester, size: const Size(960, 540));
      await enterGroups(tester);
      await key(tester, LogicalKeyboardKey.enter);
      expect(find.text('正在加载片源…'), findsOneWidget);
      library.replace(
        const SourceLibrary(
          groups: {
            _collection: SourceGroup(url: _collection, error: '加载失败，请重试'),
          },
        ),
      );
      await tester.pumpAndSettle();
      expect(focus(), 'source-action-OuonnkiTV Lite');
      expect(find.text('更新配置'), findsOneWidget);
      expect(find.text('加载失败，请重试'), findsOneWidget);
      await key(tester, LogicalKeyboardKey.escape);
      expect(focus(), 'settings-nav-source');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  testWidgets(
    'compact: uncached official catalog supports touch retry with large text',
    (tester) async {
      library.replace(
        const SourceLibrary(
          groups: {
            SourceStorage.officialUrl: SourceGroup(
              url: SourceStorage.officialUrl,
            ),
          },
        ),
      );
      library.refreshError = '更新失败，暂无本地缓存：offline';
      await pumpPage(
        tester,
        size: const Size(320, 844),
        settings: false,
        textScale: 1.3,
      );
      expect(find.textContaining('尚未同步'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('source-refresh')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('source-refresh')));
      await tester.pumpAndSettle();
      expect(library.officialUpdateRequests, 1);
      expect(find.textContaining('同步失败，暂无缓存'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    },
  );

  for (final width in [320.0, 390.0, 800.0]) {
    testWidgets(
      'touch and keyboard at width $width, enlarged text and keyboard inset',
      (tester) async {
        await pumpPage(
          tester,
          size: Size(width, 844),
          settings: false,
          textScale: 1.3,
        );
        await tester.ensureVisible(find.text('OuonnkiTV Lite'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('OuonnkiTV Lite'));
        await tester.pumpAndSettle();
        await tester.ensureVisible(find.text('测试片源 0'));
        await tester.pumpAndSettle();
        // 手机上点按启用 / 停用，长按打开管理面板
        await tester.longPress(find.text('测试片源 0'));
        await tester.pumpAndSettle();
        expect(siteSheet, findsOneWidget);
        await key(tester, LogicalKeyboardKey.escape);
        await tester.ensureVisible(find.text('添加 CMS / TVBox 配置'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('添加 CMS / TVBox 配置'));
        tester.view.viewInsets = const FakeViewPadding(bottom: 300);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await key(tester, LogicalKeyboardKey.arrowDown);
        expect(focus(), 'add-source-confirm');
        expect(tester.getRect(find.text('添加')).bottom, lessThan(544));
        await key(tester, LogicalKeyboardKey.escape);
        tester.view.resetViewInsets();
        await tester.pumpWidget(const SizedBox());
      },
    );
  }
}

class _Library extends SourceLibraryNotifier {
  Completer<void>? pendingOfficialUpdate;
  String? refreshError;
  int officialUpdateRequests = 0;

  @override
  Future<void> refresh(String url) async {
    if (url != SourceStorage.officialUrl) return super.refresh(url);
    officialUpdateRequests++;
    final previous = state.catalogStatus ?? state.groups[url]!;
    state = state.copyWith(
      catalogStatus: previous.withStatus(loading: true, error: previous.error),
      groups: {
        ...state.groups,
        if (state.groups.containsKey(url))
          url: previous.withStatus(loading: true),
      },
    );
    await pendingOfficialUpdate?.future;
    state = state.copyWith(
      catalogStatus: previous.withStatus(error: refreshError),
      groups: {
        ...state.groups,
        if (state.groups.containsKey(url))
          url: previous.withStatus(error: refreshError),
      },
    );
  }

  void replace(SourceLibrary value) {
    state = value;
  }

  final added = <String>[];
  @override
  Future<void> add(String url) async {
    added.add(url);
  }

  _Library(super.storage, super.parser, SourceLibrary initial) {
    state = initial;
  }
  @override
  Future<void> restore() async {}
}

class _MemoryPlayerSettings extends PlayerSettingsStorage {
  @override
  bool hardwareDecode = true;
  @override
  double defaultSpeed = 1.0;
  @override
  bool autoNext = true;
  @override
  bool skipIntro = true;
  @override
  bool liveUpNext = false;
}

class _MemoryAppSettings extends AppSettingsStorage {
  @override
  String tmdbApiKey = '';
  @override
  String glass = 'std';
  @override
  String fx = 'auto';
  @override
  bool reduceMotion = false;
}

class _Health extends SourceHealthNotifier {
  _Health() : super(SourceHealthChecker(Dio()));
  void update(Map<String, SourceHealth> values) {
    state = {...state, ...values};
  }
}

class _FakeMagnetService extends MagnetStreamService {
  _FakeMagnetService()
    : super(
        engine: RqbitProcess(
          downloads: () async => Directory.systemTemp,
          state: () async => Directory.systemTemp,
          supported: false,
        ),
        cache: MagnetCache(() async => Directory.systemTemp),
        cacheLimit: () => 0,
      );

  bool busy = true;
  int clears = 0;

  @override
  Future<bool> clearCache() async {
    clears++;
    return !busy;
  }

  @override
  Future<void> evict() async {}
}
