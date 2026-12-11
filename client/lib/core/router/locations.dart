/// 设置 › 配置源，落在私人服务器分页上：正在使用的服务器；用着公共片源时是第一个
/// 私人服务器；一个都没有时焦点落在「新增配置源」。
///
/// 首页片源选择里的「管理私人连接」、私人片库和「我的」上的「管理服务器」、
/// 使用私人服务器时打开的 `/source` 都跳到这里。
const privateSourcesLocation = '/settings?source=private';

/// [uri] 是不是 [privateSourcesLocation]
bool opensPrivateSources(Uri uri) => uri.queryParameters['source'] == 'private';

/// 电视上的投屏播放页（收到投屏时推入，只在电视上放行）
const castReceiverLocation = '/cast-receiver';
