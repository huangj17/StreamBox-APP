import 'media_server.dart';
import 'models.dart';
import 'webdav.dart';

PrivateAdapter createPrivateAdapter(
  PrivateConnection connection,
  String secret,
) => switch (connection.kind) {
  PrivateKind.webdav => WebDavAdapter(connection, secret),
  PrivateKind.jellyfin ||
  PrivateKind.emby => MediaServerAdapter(connection, secret),
};
