import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/cast/dlna_device.dart';
import 'package:streambox/data/cast/dlna_xml.dart';

/// 常见电视自带投屏（乐播一类）的设备描述：控制地址是相对路径，没有 URLBase
const _tvDescription = '''<?xml version="1.0" encoding="UTF-8"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <specVersion><major>1</major><minor>0</minor></specVersion>
  <device>
    <deviceType>urn:schemas-upnp-org:device:MediaRenderer:1</deviceType>
    <friendlyName>客厅的电视 &amp; 盒子</friendlyName>
    <manufacturer>Xiaomi</manufacturer>
    <modelName>MiTV</modelName>
    <UDN>uuid:1234-abcd</UDN>
    <serviceList>
      <service>
        <serviceType>urn:schemas-upnp-org:service:ConnectionManager:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:ConnectionManager</serviceId>
        <controlURL>/ConnectionManager/control</controlURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:AVTransport:1</serviceType>
        <serviceId>urn:upnp-org:serviceId:AVTransport</serviceId>
        <controlURL>AVTransport/control</controlURL>
        <eventSubURL>AVTransport/event</eventSubURL>
      </service>
      <service>
        <serviceType>urn:schemas-upnp-org:service:RenderingControl:1</serviceType>
        <controlURL>/RenderingControl/control</controlURL>
      </service>
    </serviceList>
  </device>
</root>''';

/// 根设备不是渲染器、渲染器挂在子设备上，带 URLBase
const _nestedDescription = '''<?xml version="1.0"?>
<root xmlns="urn:schemas-upnp-org:device-1-0">
  <URLBase>http://192.168.1.50:49152/base/</URLBase>
  <device>
    <deviceType>urn:schemas-upnp-org:device:Basic:1</deviceType>
    <friendlyName>Box</friendlyName>
    <UDN>uuid:root</UDN>
    <deviceList>
      <device>
        <deviceType>urn:schemas-upnp-org:device:MediaRenderer:2</deviceType>
        <friendlyName>Box Renderer</friendlyName>
        <UDN>uuid:child</UDN>
        <serviceList>
          <service>
            <serviceType>urn:schemas-upnp-org:service:AVTransport:2</serviceType>
            <controlURL>avt</controlURL>
          </service>
        </serviceList>
      </device>
    </deviceList>
  </device>
</root>''';

