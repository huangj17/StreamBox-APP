import 'package:xml/xml.dart';

import '../lan/phone_input_server.dart';
import 'dlna_xml.dart';

/// 局域网里一台能接收投屏的设备（DLNA MediaRenderer）
class DlnaRenderer {
  const DlnaRenderer({
    required this.udn,
    required this.name,
    required this.location,
    required this.avTransport,
    this.renderingControl,
    this.manufacturer = '',
    this.model = '',
  });

  /// 设备唯一编号（`uuid:…`），同一台设备多次搜到时用它去重
  final String udn;
  final String name;
  final String manufacturer;
  final String model;

  /// 设备描述地址（SSDP 的 LOCATION）
  final Uri location;
  final Uri avTransport;
  final Uri? renderingControl;

  /// 电视上的 StreamBox 接收端
  bool get isStreamBox => manufacturer == streamBoxManufacturer;

  String get host => location.host;

  static const streamBoxManufacturer = 'StreamBox';

  @override
  bool operator ==(Object other) => other is DlnaRenderer && other.udn == udn;

  @override
  int get hashCode => udn.hashCode;
}

/// 设备描述地址只接受私网 IPv4 字面地址（不去外网、不去本机）
bool isCastableLocation(Uri uri, {bool allowLoopback = false}) {
  if (uri.scheme != 'http' || uri.userInfo.isNotEmpty) return false;
  final host = uri.host;
  if (allowLoopback && host == '127.0.0.1') return true;
  return PhoneInputServer.isPrivateIPv4(host);
}

/// 解析设备描述。不是 MediaRenderer、没有 AVTransport，或者控制地址指向别的
/// 主机时返回 null。
DlnaRenderer? parseRendererDescription(String text, Uri location) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(text);
  } on XmlException {
    return null;
  }
  String? childText(XmlElement e, String name) => e.childElements
      .where((c) => c.name.local == name)
      .firstOrNull
      ?.innerText
      .trim();

  var base = location;
  final urlBase = doc.rootElement.childElements
      .where((e) => e.name.local == 'URLBase')
      .firstOrNull
      ?.innerText
      .trim();
  if (urlBase != null && urlBase.isNotEmpty) {
    final u = Uri.tryParse(urlBase);
    if (u != null && u.host == location.host && u.scheme == 'http') base = u;
  }

  final devices = doc.descendantElements.where((e) => e.name.local == 'device');
  for (final device in devices) {
    final services = [
      for (final list in device.childElements.where(
        (e) => e.name.local == 'serviceList',
      ))
        ...list.childElements.where((e) => e.name.local == 'service'),
    ];
    Uri? control(String typePrefix) {
      for (final s in services) {
        final type = childText(s, 'serviceType') ?? '';
        if (!type.startsWith(typePrefix)) continue;
        final raw = childText(s, 'controlURL');
        if (raw == null || raw.isEmpty) return null;
        final Uri url;
        try {
          url = base.resolve(raw);
        } on FormatException {
          return null;
        }
        if (url.scheme != 'http' ||
            url.host != location.host ||
            url.userInfo.isNotEmpty) {
          return null;
        }
        return url;
      }
      return null;
    }

    // 有 AVTransport 就能投（有的设备 deviceType 写得不规范）
    final av = control('urn:schemas-upnp-org:service:AVTransport:');
    if (av == null) continue;
    final udn = childText(device, 'UDN') ?? '';
    final name = childText(device, 'friendlyName') ?? '';
    return DlnaRenderer(
      udn: udn.isEmpty ? location.toString() : udn,
      name: name.isEmpty ? location.host : name,
      manufacturer: childText(device, 'manufacturer') ?? '',
      model: childText(device, 'modelName') ?? '',
      location: location,
      avTransport: av,
      renderingControl: control(
        'urn:schemas-upnp-org:service:RenderingControl:',
      ),
    );
  }
  return null;
}

/// 从 SSDP 回复里取 LOCATION（只留 MediaRenderer 或者没写 ST 的）
Uri? rendererLocationOf(SsdpMessage m, {bool allowLoopback = false}) {
  if (!m.isResponse && !m.isNotify) return null;
  if (m.isNotify && m['nts'] != 'ssdp:alive') return null;
  final type = m.isNotify ? m['nt'] : m['st'];
  if (type != null &&
      type.isNotEmpty &&
      !type.startsWith('urn:schemas-upnp-org:device:MediaRenderer:') &&
      !type.startsWith('urn:schemas-upnp-org:service:AVTransport:') &&
      type != 'upnp:rootdevice' &&
      type != 'ssdp:all') {
    return null;
  }
  final raw = m['location'];
  if (raw == null) return null;
  final uri = Uri.tryParse(raw);
  if (uri == null || !isCastableLocation(uri, allowLoopback: allowLoopback)) {
    return null;
  }
  return uri;
}
