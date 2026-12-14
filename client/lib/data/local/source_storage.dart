import 'dart:convert';
import 'package:hive/hive.dart';
import '../../core/config/official_sources.dart';
import '../../core/network/url_policy.dart';
import '../models/official_source_catalog.dart';
import '../models/site.dart';
import '../models/source_config.dart';
import 'storage_key.dart';
import 'storage_key_migration.dart';

enum _UrlField {
  name('_name:'),
  imported('_catalog_imported:'),
  warehouse('_wh:'),
  config('_config:'),
  mergedLite('_merged_lite:');

  const _UrlField(this.prefix);
  final String prefix;

  String key(String url) => storageKeyFor([prefix, url]);

  static String? migrate(String oldKey) {
    for (final field in values) {
      if (oldKey.startsWith(field.prefix)) {
        return field.key(oldKey.substring(field.prefix.length));
      }
    }
    return null;
  }
}

/// 配置源 URL 持久化存储
class SourceStorage {
  static const _boxName = 'source_urls';

  /// 仅用于升级时识别并迁移两个旧内置 CMS 记录，不再作为离线兜底。
  static const builtInUrls = [
    'https://bfzyapi.com/api.php/provide/vod/',
    'https://www.hongniuzy2.com/api.php/provide/vod/',
  ];

  static const officialUrl = OfficialSources.url;
  static const defaultSelectedUrl = officialUrl;
  static const _officialMigrationKey = '_official_sources_migrated_v1';
  static const _officialEndpointMigrationKey =
      '_official_sources_http_ip_migrated_v1';
  static const _legacyOfficialUrl =
      'https://stvbox.cloud/streambox/sources.json';
  static const _officialSnapshotKey = '_official_sources_snapshot_v1';
  static const _liteMergeKey = '_official_lite_merged_v1';

  /// 已知片源的友好名称和描述。
  static const sourceInfo = <String, ({String name, String desc})>{
    'https://bfzyapi.com/api.php/provide/vod/': (
      name: '暴风资源',
      desc: 'HD · 13万+ · 多CDN',
    ),
    'https://www.hongniuzy2.com/api.php/provide/vod/': (
      name: '红牛资源',
      desc: '双线路 · 10万+',
    ),
  };

  /// 根据 URL 获取友好名称，未知源从域名提取
  static String nameOf(String url) {
    if (url == officialUrl) return '官方片源';
    final parsed = Uri.tryParse(url);
    if (parsed?.path.toLowerCase().contains('/ouonnkitv/') == true) {
      final file = parsed!.pathSegments.last.replaceFirst(
        RegExp(r'\.json$'),
        '',
      );
      return 'OuonnkiTV ${file == 'lite' ? 'Lite' : file}';
    }
    final info = sourceInfo[url];
    if (info != null) return info.name;
    final uri = Uri.tryParse(url);
    if (uri == null) return url;
    return uri.host.replaceAll('www.', '').split('.').first;
  }

  /// 根据 URL 获取描述信息
  static String? descOf(String url) => sourceInfo[url]?.desc;

  /// 判断是否为应用管理的官方订阅分组（不包含用户手动添加的相同 CMS）。
  static bool isBuiltIn(String url) =>
      url == officialUrl || url.startsWith('$officialUrl#inline-');

  late Box<String> _box;

  Future<void> init() async {
    _box = await Hive.openBox<String>(_boxName);
    await migrateStorageKeys(_box, _UrlField.migrate);
    if (_box.get('_android_jar_migrated_v1') != 'true') {
      for (final url in getAll().where(UrlPolicy.isRetiredBridgeUrl).toList()) {
        await remove(url);
      }
      final home = getHomeSite();
      if (home != null && UrlPolicy.isRetiredBridgeUrl(home)) {
        await _box.delete('_home_site');
      }
      await _box.deleteAll(
        _box.keys
            .whereType<String>()
            .where((k) => k.startsWith('_bp:'))
            .toList(),
      );
      await _box.put('_android_jar_migrated_v1', 'true');
    }
  }

