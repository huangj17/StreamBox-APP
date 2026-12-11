/// rqbit 给每个种子都加上的公共 tracker（`--trackers-filename`）。
///
/// 很多磁力链接只带一两个 tracker，甚至一个都没有，只能靠 DHT 慢慢找节点。
/// 多问几个 tracker，取元数据和起播前都能更快连上更多节点。
///
/// 取自 ngosang/trackerslist 的 trackers_best（2026-12），HTTP(S) 和 UDP
/// 都留一些：有的网络 UDP 不通。随版本更新，不在运行时下载。
const rqbitPublicTrackers = [
  'udp://tracker.opentrackr.org:1337/announce',
  'http://tracker.opentrackr.org:1337/announce',
  'udp://open.stealth.si:80/announce',
  'udp://tracker.torrent.eu.org:451/announce',
  'udp://open.demonii.com:1337/announce',
  'udp://open.tracker.cl:1337/announce',
  'udp://exodus.desync.com:6969/announce',
  'udp://explodie.org:6969/announce',
  'udp://tracker.qu.ax:6969/announce',
  'udp://tracker-udp.gbitt.info:80/announce',
  'udp://tracker.bittor.pw:1337/announce',
  'http://tracker.dler.org:6969/announce',
  'http://tracker2.dler.org:80/announce',
  'https://tracker.aburaya.live:443/announce',
  'https://tracker.nekomi.cn:443/announce',
  'https://tr.nyacat.pw:443/announce',
];
