import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/platform/platform_service.dart';
import '../../data/cast/cast_settings.dart';
import '../../data/cast/renderer/dlna_renderer_server.dart';
import '../../data/cast/renderer/ssdp_advertiser.dart';
import '../../data/lan/phone_input_server.dart';
import '../player/playback_takeover.dart';

/// 打开电视上的投屏播放页（main.dart 换成 `appRouter.push('/cast-receiver')`）
final castReceiverOpenerProvider = Provider<void Function()>((_) => () {});

/// 电视上的投屏接收端
final castReceiverProvider = Provider<CastReceiver>((ref) {
  final receiver = CastReceiver(ref);
  ref.onDispose(receiver.dispose);
  return receiver;
});

/// 接收页：开着的时候，收到的命令都交给它
abstract interface class CastReceiverSink {
  void handle(RendererCommand command);
}

/// 电视上的投屏接收（DLNA MediaRenderer）：只在电视上、App 在前台、
/// 设置 › 播放 › 允许投屏到这台电视打开时运行。
///
/// - 开着 HTTP 服务（设备描述、控制、事件）和 SSDP 应答，安卓上拿着
///   组播锁（不然 Wi-Fi 会丢掉组播搜索）；
/// - 控制端「播放」时暂停正在播的播放器（[playbackTakeoverProvider]），
///   打开投屏播放页；播放页开着时命令都交给它（[CastReceiverSink]）；
/// - 退到后台就发 byebye 并停掉，接收页也关掉；
/// - 每 30 秒看一下局域网地址，换了网络就重新开。
class CastReceiver {
  CastReceiver(this._ref) {
    _settings = _ref.read(castSettingsProvider)..addListener(_sync);
  }

  final Ref _ref;
  late final CastSettings _settings;

  bool _foreground = false;
  bool _disposed = false;
  DlnaRendererServer? _server;
  SsdpAdvertiser? _advertiser;
  StreamSubscription<RendererCommand>? _commands;
  Timer? _watch;
  String? _host;
  Future<void> _busy = Future.value();

  CastReceiverSink? _sink;

  /// 控制端设置好、还没交给接收页的片子
  RendererMedia? _pending;

  /// 刚推了接收页、它还没接上：这段时间不重复推
  DateTime? _openingAt;

  /// 正在接收（测试和设置页用）
  bool get running => _server != null;

  /// 写进 LOCATION 的地址（测试用）
  Uri? get location => _server?.location;

  bool get _wanted =>
      !_disposed &&
      PlatformService.isTv &&
      _foreground &&
      _settings.receiverEnabled;

  /// main.dart 在启动和前后台切换时调用
  void setForeground(bool foreground) {
    _foreground = foreground;
    _sync();
  }

  void _sync() {
    _busy = _busy.then((_) => _apply()).catchError((Object e) {
      debugPrint('投屏接收启动失败: $e');
    });
  }

  Future<void> _apply() async {
    if (!_wanted) {
      _watch?.cancel();
      _watch = null;
      await _stop();
      return;
    }
    // 想开着就一直定时看：还没联网、上次没开成，过一会儿再试；开着时网络地址
    // 变了就换
    _watch ??= Timer.periodic(_watchInterval, (_) => _sync());
    final host = await _lanAddress();
    if (host != null && host == _host && _server != null) return;
    await _stop();
    if (host == null || !_wanted) return;
    await _start(host);
  }

  static const _watchInterval = Duration(seconds: 15);

  static Future<String?> _lanAddress() async {
    final ip = await PhoneInputServer.lanAddress();
    return ip != null && PhoneInputServer.isPrivateIPv4(ip) ? ip : null;
  }

  Future<void> _start(String host) async {
    await PlatformService.setMulticastLock(true);
    final DlnaRendererServer server;
    try {
      final model = await PlatformService.deviceName();
      final name = model == null || model.isEmpty
          ? 'StreamBox 电视'
          : 'StreamBox · $model';
      server = await DlnaRendererServer.start(
        host: host,
        udn: _settings.receiverUdn,
        name: name,
        model: model == null || model.isEmpty ? 'StreamBox' : model,
      );
    } catch (_) {
      // 没开成：组播锁别一直拿着，下一轮再试
      await PlatformService.setMulticastLock(false);
      rethrow;
    }
    SsdpAdvertiser? advertiser;
    try {
      advertiser = await SsdpAdvertiser.start(
        udn: server.udn,
        location: server.location,
        interfaceAddress: InternetAddress(host),
      );
    } catch (e) {
      // 发现不了，但知道地址的控制端（上次投过的）还能直接连
      debugPrint('SSDP 应答启动失败: $e');
    }
    if (!_wanted) {
      await advertiser?.close();
      await server.close();
      await PlatformService.setMulticastLock(false);
      return;
    }
    _server = server;
    _advertiser = advertiser;
    _host = host;
    _commands = server.commands.listen(_onCommand);
  }

  Future<void> _stop() async {
    final server = _server;
    if (server == null) return;
    await _commands?.cancel();
    _commands = null;
    _server = null;
    _host = null;
    _pending = null;
    _openingAt = null;
    // 接收页跟着关
    _sink?.handle(const RendererStop());
    final advertiser = _advertiser;
    _advertiser = null;
    await advertiser?.close();
    await server.close();
    await PlatformService.setMulticastLock(false);
  }

  void _onCommand(RendererCommand command) {
    final sink = _sink;
    if (sink != null) {
      sink.handle(command);
      return;
    }
    switch (command) {
      case RendererLoad(:final media, :final autoplay):
        _pending = media;
        if (autoplay) _open(media);
      case RendererPlay(:final media):
        _open(media);
      case RendererStop():
        _pending = null;
        _openingAt = null;
      default:
        // 接收页没开：暂停、跳转、音量等没有对象
        break;
    }
  }

  void _open(RendererMedia media) {
    _pending = media;
    final at = _openingAt;
    final now = DateTime.now();
    if (at != null && now.difference(at) < const Duration(seconds: 3)) return;
    _openingAt = now;
    _ref.read(playbackTakeoverProvider.notifier).state++;
    _ref.read(castReceiverOpenerProvider)();
  }

  /// 测试用：当作控制端发来了 [command]
  @visibleForTesting
  void debugCommand(RendererCommand command) => _onCommand(command);

  /// 接收页打开了：拿走待播的片子，之后的命令都交给它
  RendererMedia? attach(CastReceiverSink sink) {
    _sink = sink;
    _openingAt = null;
    final media = _pending;
    _pending = null;
    return media;
  }

  void detach(CastReceiverSink sink) {
    if (identical(_sink, sink)) _sink = null;
  }

  /// 接收页回报播放器的状态
  void report({
    TransportState? state,
    Duration? position,
    Duration? duration,
    int? volume,
    bool? muted,
  }) => _server?.report(
    state: state,
    position: position,
    duration: duration,
    volume: volume,
    muted: muted,
  );

  /// 当前音量（0–100）
  int get volume => _server?.volume ?? 100;
  bool get muted => _server?.muted ?? false;

  void dispose() {
    _disposed = true;
    _settings.removeListener(_sync);
    _sync();
  }
}