void main() {
  group('SSDP', () {
    test('M-SEARCH 组播和单播', () {
      final multi = ssdpSearch(mediaRendererType);
      expect(multi, startsWith('M-SEARCH * HTTP/1.1\r\n'));
      expect(multi, contains('HOST: 239.255.255.250:1900\r\n'));
      expect(multi, contains('MAN: "ssdp:discover"\r\n'));
      expect(multi, contains('MX: 2\r\n'));
      expect(multi, contains('ST: $mediaRendererType\r\n'));
      expect(multi, endsWith('\r\n\r\n'));

      final uni = ssdpSearch(mediaRendererType, unicastHost: '192.168.1.9');
      expect(uni, contains('HOST: 192.168.1.9:1900\r\n'));
      expect(uni, isNot(contains('MX:')));
    });

    test('解析回复：头名不分大小写，取 LOCATION', () {
      final m = SsdpMessage.parse(
        utf8.encode(
          'HTTP/1.1 200 OK\r\n'
          'Cache-Control: max-age=1800\r\n'
          'location: http://192.168.1.20:49152/description.xml\r\n'
          'St: urn:schemas-upnp-org:device:MediaRenderer:1\r\n'
          'USN: uuid:x::urn:schemas-upnp-org:device:MediaRenderer:1\r\n'
          '\r\n',
        ),
      )!;
      expect(m.isResponse, isTrue);
      expect(m['LOCATION'], 'http://192.168.1.20:49152/description.xml');
      expect(
        rendererLocationOf(m),
        Uri.parse('http://192.168.1.20:49152/description.xml'),
      );
    });

    test('只认私网地址的 LOCATION、只认渲染器', () {
      SsdpMessage reply(String location, {String st = mediaRendererType}) =>
          SsdpMessage('HTTP/1.1 200 OK', {'location': location, 'st': st});
      expect(rendererLocationOf(reply('http://8.8.8.8/d.xml')), isNull);
      expect(rendererLocationOf(reply('http://127.0.0.1:80/d.xml')), isNull);
      expect(
        rendererLocationOf(
          reply('http://127.0.0.1:80/d.xml'),
          allowLoopback: true,
        ),
        isNotNull,
      );
      expect(rendererLocationOf(reply('https://192.168.1.2/d.xml')), isNull);
      expect(rendererLocationOf(reply('http://u:p@192.168.1.2/d.xml')), isNull);
      expect(
        rendererLocationOf(
          reply(
            'http://192.168.1.2/d.xml',
            st: 'urn:schemas-upnp-org:device:MediaServer:1',
          ),
        ),
        isNull,
      );
      expect(
        rendererLocationOf(
          SsdpMessage('NOTIFY * HTTP/1.1', {
            'location': 'http://192.168.1.2/d.xml',
            'nt': mediaRendererType,
            'nts': 'ssdp:byebye',
          }),
        ),
        isNull,
      );
    });

    test('不是 SSDP 的数据报', () {
      expect(SsdpMessage.parse(utf8.encode('hello')), isNull);
      expect(SsdpMessage.parse(const []), isNull);
    });

    test('编码再解析', () {
      final m = SsdpMessage('NOTIFY * HTTP/1.1', {
        'host': '239.255.255.250:1900',
        'nt': 'upnp:rootdevice',
        'nts': 'ssdp:alive',
      });
      final back = SsdpMessage.parse(utf8.encode(m.encode()))!;
      expect(back.isNotify, isTrue);
      expect(back['NT'], 'upnp:rootdevice');
    });
  });

  group('设备描述', () {
    test('相对控制地址按 LOCATION 补全，名称解码', () {
      final r = parseRendererDescription(
        _tvDescription,
        Uri.parse('http://192.168.1.20:49152/dev/description.xml'),
      )!;
      expect(r.name, '客厅的电视 & 盒子');
      expect(r.udn, 'uuid:1234-abcd');
      expect(r.manufacturer, 'Xiaomi');
      expect(r.isStreamBox, isFalse);
      expect(
        r.avTransport,
        Uri.parse('http://192.168.1.20:49152/dev/AVTransport/control'),
      );
      expect(
        r.renderingControl,
        Uri.parse('http://192.168.1.20:49152/RenderingControl/control'),
      );
    });

    test('子设备上的渲染器、URLBase', () {
      final r = parseRendererDescription(
        _nestedDescription,
        Uri.parse('http://192.168.1.50:49152/d.xml'),
      )!;
      expect(r.udn, 'uuid:child');
      expect(r.avTransport, Uri.parse('http://192.168.1.50:49152/base/avt'));
      expect(r.renderingControl, isNull);
    });

    test('控制地址指向别的主机时不认', () {
      final evil = _tvDescription.replaceFirst(
        'AVTransport/control',
        'http://10.0.0.1/AVTransport/control',
      );
      expect(
        parseRendererDescription(
          evil,
          Uri.parse('http://192.168.1.20:49152/description.xml'),
        ),
        isNull,
      );
    });

    test('URLBase 指向别的主机时忽略它', () {
      final r = parseRendererDescription(
        _nestedDescription.replaceFirst('192.168.1.50', '10.9.9.9'),
        Uri.parse('http://192.168.1.50:49152/d.xml'),
      )!;
      expect(r.avTransport, Uri.parse('http://192.168.1.50:49152/avt'));
    });

    test('不是 XML、没有 AVTransport', () {
      final loc = Uri.parse('http://192.168.1.2/d.xml');
      expect(parseRendererDescription('<html', loc), isNull);
      expect(
        parseRendererDescription(
          _tvDescription.replaceAll('AVTransport:1', 'Other:1'),
          loc,
        ),
        isNull,
      );
    });
  });

  group('SOAP', () {
    test('请求带转义的参数，接收端解析回原文', () {
      final didl = didlLite(
        id: '0',
        title: '奥德赛 <第1集> & "特别版"',
        url: 'http://192.168.1.3:8080/a?x=1&y=2',
        mime: 'video/mp4',
      );
      final body = soapEnvelope(avTransportType, 'SetAVTransportURI', {
        'InstanceID': '0',
        'CurrentURI': 'http://192.168.1.3:8080/a?x=1&y=2',
        'CurrentURIMetaData': didl,
      });
      final call = parseSoapRequest(body);
      expect(call.action, 'SetAVTransportURI');
      expect(call['CurrentURI'], 'http://192.168.1.3:8080/a?x=1&y=2');
      expect(call['CurrentURIMetaData'], didl);
      expect(didlTitle(call['CurrentURIMetaData']), '奥德赛 <第1集> & "特别版"');
    });

    test('响应和 UPnP 错误', () {
      final ok = soapResponse(avTransportType, 'GetPositionInfo', {
        'RelTime': '0:01:02',
      });
      expect(parseSoapResponse(ok, 'GetPositionInfo'), {'RelTime': '0:01:02'});
      expect(
        () => parseSoapResponse(ok, 'GetTransportInfo'),
        throwsFormatException,
      );
      final fault = soapFault(UpnpError.transitionNotAvailable);
      expect(
        () => parseSoapResponse(fault, 'Play'),
        throwsA(isA<UpnpError>().having((e) => e.code, 'code', 701)),
      );
      expect(() => parseSoapRequest('nope'), throwsA(isA<UpnpError>()));
    });

    test('别家设备的响应（命名空间前缀不同）', () {
      const body =
          '<?xml version="1.0"?>'
          '<SOAP-ENV:Envelope xmlns:SOAP-ENV="http://schemas.xmlsoap.org/soap/envelope/">'
          '<SOAP-ENV:Body>'
          '<m:GetTransportInfoResponse xmlns:m="urn:schemas-upnp-org:service:AVTransport:1">'
          '<CurrentTransportState>PAUSED_PLAYBACK</CurrentTransportState>'
          '<CurrentTransportStatus>OK</CurrentTransportStatus>'
          '</m:GetTransportInfoResponse>'
          '</SOAP-ENV:Body></SOAP-ENV:Envelope>';
      expect(
        parseSoapResponse(body, 'GetTransportInfo')['CurrentTransportState'],
        'PAUSED_PLAYBACK',
      );
    });
  });

  group('时间、MIME', () {
    test('时间格式', () {
      expect(upnpTime(Duration.zero), '0:00:00');
      expect(
        upnpTime(const Duration(hours: 1, minutes: 2, seconds: 3)),
        '1:02:03',
      );
      expect(
        upnpTime(const Duration(minutes: 125, milliseconds: 900)),
        '2:05:00',
      );
      expect(
        parseUpnpTime('1:02:03'),
        const Duration(hours: 1, minutes: 2, seconds: 3),
      );
      expect(
        parseUpnpTime('00:00:05.5'),
        const Duration(seconds: 5, milliseconds: 500),
      );
      expect(
        parseUpnpTime('0:00:01.1/4'),
        const Duration(seconds: 1, milliseconds: 250),
      );
      expect(parseUpnpTime('NOT_IMPLEMENTED'), isNull);
      expect(parseUpnpTime(''), isNull);
      expect(parseUpnpTime(null), isNull);
    });

    test('猜 MIME', () {
      expect(
        guessVideoMime(Uri.parse('https://a.com/x/index.m3u8?t=1')),
        'application/vnd.apple.mpegurl',
      );
      expect(guessVideoMime(Uri.parse('https://a.com/x.MP4')), 'video/mp4');
      expect(guessVideoMimeFromName('奥德赛.mkv'), 'video/x-matroska');
      expect(guessVideoMime(Uri.parse('http://a/b')), 'video/*');
      expect(
        guessVideoMime(
          Uri.parse('http://a/b'),
          contentType: 'application/x-mpegURL; charset=utf-8',
        ),
        'application/x-mpegurl',
      );
    });

    test('DIDL 带封面和时长', () {
      final d = didlLite(
        id: '7',
        title: 't',
        url: 'http://192.168.1.3/v',
        mime: 'video/x-matroska',
        cover: 'https://image.tmdb.org/t/p/w500/a.jpg',
        duration: const Duration(minutes: 90),
      );
      expect(d, contains('protocolInfo="http-get:*:video/x-matroska:*"'));
      expect(d, contains('duration="1:30:00"'));
      expect(d, contains('<upnp:albumArtURI>'));
      expect(didlTitle('<broken'), isNull);
    });
  });
}
