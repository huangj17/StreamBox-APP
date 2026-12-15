import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/magnet/magnet_cache.dart';
import 'package:streambox/data/magnet/magnet_file_pick.dart';
import 'package:streambox/data/magnet/magnet_models.dart';
import 'package:streambox/data/magnet/magnet_pieces.dart';
import 'package:streambox/data/magnet/magnet_stream_service.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_client.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_process.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_trackers.dart';
import 'package:streambox/data/private_media/relay.dart';

const _hash = 'a3b4136a174e30b121a6bb6ab75b577ea7eda5f3';
const _other = '0123456789abcdef0123456789abcdef01234567';
const _gib = 1 << 30;

RqbitFile _f(int i, String path, int length, {bool padding = false}) =>
    RqbitFile(index: i, path: path, length: length, padding: padding);

String _auth(String user, String pass) =>
    'Basic ${base64.encode(utf8.encode('$user:$pass'))}';

class _Gate {
  final entered = Completer<void>();
  final resume = Completer<void>();

  Future<void> wait() {
    if (!entered.isCompleted) entered.complete();
    return resume.future;
  }
}

class _BlockedProbe extends RqbitClient {
  _BlockedProbe(super.endpoint, this.gate);

  final _Gate gate;

  @override
  Future<Map<String, dynamic>> hello({Duration? timeout}) async {
    await gate.wait();
    return {'server': 'rqbit'};
  }
}

/// 一次请求
class _Req {
  _Req(this.method, this.uri, this.auth, this.body, this.type);

  final String method;
  final Uri uri;
  final String? auth;
  final List<int> body;
  final String? type;

  List<String> get segs => uri.pathSegments;
  Map<String, String> get query => uri.queryParameters;
  String get path => '/${segs.join('/')}';
}

/// 本机假 rqbit：按 9.1.0 实测的接口回应
class _FakeRqbit {
  _FakeRqbit._(this._server, this.password) {
    _server.listen(_handle);
  }

  static Future<_FakeRqbit> start({String password = 'pw'}) async =>
      _FakeRqbit._(
        await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
        password,
      );

  final HttpServer _server;
  final String password;
  final requests = <_Req>[];
  List<Map<String, Object?>> files = [
    {
      'name': 'Show.S01E01.1080p.mkv',
      'components': ['Show', 'Show.S01E01.1080p.mkv'],
      'length': 900,
    },
    {
      'name': 'Show.S01E02.1080p.mkv',
      'components': ['Show', 'Show.S01E02.1080p.mkv'],
      'length': 1000,
    },
  ];
  Duration addDelay = Duration.zero;
  int addStatus = 200;
  int resolveStatus = 200;
  _Gate? statsGate;
  _Gate? streamGate;
  _Gate? peersGate;
  bool outboundPeer = true;
  bool failStartOnce = false;
  final ranges = <String?>[];
  _Gate? pauseGate;
  _Gate? forgetGate;
  bool forgetFails = false;

  /// 用种子文件（不是磁力）添加时回的 infoHash（模拟种子文件对不上）
  String? torrentHash;
  String state = 'live';
  bool initializingPaused = false;
  bool conflictOnce = false;
  String? selectError;
  var metadata = Uint8List.fromList(utf8.encode('d4:infod4:name4:showee'));
  int bitCount = 10;
  List<int> bits = [0x8d, 0x40];

  RqbitEndpoint get endpoint => RqbitEndpoint(
    base: Uri.parse('http://127.0.0.1:${_server.port}/'),
    authorization: _auth('streambox', password),
  );

  Iterable<_Req> named(String last) =>
      requests.where((r) => r.segs.isNotEmpty && r.segs.last == last);

  Iterable<_Req> get adds =>
      requests.where((r) => r.method == 'POST' && r.path == '/torrents');

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest req) async {
    final body = await req.fold<List<int>>([], (a, b) => a..addAll(b));
    final r = _Req(
      req.method,
      req.uri,
      req.headers.value('authorization'),
      body,
      req.headers.contentType?.mimeType,
    );
    requests.add(r);
    final res = req.response;
    Future<void> json(Object v, [int status = 200]) async {
      res.statusCode = status;
      res.headers.contentType = ContentType.json;
      res.write(jsonEncode(v));
      await res.close();
    }

    Future<void> error(String text, int status, [String kind = 'internal']) =>
        json({
          'error_kind': kind,
          'human_readable': text,
          'status': status,
          'status_text': '',
        }, status);

    if (r.auth != endpoint.authorization) {
      res.statusCode = 401;
      res.headers.set('www-authenticate', 'Basic realm="API"');
      await res.close();
      return;
    }
    final s = r.segs;
    if (s.isEmpty) {
      return json({'server': 'rqbit', 'version': '9.1.0'});
    }
    if (r.method == 'POST' && r.path == '/torrents/resolve_magnet') {
      if (resolveStatus != 200) return error('resolve failed', resolveStatus);
      res.headers.contentType = ContentType.binary;
      res.add(metadata);
      return res.close();
    }
    if (r.method == 'POST' && r.path == '/torrents') {
      if (addDelay > Duration.zero) await Future<void>.delayed(addDelay);
      if (addStatus != 200) {
        return error('error decoding torrent: invalid value', addStatus);
      }
      final listOnly = r.query['list_only'] == 'true';
      final byTorrent = r.type == 'application/x-bittorrent';
      return json({
        'id': listOnly ? null : 0,
        'details': {
          'info_hash': ((byTorrent ? torrentHash : null) ?? _hash)
              .toUpperCase(),
          'name': 'Show',
          'output_folder': r.query['output_folder'] ?? '/tmp',
          'files': files,
        },
        'seen_peers': byTorrent ? [] : ['1.2.3.4:6881', '5.6.7.8:51413'],
      });
    }
    if (s.length >= 3 && s[0] == 'torrents' && s[1] == _hash) {
      switch (s[2]) {
        case 'forget':
          await forgetGate?.wait();
          if (forgetFails) return error('busy', 500);
          return json({});
        case 'update_only_files':
          if (state == 'initializing' || conflictOnce) {
            conflictOnce = false;
            return error(
              "error updating only_files: can't update initializing torrent",
              500,
            );
          }
          if (selectError != null) return error(selectError!, 400);
          return json({});
        case 'delete':
          return json({});
        case 'peer_stats':
          await peersGate?.wait();
          return json({
            'peers': {
              if (outboundPeer)
                '192.0.2.1:6881': {
                  'counters': {'connections': 1},
                },
              '192.0.2.2:55678': {
                'counters': {'connections': 0, 'incoming_connections': 1},
              },
            },
          });
        case 'add_peers':
          return json({'added': 1});
        case 'start':
          if (failStartOnce) {
            failStartOnce = false;
            return error('busy', 503);
          }
          if (state == 'live') return error('torrent is already live', 400);
          state = 'live';
          return json({});
        case 'pause':
          await pauseGate?.wait();
          if (state == 'paused') return error('torrent is already paused', 400);
          state = 'paused';
          return json({});
        case 'metadata':
          res.headers.contentType = ContentType.binary;
          res.add(metadata);
          return res.close();
        case 'haves':
          if (req.headers.value('accept') != 'application/octet-stream') {
            return error('binary required', 406);
          }
          res.headers.contentType = ContentType.binary;
          res.headers.set('x-bitfield-len', bitCount);
          res.add(bits);
          return res.close();
        case 'stats':
          await statsGate?.wait();
          return json({
            'state': state,
            'initializing_paused': initializingPaused,
            'file_progress': [900, 250],
            'error': null,
            'progress_bytes': 250,
            'total_bytes': 1900,
            'finished': false,
            'live': state != 'live'
                ? null
                : {
                    'snapshot': {
                      'peer_stats': {'live': 12, 'seen': 80},
                    },
                    'download_speed': {
                      'mbps': 2.5,
                      'human_readable': '2.50 MiB/s',
                    },
                  },
          });
        case 'stream':
          final range = req.headers.value('range');
          ranges.add(range);
          res.statusCode = range == null ? 200 : 206;
          res.headers.set('accept-ranges', 'bytes');
          if (range != null) res.headers.set('content-range', 'bytes 0-3/10');
          if (streamGate case final gate?) {
            await res.flush();
            await gate.wait();
          }
          res.add(utf8.encode('abcd'));
          return res.close();
      }
    }
    return error('torrent not found', 404, 'torrent_not_found');
  }
}

