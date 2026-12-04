import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/features/player/playback_error.dart';

void main() {
  test('失败面板按错误类型给人话，不出现原始错误', () {
    const cases = {
      'HTTP 403': '播放地址已失效',
      'Failed to open https://video.example/0.m3u8': '播放地址已失效',
      'Source error: InvalidResponseCodeException: Response code: 404':
          '播放地址已失效',
      'SocketException: Failed host lookup: video.example': '找不到视频服务器，可能是网络有问题',
      'HandshakeException: CERTIFICATE_VERIFY_FAILED': '和视频服务器的安全连接没有建立起来',
      'Connection timed out': '连接太慢，一直没有加载出来',
      'UnrecognizedInputFormatException: None of the available extractors':
          '视频格式这台设备放不了',
      'Connection reset by peer': '网络连接中断了',
      '测试网络失败': '网络连接中断了',
      'HTTP 502 Bad Gateway': '视频服务器暂时出错了',
      '加载超时（30 秒未取到首帧），请尝试切换线路': '等了很久还是没有出画面',
      '跳转后恢复播放超时，请重试或切换线路': '跳转后一直没能接着播放',
      '切换画质后恢复播放超时，请重试或切换线路': '切换画质后一直没能接着播放',
      '播放地址解析失败: TimeoutException after 0:00:15': '解析播放地址超时了',
      '播放地址解析失败: FormatException: 不支持的地址': '给出的播放地址这台设备打不开',
      '播放地址解析失败: 插件返回空': '没能解析出可用的播放地址',
      '': '没有返回可以播放的视频',
    };
    for (final MapEntry(key: raw, value: reason) in cases.entries) {
      expect(playbackErrorReason(raw), reason, reason: raw);
    }
  });
}
