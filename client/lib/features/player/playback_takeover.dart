import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 别的播放要占用屏幕（电视上收到了投屏）：数字加一，正在播的播放器
/// （公共、私人、直播）收到后暂停，回来时由用户自己继续。
final playbackTakeoverProvider = StateProvider<int>((_) => 0);
