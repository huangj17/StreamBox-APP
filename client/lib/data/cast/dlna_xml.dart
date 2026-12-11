import 'dart:convert';
import 'dart:math';

import 'package:xml/xml.dart';

/// 投屏（DLNA / UPnP AV）发送端和接收端共用的报文：SSDP、SOAP、DIDL-Lite、
/// 时间格式和 MIME。这里只拼和解析字符串，不碰网络。

const ssdpGroup = '239.255.255.250';
const ssdpPort = 1900;

const mediaRendererType = 'urn:schemas-upnp-org:device:MediaRenderer:1';
const avTransportType = 'urn:schemas-upnp-org:service:AVTransport:1';
const renderingControlType = 'urn:schemas-upnp-org:service:RenderingControl:1';
const connectionManagerType =
    'urn:schemas-upnp-org:service:ConnectionManager:1';

/// XML 文本和属性值转义（`&` `<` `>` `"` `'`）
String xmlEscape(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&apos;');

// ---------------------------------------------------------------------------
// SSDP

/// 一条 SSDP 报文：起始行 + 头（头名小写）
class SsdpMessage {
  const SsdpMessage(this.startLine, this.headers);

  final String startLine;
  final Map<String, String> headers;

  bool get isSearch => startLine.toUpperCase().startsWith('M-SEARCH ');
  bool get isNotify => startLine.toUpperCase().startsWith('NOTIFY ');
  bool get isResponse => startLine.toUpperCase().startsWith('HTTP/1.');

  String? operator [](String name) => headers[name.toLowerCase()];

  /// 收到的数据报。不是 SSDP 时返回 null。
  static SsdpMessage? parse(List<int> bytes) {
    if (bytes.isEmpty || bytes.length > 8 * 1024) return null;
    final String text;
    try {
      text = utf8.decode(bytes, allowMalformed: true);
    } catch (_) {
      return null;
    }
    final lines = text.split(RegExp(r'\r?\n'));
    final start = lines.first.trim();
    if (start.isEmpty) return null;
    final headers = <String, String>{};
    for (final line in lines.skip(1)) {
      if (line.trim().isEmpty) break;
      final i = line.indexOf(':');
      if (i <= 0) continue;
      final name = line.substring(0, i).trim().toLowerCase();
      headers.putIfAbsent(name, () => line.substring(i + 1).trim());
    }
    final message = SsdpMessage(start, headers);
    if (!message.isSearch && !message.isNotify && !message.isResponse) {
      return null;
    }
    return message;
  }

  String encode() {
    final b = StringBuffer('$startLine\r\n');
    headers.forEach((k, v) => b.write('${k.toUpperCase()}: $v\r\n'));
    b.write('\r\n');
    return b.toString();
  }
}

/// 找设备的 M-SEARCH。[unicastHost] 不为空时 HOST 写对方地址（UPnP 1.1 单播
/// 搜索）。
String ssdpSearch(String st, {int mx = 2, String? unicastHost}) {
  final host = unicastHost == null
      ? '$ssdpGroup:$ssdpPort'
      : '$unicastHost:$ssdpPort';
  return 'M-SEARCH * HTTP/1.1\r\n'
      'HOST: $host\r\n'
      'MAN: "ssdp:discover"\r\n'
      '${unicastHost == null ? 'MX: $mx\r\n' : ''}'
      'ST: $st\r\n'
      'USER-AGENT: StreamBox UPnP/1.1 DLNADOC/1.50\r\n'
      '\r\n';
}

// ---------------------------------------------------------------------------
// SOAP

/// 设备回的 UPnP 错误（或者我们回给控制端的错误）
class UpnpError implements Exception {
  const UpnpError(this.code, this.description);

  final int code;
  final String description;

  static const invalidAction = UpnpError(401, 'Invalid Action');
  static const invalidArgs = UpnpError(402, 'Invalid Args');
  static const actionFailed = UpnpError(501, 'Action Failed');
  static const transitionNotAvailable = UpnpError(
    701,
    'Transition not available',
  );
  static const noContents = UpnpError(701, 'No contents');
  static const seekModeNotSupported = UpnpError(710, 'Seek mode not supported');
  static const illegalSeekTarget = UpnpError(711, 'Illegal seek target');
  static const resourceNotFound = UpnpError(716, 'Resource not found');
  static const invalidInstanceId = UpnpError(718, 'Invalid InstanceID');

  @override
  String toString() => 'UPnP 错误 $code：$description';
}

String soapEnvelope(
  String serviceType,
  String action,
  Map<String, String> args,
) {
  final body = StringBuffer('<u:$action xmlns:u="${xmlEscape(serviceType)}">');
  args.forEach((k, v) => body.write('<$k>${xmlEscape(v)}</$k>'));
  body.write('</u:$action>');
  return _envelope(body.toString());
}

String soapResponse(
  String serviceType,
  String action,
  Map<String, String> out,
) => soapEnvelope(serviceType, '${action}Response', out);

String soapFault(UpnpError error) => _envelope(
  '<s:Fault>'
  '<faultcode>s:Client</faultcode>'
  '<faultstring>UPnPError</faultstring>'
  '<detail>'
  '<UPnPError xmlns="urn:schemas-upnp-org:control-1-0">'
  '<errorCode>${error.code}</errorCode>'
  '<errorDescription>${xmlEscape(error.description)}</errorDescription>'
  '</UPnPError>'
  '</detail>'
  '</s:Fault>',
);

String _envelope(String body) =>
    '<?xml version="1.0" encoding="utf-8"?>'
    '<s:Envelope xmlns:s="http://schemas.xmlsoap.org/soap/envelope/" '
    's:encodingStyle="http://schemas.xmlsoap.org/soap/encoding/">'
    '<s:Body>$body</s:Body>'
    '</s:Envelope>';

/// SOAP 请求里的动作和参数（参数按本地名，值是解码后的文本）
class SoapCall {
  const SoapCall(this.action, this.args);

  final String action;
  final Map<String, String> args;

  String? operator [](String name) => args[name];
}

XmlElement? _bodyChild(String text) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(text);
  } on XmlException {
    return null;
  }
  final body = doc.descendantElements
      .where((e) => e.name.local == 'Body')
      .firstOrNull;
  return body?.childElements.firstOrNull;
}

