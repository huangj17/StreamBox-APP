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
  final List<LiveChannel> channels;
  final DateTime updatedAt;

  /// 节目单（XMLTV）地址：M3U 头里的 `x-tvg-url` / `url-tvg`。为空时没有节目单。
  final List<String> epgUrls;

  const LivePlaylist({
    required this.channels,
    required this.updatedAt,
    this.epgUrls = const [],
  });

  /// 直播配置里给订阅指定的节目单地址排在前面（运营方核对过、能下载），
  /// M3U 头里的地址作为后备。没有额外地址时返回自己。
  LivePlaylist withPreferredEpg(List<String> preferred) {
    if (preferred.isEmpty) return this;
    final urls = <String>[];
    for (final u in [...preferred, ...epgUrls]) {
      if (!urls.contains(u)) urls.add(u);
    }
    return LivePlaylist(
      channels: channels,
      updatedAt: updatedAt,
      epgUrls: urls,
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
