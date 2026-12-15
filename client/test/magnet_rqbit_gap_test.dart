import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/magnet/magnet_cache.dart';
import 'package:streambox/data/magnet/magnet_models.dart';
import 'package:streambox/data/magnet/magnet_stream_service.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_client.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_process.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/features/magnet/magnet_playback_window.dart';

const _size = 16 * 1024;
final _pieces = List.generate(
  8,
  (i) => Uint8List(_size)..fillRange(0, _size, i + 1),
);
final _info = [
  ...ascii.encode(
    'd6:lengthi${8 * _size}e4:name8:test.mkv12:piece lengthi${_size}e6:pieces160:',
  ),
  for (final piece in _pieces) ...sha1.convert(piece).bytes,
  101,
];

/// 仅本机的合成种子。第一次连接故意扣住第 3 片，继续提供后面所有片；
/// 重新分配后才补齐。每片恰好一个 BT 请求块。
Future<void> _serve(Socket socket, {required bool first}) async {
  final buffer = <int>[];
  var handshake = true;
  try {
    await for (final chunk in socket) {
      buffer.addAll(chunk);
      if (handshake) {
        if (buffer.length < 68) continue;
        socket.add([
          ...buffer.take(20),
          ...List.filled(8, 0),
          ...sha1.convert(_info).bytes,
          ...ascii.encode('-SB0001-012345678901'),
          0, 0, 0, 2, 5, 255, // bitfield
          0, 0, 0, 1, 1, // unchoke
        ]);
        buffer.removeRange(0, 68);
        handshake = false;
      }
      while (buffer.length >= 4) {
        final data = ByteData.sublistView(Uint8List.fromList(buffer));
        final length = data.getUint32(0);
        if (buffer.length < length + 4) break;
        if (length == 13 && buffer[4] == 6) {
          final i = data.getUint32(5);
          if (!first || i != 2) {
            socket.add([
              ...(ByteData(4)..setUint32(0, _size + 9)).buffer.asUint8List(),
              7,
              ...buffer.getRange(5, 13),
              ..._pieces[i],
            ]);
          }
        }
        buffer.removeRange(0, length + 4);
      }
    }
  } on SocketException {
    // pause 会断开已有节点。
  } finally {
    socket.destroy();
  }
}

void main() {
  final binary = File(
    Platform.isWindows ? 'windows/rqbit/rqbit.exe' : 'macos/rqbit/rqbit',
  );
  test('真实 rqbit：缓存 7/8 仍卡在第 3 片，重排后同一条中转连接无损读完', () async {
    final dir = await Directory.systemTemp.createTemp('streambox-gap-');
    addTearDown(() => dir.delete(recursive: true));
    final peer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(peer.close);
    var connections = 0;
    peer.listen((s) => unawaited(_serve(s, first: ++connections == 1)));
    final engine = RqbitProcess(
      downloads: () async => dir,
      state: () async => dir,
      locate: () => binary.absolute,
      start: (exe, args, env) => Process.start(
        exe,
        [
          '--disable-dht',
          '--disable-trackers',
          '--disable-lsd',
          '--disable-tcp-listen',
          '--disable-upnp-port-forward',
          '--peer-read-write-timeout',
          '60s',
          '--http-api-listen-addr',
          args[args.indexOf('--http-api-listen-addr') + 1],
          'server',
          'start',
          '--disable-persistence',
          dir.path,
        ],
        environment: env,
        includeParentEnvironment: false,
      ),
    );
    addTearDown(engine.close);
    final service = MagnetStreamService(
      engine: engine,
      cache: MagnetCache(() async => dir),
      cacheLimit: () => 1 << 30,
    );
    addTearDown(service.dispose);
    final hash = sha1.convert(_info).toString();
    final stream = await service.prepare(
      MagnetSource(
        infoHash: hash,
        magnet: 'magnet:?xt=urn:btih:$hash',
        title: 'test',
      ),
      torrentFile: () async =>
          Uint8List.fromList([...ascii.encode('d4:info'), ..._info, 101]),
    );
    addTearDown(() => service.release(stream));
    final window = MagnetPlaybackWindow(service, stream);
    final relay = await PrivateRelay.start(
      stream.endpoint.base,
      stream.media,
      stream.headers,
      mapBody: window.observe,
    );
    addTearDown(relay.close);
    final client = HttpClient()..findProxy = (_) => 'DIRECT';
    addTearDown(() => client.close(force: true));
    final response = await (await client.getUrl(relay.uri)).close();
    final body = BytesBuilder();
    final done = response.forEach(body.add);
    final rq = RqbitClient(stream.endpoint);
    await rq.addPeers(hash, ['127.0.0.1:${peer.port}']);
    final deadline = Stopwatch()..start();
    while (deadline.elapsed < const Duration(seconds: 5)) {
      if (body.length == 2 * _size &&
          (await service.cachedPieces(stream))?.bytes == 7 * _size) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    final pieces = (await service.cachedPieces(stream))!;
    expect(pieces.ranges, [(0.0, 2 / 8), (3 / 8, 1.0)]);
    expect(body.length, 2 * _size);
    expect(connections, 1);
    for (var i = 0; i < 24; i++) {
      window.tick(
        pieces: pieces,
        duration: Duration.zero,
        speed: 1,
        waiting: true,
      );
    }
    await done.timeout(const Duration(seconds: 5));
    expect(connections, 2);
    expect(body.takeBytes(), orderedEquals(_pieces.expand((p) => p)));
  }, skip: !binary.existsSync() || !(Platform.isMacOS || Platform.isWindows));
}
