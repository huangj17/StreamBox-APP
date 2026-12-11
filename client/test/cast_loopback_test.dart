import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/core/network/url_policy.dart';
import 'package:streambox/data/cast/dlna_controller.dart';
import 'package:streambox/data/cast/dlna_xml.dart';
import 'package:streambox/data/cast/renderer/dlna_renderer_server.dart';
import 'package:streambox/data/cast/renderer/ssdp_advertiser.dart';
import 'package:streambox/data/cast/ssdp_discovery.dart';

/// 发送端和接收端在本机回环上对接：找设备 → 取描述 → SOAP 控制 → 事件
void main() {
  late DlnaRendererServer server;
  late DlnaController controller;
  final commands = <RendererCommand>[];
  StreamSubscription<RendererCommand>? sub;

  setUp(() async {
    server = await DlnaRendererServer.start(
      host: '127.0.0.1',
      udn: 'uuid:test-renderer',
      name: 'StreamBox · 测试电视',
      model: 'TestTV',
      port: 0,
      bind: InternetAddress.loopbackIPv4,
      allowLoopback: true,
      // 不真的查 DNS：测试用的域名都当作公网地址
      checkUrl: (raw) => UrlPolicy.requireCastTarget(
        raw,
        lookup: (_) async => [InternetAddress('93.184.216.34')],
        ownAddresses: () async => const {},
      ),
    );
    commands.clear();
    sub = server.commands.listen(commands.add);
    final discovery = CastDiscovery(allowLoopback: true);
    final r = await discovery.describe(server.location);
    await discovery.close();
    controller = DlnaController(r!);
  });

  tearDown(() async {
    controller.close();
    await sub?.cancel();
    await server.close();
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);

  test('描述：StreamBox 接收端，控制地址在同一主机', () {
    final r = controller.renderer;
    expect(r.name, 'StreamBox · 测试电视');
    expect(r.isStreamBox, isTrue);
    expect(r.udn, 'uuid:test-renderer');
    expect(r.avTransport.path, '/dlna/AVTransport/control');
    expect(r.renderingControl?.path, '/dlna/RenderingControl/control');
  });

  test('设置地址 → 播放 → 查位置 → 跳转 → 暂停 → 停止', () async {
    expect(await controller.transport(), CastTransport.noMedia);
    const url = 'http://192.168.1.3:8123/cast/abc?x=1&y=2';
    final didl = didlLite(
      id: '0',
      title: '奥德赛 第1集',
      url: url,
      mime: 'video/mp4',
    );
    await controller.setUri(url, didl);
    await settle();
    expect(commands.single, isA<RendererLoad>());
    final load = commands.single as RendererLoad;
    expect(load.media.uri.toString(), url);
    expect(load.media.title, '奥德赛 第1集');
    expect(load.autoplay, isFalse);
    expect(await controller.transport(), CastTransport.stopped);

    await controller.play();
    await settle();
    expect(commands.last, isA<RendererPlay>());
    // 接收页开始播了
    server.report(
      state: TransportState.playing,
      position: const Duration(seconds: 30),
      duration: const Duration(minutes: 90),
    );
    expect(await controller.transport(), CastTransport.playing);
    final p = await controller.position();
    expect(p.duration, const Duration(minutes: 90));
    expect(p.position.inSeconds, inInclusiveRange(30, 31));
    expect(p.uri, url);

    await controller.seek(const Duration(minutes: 10, seconds: 5));
    await settle();
    expect(
      (commands.last as RendererSeek).position,
      const Duration(minutes: 10, seconds: 5),
    );

    await controller.pause();
    await settle();
    expect(commands.last, isA<RendererPause>());
    server.report(state: TransportState.paused);
    expect(await controller.transport(), CastTransport.paused);

    await controller.setVolume(35);
    await settle();
    expect((commands.last as RendererVolume).volume, 35);
    expect(await controller.volume(), 35);

    await controller.stop();
    await settle();
    expect(commands.last, isA<RendererStop>());
    expect(await controller.transport(), CastTransport.stopped);
  });

  test('正在播时换片：接着播新的', () async {
    const a = 'https://cdn.example.com/a.m3u8';
    await controller.setUri(a, '');
    await controller.play();
    server.report(state: TransportState.playing);
    await controller.setUri('https://cdn.example.com/b.m3u8', '');
    await settle();
    final load = commands.whereType<RendererLoad>().last;
    expect(load.autoplay, isTrue);
    expect(load.media.uri.path, '/b.m3u8');
  });

  test('本机地址、非 http 地址一律拒绝，没片子时不能播', () async {
    for (final bad in [
      'http://127.0.0.1:8080/x',
      'http://localhost/x',
      'http://169.254.1.1/x',
      'file:///sdcard/a.mp4',
      'rtsp://192.168.1.2/x',
    ]) {
      await expectLater(
        controller.setUri(bad, ''),
        throwsA(isA<UpnpError>().having((e) => e.code, 'code', 716)),
        reason: bad,
      );
    }
    await expectLater(
      controller.play(),
      throwsA(isA<UpnpError>().having((e) => e.code, 'code', 701)),
    );
    expect(commands, isEmpty);
  });

  test('只接受私网来源：本机来源在正式模式下被拒', () async {
    final strict = await DlnaRendererServer.start(
      host: '127.0.0.1',
      udn: 'uuid:strict',
      name: 'x',
      port: 0,
      bind: InternetAddress.loopbackIPv4,
    );
    final client = HttpClient();
    try {
      final req = await client.getUrl(strict.location);
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, HttpStatus.forbidden);
    } finally {
      client.close(force: true);
      await strict.close();
    }
  });

  test('GENA：订阅后马上推一次，状态变了再推 LastChange', () async {
    final events = StreamController<String>();
    final callback = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    callback.listen((req) async {
      final body = await utf8.decodeStream(req);
      if (req.method == 'NOTIFY' &&
          req.headers.value('nt') == 'upnp:event' &&
          req.headers.value('sid') != null) {
        events.add(body);
      }
      req.response.statusCode = 200;
      await req.response.close();
    });
    final client = HttpClient();
    try {
      final req = await client.openUrl(
        'SUBSCRIBE',
        server.location.replace(path: '/dlna/AVTransport/event'),
      );
      req.headers
        ..set('CALLBACK', '<http://127.0.0.1:${callback.port}/cb>')
        ..set('NT', 'upnp:event')
        ..set('TIMEOUT', 'Second-300');
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, 200);
      expect(res.headers.value('sid'), startsWith('uuid:'));
      expect(res.headers.value('timeout'), 'Second-300');

      final queue = StreamIterator(events.stream);
      expect(
        await queue.moveNext().timeout(const Duration(seconds: 3)),
        isTrue,
      );
      expect(queue.current, contains('NO_MEDIA_PRESENT'));

      await controller.setUri('https://cdn.example.com/v.mp4', '');
      expect(
        await queue.moveNext().timeout(const Duration(seconds: 3)),
        isTrue,
      );
      expect(queue.current, contains('STOPPED'));
      server.report(state: TransportState.playing);
      expect(
        await queue.moveNext().timeout(const Duration(seconds: 3)),
        isTrue,
      );
      // LastChange 是转义后的 XML
      expect(queue.current, contains('TransportState val=&quot;PLAYING&quot;'));
      await queue.cancel();
    } finally {
      client.close(force: true);
      await callback.close(force: true);
    }
  });

  test('GENA：回调地址不是订阅者自己时拒绝', () async {
    final client = HttpClient();
    try {
      final req = await client.openUrl(
        'SUBSCRIBE',
        server.location.replace(path: '/dlna/AVTransport/event'),
      );
      req.headers
        ..set('CALLBACK', '<http://192.168.1.99:9999/cb>')
        ..set('NT', 'upnp:event');
      final res = await req.close();
      await res.drain<void>();
      expect(res.statusCode, HttpStatus.preconditionFailed);
    } finally {
      client.close(force: true);
    }
  });

  group('SSDP 应答', () {
    test('按 ST 回应哪些类型', () {
      SsdpMessage search(String st) => SsdpMessage('M-SEARCH * HTTP/1.1', {
        'man': '"ssdp:discover"',
        'st': st,
      });
      const udn = 'uuid:u1';
      expect(SsdpAdvertiser.matches(search('ssdp:all'), udn), hasLength(6));
      expect(SsdpAdvertiser.matches(search(mediaRendererType), udn), [
        mediaRendererType,
      ]);
      expect(SsdpAdvertiser.matches(search('uuid:u1'), udn), ['uuid:u1']);
      expect(
        SsdpAdvertiser.matches(
          search('urn:schemas-upnp-org:device:MediaServer:1'),
          udn,
        ),
        isEmpty,
      );
      expect(
        SsdpAdvertiser.matches(
          SsdpMessage('M-SEARCH * HTTP/1.1', {'st': 'ssdp:all'}),
          udn,
        ),
        isEmpty,
        reason: '没有 MAN 头',
      );
      expect(
        SsdpAdvertiser.usnOf(udn, mediaRendererType),
        'uuid:u1::$mediaRendererType',
      );
    });

    test('单播找设备：搜到本机回环上的接收端', () async {
      final ad = await SsdpAdvertiser.start(
        udn: server.udn,
        location: server.location,
        port: 0,
        multicast: false,
        allowLoopback: true,
      );
      final discovery = CastDiscovery(
        allowLoopback: true,
        searchPort: ad.port,
        bindAddresses: [InternetAddress.loopbackIPv4],
        unicastTargets: [InternetAddress.loopbackIPv4],
        multicast: false,
      );
      try {
        final found = Completer<void>();
        discovery.addListener(() {
          if (discovery.renderers.isNotEmpty && !found.isCompleted) {
            found.complete();
          }
        });
        await discovery.start(repeat: false);
        await found.future.timeout(const Duration(seconds: 5));
        final r = discovery.renderers.single;
        expect(r.isStreamBox, isTrue);
        expect(r.location, server.location);
      } finally {
        await discovery.close();
        await ad.close();
      }
    });
  });
}
