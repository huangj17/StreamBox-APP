import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// 语音搜索：Android 上调起系统语音识别（见 `MainActivity` 的
/// `com.streambox/voice`），其他平台不可用。
class VoiceInput {
  static const _channel = MethodChannel('com.streambox/voice');
  bool? _available;

  /// 这台设备有没有系统语音识别（结果会缓存）
  Future<bool> available() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    try {
      return _available ??=
          await _channel.invokeMethod<bool>('available') ?? false;
    } catch (_) {
      return _available = false;
    }
  }

  /// 打开系统语音识别，返回识别出的文字；取消、没听清或出错时为 null
  Future<String?> listen() async {
    try {
      final text = await _channel.invokeMethod<String>('listen', {
        'prompt': '说出片名',
      });
      final t = text?.trim();
      return t == null || t.isEmpty ? null : t;
    } catch (_) {
      return null;
    }
  }
}

final voiceInputProvider = Provider<VoiceInput>((_) => VoiceInput());

/// 搜索页键盘下面的提示用：有语音识别时提示语音键
final voiceAvailableProvider = FutureProvider<bool>(
  (ref) => ref.watch(voiceInputProvider).available(),
);
