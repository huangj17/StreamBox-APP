/// 播放失败的原因（给人看的）。
///
/// 底层错误（libmpv / ExoPlayer / 解析插件）原样拼到面板上用户看不懂，这里按
/// 错误类型换成一句话；原始错误只打到日志里。面板上显示为「线路 1：播放地址已失效」。
String playbackErrorReason(String raw) {
  final e = raw.toLowerCase();
  bool has(List<String> words) => words.any(e.contains);

  // 播放器自己的兜底（卡住没出画面）
  if (has(['跳转后恢复播放超时'])) return '跳转后一直没能接着播放';
  if (has(['切换画质'])) return '切换画质后一直没能接着播放';
  if (has(['加载超时', '未取到首帧'])) return '等了很久还是没有出画面';
  // JAR 插件解析、地址校验
  if (has(['播放地址解析失败'])) {
    if (has(['timeout', '超时'])) return '解析播放地址超时了';
    if (has(['formatexception', '不支持', 'scheme', 'invalid'])) {
      return '给出的播放地址这台设备打不开';
    }
    return '没能解析出可用的播放地址';
  }
  if (has(['timeout', 'timed out', '超时'])) return '连接太慢，一直没有加载出来';
  if (has([
    'failed host lookup',
    'unable to resolve host',
    'name or service not known',
    'nodename nor servname',
    'no address associated',
  ])) {
    return '找不到视频服务器，可能是网络有问题';
  }
  if (has(['certificate', 'handshake', 'ssl', 'tls'])) {
    return '和视频服务器的安全连接没有建立起来';
  }
  if (RegExp(r'\b(401|403|404|410|451)\b').hasMatch(e) ||
      has([
        'forbidden',
        'not found',
        'invalidresponsecode',
        'response code',
        'http error',
        'failed to open',
        'loading failed',
      ])) {
    return '播放地址已失效';
  }
  if (has([
    'unrecognized',
    'unsupported',
    'not supported',
    'decoder',
    'codec',
    'format',
    'demux',
    'no video',
    'parser',
  ])) {
    return '视频格式这台设备放不了';
  }
  if (has([
    '网络',
    'connection',
    'network',
    'socket',
    'refused',
    'reset by peer',
    'unreachable',
  ])) {
    return '网络连接中断了';
  }
  if (RegExp(r'\b5\d\d\b').hasMatch(e)) return '视频服务器暂时出错了';
  return '没有返回可以播放的视频';
}
