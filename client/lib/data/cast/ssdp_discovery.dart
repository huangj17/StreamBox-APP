import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../lan/phone_input_server.dart';
import 'dlna_device.dart';
import 'dlna_xml.dart';

/// 在局域网里找能投屏的设备（DLNA MediaRenderer）。
///
/// - 每个私网 IPv4 网卡一个套接字，绑在网卡地址上，并指定从这块网卡发组播
///   （开着 VPN、Docker 网桥时组播不会走错网卡）；
/// - 发组播失败（iPhone 没有组播权限）或者在 iPhone 上，再向本网段（/24）
///   每个地址单播问一遍；
/// - 上次投过的设备直接请求它的描述地址，不用等搜索；
/// - 搜到的设备描述只从私网地址取。
class CastDiscovery extends ChangeNotifier {
  CastDiscovery({
    Dio? dio,
    this.allowLoopback = false,
    this.searchPort = ssdpPort,
    List<InternetAddress>? bindAddresses,
    List<InternetAddress>? unicastTargets,
    this.multicast = true,
    this.sweep,
  }) : _dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 5),
               receiveTimeout: const Duration(seconds: 5),
               responseType: ResponseType.plain,
               followRedirects: false,
             ),
           ),
       _bindAddresses = bindAddresses,
       _unicastTargets = unicastTargets;

  static const _maxDescription = 256 * 1024;

  final Dio _dio;
  final bool allowLoopback;

  /// 设备的 SSDP 端口（测试用随机端口）
  final int searchPort;
  final bool multicast;

  /// 是否逐个地址单播问（null = 只在 iPhone 上或者组播失败时）
  final bool? sweep;
  final List<InternetAddress>? _bindAddresses;
  final List<InternetAddress>? _unicastTargets;

  final _sockets = <RawDatagramSocket>[];
  final _found = <String, DlnaRenderer>{};
  final _fetching = <String>{};
  final _seen = <String, DateTime>{};
  Timer? _repeat;
  bool _closed = false;
  bool _searching = false;

  /// 找到的设备：StreamBox 在前，再按名称
  List<DlnaRenderer> get renderers {
    final list = _found.values.toList()
      ..sort((a, b) {
        if (a.isStreamBox != b.isStreamBox) return a.isStreamBox ? -1 : 1;
        return a.name.compareTo(b.name);
      });
    return list;
  }

  /// 正在搜索（刚开始或者刚刷新的几秒）
  bool get searching => _searching;

  /// 开始找。[remembered] 是上次投过的设备描述地址。
  Future<void> start({Uri? remembered, bool repeat = true}) async {
    final addresses = _bindAddresses ?? await _lanAddresses();
    for (final a in addresses) {
      try {
        final s = await RawDatagramSocket.bind(a, 0, ttl: 2);
        if (multicast && !a.isLoopback) {
          try {
            s.setRawOption(
              RawSocketOption(
                RawSocketOption.levelIPv4,
                RawSocketOption.IPv4MulticastInterface,
                Uint8List.fromList(a.rawAddress),
              ),
            );
          } catch (_) {}
        }
        s.listen((e) => _onEvent(s, e), onError: (_) {});
        _sockets.add(s);
      } catch (e) {
        debugPrint('投屏搜索绑定 ${a.address} 失败: $e');
      }
    }
    if (_closed) return close();
    if (remembered != null) unawaited(_describe(remembered));
    await refresh();
    if (repeat) {
      _repeat = Timer.periodic(const Duration(seconds: 5), (_) => refresh());
    }
  }

  /// 再搜一次
  Future<void> refresh() async {
    if (_closed) return;
    _setSearching(true);
    final search = utf8.encode(ssdpSearch(mediaRendererType));
    for (final delay in const [0, 500, 1500]) {
      if (delay > 0) await Future<void>.delayed(Duration(milliseconds: delay));
      if (_closed) return;
      var failed = false;
      if (multicast) {
        for (final s in _sockets) {
          try {
            s.send(search, InternetAddress(ssdpGroup), searchPort);
          } catch (_) {
            failed = true;
          }
        }
      }
      if (delay == 0) {
        final doSweep = sweep ?? (Platform.isIOS || failed || !multicast);
        if (doSweep || _unicastTargets != null) unawaited(_unicast());
      }
    }
    Timer(const Duration(seconds: 2), () => _setSearching(false));
  }

  void _setSearching(bool v) {
    if (_closed || _searching == v) return;
    _searching = v;
    notifyListeners();
  }

  /// 逐个地址单播 M-SEARCH（UPnP 1.1）
  Future<void> _unicast() async {
    for (final s in List.of(_sockets)) {
      final targets = _unicastTargets ?? _subnetOf(s.address);
      var sent = 0;
      for (final t in targets) {
        if (_closed) return;
        try {
          s.send(
            utf8.encode(ssdpSearch(mediaRendererType, unicastHost: t.address)),
            t,
            searchPort,
          );
        } catch (_) {}
        // 一批 32 个，别把网卡发满
        if (++sent % 32 == 0) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
    }
  }

  static List<InternetAddress> _subnetOf(InternetAddress self) {
    final b = self.rawAddress;
    if (self.type != InternetAddressType.IPv4 || self.isLoopback) {
      return const [];
    }
    return [
      for (var i = 1; i < 255; i++)
        if (i != b[3])
          InternetAddress.fromRawAddress(
            Uint8List.fromList([b[0], b[1], b[2], i]),
          ),
    ];
  }

  static Future<List<InternetAddress>> _lanAddresses() async {
    try {
      final nics = await NetworkInterface.list(type: InternetAddressType.IPv4);
      return [
        for (final n in nics)
          for (final a in n.addresses)
            if (!a.isLoopback &&
                !a.isLinkLocal &&
                PhoneInputServer.isPrivateIPv4(a.address))
              a,
      ];
    } catch (_) {
      return const [];
    }
  }

  void _onEvent(RawDatagramSocket s, RawSocketEvent e) {
    if (e != RawSocketEvent.read) return;
    final dg = s.receive();
    if (dg == null || _closed) return;
    final msg = SsdpMessage.parse(dg.data);
    if (msg == null) return;
    final location = rendererLocationOf(msg, allowLoopback: allowLoopback);
    // 回复必须来自 LOCATION 里的那台主机
    if (location == null || location.host != dg.address.address) return;
    unawaited(_describe(location));
  }

  Future<void> _describe(Uri location) async {
    if (!isCastableLocation(location, allowLoopback: allowLoopback)) return;
    final key = location.toString();
    final last = _seen[key];
    if (_fetching.contains(key) ||
        (last != null &&
            DateTime.now().difference(last) < const Duration(minutes: 1))) {
      return;
    }
    _fetching.add(key);
    try {
      final res = await _dio.getUri<String>(location);
      final body = res.data ?? '';
      if (res.statusCode != 200 || body.length > _maxDescription) return;
      final r = parseRendererDescription(body, location);
      if (r == null || _closed) return;
      _seen[key] = DateTime.now();
      final before = _found[r.udn];
      if (before == null ||
          before.location != r.location ||
          before.name != r.name) {
        _found[r.udn] = r;
        notifyListeners();
      }
    } catch (_) {
      // 设备没回描述：下次搜到再试
    } finally {
      _fetching.remove(key);
    }
  }

  /// 直接按描述地址取一台设备（上次投过的设备、测试）
  Future<DlnaRenderer?> describe(Uri location) async {
    await _describe(location);
    return _found.values.where((r) => r.location == location).firstOrNull;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _repeat?.cancel();
    for (final s in _sockets) {
      s.close();
    }
    _sockets.clear();
    _dio.close(force: true);
  }

  @override
  void dispose() {
    unawaited(close());
    super.dispose();
  }
}
