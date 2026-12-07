import 'dart:convert';

import 'package:xml/xml.dart';

import 'models.dart';
import 'transport.dart';

const _dav = 'DAV:';
const _properties = '''<?xml version="1.0" encoding="utf-8"?>
<d:propfind xmlns:d="DAV:"><d:prop><d:displayname/><d:resourcetype/>
<d:getcontenttype/></d:prop></d:propfind>''';
final _videoExtension = RegExp(
  r'\.(?:mkv|mk3d|webm|mp4|m4v|mov|avi|wmv|flv|mpg|mpeg|m2v|vob|ts|m2ts|mts|ogv|3gp|3g2|rm|rmvb|asf|f4v)$',
  caseSensitive: false,
);
final _okStatus = RegExp(r'^HTTP/\S+\s+2\d\d(?:\s|$)', caseSensitive: false);

List<String> _parts(Uri uri) {
  final parts = uri.pathSegments.toList();
  if (parts.isNotEmpty && parts.last.isEmpty) parts.removeLast();
  return parts;
}

bool _safePart(String part) =>
    part.isNotEmpty &&
    part != '.' &&
    part != '..' &&
    !part.contains(RegExp(r'[/\\\x00-\x1f\x7f]'));

class WebDavAdapter implements PrivateAdapter {
  WebDavAdapter(this._connection, this._password)
    : _transport = PrivateTransport(
        privateApiRoot(_connection.kind, _connection.base),
      );

  final PrivateConnection _connection;
  final PrivateTransport _transport;
  String _password;

  @override
  Uri get requestRoot => _transport.base;

  Map<String, String> _auth(String password) => {
    if (_connection.username.isNotEmpty)
      'Authorization':
          'Basic ${base64Encode(utf8.encode('${_connection.username}:$password'))}',
  };

  @override
  Map<String, String> get headers => _auth(_password);

  Uri _resource(String? id, {bool directory = false}) {
    final parts = id == null
        ? <String>[]
        : id.split('/').map(Uri.decodeComponent).toList();
    if (!parts.every(_safePart)) throw const FormatException('WebDAV 路径无效');
    // Keep the server's escaped octets. Rebuilding with pathSegments changes
    // e.g. "%26" to "&", which need not identify the same DAV resource.
    return requestRoot.replace(
      path:
          '${requestRoot.path}${id ?? ''}${directory && id != null ? '/' : ''}',
    );
  }

  @override
  Future<(String, String)> login(String password) async {
    final (isDirectory, _) = await _list(null, '0', _auth(password));
    if (!isDirectory) throw const FormatException('所选 WebDAV 地址不是目录');
    _password = password;
    return ('', password);
  }

  Future<(bool, List<PrivateItem>)> _list(
    String? parent,
    String depth,
    Map<String, String> auth,
  ) async {
    final directory = _resource(parent, directory: true);
    final (status, data) = await _transport.request(
      'PROPFIND',
      directory,
      headers: {
        ...auth,
        'Depth': depth,
        'Content-Type': 'application/xml; charset=utf-8',
      },
      body: utf8.encode(_properties),
    );
    if (status != 207) throw StateError('WebDAV 目录请求失败（HTTP $status）');
    final XmlElement root;
    try {
      root = XmlDocument.parse(utf8.decode(data)).rootElement;
    } on XmlException {
      throw const FormatException('WebDAV 未返回有效 XML');
    } on FormatException {
      throw const FormatException('WebDAV 未返回有效 XML');
    }
    if (root.name.local != 'multistatus' || root.name.namespaceUri != _dav) {
      throw const FormatException('WebDAV 未返回 DAV:multistatus');
    }

    final prefix = _parts(directory);
    final rootLength = _parts(_connection.base).length;
    final entries = <String, PrivateItem>{};
    var isDirectory = false;
    for (final response in root.findElements('response', namespace: _dav)) {
      final href = response
          .getElement('href', namespace: _dav)
          ?.innerText
          .trim();
      if (href == null || href.isEmpty) continue;
      final ref = Uri.tryParse(href);
      if (ref == null) continue;
      final url = directory.resolveUri(ref);
      if (url.scheme != directory.scheme ||
          url.host != directory.host ||
          url.port != directory.port ||
          url.userInfo.isNotEmpty ||
          url.hasQuery ||
          url.hasFragment) {
        continue;
      }
      List<String> parts;
      try {
        parts = _parts(url);
      } on FormatException {
        continue;
      }
      if (parts.length < prefix.length ||
          parts.length > prefix.length + 1 ||
          !parts.every(_safePart) ||
          !prefix.indexed.every((e) => e.$2 == parts[e.$1])) {
        continue;
      }

      final props = response
          .findElements('propstat', namespace: _dav)
          .where(
            (p) => _okStatus.hasMatch(
              p.getElement('status', namespace: _dav)?.innerText.trim() ?? '',
            ),
          )
          .expand((p) => p.findElements('prop', namespace: _dav))
          .toList();
      if (props.isEmpty) {
        if (parts.length == prefix.length) {
          throw const FormatException('无法读取 WebDAV 目录属性');
        }
        continue;
      }
      XmlElement? property(String name) => props
          .expand((p) => p.findElements(name, namespace: _dav))
          .firstOrNull;
      final folder =
          property('resourcetype')?.getElement('collection', namespace: _dav) !=
          null;
      if (parts.length == prefix.length) {
        isDirectory = folder;
        continue;
      }
      final mime = property('getcontenttype')?.innerText.trim().toLowerCase();
      if (!folder &&
          !(mime?.startsWith('video/') ?? false) &&
          !_videoExtension.hasMatch(parts.last)) {
        continue;
      }
      final name = property('displayname')?.innerText.trim();
      final id = url.path
          .split('/')
          .skip(1 + rootLength)
          .take(parts.length - rootLength)
          .join('/');
      entries[id] = PrivateItem(
        id: id,
        title: name == null || name.isEmpty ? parts.last : name,
        kind: folder ? MediaKind.folder : MediaKind.file,
      );
    }
    return (isDirectory, entries.values.toList());
  }

  @override
  Future<List<PrivateItem>> browse(String? parent) async =>
      (await _list(parent, '1', headers)).$2;

  // WebDAV has no interoperable full-text search. Keep this to one Depth: 1
  // request at the configured root; never recursively enumerate a NAS.
  @override
  Future<List<PrivateItem>> search(String query) async {
    final term = query.trim().toLowerCase();
    if (term.isEmpty) return [];
    return (await browse(null))
        .where(
          (e) =>
              e.playable &&
              (e.title.toLowerCase().contains(term) ||
                  Uri.decodeComponent(
                    e.id.split('/').last,
                  ).toLowerCase().contains(term)),
        )
        .toList();
  }

  @override
  Future<List<PrivateItem>> resume() async => [];

  @override
  Future<PrivateStream> resolve(PrivateItem item) async {
    if (!item.playable) throw StateError('不能播放 WebDAV 目录');
    return PrivateStream(_resource(item.id), position: item.position);
  }

  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async {}

  @override
  void close() => _transport.close();
}