  /// 获取所有已保存的配置源 URL
  /// 只返回 add() 写入的整数键条目，过滤掉 '_selected' 字符串键
  List<String> getAll() =>
      _box.keys.whereType<int>().map((k) => _box.get(k)!).toList();

  /// 添加配置源 URL
  Future<void> add(String url) async {
    if (getAll().contains(url)) return;
    await _box.add(url);
  }

  String? getName(String url) => _box.get(_UrlField.name.key(url));

  /// Import remote entries just like manually added subscriptions. Remember a
  /// deliberate removal so a periodic catalog refresh does not add it back.
  Future<void> importCatalogSource(String url, String title) async {
    final marker = _UrlField.imported.key(url);
    if (_box.get(marker) != '1') {
      await add(url);
      await _box.put(marker, '1');
    }
    if (getAll().contains(url)) await _box.put(_UrlField.name.key(url), title);
  }

  /// 删除配置源 URL
  Future<void> remove(String url) async {
    // 旧 Bridge 插件只清理盒中已有的键，不把拼接的长 URL 交给 Hive。
    final legacyPlugin = '_bp:$url';
    await _box.deleteAll([
      for (final key in _box.keys)
        if (key is int ? _box.get(key) == url : key == legacyPlugin) key,
      // 保留 imported 标记，避免刷新目录后又自动添加已删除的订阅。
      _UrlField.name.key(url),
      _UrlField.warehouse.key(url),
      _UrlField.config.key(url),
      if (getSelected() == url) '_selected',
    ]);
  }

  /// 获取当前选中的配置源 URL
  String? getSelected() => _box.get('_selected');

  /// 设置当前选中的配置源 URL
  Future<void> setSelected(String url) async {
    await _box.put('_selected', url);
  }

  /// 获取多仓源上次选中的仓库 URL
  String? getSelectedWarehouse(String sourceUrl) =>
      _box.get(_UrlField.warehouse.key(sourceUrl));

  /// 保存多仓源选中的仓库 URL
  Future<void> setSelectedWarehouse(
    String sourceUrl,
    String warehouseUrl,
  ) async {
    await _box.put(_UrlField.warehouse.key(sourceUrl), warehouseUrl);
  }