Map<String, String> _argsOf(XmlElement e) => {
  for (final c in e.childElements) c.name.local: c.innerText,
};

/// 解析控制端发来的 SOAP 请求。格式不对时抛 [UpnpError.invalidAction]。
SoapCall parseSoapRequest(String text) {
  final call = _bodyChild(text);
  if (call == null) throw UpnpError.invalidAction;
  return SoapCall(call.name.local, _argsOf(call));
}

/// 解析设备回的 SOAP 响应。设备回 Fault 时抛 [UpnpError]。
Map<String, String> parseSoapResponse(String text, String action) {
  final child = _bodyChild(text);
  if (child == null) throw const FormatException('设备回复的不是 SOAP');
  if (child.name.local == 'Fault') {
    final err = child.descendantElements
        .where((e) => e.name.local == 'UPnPError')
        .firstOrNull;
    final code = int.tryParse(
      err?.childElements
              .where((e) => e.name.local == 'errorCode')
              .firstOrNull
              ?.innerText
              .trim() ??
          '',
    );
    final desc =
        err?.childElements
            .where((e) => e.name.local == 'errorDescription')
            .firstOrNull
            ?.innerText
            .trim() ??
        '';
    throw UpnpError(code ?? 501, desc.isEmpty ? 'Action Failed' : desc);
  }
  if (child.name.local != '${action}Response') {
    throw FormatException('设备回复的动作不对：${child.name.local}');
  }
  return _argsOf(child);
}

// ---------------------------------------------------------------------------
// DIDL-Lite

String protocolInfoFor(String mime) => 'http-get:*:$mime:*';

