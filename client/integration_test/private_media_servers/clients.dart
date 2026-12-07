// Protocol test clients. All credentials and port numbers belong to disposable
// loopback fixtures created by run.py, never the application's connection store.
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:streambox/data/private_media/adapters.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/relay.dart';

const serverKinds = [PrivateKind.jellyfin, PrivateKind.emby];
const seekTo = Duration(minutes: 3);

void check(bool condition, String reason) {
  if (!condition) throw StateError(reason);
}

class FixtureClient {
  FixtureClient(this.kind, int port, String side, {bool emulator = false})
    : base = Uri(
        scheme: 'http',
        host: emulator ? '10.0.2.2' : '127.0.0.1',
        port: port,
        path: '/${kind.name}',
      ) {
    connection = PrivateConnection(
      kind: kind,
      id: 'real-${kind.name}-$side',
      name: 'Isolated fixture $side',
      base: base,
      username: 'streambox',
      authDeviceId: side == 'B' ? 'reader-${kind.name}' : null,
    );
    adapter = createPrivateAdapter(connection, '');
  }
  final PrivateKind kind;
  final Uri base;
  late final PrivateConnection connection;
  late PrivateAdapter adapter;
  late final PrivateItem episode;

  Future<void> loginAndBrowse({bool restore = false}) async {
    final (userId, token) = await adapter.login('streambox-fixture-only');
    if (restore) {
      // Reconstruct from the same fields as a vault unlock. The original login
      // adapter is gone; no password or extra login is available for any read.
      adapter.close();
      adapter = createPrivateAdapter(
        PrivateConnection.fromMap({
          ...connection.toMap(),
          'base': base.toString(),
          'userId': userId,
        }),
        token,
      );
    }
    final lib = (await adapter.browse(null)).singleWhere(
      (i) => i.title == 'StreamBox TV' && i.kind == MediaKind.folder,
    );
    final show = (await adapter.browse(lib.id)).singleWhere(
      (i) => i.title == 'StreamBox Observatory' && i.kind == MediaKind.series,
    );
    final season = (await adapter.browse(
      show.id,
    )).singleWhere((i) => i.kind == MediaKind.season);
    final episodes = await adapter.browse(season.id);
    check(
      episodes.length == 2 &&
          episodes.every((i) => i.kind == MediaKind.episode),
      'Expected two indexed episodes',
    );
    episode = episodes.singleWhere((i) => i.title == 'First Light');
    check(
      episode.duration.inSeconds == 600,
      'Episode is not the generated ten-minute MP4',
    );
    check(
      (await adapter.search('First Light')).any((i) => i.id == episode.id),
      'Search did not return selected episode',
    );
  }

  Future<PrivateRelay> relay(PrivateStream stream) async {
    check(
      stream.url.origin == base.origin &&
          stream.url.queryParameters['Static'] == 'true',
      'Playback did not resolve to a static same-origin API URL',
    );
    check(
      stream.sourceId.isNotEmpty && stream.sessionId.isNotEmpty,
      'Missing negotiated source/session',
    );
    return PrivateRelay.start(base, stream.url, adapter.headers);
  }
}

/// Linux/macOS fallback writer. FFmpeg decodes through the exact production
/// adapter/relay and reports its media clock; this is not the native TV player.
Future<void> _write(FixtureClient c) async {
  await c.loginAndBrowse();
  final stream = await c.adapter.resolve(c.episode);
  final relay = await c.relay(stream);
  try {
    await c.adapter.report(
      c.episode,
      stream,
      ReportEvent.start,
      stream.position,
      false,
    );
    final result = await Process.run('ffmpeg', [
      '-nostdin',
      '-v',
      'error',
      '-ss',
      '${seekTo.inSeconds}',
      '-i',
      relay.uri.toString(),
      '-map',
      '0:v:0',
      '-t',
      '3',
      '-progress',
      'pipe:1',
      '-f',
      'null',
      '-',
    ]);
    check(result.exitCode == 0, 'FFmpeg did not decode the static original');
    final clock = RegExp(
      r'^out_time_us=(\d+)$',
      multiLine: true,
    ).allMatches(result.stdout as String).map((m) => int.parse(m[1]!)).last;
    check(
      clock >= 2000000 && clock <= 4000000,
      'FFmpeg media clock did not advance',
    );
    final position = seekTo + Duration(microseconds: clock);
    await c.adapter.report(
      c.episode,
      stream,
      ReportEvent.progress,
      position,
      false,
    );
    await c.adapter.report(c.episode, stream, ReportEvent.stop, position, true);
    stdout.writeln('WRITTEN ${c.kind.name} ${position.inMicroseconds}');
  } finally {
    await relay.close();
  }
}

Future<void> _read(FixtureClient c, int expectedUs) async {
  // The actual DTO from this reader's pre-play browse still has a zero position.
  check(
    c.episode.position == Duration.zero,
    'The stale pre-play DTO was replaced',
  );
  final expected = Duration(microseconds: expectedUs);
  check(expected > seekTo, 'Invalid writer clock');
  final resumed = (await c.adapter.resume()).singleWhere(
    (i) => i.id == c.episode.id,
  );
  check(
    resumed.position == expected,
    'Resume: expected $expected, got ${resumed.position}',
  );
  final stream = await c.adapter.resolve(c.episode);
  check(
    stream.position == expected,
    'Fresh resolve: expected $expected, got ${stream.position}',
  );
  final relay = await c.relay(stream);
  final http = HttpClient()..findProxy = (_) => 'DIRECT';
  try {
    final req = await http.getUrl(relay.uri);
    req.headers.set('Range', 'bytes=0-15');
    final res = await req.close();
    check(
      res.statusCode == 206 &&
          (res.headers.value('Content-Range') ?? '').startsWith('bytes 0-15/'),
      'Original stream did not honor Range',
    );
    final bytes = await res.fold<List<int>>(
      [],
      (all, part) => all..addAll(part),
    );
    check(
      bytes.length == 16 && ascii.decode(bytes.sublist(4, 8)) == 'ftyp',
      'Returned bytes are not MP4',
    );
    final full = await (await http.getUrl(relay.uri)).close();
    check(full.statusCode == 200, 'Cannot fetch full original');
    final digest = await sha256.bind(full).first;
    check(
      digest.toString() == Platform.environment['SB_FIXTURE_ORIGINAL_SHA'],
      'Returned bytes differ from the generated original MP4',
    );
    stdout.writeln(
      'READ ${c.kind.name}: Series > Season > Episode ×2; stale=0, resume=resolve=${expected.inMilliseconds} ms; Range=206, SHA-256=original',
    );
  } finally {
    http.close(force: true);
    await relay.close();
  }
}

Future<void> main(List<String> args) async {
  final writer = args.single == 'write';
  final clients = [
    for (final k in serverKinds)
      FixtureClient(
        k,
        int.parse(Platform.environment['SB_FIXTURE_PORT']!),
        writer ? 'A' : 'B',
      ),
  ];
  try {
    if (writer) {
      for (final c in clients) {
        await _write(c);
      }
      return;
    }
    for (final c in clients) {
      await c.loginAndBrowse(restore: true);
      check(
        c.episode.position == Duration.zero &&
            (await c.adapter.resume()).isEmpty,
        'Fixture user has prior playback history',
      );
    }
    File(Platform.environment['SB_FIXTURE_READY']!).writeAsStringSync('ready');
    final input = await stdin
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first;
    final positions = jsonDecode(input) as Map<String, dynamic>;
    for (final c in clients) {
      await _read(c, positions[c.kind.name] as int);
    }
  } finally {
    for (final c in clients) {
      c.adapter.close();
    }
  }
}
