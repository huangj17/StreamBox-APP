part of 'source_library_provider.dart';

/// One pass over the raw sites per library snapshot. Display order and the
/// winner for shared APIs are independent: the latter follows legacy URL order.
class _SourceSiteIndex {
  final canonical = <String, Site>{};
  final origins = <String, List<SourceGroup>>{};
  final officiallyDisabled = <String>{};
  final groupSites = <String, List<Site>>{};
  final androidJarGroups = <String>{};
  late final List<Site> allSites;
  late final List<Site> activeSites = List.unmodifiable(
    allSites.where((site) => site.isEnabled && site.isSupported),
  );
  late final Map<String, String> subscriptionKeys;

  _SourceSiteIndex(SourceLibrary library) {
    final inline = <String, Map<String, Site>>{};
    final subscriptions = <String, Map<String, Site>>{};
    for (final group in library.groups.values) {
      final official = SourceStorage.isBuiltIn(group.url);
      final sites = <String, Site>{};
      (official ? inline : subscriptions)[group.url] = sites;
      for (final site in group.config?.sites ?? const <Site>[]) {
        final id = site.identity;
        if (official && !site.isEnabled) officiallyDisabled.add(id);
        if (site.isJar && !site.isBuiltinSpider) {
          androidJarGroups.add(group.url);
        }
        final sources = origins[id] ??= [];
        if (sources.lastOrNull != group) sources.add(group);
        if (site.isVisible) sites[id] ??= site;
      }
    }
    origins.updateAll((_, groups) => List.unmodifiable(groups));

    final keys = _SubscriptionKeys(library._subscriptionKeys);
    for (final urls in [inline, subscriptions]) {
      for (final url in urls.keys.toList()..sort()) {
        final official = SourceStorage.isBuiltIn(url);
        for (final entry in urls[url]!.entries) {
          final id = entry.key;
          if (canonical.containsKey(id)) continue;
          final site = entry.value;
          canonical[id] = site.copyWith(
            key: keys.resolve(site.key, id, url, official: official),
            isEnabled:
                !officiallyDisabled.contains(id) &&
                (library.enabled[id] ?? site.isEnabled),
          );
        }
      }
    }
    subscriptionKeys = keys.result;
    final displayed = <String>{};
    for (final groups in [inline, subscriptions]) {
      for (final group in groups.entries) {
        displayed.addAll(group.value.keys);
        groupSites[group.key] = List.unmodifiable(
          group.value.keys.map((id) => canonical[id]!),
        );
      }
    }
    allSites = List.unmodifiable(displayed.map((id) => canonical[id]!));
  }
}

/// Official IDs deliberately follow address changes. A TVBox key, in contrast,
/// is only a suggestion: once used it belongs to that API, even while absent.
class _SubscriptionKeys {
  _SubscriptionKeys(this._saved);

  final Map<String, String> _saved;
  Map<String, String>? _updated;
  Map<String, String> get result => _updated ?? _saved;
  final _official = <String>{};
  late final _reserved = _saved.values.toSet();
  static final _legacy = {
    for (final api in OfficialSources.legacyApis.values)
      api.hashCode.toString(),
  };

  String resolve(String key, String id, String url, {required bool official}) {
    if (official) return _official.add(key) ? key : '$key@$url';
    final saved = _saved[id];
    if (saved != null) return saved;

    // Reproduce the old bare/scoped keys when seeding from existing caches.
    // Reserve official namespaces even when the catalog has not loaded yet.
    if (_official.contains(key) ||
        key.startsWith('official:') ||
        _legacy.contains(key) ||
        !_reserved.add(key)) {
      final scoped = '$key@$url';
      key = _reserved.contains(scoped) ? '$scoped@$id' : scoped;
      if (!_reserved.add(key)) {
        key = 'site:${sha256.convert(utf8.encode(id))}';
        while (!_reserved.add(key)) {
          key = '$key@';
        }
      }
    }
    (_updated ??= {..._saved})[id] = key;
    return key;
  }
}