/// 交给电视的元数据：片名、视频类别、地址。部分电视元数据为空时拒绝播放。
String didlLite({
  required String id,
  required String title,
  required String url,
  required String mime,
  String? cover,
  Duration? duration,
}) {
  final b = StringBuffer(
    '<DIDL-Lite xmlns="urn:schemas-upnp-org:metadata-1-0/DIDL-Lite/" '
    'xmlns:dc="http://purl.org/dc/elements/1.1/" '
    'xmlns:upnp="urn:schemas-upnp-org:metadata-1-0/upnp/" '
    'xmlns:dlna="urn:schemas-dlna-org:metadata-1-0/">'
    '<item id="${xmlEscape(id)}" parentID="-1" restricted="1">'
    '<dc:title>${xmlEscape(title)}</dc:title>'
    '<upnp:class>object.item.videoItem</upnp:class>',
  );
  if (cover != null && cover.isNotEmpty) {
    b.write('<upnp:albumArtURI>${xmlEscape(cover)}</upnp:albumArtURI>');
  }
  final dur = duration != null && duration > Duration.zero
      ? ' duration="${upnpTime(duration)}"'
      : '';
  b.write(
    '<res protocolInfo="${xmlEscape(protocolInfoFor(mime))}"$dur>'
    '${xmlEscape(url)}</res>',
  );
  b.write('</item></DIDL-Lite>');
  return b.toString();
}

/// 元数据里的片名。没有或解析不了时返回 null。
String? didlTitle(String? metadata) {
  if (metadata == null || metadata.trim().isEmpty) return null;
  try {
    final doc = XmlDocument.parse(metadata);
    final title = doc.descendantElements
        .where((e) => e.name.local == 'title')
        .firstOrNull
        ?.innerText
        .trim();
    return (title == null || title.isEmpty) ? null : title;
  } on XmlException {
    return null;
  }
}

// ---------------------------------------------------------------------------
// 时间和 MIME

/// `H:MM:SS`（不足一小时也写小时）
String upnpTime(Duration d) {
  if (d.isNegative) d = Duration.zero;
  final h = d.inHours;
  final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
  final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
  return '$h:$m:$s';
}

/// 解析 `H+:MM:SS[.F+]` 或 `H+:MM:SS.F0/F1`；`NOT_IMPLEMENTED` 等返回 null。
Duration? parseUpnpTime(String? raw) {
  final s = raw?.trim() ?? '';
  final m = RegExp(
    r'^[+-]?(\d+):(\d{1,2}):(\d{1,2})(?:\.(\d+)(?:/(\d+))?)?$',
  ).firstMatch(s);
  if (m == null) return null;
  final h = int.parse(m[1]!), mi = int.parse(m[2]!), se = int.parse(m[3]!);
  var ms = 0;
  final frac = m[4];
  if (frac != null) {
    final den = m[5];
    if (den != null) {
      final d = int.parse(den);
      if (d > 0) ms = (int.parse(frac) * 1000 ~/ d).clamp(0, 999);
    } else {
      ms = int.parse(frac.padRight(3, '0').substring(0, 3));
    }
  }
  return Duration(hours: h, minutes: mi, seconds: se, milliseconds: ms);
}

/// 按 content-type 或地址后缀猜 MIME
String guessVideoMime(Uri url, {String? contentType}) {
  final type = contentType?.split(';').first.trim().toLowerCase() ?? '';
  if (type.startsWith('video/') ||
      type == 'application/vnd.apple.mpegurl' ||
      type == 'application/x-mpegurl') {
    return type;
  }
  final path = url.path.toLowerCase();
  if (path.endsWith('.m3u8')) return 'application/vnd.apple.mpegurl';
  if (path.endsWith('.mp4') || path.endsWith('.m4v')) return 'video/mp4';
  if (path.endsWith('.mkv')) return 'video/x-matroska';
  if (path.endsWith('.webm')) return 'video/webm';
  if (path.endsWith('.ts')) return 'video/mp2t';
  if (path.endsWith('.flv')) return 'video/x-flv';
  if (path.endsWith('.avi')) return 'video/x-msvideo';
  if (path.endsWith('.mov')) return 'video/quicktime';
  return 'video/*';
}

/// 文件名或地址后缀猜 MIME（私人服务器的中转地址没有后缀，用原文件名）
String guessVideoMimeFromName(String name) =>
    guessVideoMime(Uri(path: name.toLowerCase()));

/// 随机 UUID（v4）
String randomUuid() {
  final r = Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String hex(int from, int to) => b
      .sublist(from, to)
      .map((x) => x.toRadixString(16).padLeft(2, '0'))
      .join();
  return '${hex(0, 4)}-${hex(4, 6)}-${hex(6, 8)}-${hex(8, 10)}-${hex(10, 16)}';
}