/// 种子在后台写入，等文件落盘再断言，不依赖事件循环空转的次数。
class _TestCache extends MagnetCache {
  _TestCache(super.root);
  final saved = Completer<void>();
  final removed = Completer<void>();
  _Gate? overflowGate;
  _Gate? removeGate;
  int scans = 0;

  @override
  Future<List<String>> overflow({
    required int limitBytes,
    Set<String> keep = const {},
  }) async {
    scans++;
    final over = await super.overflow(limitBytes: limitBytes, keep: keep);
    await overflowGate?.wait();
    return over;
  }

  @override
  Future<void> remove(String infoHash) async {
    await removeGate?.wait();
    await super.remove(infoHash);
    if (!removed.isCompleted) removed.complete();
  }

  @override
  Future<void> saveTorrentFile(String infoHash, Uint8List bytes) async {
    await super.saveTorrentFile(infoHash, bytes);
    if (!saved.isCompleted) saved.complete();
  }
}

/// 假的磁力引擎：直接指向假 rqbit
class _FakeEngine implements MagnetEngine {
  _FakeEngine(this.endpoint);

  final RqbitEndpoint endpoint;
  MagnetEngineException? error;
  _Gate? startGate;
  bool _running = false;
  int shutdowns = 0;

  @override
  bool get available => true;

  @override
  bool get running => _running;

  @override
  Future<RqbitEndpoint> ensureStarted() async {
    await startGate?.wait();
    if (error != null) throw error!;
    _running = true;
    return endpoint;
  }

  @override
  Future<void> shutdown() async {
    shutdowns++;
    _running = false;
  }
}

/// 假的 rqbit 子进程
class _FakeProcess implements Process {
  _FakeProcess({this.server});

  final HttpServer? server;
  final _exit = Completer<int>();
  final _out = StreamController<List<int>>();
  final _err = StreamController<List<int>>();
  final signals = <ProcessSignal>[];

  @override
  final int pid = 424242;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  Stream<List<int>> get stdout => _out.stream;

  @override
  Stream<List<int>> get stderr => _err.stream;

  @override
  IOSink get stdin => throw UnimplementedError();

  void say(String line) => _err.add(utf8.encode('$line\n'));

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    signals.add(signal);
    exit(0);
    return true;
  }

  void exit(int code) {
    if (_exit.isCompleted) return;
    unawaited(server?.close(force: true));
    unawaited(_out.close());
    unawaited(_err.close());
    _exit.complete(code);
  }
}

/// 假的启动器：按参数在指定端口起一个只会回答 `GET /` 的服务器
class _Starter {
  final calls = <(String, List<String>, Map<String, String>)>[];
  final processes = <_FakeProcess>[];

  /// 前几次启动直接崩溃
  int crashes = 0;
  int helloStatus = 200;

  Future<Process> call(
    String exe,
    List<String> args,
    Map<String, String> env,
  ) async {
    calls.add((exe, args, env));
    if (crashes > 0) {
      crashes--;
      final p = _FakeProcess();
      processes.add(p);
      scheduleMicrotask(() {
        p.say('Error: address already in use');
        p.exit(1);
      });
      return p;
    }
    final addr = args[args.indexOf('--http-api-listen-addr') + 1];
    final port = int.parse(addr.split(':').last);
    final expected =
        'Basic ${base64.encode(utf8.encode(env['RQBIT_HTTP_BASIC_AUTH_USERPASS']!))}';
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, port);
    server.listen((req) async {
      final res = req.response;
      if (req.headers.value('authorization') != expected) {
        res.statusCode = 401;
      } else if (helloStatus != 200) {
        res.statusCode = helloStatus;
      } else {
        res.headers.contentType = ContentType.json;
        res.write(jsonEncode({'server': 'rqbit', 'version': '9.1.0'}));
      }
      await res.close();
    });
    final p = _FakeProcess(server: server);
    processes.add(p);
    return p;
  }
}

