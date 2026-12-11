import '../magnet/magnet_source_adapter.dart';
import 'media_server.dart';
import 'models.dart';
import 'webdav.dart';

/// [history]：这个连接的本机播放记录（磁力索引用它给分集标进度）
PrivateAdapter createPrivateAdapter(
  PrivateConnection connection,
  String secret, {
  List<PrivateItem> Function()? history,
}) => switch (connection.kind) {
  PrivateKind.webdav => WebDavAdapter(connection, secret),
  PrivateKind.jellyfin ||
  PrivateKind.emby => MediaServerAdapter(connection, secret),
  PrivateKind.magnet => MagnetIndexAdapter(connection, history: history),
};
