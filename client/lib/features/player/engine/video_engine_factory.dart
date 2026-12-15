import 'dart:io' show Platform;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'media_kit_engine.dart';
import 'native_engine.dart';
import 'playback_target.dart';
import 'video_engine.dart';

/// 每个播放页创建自己的引擎；测试可替换工厂而不启动原生解码器。
final videoEngineFactoryProvider = Provider((_) => createVideoEngine);

/// 按平台创建播放引擎
///
/// - 桌面（macOS / Windows / Linux）：[MediaKitEngine]（libmpv）
/// - Android / iOS（含 Android TV）：[NativeEngine]（ExoPlayer / AVPlayer 硬解）
///
/// 私人服务器播放另见 [createPrivateVideoEngine]：iOS 也走 libmpv。
VideoEngine createVideoEngine({required bool hardwareDecode}) {
  if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
    return MediaKitEngine(hardwareDecode: hardwareDecode);
  }
  return NativeEngine();
}

/// This factory cannot be used to whitelist arbitrary LAN or loopback URLs.
VideoEngine createPrivateVideoEngine({
  required bool hardwareDecode,
  required Uri sessionUri,
}) {
  final target = PlaybackTarget.privateSession(sessionUri);
  // 私人服务器只要原文件直放，常见 MKV、DTS / TrueHD 音轨；本地中转地址也没有
  // 扩展名，网盘直链又常回 application/octet-stream。AVPlayer 认不了这些，
  // iOS 和桌面一样交给 libmpv。Android 仍走 ExoPlayer。
  if (Platform.isMacOS ||
      Platform.isWindows ||
      Platform.isLinux ||
      Platform.isIOS) {
    return MediaKitEngine(hardwareDecode: hardwareDecode, target: target);
  }
  return NativeEngine(target: target);
}

/// 磁力：只在 macOS / Windows，播放器经本机中转读 rqbit 的流（令牌地址固定在
/// [PlaybackTarget.privateSession]）。rqbit 等数据块时连接开着不回数据，
/// libmpv 的网络超时放宽到 120 秒；别的平台直接报错。
VideoEngine createMagnetVideoEngine({
  required bool hardwareDecode,
  required Uri sessionUri,
}) {
  if (!(Platform.isMacOS || Platform.isWindows)) {
    throw UnsupportedError('磁力播放只支持 macOS 和 Windows');
  }
  return MediaKitEngine(
    hardwareDecode: hardwareDecode,
    target: PlaybackTarget.privateSession(sessionUri),
    magnetStream: true,
    networkTimeout: const Duration(seconds: 120),
  );
}
