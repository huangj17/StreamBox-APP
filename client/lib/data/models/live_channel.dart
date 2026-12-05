/// A channel in an IPTV playlist. `tvgId` / `tvgName` match the channel to
/// the playlist's XMLTV guide (`tvgId` falls back to `tvg-name`).
class LiveChannel {
  final String name;
  final String group;
  final String url;
  final String? logo;
  final String? tvgId;
  final String? tvgName;
  final Map<String, String> headers;

  const LiveChannel({
    required this.name,
    required this.group,
    required this.url,
    this.logo,
    this.tvgId,
    this.tvgName,
    this.headers = const {},
  });

  String get identity => '$group\u0000$name\u0000$url';

  Map<String, dynamic> toJson() => {
    'name': name,
    'group': group,
    'url': url,
    'logo': logo,
    'tvgId': tvgId,
    if (tvgName != null) 'tvgName': tvgName,
    'headers': headers,
  };

  factory LiveChannel.fromJson(Map<String, dynamic> json) => LiveChannel(
    name: json['name'] as String,
    group: json['group'] as String,
    url: json['url'] as String,
    logo: json['logo'] as String?,
    tvgId: json['tvgId'] as String?,
    tvgName: json['tvgName'] as String?,
    headers: Map<String, String>.from(json['headers'] as Map? ?? const {}),
  );
}

class LivePlaylist {
  // 两类来源分别限额，合法配置填满时仍可回退到 M3U 头。
  static const maxPreferredEpgUrls = 5;
  static const maxHeaderEpgUrls = 4;
  static const maxEpgUrls = maxPreferredEpgUrls + maxHeaderEpgUrls;

  final List<LiveChannel> channels;
  final DateTime updatedAt;

  /// 节目单（XMLTV）候选地址，原始订阅只含 M3U 头里的地址。
  final List<String> epgUrls;

  const LivePlaylist({
    required this.channels,
    required this.updatedAt,
    this.epgUrls = const [],
  });

  /// 先试直播配置，再试 M3U 头里的地址；同一地址只放在首次出现的位置。
  LivePlaylist withPreferredEpg(List<String> preferred) {
    if (preferred.isEmpty && epgUrls.isEmpty) return this;
    final urls = preferred.take(maxPreferredEpgUrls).toSet();
    final limit = urls.length + maxHeaderEpgUrls;
    for (final url in epgUrls) {
      urls.add(url);
      if (urls.length == limit) break;
    }
    return LivePlaylist(
      channels: channels,
      updatedAt: updatedAt,
      epgUrls: List.unmodifiable(urls),
    );
  }

  List<String> get groups => channels.map((c) => c.group).toSet().toList();
}

/// 预约的节目：到点时提醒（App 在运行时）。按台名 + 开始时间区分，同名的台
/// （不同分组、不同订阅里的同一个台）共用一个预约。
class LiveReservation {
  /// 台名（提醒里显示）
  final String channel;
  final String title;
  final DateTime start;
  final DateTime stop;

  const LiveReservation({
    required this.channel,
    required this.title,
    required this.start,
    required this.stop,
  });

  String get id => liveReservationId(channel, start);

  Map<String, dynamic> toJson() => {
    'channel': channel,
    'title': title,
    'start': start.toUtc().toIso8601String(),
    'stop': stop.toUtc().toIso8601String(),
  };

  factory LiveReservation.fromJson(Map<String, dynamic> json) =>
      LiveReservation(
        channel: json['channel'] as String,
        title: json['title'] as String,
        start: DateTime.parse(json['start'] as String),
        stop: DateTime.parse(json['stop'] as String),
      );
}

String liveReservationId(String channel, DateTime start) =>
    '${channel.trim().toLowerCase()}\u0000${start.millisecondsSinceEpoch}';

class LiveSubscription {
  final String? id;
  final String name;
  final String url;
  final bool isEnabled;
  final List<String> fallbackUrls;

  /// 直播配置里指定的节目单（XMLTV）地址，优先于 M3U 头里的 `x-tvg-url`
  final List<String> epgUrls;
  const LiveSubscription({
    required this.name,
    required this.url,
    this.id,
    this.isEnabled = true,
    this.fallbackUrls = const [],
    this.epgUrls = const [],
  });

  /// Official endpoints can move; custom subscriptions are identified by URL.
  String get identity => id == null ? 'url:$url' : 'id:$id';

  Map<String, dynamic> toJson() => {
    if (id != null) 'id': id,
    'name': name,
    'url': url,
    'isEnabled': isEnabled,
    if (fallbackUrls.isNotEmpty) 'fallbackUrls': fallbackUrls,
    if (epgUrls.isNotEmpty) 'epgUrls': epgUrls,
  };
  factory LiveSubscription.fromJson(Map<String, dynamic> json) =>
      LiveSubscription(
        id: json['id'] as String?,
        name: json['name'] as String,
        url: json['url'] as String,
        isEnabled: json['isEnabled'] as bool? ?? true,
        fallbackUrls: List<String>.from(json['fallbackUrls'] as List? ?? []),
        epgUrls: List<String>.from(json['epgUrls'] as List? ?? []),
      );
}
