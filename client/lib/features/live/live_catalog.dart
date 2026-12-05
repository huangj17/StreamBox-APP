import '../../data/models/live_channel.dart';

/// Restore a channel rather than its old position or an expiring stream URL.
/// Use the exact last working line when present, otherwise use a current line
/// for that station. Ambiguous matches never jump to an unrelated group.
int liveResumeIndex(List<LiveChannel> channels, LiveChannel? last) =>
    last == null ? 0 : LiveCatalog(channels).matchLine(last) ?? 0;

/// Some subscriptions include an update timestamp as a fake channel pointing
/// at CCTV-1. Exclude only these recognisable metadata rows, including caches.
List<LiveChannel> liveViewingChannels(List<LiveChannel> channels) => channels
    .where(
      (c) => !RegExp(r'^\d{4}-\d{2}-\d{2}[ T]\d{2}:\d{2}').hasMatch(c.name),
    )
    .toList(growable: false);

class LiveStation {
  final List<int> lines;
  LiveStation(int first) : lines = [first];
}

/// Alternate addresses for the same channel within a group are lines, rather
/// than repeated stations. Keep every original URL and header for line choice.
class LiveCatalog {
  final List<LiveChannel> channels;
  final stations = <LiveStation>[];
  final _stationForLine = <int, int>{};
  final _lineByIdentity = <String, int>{};
  late final _byName = _indexBy((c) => c.name);
  late final _byGuideId = _indexBy((c) => c.tvgId ?? '');
  LiveCatalog(this.channels) {
    final byName = <String, int>{};
    for (var i = 0; i < channels.length; i++) {
      final c = channels[i];
      _lineByIdentity.putIfAbsent(c.identity, () => i);
      final key = '${c.group}\u0000${c.name.trim().toLowerCase()}';
      final station = byName[key];
      if (station == null) {
        byName[key] = stations.length;
        _stationForLine[i] = stations.length;
        stations.add(LiveStation(i));
      } else {
        _stationForLine[i] = station;
        stations[station].lines.add(i);
      }
    }
  }
  int stationForLine(int line) => _stationForLine[line]!;
  LiveChannel channelForStation(int station) =>
      channels[stations[station].lines.first];

  /// Unlike cold-start restoration, a missing station must not transfer its
  /// focus, failed status or playback history to an unrelated first channel.
  int? matchLine(LiveChannel last) {
    final exact = _lineByIdentity[last.identity];
    if (exact != null) return exact;
    final group = _normal(last.group);
    int? uniqueStation(List<int>? lines, {bool sameGroup = false}) {
      if (lines == null) return null;
      (String, String)? station;
      int? first;
      int? sameUrl;
      for (final i in lines) {
        final c = channels[i];
        final key = (_normal(c.group), _normal(c.name));
        if (sameGroup && key.$1 != group) continue;
        if (station != null && key != station) return null;
        station = key;
        first ??= i;
        if (c.url == last.url) sameUrl ??= i;
      }
      return sameUrl ?? first;
    }

    final byName = _byName[_normal(last.name)];
    final id = _normal(last.tvgId ?? '');
    late final byId = id.isEmpty ? null : _byGuideId[id];
    return uniqueStation(byName, sameGroup: true) ??
        uniqueStation(byId, sameGroup: true) ??
        uniqueStation(byName) ??
        uniqueStation(byId);
  }

  static String _normal(String value) => value.trim().toLowerCase();

  Map<String, List<int>> _indexBy(String Function(LiveChannel) field) {
    final index = <String, List<int>>{};
    for (var i = 0; i < channels.length; i++) {
      final key = _normal(field(channels[i]));
      if (key.isNotEmpty) (index[key] ??= []).add(i);
    }
    return index;
  }

  Set<int> matchStations(Iterable<LiveChannel> previous) => {
    for (final channel in previous)
      if (matchLine(channel) case final line?) stationForLine(line),
  };

  List<String> get groups => channels.map((c) => c.group).toSet().toList();
  List<int> stationIndices(String? group) => [
    for (var i = 0; i < stations.length; i++)
      if (group == null || channels[stations[i].lines.first].group == group) i,
  ];
}