  SourceConfig? getCachedConfig(String url) {
    final raw = _box.get(_UrlField.config.key(url));
    if (raw == null) return null;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      final config = SourceConfig.fromJson(json);
      return SourceConfig(
        sites: (json['sites'] as List)
            .map((s) => Site.fromCache(Map<String, dynamic>.from(s as Map)))
            .toList(),
        spider: config.spider,
        configUrl: config.configUrl ?? url,
        options: config.options,
        lives: config.lives,
        parses: config.parses,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> cacheConfig(String url, SourceConfig config) => _box.put(
    _UrlField.config.key(url),
    jsonEncode({
      ...config.options,
      'configUrl': config.configUrl ?? url,
      'sites': config.sites.map((s) => s.toJson()).toList(),
      'spider': config.spider,
      'lives': config.lives
          .map(
            (s) => {'name': s.name, 'url': s.url, 'playerType': s.playerType},
          )
          .toList(),
      'parses': config.parses
          .map((s) => {'name': s.name, 'url': s.url})
          .toList(),
    }),
  );

  Future<void> clearCachedConfig(String url) =>
      _box.delete(_UrlField.config.key(url));

  Map<String, bool> getSiteEnabled() {
    final raw = _box.get('_site_enabled');
    if (raw == null) return {};
    return Map<String, bool>.from(jsonDecode(raw) as Map);
  }

  Future<void> setSiteEnabled(Map<String, bool> values) =>
      _box.put('_site_enabled', jsonEncode(values));

  String? getHomeSite() => _box.get('_home_site');
  Future<void> setHomeSite(String identity) => _box.put('_home_site', identity);

  OfficialSourceSnapshot? getOfficialSnapshot() {
    try {
      final raw = _box.get(_officialSnapshotKey);
      if (raw == null) return null;
      final json = jsonDecode(raw) as Map<String, dynamic>;
      return OfficialSourceSnapshot(
        OfficialSourceCatalog.fromJson(json['catalog']),
        DateTime.parse(json['syncedAt'] as String),
      );
    } catch (_) {
      return null;
    }
  }

  /// Document and metadata commit together, only after validation succeeded.
  Future<void> saveOfficialSnapshot(OfficialSourceSnapshot snapshot) =>
      _box.put(
        _officialSnapshotKey,
        jsonEncode({
          'catalog': snapshot.catalog.toJson(),
          'syncedAt': snapshot.syncedAt.toUtc().toIso8601String(),
        }),
      );

  /// Retire only the legacy Lite subscription already covered by the official
  /// cache. Keep its URL/cache for recovery and never change API-keyed preferences.
  Future<void> _mergeDuplicatedLite() async {
    if (_box.get(_liteMergeKey) == '1') return;
    final candidates = getAll()
        .where((url) => nameOf(url) == 'OuonnkiTV Lite')
        .toList();
    final official = getOfficialSnapshot()?.catalog.config.sites ?? <Site>[];
    if (candidates.isNotEmpty && official.isEmpty) return;
    final covered = {for (final site in official) (site.identity, site.type)};
    for (final url in candidates) {
      final cached = getCachedConfig(url);
      if (cached == null ||
          cached.sites.isEmpty ||
          getSelectedWarehouse(url) != null ||
          !cached.sites.every(
            (site) => covered.contains((site.identity, site.type)),
          )) {
        continue;
      }
      // Archive before retiring the subscription. Re-adding this URL restores
      // the retained cache; the completed migration will not remove it again.
      await _box.put(_UrlField.mergedLite.key(url), url);
      if (getSelected() == url) await setSelected(officialUrl);
      final keys = _box.keys
          .whereType<int>()
          .where((key) => _box.get(key) == url)
          .toList();
      await _box.deleteAll(keys);
    }
    await _box.put(_liteMergeKey, '1');
  }

  /// Only migrate identified legacy subscriptions. Never broadly clean up
  /// custom sources, preferences or warehouse selections.
  Future<void> initDefaultsIfEmpty() async {
    if (_box.get(_officialMigrationKey) != '1') {
      final selected = getSelected();
      if (builtInUrls.contains(selected) && getHomeSite() == null) {
        await setHomeSite(Site.canonicalApi(selected!));
      }
      final legacyKeys = _box.keys
          .whereType<int>()
          .where((key) => builtInUrls.contains(_box.get(key)))
          .toList();
      await _box.deleteAll(legacyKeys);
      if (builtInUrls.contains(selected)) await setSelected(officialUrl);
      await _box.put(_officialMigrationKey, '1');
    }
    await add(officialUrl);
    if (officialUrl != _legacyOfficialUrl &&
        _box.get(_officialEndpointMigrationKey) != '1') {
      // Only replace the former app-owned endpoint. The shared snapshot and
      // API-keyed preferences remain valid; other subscriptions are untouched.
      if (getSelected() == _legacyOfficialUrl) await setSelected(officialUrl);
      final legacyKeys = _box.keys
          .whereType<int>()
          .where((key) => _box.get(key) == _legacyOfficialUrl)
          .toList();
      await _box.deleteAll(legacyKeys);
      await _box.put(_officialEndpointMigrationKey, '1');
    }
    await _mergeDuplicatedLite();
    final selected = getSelected();
    if (selected == null || !getAll().contains(selected)) {
      await setSelected(defaultSelectedUrl);
    }
  }

  /// 收藏和历史只记录 siteKey。移除订阅时也必须保留接口的键归属。
  Map<String, String> getSubscriptionSiteKeys() {
    final raw = _box.get('_subscription_site_keys_v1');
    if (raw == null) return const {};
    return Map<String, String>.from(jsonDecode(raw) as Map);
  }

  Future<void> setSubscriptionSiteKeys(Map<String, String> keys) =>
      _box.put('_subscription_site_keys_v1', jsonEncode(keys));
}
