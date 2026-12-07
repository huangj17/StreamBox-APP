enum PrivateKind { webdav, jellyfin, emby }

enum MediaKind { folder, series, season, movie, episode, file }

class PrivateConnection {
  const PrivateConnection({
    required this.id,
    required this.name,
    required this.kind,
    required this.base,
    this.username = '',
    this.userId = '',
    this.authDeviceId,
  });
  final String id, name, username, userId;

  /// Login generation, independent of the local library ID. Null retains the
  /// historical wire DeviceId (derived from [id]) for existing server tokens.
  final String? authDeviceId;
  final PrivateKind kind;

  /// Complete only for an authenticated adapter or an editor. Catalog and
  /// navigation snapshots may contain just the display origin.
  final Uri base;

  /// Public metadata. A WebDAV share URL can grant access by itself.
  Map<String, dynamic> toMap() => {
    'id': id,
    'name': name,
    'kind': kind.name,
    'base': base.origin,
    'username': username,
    'userId': userId,
    if (authDeviceId != null) 'authDeviceId': authDeviceId,
  };
  factory PrivateConnection.fromMap(Map m) => PrivateConnection(
    id: m['id'],
    name: m['name'],
    kind: PrivateKind.values.byName(m['kind']),
    base: Uri.parse(m['base']),
    username: m['username'] ?? '',
    userId: m['userId'] ?? '',
    authDeviceId: m['authDeviceId'],
  );
}

/// Compare the directory the adapter actually addresses. Do not decode path
/// segments, fold their case, or collapse interior slashes: a reverse proxy or
/// WebDAV server may legitimately distinguish those paths.
Uri privateApiRoot(PrivateKind kind, Uri base) {
  var path = base.path.endsWith('/') ? base.path : '${base.path}/';
  if (kind == PrivateKind.emby &&
      base.pathSegments.where((p) => p.isNotEmpty).lastOrNull?.toLowerCase() !=
          'emby') {
    path += 'emby/';
  }
  return base.replace(path: path);
}

class PrivateItem {
  const PrivateItem({
    required this.id,
    required this.title,
    required this.kind,
    this.image,
    this.position = Duration.zero,
    this.duration = Duration.zero,
  });
  final String id, title;
  final MediaKind kind;
  final Uri? image;
  final Duration position, duration;
  bool get playable =>
      kind == MediaKind.movie ||
      kind == MediaKind.episode ||
      kind == MediaKind.file;
  bool isFinished({Duration fallbackDuration = Duration.zero}) {
    final length = duration > Duration.zero ? duration : fallbackDuration;
    return length > Duration.zero &&
        position.inMicroseconds * 100 >= length.inMicroseconds * 95;
  }

  Duration resumePosition({Duration fallbackDuration = Duration.zero}) =>
      isFinished(fallbackDuration: fallbackDuration) ? Duration.zero : position;

  PrivateItem at(Duration p, Duration d) => PrivateItem(
    id: id,
    title: title,
    kind: kind,
    image: image,
    position: p,
    duration: d,
  );
  Map<String, dynamic> toMap() => {
    'id': id,
    'title': title,
    'kind': kind.name,
    'position': position.inMilliseconds,
    'duration': duration.inMilliseconds,
  };
  factory PrivateItem.fromMap(Map m) => PrivateItem(
    id: m['id'],
    title: m['title'],
    kind: MediaKind.values.byName(m['kind']),
    position: Duration(milliseconds: m['position'] ?? 0),
    duration: Duration(milliseconds: m['duration'] ?? 0),
  );
}

class PrivateStream {
  const PrivateStream(
    this.url, {
    this.sourceId = '',
    this.sessionId = '',
    this.position = Duration.zero,
  });
  final Uri url;
  final String sourceId, sessionId;
  final Duration position;
}

enum ReportEvent { start, progress, stop }

abstract interface class PrivateAdapter {
  /// Credential scope of the actual authenticated client. The connection
  /// shown in navigation may contain only an origin, never use it for I/O.
  Uri get requestRoot;

  /// Validates login and returns (server user ID, token or WebDAV password).
  Future<(String, String)> login(String password);
  Future<List<PrivateItem>> browse(String? parent);
  Future<List<PrivateItem>> search(String query);
  Future<List<PrivateItem>> resume();
  Future<PrivateStream> resolve(PrivateItem item);
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  );
  Map<String, String> get headers;
  void close();
}