void main() {
  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('magnet_engine_test');
  });

  tearDown(() async {
    if (await tmp.exists()) await tmp.delete(recursive: true);
  });

  group('选文件', () {
    final pack = [
      _f(0, 'Show/Show.S01E01.1080p.mkv', 900 << 20),
      _f(1, 'Show/Show.S01E02.1080p.mkv', 950 << 20),
      _f(2, 'Show/Show.S01E10.1080p.mkv', 980 << 20),
      _f(3, 'Show/Sample/show.sample.mkv', 30 << 20),
      _f(4, 'Show/Show.S01E02.chs.ass', 80 << 10),
      _f(5, 'Show/.pad/0', 1000, padding: true),
    ];

    test('索引给的文件大小对得上就用它，对不上按集号重新挑', () {
      final hint = MagnetFileHint(
        index: 1,
        path: 'Show.S01E02.1080p.mkv',
        size: 950 << 20,
      );
      expect(pickMagnetFile(pack, hint: hint, season: 1, episode: 2), 1);
      final wrong = MagnetFileHint(index: 0, path: 'x', size: 1);
      expect(pickMagnetFile(pack, hint: wrong, season: 1, episode: 2), 1);
      final padding = MagnetFileHint(index: 5, path: 'x');
      expect(pickMagnetFile(pack, hint: padding, season: 1, episode: 10), 2);
    });

    test('按集号认：S01E02、第2集、[02]、EP02，集号前缀不会误认', () {
      expect(pickMagnetFile(pack, season: 1, episode: 2), 1);
      expect(pickMagnetFile(pack, season: 1, episode: 1), 0);
      expect(pickMagnetFile(pack, season: 1, episode: 3), isNull);
      // 文件名写的是第 2 季：不算第 1 季的
      expect(
        pickMagnetFile(
          [
            _f(0, 'Show.S02E01.mkv', 1 << 30),
            _f(1, 'Show.S02E02.mkv', 1 << 30),
          ],
          season: 1,
          episode: 2,
        ),
        isNull,
      );
      for (final name in [
        '某剧 第2集.mp4',
        '[字幕组][某剧][02][1080P].mkv',
        'Show EP02.mkv',
        'Show - 02 [1080p].mkv',
      ]) {
        final files = [
          _f(0, name, 1 << 30),
          _f(1, name.replaceAll('2', '3'), 1 << 30),
        ];
        expect(pickMagnetFile(files, episode: 2), 0, reason: name);
      }
      expect(
        pickMagnetFile([
          _f(0, 'Show.E12.mkv', 1 << 30),
          _f(1, 'Show.E01.mkv', 1 << 30),
        ], episode: 1),
        1,
      );
    });

    test('电影挑最大的视频，排除样片；单个正片的单集资源直接用', () {
      final movie = [
        _f(0, 'Movie/movie-sample.mkv', 50 << 20),
        _f(1, 'Movie/Movie.2024.2160p.mkv', 20 << 30),
        _f(2, 'Movie/Movie.2024.nfo', 2000),
      ];
      expect(pickMagnetFile(movie), 1);
      expect(
        pickMagnetFile([
          _f(0, 'Show.Special.mkv', 1 << 30),
          _f(1, 'readme.txt', 10),
        ], episode: 7),
        0,
      );
    });

    test('只有光盘结构时不挑', () {
      final disc = [
        _f(0, 'Movie/BDMV/STREAM/00001.m2ts', 30 << 30),
        _f(1, 'Movie/BDMV/index.bdmv', 100),
      ];
      expect(isDiscLayout(disc), isTrue);
      expect(isDiscLayout(pack), isFalse);
      expect(pickMagnetFile([_f(0, 'Movie.iso', 40 << 30)]), isNull);
      expect(isDiscLayout([_f(0, 'Movie.iso', 40 << 30)]), isTrue);
    });
  });

  group('缓存', () {
    Future<void> fill(String hash, int bytes, DateTime used) async {
      final dir = Directory('${tmp.path}/$hash')..createSync();
      final f = File('${dir.path}/video.mkv');
      final raf = f.openSync(mode: FileMode.write)..truncateSync(bytes);
      raf.closeSync();
      final mark = File('${dir.path}/.streambox-used')..writeAsStringSync('x');
      mark.setLastModifiedSync(used);
    }

    test('超过上限时先挑最久没看的，正在播的不动；只认 infohash 目录', () async {
      final cache = MagnetCache(() async => tmp);
      final now = DateTime.now();
      await fill(_hash, 600, now.subtract(const Duration(days: 3)));
      await fill(_other, 600, now.subtract(const Duration(days: 1)));
      Directory('${tmp.path}/not-a-hash').createSync();
      File('${tmp.path}/not-a-hash/big').writeAsBytesSync(List.filled(5000, 0));

      final entries = await cache.entries();
      expect(entries.map((e) => e.infoHash).toSet(), {_hash, _other});
      expect(await cache.size(), greaterThanOrEqualTo(1200));
      expect(await cache.overflow(limitBytes: 5000), isEmpty);
      expect(await cache.overflow(limitBytes: 1000), [_hash]);
      expect(await cache.overflow(limitBytes: 1000, keep: {_hash}), [_other]);
      expect(await cache.overflow(limitBytes: 0), [_hash, _other]);

      await cache.remove(_hash);
      expect(Directory('${tmp.path}/$_hash').existsSync(), isFalse);
      await cache.remove('../not-a-hash');
      expect(Directory('${tmp.path}/not-a-hash').existsSync(), isTrue);
    });

    test('稀疏文件按根标记计量；缺失或无效记录退回递归计量，保留 LRU 顺序', () async {
      final cache = MagnetCache(() async => tmp);
      await fill(_hash, _gib, DateTime(2020));
      await cache.touch(_hash, downloaded: 100);
      final nested = Directory('${tmp.path}/$_other/season')
        ..createSync(recursive: true);
      File('${nested.path}/video').writeAsBytesSync(List.filled(500, 1));
      final marker = File('${nested.parent.path}/.streambox-used')
        ..writeAsStringSync('old\n-1\n')
        ..setLastModifiedSync(DateTime(2020));
      expect(await cache.size(), 600 + marker.lengthSync());
      expect(await cache.overflow(limitBytes: 550), [_other]);
      marker.deleteSync();
      expect(await cache.size(), 600);
      await cache.touch(_hash, downloaded: 0);
      expect(await cache.size(), 500);
    });

    test('种子文件存下来，下次直接用', () async {
      final cache = MagnetCache(() async => Directory('${tmp.path}/root'));
      expect(await cache.torrentFile(_hash), isNull);
      await cache.saveTorrentFile(_hash, Uint8List.fromList([1, 2, 3]));
      expect(await cache.torrentFile(_hash), [1, 2, 3]);
      final before = DateTime.now().subtract(const Duration(seconds: 2));
      await cache.touch(_hash);
      final used = (await cache.entries()).single.used;
      expect(used.isAfter(before), isTrue);
    });
  });

  group('rqbit 接口', () {
    late _FakeRqbit rq;
    late RqbitClient client;

    setUp(() async {
      rq = await _FakeRqbit.start();
      client = RqbitClient(rq.endpoint);
    });
    tearDown(() => rq.close());

    test('添加磁力：认证、查询参数、文件列表和节点', () async {
      final t = await client.add(
        magnet: 'magnet:?xt=urn:btih:$_hash',
        outputFolder: '/tmp/a b',
        onlyFile: 1,
        initialPeers: const ['1.1.1.1:1'],
        timeout: const Duration(seconds: 5),
      );
      expect(t.infoHash, _hash);
      expect(t.files.map((f) => f.path), [
        'Show/Show.S01E01.1080p.mkv',
        'Show/Show.S01E02.1080p.mkv',
      ]);
      expect(t.files[1].index, 1);
      expect(t.seenPeers, hasLength(2));
      final r = rq.adds.single;
      expect(r.auth, rq.endpoint.authorization);
      expect(utf8.decode(r.body), 'magnet:?xt=urn:btih:$_hash');
      expect(r.query, {
        'overwrite': 'true',
        'output_folder': '/tmp/a b',
        'only_files': '1',
        'initial_peers': '1.1.1.1:1',
      });
    });

    test('添加种子文件内容', () async {
      await client.add(
        torrent: Uint8List.fromList([100, 101]),
        listOnly: true,
        timeout: const Duration(seconds: 5),
      );
      final r = rq.adds.single;
      expect(r.body, [100, 101]);
      expect(r.type, 'application/x-bittorrent');
      expect(r.query['list_only'], 'true');
    });

    test('下载情况：速度单位是 MiB/s，暂停时没有 live', () async {
      final s = await client.stats(_hash);
      expect(s.state, 'live');
      expect(s.livePeers, 12);
      expect(s.seenPeers, 80);
      expect(s.downloadSpeed, 2.5 * 1024 * 1024);
      expect(s.fileBytes(1), 250);
      expect(s.fileBytes(9), 0);
      rq.state = 'paused';
      final p = await client.stats(_hash);
      expect(p.livePeers, isNull);
      expect(p.downloadSpeed, isNull);
    });

    test('已经暂停 / 已经在下载 / 没有这个种子都不算错', () async {
      await client.start(_hash);
      await client.pause(_hash);
      await client.pause(_hash);
      await client.forget(_other);
      await client.delete(_other);
      expect(rq.named('pause'), hasLength(2));
    });

    test('错误：rqbit 的说明、404、认证不对、超时', () async {
      rq.addStatus = 400;
      await expectLater(
        client.add(magnet: 'x', timeout: const Duration(seconds: 5)),
        throwsA(
          isA<RqbitException>()
              .having((e) => e.status, 'status', 400)
              .having((e) => e.message, 'message', contains('decoding')),
        ),
      );
      await expectLater(
        client.stats(_other),
        throwsA(isA<RqbitException>().having((e) => e.notFound, 'nf', true)),
      );
      final wrong = RqbitClient(
        RqbitEndpoint(
          base: rq.endpoint.base,
          authorization: _auth('streambox', 'nope'),
        ),
      );
      await expectLater(
        wrong.hello(),
        throwsA(isA<RqbitException>().having((e) => e.status, 's', 401)),
      );
      rq
        ..addStatus = 200
        ..addDelay = const Duration(seconds: 2);
      await expectLater(
        client.add(magnet: 'x', timeout: const Duration(milliseconds: 200)),
        throwsA(isA<RqbitException>().having((e) => e.timeout, 't', true)),
      );
    });

    test('中转带上认证读流，播放器只看到本机令牌地址', () async {
      final media = client.streamUri(_hash, 1);
      expect(media.path, '/torrents/$_hash/stream/1');
      final offsets = <int>[];
      final relay = await PrivateRelay.start(
        rq.endpoint.base,
        media,
        {'authorization': rq.endpoint.authorization},
        mapBody: (offset, source) {
          offsets.add(offset);
          return source;
        },
      );
      addTearDown(relay.close);
      expect(relay.uri.userInfo, isEmpty);
      expect(relay.uri.toString(), isNot(contains('torrents')));
      final http = HttpClient();
      addTearDown(http.close);
      final req = await http.getUrl(relay.uri);
      req.headers.set('range', 'bytes=0-3');
      final res = await req.close();
      final body = await res.fold<List<int>>([], (a, b) => a..addAll(b));
      expect(res.statusCode, 206);
      expect(utf8.decode(body), 'abcd');
      final hit = rq.named('1').single;
      expect(hit.auth, rq.endpoint.authorization);
      expect(offsets, [0]);
    });
  });

  group('rqbit 子进程', () {
    RqbitProcess make(
      _Starter starter, {
      bool found = true,
      ProcessStarter? start,
      _Gate? probe,
    }) => RqbitProcess(
      downloads: () async => Directory('${tmp.path}/downloads'),
      state: () async => Directory('${tmp.path}/state'),
      locate: () => found ? File('${tmp.path}/rqbit') : null,
      start: start ?? starter.call,
      client: probe == null ? null : (ep) => _BlockedProbe(ep, probe),
      supported: true,
      readyTimeout: Duration(seconds: probe == null ? 2 : 8),
    );

    test('退出中断未完成的就绪检查，立即清理 pid，迟到的 hello 不能复活进程', () async {
      final starter = _Starter();
      final probe = _Gate();
      final engine = make(starter, probe: probe);
      final failed = expectLater(
        engine.ensureStarted(),
        throwsA(isA<MagnetEngineException>()),
      );
      await probe.entered.future;
      expect(engine.running, isFalse);
      final pid = File('${tmp.path}/state/rqbit.pid');
      if (Platform.isMacOS) expect(pid.existsSync(), isTrue);
      await Future.wait([
        engine.close(),
        engine.shutdown(),
      ]).timeout(const Duration(seconds: 1));
      await failed;
      expect(starter.processes.single.signals, [ProcessSignal.sigkill]);
      expect(pid.existsSync(), isFalse);
      probe.resume.complete();
      await pumpEventQueue();
      expect(engine.running, isFalse);
      await expectLater(
        engine.ensureStarted(),
        throwsA(isA<MagnetEngineException>()),
      );
      expect(starter.calls, hasLength(1));
    });

    test('Process.start 在关停后才返回：接管并结束，不重试；空闲关停后允许重新启动', () async {
      final starter = _Starter();
      final gate = _Gate();
      final engine = make(
        starter,
        start: (exe, args, env) async {
          await gate.wait();
          return starter.call(exe, args, env);
        },
      );
      final failed = expectLater(
        engine.ensureStarted(),
        throwsA(isA<MagnetEngineException>()),
      );
      await gate.entered.future;
      final stopped = engine.shutdown();
      gate.resume.complete();
      await stopped.timeout(const Duration(seconds: 1));
      await failed;
      expect(starter.processes.single.signals, [ProcessSignal.sigkill]);
      expect(engine.running, isFalse);
      await engine.ensureStarted();
      expect(starter.calls, hasLength(2));
      await engine.shutdown();
    });

    test('启动准备阶段退出，不会启动子进程', () async {
      final starter = _Starter();
      final engine = make(starter);
      final failed = expectLater(
        engine.ensureStarted(),
        throwsA(isA<MagnetEngineException>()),
      );
      await engine.shutdown();
      await failed;
      expect(starter.calls, isEmpty);
    });

    test('随机端口和口令只经环境变量传，准备好后返回地址，并发启动只起一个', () async {
      final starter = _Starter();
      final engine = make(starter);
      expect(engine.available, isTrue);
      final (a, b) = await (
        engine.ensureStarted(),
        engine.ensureStarted(),
      ).wait;
      expect(identical(a, b), isTrue);
      expect(starter.calls, hasLength(1));
      expect(engine.running, isTrue);
      final (exe, args, env) = starter.calls.single;
      expect(exe, '${tmp.path}/rqbit');
      expect(args.join(' '), contains('--http-api-listen-addr 127.0.0.1:'));
      // 不做局域网广播；UPnP 端口映射打开（内网节点也能连进来）
      expect(args, contains('--disable-lsd'));
      expect(args, isNot(contains('--disable-upnp-port-forward')));
      // 每个种子都多问一组公共 tracker
      final trackers = args[args.indexOf('--trackers-filename') + 1];
      expect(trackers, '${tmp.path}/state/trackers.txt');
      expect(
        File(trackers).readAsLinesSync(),
        containsAll(rqbitPublicTrackers),
      );
      expect(args.sublist(args.length - 4), [
        'server',
        'start',
        '--disable-persistence',
        '${tmp.path}/downloads',
      ]);
      expect(
        args.join(' '),
        isNot(contains(env['RQBIT_HTTP_BASIC_AUTH_USERPASS']!.split(':').last)),
      );
      expect(env['RQBIT_HTTP_BASIC_AUTH_USERPASS'], startsWith('streambox:'));
      expect(a.base.host, '127.0.0.1');
      expect(Directory('${tmp.path}/downloads').existsSync(), isTrue);
      if (Platform.isMacOS) {
        final pid = jsonDecode(
          File('${tmp.path}/state/rqbit.pid').readAsStringSync(),
        );
        expect(pid['pid'], 424242);
      }

      expect(identical(await engine.ensureStarted(), a), isTrue);
      await engine.shutdown();
      expect(engine.running, isFalse);
      expect(starter.processes.single.signals, [ProcessSignal.sigterm]);
      expect(File('${tmp.path}/state/rqbit.pid').existsSync(), isFalse);

      // 关掉后再用：重新启动，换一个口令
      final c = await engine.ensureStarted();
      expect(c.authorization, isNot(a.authorization));
      await engine.shutdown();
    });

    test('启动时崩溃换端口重试，三次都崩溃时报错带最后一行输出', () async {
      final starter = _Starter()..crashes = 2;
      final engine = make(starter);
      await engine.ensureStarted();
      expect(starter.calls, hasLength(3));
      await engine.shutdown();

      final always = _Starter()..crashes = 3;
      await expectLater(
        make(always).ensureStarted(),
        throwsA(
          isA<MagnetEngineException>()
              .having((e) => e.kind, 'kind', MagnetEngineError.crashed)
              .having(
                (e) => e.message,
                'msg',
                contains('address already in use'),
              ),
        ),
      );
    });

    test('半路退出后标记为没在运行，下次重新启动', () async {
      final starter = _Starter();
      final engine = make(starter);
      await engine.ensureStarted();
      starter.processes.single.exit(9);
      await pumpEventQueue();
      expect(engine.running, isFalse);
      await engine.ensureStarted();
      expect(starter.calls, hasLength(2));
      await engine.shutdown();
    });

    test('一直没准备好：结束进程并报错；没有程序、平台不支持时说明原因', () async {
      final starter = _Starter()..helloStatus = 503;
      await expectLater(
        make(starter).ensureStarted(),
        throwsA(
          isA<MagnetEngineException>().having(
            (e) => e.kind,
            'kind',
            MagnetEngineError.notReady,
          ),
        ),
      );
      expect(starter.processes.single.signals, [ProcessSignal.sigkill]);

      final missing = make(_Starter(), found: false);
      expect(missing.available, isFalse);
      await expectLater(
        missing.ensureStarted(),
        throwsA(
          isA<MagnetEngineException>().having(
            (e) => e.kind,
            'kind',
            MagnetEngineError.missing,
          ),
        ),
      );
      final unsupported = RqbitProcess(
        downloads: () async => tmp,
        state: () async => tmp,
        locate: () => File('${tmp.path}/rqbit'),
        supported: false,
      );
      expect(unsupported.available, isFalse);
      await expectLater(
        unsupported.ensureStarted(),
        throwsA(
          isA<MagnetEngineException>().having(
            (e) => e.kind,
            'kind',
            MagnetEngineError.unsupported,
          ),
        ),
      );
    });

    test('macOS：上次留下的 pid 文件问不通时只删文件', () async {
      if (!Platform.isMacOS) return;
      final dir = Directory('${tmp.path}/state')..createSync();
      final pidFile = File('${dir.path}/rqbit.pid')
        ..writeAsStringSync(
          jsonEncode({
            'pid': 999999,
            'base': 'http://127.0.0.1:1/',
            'auth': 'Basic x',
          }),
        );
      final engine = make(_Starter());
      await engine.ensureStarted();
      final pid = jsonDecode(pidFile.readAsStringSync());
      expect(pid['pid'], 424242);
      await engine.shutdown();
    });
  });

  group('边下边播服务', () {
    late _FakeRqbit rq;
    late _FakeEngine engine;
    late _TestCache cache;
    late int limit;

    MagnetStreamService make({
      bool Function()? deleteAfterPlayback,
      Duration metadataTimeout = const Duration(seconds: 5),
      Duration initializationTimeout = const Duration(seconds: 5),
      Duration idleShutdown = const Duration(minutes: 10),
    }) {
      final s = MagnetStreamService(
        engine: engine,
        cache: cache,
        cacheLimit: () => limit,
        deleteAfterPlayback: deleteAfterPlayback,
        metadataTimeout: metadataTimeout,
        initializationTimeout: initializationTimeout,
        idleShutdown: idleShutdown,
      );
      addTearDown(s.dispose);
      return s;
    }

    MagnetSource source({
      MagnetFileHint? file,
      bool disc = false,
    }) => MagnetSource(
      infoHash: _hash,
      magnet:
          'magnet:?xt=urn:btih:$_hash&dn=Show&tr=udp%3A%2F%2F192.168.1.2%3A80',
      title: 'Show S01',
      file: file,
      disc: disc,
    );

    setUp(() async {
      rq = await _FakeRqbit.start();
      engine = _FakeEngine(rq.endpoint);
      cache = _TestCache(() async => Directory('${tmp.path}/downloads'));
      limit = 10 * _gib;
    });
    tearDown(() => rq.close());

    Future<File> writeEpisode(int index) async {
      final folder = await cache.folderFor(_hash);
      final path = (rq.files[index]['components'] as List).join('/');
      final file = File('${folder.path}/$path');
      await file.create(recursive: true);
      await file.writeAsBytes(List.filled(index == 0 ? 900 : 250, 1));
      return file;
    }

    test('默认看完就删：只删本集、保留同种其他集和种子，更新占用', () async {
      final service = make();
      final first = await writeEpisode(0);
      final second = await writeEpisode(1);
      final stream = await service.prepare(source(), episode: 1);
      await cache.saved.future;
      await service.release(stream, reason: MagnetRelease.completed);
      expect(await first.exists(), isFalse);
      expect(await second.length(), 250);
      expect(await cache.torrentFile(_hash), rq.metadata);
      expect(await service.cacheSize(), 250);
      expect(rq.named('forget'), hasLength(1));
      expect(rq.named('delete'), isEmpty);
    });

    test('关闭开关或中途退出保留缓存，下次播完按最新开关删除', () async {
      var enabled = false;
      final service = make(deleteAfterPlayback: () => enabled);
      final file = await writeEpisode(0);
      final first = await service.prepare(source(), episode: 1);
      await service.release(first, reason: MagnetRelease.completed);
      expect(await file.exists(), isTrue);
      enabled = true;
      final again = await service.prepare(source(), episode: 1);
      await service.release(again, reason: MagnetRelease.stopped);
      expect(await file.exists(), isTrue);
      expect(rq.named('forget'), isEmpty);
      final last = await service.prepare(source(), episode: 1);
      await service.release(last, reason: MagnetRelease.completed);
      expect(await file.exists(), isFalse);
    });

    test('同一合集另一集仍被使用时延迟删除，不影响另一个播放会话', () async {
      final service = make();
      final file = await writeEpisode(0);
      final a = await service.prepare(source(), episode: 1);
      final b = await service.prepare(source(), episode: 2);
      await service.release(a, reason: MagnetRelease.completed);
      expect(await file.exists(), isTrue);
      expect(rq.named('forget'), isEmpty);
      await service.release(b);
      expect(await file.exists(), isFalse);
    });

    test('准备重播接管旧流时取消删除；引擎未释放文件也不能删', () async {
      final service = make();
      final file = await writeEpisode(0);
      final first = await service.prepare(source(), episode: 1);
      final gate = rq.statsGate = _Gate();
      final releasing = service.release(first, reason: MagnetRelease.completed);
      await gate.entered.future;
      rq.statsGate = null;
      final second = await service.prepare(source(), episode: 1);
      gate.resume.complete();
      await releasing;
      await service.release(second);
      expect(await file.exists(), isTrue);
      expect(rq.named('forget'), isEmpty);
      final third = await service.prepare(source(), episode: 1);
      rq.forgetFails = true;
      await service.release(third, reason: MagnetRelease.completed);
      expect(rq.named('forget'), hasLength(1));
      expect(await file.exists(), isTrue);
    });

    test('按视频清理不越过缓存目录，不跟随符号链接', () async {
      final folder = await cache.folderFor(_hash);
      final outside = File('${tmp.path}/outside.mkv');
      await outside.writeAsString('keep');
      expect(await cache.removeVideo(_hash, '../../outside.mkv'), isFalse);
      expect(await cache.removeVideo(_hash, outside.path), isFalse);
      if (!Platform.isWindows) {
        await Link('${folder.path}/link').create(tmp.path);
        expect(await cache.removeVideo(_hash, 'link/outside.mkv'), isFalse);
      }
      expect(await outside.readAsString(), 'keep');
    });

    test('补片只请求一个字节；共享、入站节点、缺片已到或 seek 时不打断下载', () async {
      final service = make();
      rq.metadata = Uint8List.fromList(
        ascii.encode('d4:infod12:piece lengthi200eee'),
      );
      final a = await service.prepare(source(), episode: 1);
      await service.prioritizeGap(a, 200, cancel: CancelToken());
      expect(rq.ranges, ['bytes=200-200']);
      var waiting = true;
      Future<void> recover() =>
          service.requeueGap(a, 200, stillBlocked: () => waiting);
      final cast = await service.prepare(source(), episode: 1);
      await recover();
      expect(rq.named('peer_stats'), isEmpty);
      await service.release(cast);
      rq.outboundPeer = false;
      await recover();
      expect(rq.named('haves'), isEmpty);
      rq.outboundPeer = true;
      rq.bits = [0xc0, 0]; // 片 1 已在轮询和执行重排之间通过校验。
      await recover();
      expect(rq.named('haves'), hasLength(1));
      rq.bits = [0xa0, 0];
      final gate = rq.peersGate = _Gate();
      final pending = recover();
      await gate.entered.future;
      waiting = false;
      gate.resume.complete();
      await pending;
      expect(rq.named('pause'), isEmpty);
      await service.release(a);
    });

    test('恢复下载暂时失败时下一轮只重试 start；仅交还主动连接，退出后不能复活', () async {
      final service = make();
      rq.metadata = Uint8List.fromList(
        ascii.encode('d4:infod12:piece lengthi200eee'),
      );
      final stream = await service.prepare(source(), episode: 1);
      rq.failStartOnce = true;
      await service.requeueGap(stream, 200, stillBlocked: () => true);
      expect(rq.state, 'paused');
      await service.stats(stream);
      // prepare 会等同一哈希尚未完成的写队列。
      final next = await service.prepare(source(), episode: 1);
      expect(rq.state, 'live');
      expect(rq.named('pause'), hasLength(1));
      expect(rq.named('start'), hasLength(2));
      expect(utf8.decode(rq.named('add_peers').single.body), '192.0.2.1:6881');
      await service.release(next);
      final gate = rq.pauseGate = _Gate();
      final work = service.requeueGap(stream, 200, stillBlocked: () => true);
      await gate.entered.future;
      final releasing = service.release(stream);
      gate.resume.complete();
      await Future.wait([work, releasing]);
      expect(rq.state, 'paused');
      expect(rq.named('start'), hasLength(2));
    });

    test('位图按高位优先，跳过上集和填充，截断跨文件分片并保留中间空洞', () async {
      rq.files.insert(1, {
        'name': 'padding',
        'length': 50,
        'attributes': {'padding': true},
      });
      rq.metadata = Uint8List.fromList(
        ascii.encode('d4:infod5:filesld6:lengthi900eee12:piece lengthi200eee'),
      );
      final service = make();
      final stream = await service.prepare(source(), season: 1, episode: 2);
      expect(stream.fileIndex, 2);
      final pieces = await service.cachedPieces(stream);
      // 第 0、4、5、7、9 片已校验。第 0 片和本集无关，4、9 两片只有部分落在本集。
      expect(pieces?.bytes, 600);
      expect(pieces?.ranges, [(0.0, .25), (.45, .65), (.85, 1.0)]);
      expect(rq.named('haves').single.auth, rq.endpoint.authorization);
      expect(rq.named('metadata'), isEmpty);
      rq.bits = [0xff, 0xff];
      expect((await service.cachedPieces(stream))?.ranges, [(0.0, 1.0)]);
      rq.bits = [0, 0];
      expect((await service.cachedPieces(stream))?.ranges, isEmpty);
      rq.bits = [0xff];
      expect(await service.cachedPieces(stream), isNull);
      rq.bitCount = 8;
      expect(await service.cachedPieces(stream), isNull);
      await service.release(stream);
    });

    test('种子缺少可信的分片长度时不猜测，忽略注释里伪装的字段', () {
      for (final metadata in [
        'd7:comment19:12:piece lengthi10e4:infodee',
        'd4:infod12:piece lengthi0eee',
        'd4:infod12:piece lengthi200',
        'd4:infod6:pieces99999:x',
      ]) {
        expect(
          MagnetPieceLayout.fromTorrent(
            Uint8List.fromList(ascii.encode(metadata)),
            offset: 0,
            length: 100,
            total: 100,
          ),
          isNull,
        );
      }
    });

    test('重开已缓存的一集：等校验完成，已选对文件不再提交 only_files', () async {
      final service = make();
      final first = await service.prepare(source(), episode: 2);
      await cache.saved.future;
      await service.release(first);
      rq.requests.clear();
      rq.files[0]['included'] = false;
      rq.files[1]['included'] = true;
      rq.state = 'initializing';
      final checking = Completer<void>();
      final opening = service.prepare(
        source(),
        episode: 2,
        onStage: (stage) {
          if (stage == MagnetPrepareStage.checking) checking.complete();
        },
      );
      await checking.future.timeout(const Duration(seconds: 2));
      expect(service.active, isEmpty);
      expect(rq.named('update_only_files'), isEmpty);
      rq.state = 'live';
      final reopened = await opening;
      expect(reopened.fileIndex, 1);
      expect(rq.named('update_only_files'), isEmpty);
      expect(rq.named('resolve_magnet'), isEmpty);
      await service.release(reopened);
    });

    test('暂停在校验中的合集：先恢复校验，再从上集切到本集', () async {
      final service = make();
      rq.state = 'initializing';
      rq.initializingPaused = true;
      rq.files[0]['included'] = true;
      rq.files[1]['included'] = false;
      final stream = await service.prepare(source(), episode: 2);
      final start = rq.named('start').single;
      final change = rq.named('update_only_files').single;
      expect(rq.requests.indexOf(start), lessThan(rq.requests.indexOf(change)));
      expect(jsonDecode(utf8.decode(change.body)), {
        'only_files': [1],
      });
      expect(stream.fileIndex, 1);
      await service.release(stream);
    });

    test('查询就绪后更新仍撞上初始化时重试，其他拒绝不盲目重试', () async {
      final service = make();
      rq.conflictOnce = true;
      final stream = await service.prepare(source(), episode: 1);
      expect(rq.named('update_only_files'), hasLength(2));
      await service.release(stream);
      rq.requests.clear();
      rq.selectError = 'only_files contains invalid value';
      await expectLater(
        service.prepare(source(), episode: 2),
        throwsA(
          isA<MagnetPrepareException>().having(
            (e) => e.kind,
            'kind',
            MagnetPrepareFailure.rejected,
          ),
        ),
      );
      expect(rq.named('update_only_files'), hasLength(1));
    });

    test('校验中取消，不再更新文件', () async {
      rq.state = 'initializing';
      final service = make();
      final cancel = CancelToken();
      await expectLater(
        service.prepare(
          source(),
          episode: 1,
          cancel: cancel,
          onStage: (stage) {
            if (stage == MagnetPrepareStage.checking) cancel.cancel();
          },
        ),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      expect(service.active, isEmpty);
      expect(rq.named('update_only_files'), isEmpty);
    });

    test('校验有独立超时，不误报元数据失败', () async {
      rq.state = 'initializing';
      final service = make(
        initializationTimeout: const Duration(milliseconds: 100),
      );
      await expectLater(
        service.prepare(source(), episode: 1),
        throwsA(
          isA<MagnetPrepareException>().having(
            (e) => e.message,
            'message',
            contains('校验本机缓存超时'),
          ),
        ),
      );
      expect(rq.named('update_only_files'), isEmpty);
      expect(service.active, isEmpty);
    });

    test('续播 11:33：跳过已校验的头尾，按历史时长从续播窗口首个缺口顺序预读', () async {
      final service = make();
      rq.files[1]['length'] = 1440 << 20;
      final stream = await service.prepare(source(), episode: 2);
      final ready = Completer<void>();
      await service.prioritizeStartup(
        stream,
        position: const Duration(minutes: 11, seconds: 33),
        duration: const Duration(minutes: 24),
        pieces: (
          bytes: 10 << 20,
          ranges: [
            (0.0, 4 / 1440),
            (692 / 1440, 694 / 1440),
            (696 / 1440, 699 / 1440),
            (1439 / 1440, 1.0),
          ],
        ),
        until: ready.future,
      );
      ready.complete();
      expect(rq.ranges, ['bytes=${694 << 20}-${(701 << 20) - 1}']);
      await service.release(stream);
    });

    test('缺少时长时从头填空洞；启动窗口、尾部索引都已缓存则不重复读取', () async {
      final service = make();
      rq.files[1]['length'] = 16 << 20;
      final stream = await service.prepare(source(), episode: 2);
      final ready = Completer<void>();
      await service.prioritizeStartup(
        stream,
        position: const Duration(minutes: 11),
        pieces: (bytes: 5 << 20, ranges: [(0.0, .25), (15 / 16, 1.0)]),
        until: ready.future,
      );
      expect(rq.ranges, ['bytes=4194304-8388607']);
      rq.ranges.clear();
      await service.prioritizeStartup(
        stream,
        pieces: (bytes: 9 << 20, ranges: [(0.0, .5), (15 / 16, 1.0)]),
        until: ready.future,
      );
      ready.complete();
      expect(rq.ranges, isEmpty);
      await service.release(stream);
    });

    test('MKV 从头只预读连续片头，续播则包含 Cues 和目标窗口', () async {
      final service = make();
      rq.files[1]['length'] = 64 << 20;
      final stream = await service.prepare(source(), season: 1, episode: 2);
      final ready = Completer<void>();
      await service.prioritizeStartup(stream, until: ready.future);
      expect(rq.ranges, ['bytes=0-8388607']);
      rq.ranges.clear();
      await service.prioritizeStartup(
        stream,
        until: ready.future,
        position: const Duration(minutes: 1),
        duration: const Duration(minutes: 2),
      );
      ready.complete();
      expect(
        rq.ranges,
        unorderedEquals([
          'bytes=0-262143',
          'bytes=${31 << 20}-${(40 << 20) - 1}',
          'bytes=${63 << 20}-${(64 << 20) - 1}',
        ]),
      );
      await service.release(stream);
    });

    test('MP4 从头仍预读所选集的连续窗口和尾部索引，使用有界 Range 和本机认证', () async {
      final service = make();
      rq.files[1]['length'] = 16 << 20;
      rq.files[1]['components'] = ['Show', 'Show.S01E02.1080p.mp4'];
      final stream = await service.prepare(source(), season: 1, episode: 2);
      final ready = Completer<void>();
      await service.prioritizeStartup(stream, until: ready.future);
      ready.complete();
      expect(
        rq.ranges,
        unorderedEquals(['bytes=0-8388607', 'bytes=15728640-16777215']),
      );
      final reads = rq.requests.where((r) => r.segs.contains('stream'));
      expect(reads, hasLength(2));
      for (final read in reads) {
        expect(read.method, 'GET');
        expect(read.path, '/torrents/$_hash/stream/1');
        expect(read.auth, rq.endpoint.authorization);
      }
      await service.release(stream);
    });

    test('小文件只读一次；收到响应头后仍在等分片时，媒体就绪可立即取消预读', () async {
      final service = make();
      final stream = await service.prepare(source(), season: 1, episode: 1);
      final gate = rq.streamGate = _Gate();
      final ready = Completer<void>();
      var done = false;
      final work = service
          .prioritizeStartup(stream, until: ready.future)
          .whenComplete(() => done = true);
      try {
        await gate.entered.future.timeout(const Duration(seconds: 2));
        expect(rq.ranges, ['bytes=0-899']);
        expect(done, isFalse);
        ready.complete();
        await work.timeout(const Duration(seconds: 2));
        expect(rq.state, 'live');
      } finally {
        gate.resume.complete();
        await service.release(stream);
      }
    });

    test('索引给了文件：直接添加只下这个文件，存下种子文件', () async {
      final service = make();
      final stages = <MagnetPrepareStage>[];
      final stream = await service.prepare(
        source(
          file: const MagnetFileHint(
            index: 1,
            path: 'Show.S01E02.1080p.mkv',
            size: 1000,
          ),
        ),
        season: 1,
        episode: 2,
        onStage: stages.add,
      );
      expect(stages, [MagnetPrepareStage.engine, MagnetPrepareStage.metadata]);
      expect(stream.fileIndex, 1);
      expect(stream.fileLength, 1000);
      expect(stream.media.path, '/torrents/$_hash/stream/1');
      expect(stream.headers, {'authorization': rq.endpoint.authorization});
      expect(rq.named('resolve_magnet'), isEmpty);
      final add = rq.adds.single;
      expect(add.query['only_files'], '1');
      expect(add.query['output_folder'], '${tmp.path}/downloads/$_hash');
      // 局域网 tracker 去掉了
      expect(utf8.decode(add.body), isNot(contains('192.168')));
      expect(
        jsonDecode(utf8.decode(rq.named('update_only_files').single.body)),
        {
          'only_files': [1],
        },
      );
      expect(rq.named('start'), isEmpty, reason: 'live 无需再次启动');
      expect(service.active, {_hash});
      await cache.saved.future;
      expect(await cache.torrentFile(_hash), rq.metadata);
    });

    test('纯磁力只解析一次，列文件、添加和下次换集复用同一份种子', () async {
      final service = make();
      final stream = await service.prepare(source(), season: 1, episode: 1);
      expect(stream.fileIndex, 0);
      final resolve = rq.named('resolve_magnet').single;
      expect(utf8.decode(resolve.body), 'magnet:?xt=urn:btih:$_hash&dn=Show');
      expect(resolve.type, 'text/plain');
      expect(rq.named('metadata'), isEmpty);
      final [list, add] = rq.adds.toList();
      expect(list.body, rq.metadata);
      expect(add.body, rq.metadata);
      expect(list.query['list_only'], 'true');
      expect(list.query.containsKey('output_folder'), isFalse);
      expect(add.query['only_files'], '0');
      expect(add.query.containsKey('initial_peers'), isFalse);
      await cache.saved.future;
      await service.release(stream);
      expect(rq.named('pause'), hasLength(1));

      rq.requests.clear();
      final again = await service.prepare(source(), season: 1, episode: 2);
      expect(again.fileIndex, 1);
      expect(rq.named('resolve_magnet'), isEmpty);
      for (final r in rq.adds) {
        expect(r.body, rq.metadata);
        expect(r.type, 'application/x-bittorrent');
      }
      // 之前暂停了：要继续下载
      expect(rq.state, 'live');
      expect(rq.named('metadata'), isEmpty);
      await service.release(again);
    });

    test('旧引擎没有 resolve_magnet 时复用列文件拿到的节点', () async {
      rq.resolveStatus = 404;
      await make().prepare(source(), season: 1, episode: 2);
      final [list, add] = rq.adds.toList();
      expect(list.query['list_only'], 'true');
      expect(utf8.decode(add.body), startsWith('magnet:'));
      expect(add.query['only_files'], '1');
      expect(add.query['initial_peers'], '1.2.3.4:6881,5.6.7.8:51413');
      await cache.saved.future;
    });

    test('解析结果不匹配时不下载；解析报错不重复等一轮', () async {
      final service = make();
      rq.torrentHash = _other;
      await expectLater(
        service.prepare(source()),
        throwsA(isA<MagnetPrepareException>()),
      );
      expect(rq.adds.single.query['list_only'], 'true');
      rq.requests.clear();
      rq.resolveStatus = 500;
      await expectLater(
        service.prepare(source()),
        throwsA(isA<MagnetPrepareException>()),
      );
      expect(rq.adds, isEmpty);
      expect(await cache.torrentFile(_hash), isNull);
    });

    test('种子里没有这一集、原盘、链接无效：不添加，说明原因', () async {
      final service = make();
      await expectLater(
        service.prepare(source(), season: 1, episode: 5),
        throwsA(
          isA<MagnetPrepareException>()
              .having((e) => e.kind, 'kind', MagnetPrepareFailure.noFile)
              .having((e) => e.message, 'msg', contains('第 5 集')),
        ),
      );
      expect(rq.adds.single.query['list_only'], 'true');
      await expectLater(
        service.prepare(source(disc: true)),
        throwsA(
          isA<MagnetPrepareException>().having(
            (e) => e.kind,
            'kind',
            MagnetPrepareFailure.disc,
          ),
        ),
      );
      await expectLater(
        service.prepare(
          const MagnetSource(infoHash: _hash, magnet: 'http://x', title: 'x'),
        ),
        throwsA(
          isA<MagnetPrepareException>().having(
            (e) => e.kind,
            'kind',
            MagnetPrepareFailure.badLink,
          ),
        ),
      );
      rq.files = [
        {
          'name': '00001.m2ts',
          'components': ['M', 'BDMV', 'STREAM', '00001.m2ts'],
          'length': 5,
        },
      ];
      await expectLater(
        service.prepare(source()),
        throwsA(
          isA<MagnetPrepareException>().having(
            (e) => e.kind,
            'kind',
            MagnetPrepareFailure.disc,
          ),
        ),
      );
      expect(service.active, isEmpty);
    });

    test('取不到元数据、rqbit 报错、引擎起不来：分开报', () async {
      rq.addDelay = const Duration(seconds: 2);
      final service = make(metadataTimeout: const Duration(milliseconds: 200));
      final hinted = source(
        file: const MagnetFileHint(index: 1, path: 'x', size: 1000),
      );
      await expectLater(
        service.prepare(hinted, season: 1, episode: 2),
        throwsA(
          isA<MagnetPrepareException>()
              .having((e) => e.kind, 'kind', MagnetPrepareFailure.noMetadata)
              .having((e) => e.message, 'msg', contains('元数据')),
        ),
      );
      // 已经交给 rqbit 的要停下
      await pumpEventQueue();
      expect(rq.named('pause'), hasLength(1));

      rq
        ..addDelay = Duration.zero
        ..addStatus = 400;
      await expectLater(
        service.prepare(source()),
        throwsA(
          isA<MagnetPrepareException>().having(
            (e) => e.kind,
            'kind',
            MagnetPrepareFailure.rejected,
          ),
        ),
      );
      engine.error = const MagnetEngineException(
        MagnetEngineError.missing,
        '这个安装包缺少磁力播放组件',
      );
      await expectLater(
        service.prepare(source()),
        throwsA(
          isA<MagnetPrepareException>()
              .having((e) => e.kind, 'kind', MagnetPrepareFailure.engine)
              .having((e) => e.message, 'msg', contains('缺少')),
        ),
      );
    });

    test('取消：抛出取消，已经交给 rqbit 的停下来', () async {
      rq.addDelay = const Duration(milliseconds: 500);
      final service = make();
      final cancel = CancelToken();
      final future = service.prepare(
        source(file: const MagnetFileHint(index: 0, path: 'x')),
        season: 1,
        episode: 1,
        cancel: cancel,
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      cancel.cancel();
      await expectLater(
        future,
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.cancel,
          ),
        ),
      );
      await pumpEventQueue();
      expect(rq.named('pause'), hasLength(1));
      expect(service.active, isEmpty);
    });

    test('旧流等 stats 时下一集已启动：不暂停、不覆盖进度，重复放手无效', () async {
      final service = make();
      final old = await service.prepare(source(), episode: 1);
      final gate = rq.statsGate = _Gate();
      final releasing = service.release(old);
      await gate.entered.future;
      rq.statsGate = null; // 只挂起旧流的统计，新一集应能独立检查初始化状态。
      final next = await service.prepare(source(), episode: 2);
      gate.resume.complete();
      await releasing;
      await service.release(old);
      expect(service.active, {_hash});
      expect(rq.named('pause'), isEmpty);
      expect(rq.state, 'live');
      await service.release(next);
      expect(rq.named('pause'), hasLength(1));
      expect(await service.cacheSize(), 1150);
    });

    test('新一集还在启动引擎时，旧流不暂停，同哈希不会被空闲关机或清缓存', () async {
      final service = make(idleShutdown: const Duration(milliseconds: 30));
      final old = await service.prepare(source(), episode: 1);
      final stats = rq.statsGate = _Gate();
      final releasing = service.release(old);
      await stats.entered.future;
      final start = engine.startGate = _Gate();
      final preparing = service.prepare(source(), episode: 2);
      await start.entered.future;
      stats.resume.complete();
      await releasing;
      expect(await service.clearCache(), isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(engine.shutdowns, 0);
      expect(rq.named('pause'), isEmpty);
      start.resume.complete();
      await service.release(await preparing);
      expect(rq.named('pause'), hasLength(1));
    });

    test('已发出的 pause 先结束，再让同哈希的新流启动', () async {
      final service = make();
      final old = await service.prepare(source(), episode: 1);
      final pause = rq.pauseGate = _Gate();
      final releasing = service.release(old);
      await pause.entered.future;
      final preparing = service.prepare(source(), episode: 2);
      await pumpEventQueue();
      expect(rq.named('start'), isEmpty);
      pause.resume.complete();
      await releasing;
      final next = await preparing;
      expect(rq.named('start'), hasLength(1));
      expect(rq.state, 'live');
      await service.release(next);
    });

    test('接手下载的请求在 add 之前取消，最后一个持有者仍然负责暂停', () async {
      final service = make();
      final old = await service.prepare(source(), episode: 1);
      final gate = engine.startGate = _Gate();
      final cancel = CancelToken();
      final preparing = service.prepare(source(), episode: 2, cancel: cancel);
      await gate.entered.future;
      await service.release(old);
      expect(rq.named('pause'), isEmpty);
      final pause = rq.pauseGate = _Gate();
      cancel.cancel();
      gate.resume.complete();
      await expectLater(preparing, throwsA(isA<DioException>()));
      await pause.entered.future.timeout(const Duration(seconds: 1));
      pause.resume.complete();
      expect(rq.named('pause'), hasLength(1));
      expect(service.active, isEmpty);
    });

    test('扫描完成后种子进入准备阶段，旧淘汰名单失效', () async {
      final service = make();
      limit = 1;
      await cache.touch(_hash, downloaded: 500);
      final gate = cache.overflowGate = _Gate();
      final evict = service.evict();
      await gate.entered.future;
      final start = engine.startGate = _Gate();
      final preparing = service.prepare(source(), episode: 1);
      await start.entered.future;
      gate.resume.complete();
      await evict;
      expect(cache.removed.isCompleted, isFalse);
      expect(await service.clearCache(), isFalse);
      start.resume.complete();
      final stream = await preparing;
      await service.evict();
      expect(cache.removed.isCompleted, isFalse);
      expect(rq.named('forget'), isEmpty);
      await service.release(stream); // 等缓存标记写完后再删除测试目录。
    });

    test('清理等待 forget 时同种子重新准备：不删目录，等 forget 完再添加', () async {
      final service = make();
      final old = await service.prepare(source(), episode: 1);
      await service.release(old);
      final gate = rq.forgetGate = _Gate();
      final clear = service.clearCache();
      await gate.entered.future;
      final preparing = service.prepare(source(), episode: 2);
      await pumpEventQueue();
      expect(rq.named('start'), isEmpty);
      gate.resume.complete();
      expect(await clear, isFalse);
      final next = await preparing;
      expect(cache.removed.isCompleted, isFalse);
      expect(rq.state, 'live');
      await service.release(next);
    });

    test('删除已开始时，新流等删除结束再使用目录', () async {
      final service = make();
      await cache.touch(_hash, downloaded: 500);
      limit = 1;
      final gate = cache.removeGate = _Gate();
      final evict = service.evict();
      await gate.entered.future;
      final stages = <MagnetPrepareStage>[];
      final preparing = service.prepare(
        source(),
        episode: 1,
        onStage: stages.add,
      );
      await pumpEventQueue();
      expect(stages, [MagnetPrepareStage.engine]);
      gate.resume.complete();
      await evict;
      await preparing;
      await cache.saved.future;
      expect(await cache.torrentFile(_hash), rq.metadata);
    });

    test('连续放手不等待缓存扫描，后台只执行一轮淘汰', () async {
      final service = make();
      final a = await service.prepare(source(), episode: 1);
      final b = await service.prepare(source(), episode: 2);
      final gate = cache.overflowGate = _Gate();
      await service.release(a).timeout(const Duration(seconds: 1));
      await service.release(b).timeout(const Duration(seconds: 1));
      await gate.entered.future.timeout(const Duration(seconds: 2));
      expect(cache.scans, 1);
      expect(rq.named('pause'), hasLength(1));
      final clear = service.clearCache();
      expect(cache.removed.isCompleted, isFalse);
      gate.resume.complete();
      expect(await clear, isTrue);
      expect(cache.removed.isCompleted, isTrue);
    });

    test('放手：暂停、淘汰超限的旧缓存；都不播了过一会儿关掉引擎', () async {
      final service = make(idleShutdown: const Duration(milliseconds: 100));
      final old = Directory('${tmp.path}/downloads/$_other')
        ..createSync(recursive: true);
      File('${old.path}/v.mkv').writeAsBytesSync(List.filled(4000, 1));
      File('${old.path}/.streambox-used')
        ..writeAsStringSync('x')
        ..setLastModifiedSync(DateTime(2020));

      final a = await service.prepare(source(), season: 1, episode: 1);
      final b = await service.prepare(source(), season: 1, episode: 2);
      limit = 1000;
      await service.release(a);
      // 另一集还在播：不暂停，正在播的不删
      expect(rq.named('pause'), isEmpty);
      await cache.removed.future.timeout(const Duration(seconds: 2));
      expect(old.existsSync(), isFalse);
      expect(Directory('${tmp.path}/downloads/$_hash').existsSync(), isTrue);
      expect(await service.clearCache(), isFalse);

      await service.release(b);
      expect(rq.named('pause'), hasLength(1));
      expect(engine.shutdowns, 0);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(engine.shutdowns, 1);

      expect(await service.clearCache(), isTrue);
      expect(await cache.entries(), isEmpty);
    });

    test('索引存了种子文件：不用磁力，直接用它添加，存进本机缓存；本机有了就不再要', () async {
      final service = make();
      final fromIndex = Uint8List.fromList(
        utf8.encode('d4:infod4:name5:indexee'),
      );
      var asked = 0;
      Future<Uint8List?> fetch() async {
        asked++;
        return fromIndex;
      }

      final stream = await service.prepare(
        source(
          file: const MagnetFileHint(
            index: 1,
            path: 'Show.S01E02.1080p.mkv',
            size: 1000,
          ),
        ),
        season: 1,
        episode: 2,
        torrentFile: fetch,
      );
      expect(stream.fileIndex, 1);
      expect(asked, 1);
      expect(rq.named('resolve_magnet'), isEmpty);
      final [list, add] = rq.adds.toList();
      expect(list.query['list_only'], 'true');
      expect(add.query['only_files'], '1');
      for (final r in rq.adds) {
        expect(r.body, fromIndex);
        expect(r.type, 'application/x-bittorrent');
      }
      await cache.saved.future;
      expect(rq.named('metadata'), isEmpty);
      expect(await cache.torrentFile(_hash), fromIndex);
      await service.release(stream);

      rq.requests.clear();
      final next = await service.prepare(
        source(),
        season: 1,
        episode: 1,
        torrentFile: fetch,
      );
      expect(asked, 1);
      for (final r in rq.adds) {
        expect(r.body, fromIndex);
      }
      await service.release(next);
    });

    test('索引的种子文件对不上、拿不到：照常用磁力', () async {
      final service = make();
      rq
        ..torrentHash = _other
        ..resolveStatus = 405;
      final stream = await service.prepare(
        source(),
        season: 1,
        episode: 1,
        torrentFile: () async =>
            Uint8List.fromList(utf8.encode('d4:infod4:name5:otheree')),
      );
      expect(stream.fileIndex, 0);
      final [wrong, list, add] = rq.adds.toList();
      expect(wrong.type, 'application/x-bittorrent');
      for (final r in [list, add]) {
        expect(utf8.decode(r.body), startsWith('magnet:'));
      }
      await cache.saved.future;
      // 本机存的是 rqbit 自己取到的元数据，不是索引给错的那份
      expect(await cache.torrentFile(_hash), rq.metadata);
      await service.release(stream);

      final other = make();
      await Directory('${tmp.path}/downloads/$_hash').delete(recursive: true);
      rq.requests.clear();
      final fallback = await other.prepare(
        source(),
        season: 1,
        episode: 1,
        torrentFile: () => throw Exception('连不上索引'),
      );
      expect(utf8.decode(rq.adds.first.body), startsWith('magnet:'));
      await other.release(fallback);
    });

    test('预热：启动引擎，没人播时照样过一会儿关掉；启动失败不报错', () async {
      final service = make(idleShutdown: const Duration(milliseconds: 100));
      await service.warmUp();
      expect(engine.running, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(engine.shutdowns, 1);

      engine.error = const MagnetEngineException(
        MagnetEngineError.crashed,
        '磁力引擎启动失败',
      );
      await service.warmUp();
      expect(engine.running, isFalse);
    });

    test('又开始播时取消关引擎', () async {
      final service = make(idleShutdown: const Duration(milliseconds: 100));
      final a = await service.prepare(source(), season: 1, episode: 1);
      await service.release(a);
      final b = await service.prepare(source(), season: 1, episode: 1);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(engine.shutdowns, 0);
      await service.release(b);
    });
  });
}
