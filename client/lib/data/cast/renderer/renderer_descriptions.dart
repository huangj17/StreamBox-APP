import '../dlna_device.dart';
import '../dlna_xml.dart';

/// 接收端的设备描述和三份服务描述（静态 XML）

String rendererDeviceDescription({
  required String udn,
  required String name,
  required String model,
}) =>
    '<?xml version="1.0" encoding="utf-8"?>'
    '<root xmlns="urn:schemas-upnp-org:device-1-0" '
    'xmlns:dlna="urn:schemas-dlna-org:device-1-0">'
    '<specVersion><major>1</major><minor>0</minor></specVersion>'
    '<device>'
    '<deviceType>$mediaRendererType</deviceType>'
    '<friendlyName>${xmlEscape(name)}</friendlyName>'
    '<manufacturer>${DlnaRenderer.streamBoxManufacturer}</manufacturer>'
    '<modelName>${xmlEscape(model)}</modelName>'
    '<modelDescription>StreamBox DLNA Renderer</modelDescription>'
    '<UDN>${xmlEscape(udn)}</UDN>'
    '<dlna:X_DLNADOC>DMR-1.50</dlna:X_DLNADOC>'
    '<serviceList>'
    '${_service(avTransportType, 'AVTransport')}'
    '${_service(renderingControlType, 'RenderingControl')}'
    '${_service(connectionManagerType, 'ConnectionManager')}'
    '</serviceList>'
    '</device>'
    '</root>';

String _service(String type, String id) =>
    '<service>'
    '<serviceType>$type</serviceType>'
    '<serviceId>urn:upnp-org:serviceId:$id</serviceId>'
    '<SCPDURL>/dlna/$id.xml</SCPDURL>'
    '<controlURL>/dlna/$id/control</controlURL>'
    '<eventSubURL>/dlna/$id/event</eventSubURL>'
    '</service>';

/// 接收端能放的格式（ConnectionManager.GetProtocolInfo）
const rendererSinkProtocols = [
  'http-get:*:video/mp4:*',
  'http-get:*:video/x-matroska:*',
  'http-get:*:video/webm:*',
  'http-get:*:video/mp2t:*',
  'http-get:*:video/quicktime:*',
  'http-get:*:video/x-flv:*',
  'http-get:*:video/x-msvideo:*',
  'http-get:*:video/*:*',
  'http-get:*:application/vnd.apple.mpegurl:*',
  'http-get:*:application/x-mpegurl:*',
  'http-get:*:audio/mpeg:*',
  'http-get:*:audio/mp4:*',
  'http-get:*:*:*',
];

String _scpd(String actions, String variables) =>
    '<?xml version="1.0" encoding="utf-8"?>'
    '<scpd xmlns="urn:schemas-upnp-org:service-1-0">'
    '<specVersion><major>1</major><minor>0</minor></specVersion>'
    '<actionList>$actions</actionList>'
    '<serviceStateTable>$variables</serviceStateTable>'
    '</scpd>';

String _action(String name, List<(String, String, String)> args) {
  final b = StringBuffer('<action><name>$name</name><argumentList>');
  for (final (arg, dir, variable) in args) {
    b.write(
      '<argument><name>$arg</name><direction>$dir</direction>'
      '<relatedStateVariable>$variable</relatedStateVariable></argument>',
    );
  }
  b.write('</argumentList></action>');
  return b.toString();
}

String _var(
  String name,
  String type, {
  bool events = false,
  List<String>? allowed,
}) {
  final b = StringBuffer(
    '<stateVariable sendEvents="${events ? 'yes' : 'no'}">'
    '<name>$name</name><dataType>$type</dataType>',
  );
  if (allowed != null) {
    b.write('<allowedValueList>');
    for (final v in allowed) {
      b.write('<allowedValue>$v</allowedValue>');
    }
    b.write('</allowedValueList>');
  }
  b.write('</stateVariable>');
  return b.toString();
}

const _id = ('InstanceID', 'in', 'A_ARG_TYPE_InstanceID');

final avTransportScpd = _scpd(
  [
    _action('SetAVTransportURI', [
      _id,
      ('CurrentURI', 'in', 'AVTransportURI'),
      ('CurrentURIMetaData', 'in', 'AVTransportURIMetaData'),
    ]),
    _action('GetMediaInfo', [
      _id,
      ('NrTracks', 'out', 'NumberOfTracks'),
      ('MediaDuration', 'out', 'CurrentMediaDuration'),
      ('CurrentURI', 'out', 'AVTransportURI'),
      ('CurrentURIMetaData', 'out', 'AVTransportURIMetaData'),
      ('NextURI', 'out', 'NextAVTransportURI'),
      ('NextURIMetaData', 'out', 'NextAVTransportURIMetaData'),
      ('PlayMedium', 'out', 'PlaybackStorageMedium'),
      ('RecordMedium', 'out', 'RecordStorageMedium'),
      ('WriteStatus', 'out', 'RecordMediumWriteStatus'),
    ]),
    _action('GetTransportInfo', [
      _id,
      ('CurrentTransportState', 'out', 'TransportState'),
      ('CurrentTransportStatus', 'out', 'TransportStatus'),
      ('CurrentSpeed', 'out', 'TransportPlaySpeed'),
    ]),
    _action('GetPositionInfo', [
      _id,
      ('Track', 'out', 'CurrentTrack'),
      ('TrackDuration', 'out', 'CurrentTrackDuration'),
      ('TrackMetaData', 'out', 'CurrentTrackMetaData'),
      ('TrackURI', 'out', 'CurrentTrackURI'),
      ('RelTime', 'out', 'RelativeTimePosition'),
      ('AbsTime', 'out', 'AbsoluteTimePosition'),
      ('RelCount', 'out', 'RelativeCounterPosition'),
      ('AbsCount', 'out', 'AbsoluteCounterPosition'),
    ]),
    _action('GetDeviceCapabilities', [
      _id,
      ('PlayMedia', 'out', 'PossiblePlaybackStorageMedia'),
      ('RecMedia', 'out', 'PossibleRecordStorageMedia'),
      ('RecQualityModes', 'out', 'PossibleRecordQualityModes'),
    ]),
    _action('GetTransportSettings', [
      _id,
      ('PlayMode', 'out', 'CurrentPlayMode'),
      ('RecQualityMode', 'out', 'CurrentRecordQualityMode'),
    ]),
    _action('Stop', [_id]),
    _action('Play', [_id, ('Speed', 'in', 'TransportPlaySpeed')]),
    _action('Pause', [_id]),
    _action('Seek', [
      _id,
      ('Unit', 'in', 'A_ARG_TYPE_SeekMode'),
      ('Target', 'in', 'A_ARG_TYPE_SeekTarget'),
    ]),
    _action('Next', [_id]),
    _action('Previous', [_id]),
    _action('SetPlayMode', [_id, ('NewPlayMode', 'in', 'CurrentPlayMode')]),
    _action('GetCurrentTransportActions', [
      _id,
      ('Actions', 'out', 'CurrentTransportActions'),
    ]),
  ].join(),
  [
    _var(
      'TransportState',
      'string',
      allowed: [
        'STOPPED',
        'PLAYING',
        'TRANSITIONING',
        'PAUSED_PLAYBACK',
        'NO_MEDIA_PRESENT',
      ],
    ),
    _var('TransportStatus', 'string', allowed: ['OK', 'ERROR_OCCURRED']),
    _var('PlaybackStorageMedium', 'string'),
    _var('RecordStorageMedium', 'string'),
    _var('PossiblePlaybackStorageMedia', 'string'),
    _var('PossibleRecordStorageMedia', 'string'),
    _var('CurrentPlayMode', 'string', allowed: ['NORMAL']),
    _var('TransportPlaySpeed', 'string', allowed: ['1']),
    _var('RecordMediumWriteStatus', 'string'),
    _var('CurrentRecordQualityMode', 'string'),
    _var('PossibleRecordQualityModes', 'string'),
    _var('NumberOfTracks', 'ui4'),
    _var('CurrentTrack', 'ui4'),
    _var('CurrentTrackDuration', 'string'),
    _var('CurrentMediaDuration', 'string'),
    _var('CurrentTrackMetaData', 'string'),
    _var('CurrentTrackURI', 'string'),
    _var('AVTransportURI', 'string'),
    _var('AVTransportURIMetaData', 'string'),
    _var('NextAVTransportURI', 'string'),
    _var('NextAVTransportURIMetaData', 'string'),
    _var('RelativeTimePosition', 'string'),
    _var('AbsoluteTimePosition', 'string'),
    _var('RelativeCounterPosition', 'i4'),
    _var('AbsoluteCounterPosition', 'i4'),
    _var('CurrentTransportActions', 'string'),
    _var('LastChange', 'string', events: true),
    _var(
      'A_ARG_TYPE_SeekMode',
      'string',
      allowed: ['REL_TIME', 'ABS_TIME', 'TRACK_NR'],
    ),
    _var('A_ARG_TYPE_SeekTarget', 'string'),
    _var('A_ARG_TYPE_InstanceID', 'ui4'),
  ].join(),
);

final renderingControlScpd = _scpd(
  [
    _action('GetVolume', [
      _id,
      ('Channel', 'in', 'A_ARG_TYPE_Channel'),
      ('CurrentVolume', 'out', 'Volume'),
    ]),
    _action('SetVolume', [
      _id,
      ('Channel', 'in', 'A_ARG_TYPE_Channel'),
      ('DesiredVolume', 'in', 'Volume'),
    ]),
    _action('GetMute', [
      _id,
      ('Channel', 'in', 'A_ARG_TYPE_Channel'),
      ('CurrentMute', 'out', 'Mute'),
    ]),
    _action('SetMute', [
      _id,
      ('Channel', 'in', 'A_ARG_TYPE_Channel'),
      ('DesiredMute', 'in', 'Mute'),
    ]),
  ].join(),
  [
    _var('Volume', 'ui2'),
    _var('Mute', 'boolean'),
    _var('LastChange', 'string', events: true),
    _var('A_ARG_TYPE_Channel', 'string', allowed: ['Master']),
    _var('A_ARG_TYPE_InstanceID', 'ui4'),
  ].join(),
);

final connectionManagerScpd = _scpd(
  [
    _action('GetProtocolInfo', [
      ('Source', 'out', 'SourceProtocolInfo'),
      ('Sink', 'out', 'SinkProtocolInfo'),
    ]),
    _action('GetCurrentConnectionIDs', [
      ('ConnectionIDs', 'out', 'CurrentConnectionIDs'),
    ]),
    _action('GetCurrentConnectionInfo', [
      ('ConnectionID', 'in', 'A_ARG_TYPE_ConnectionID'),
      ('RcsID', 'out', 'A_ARG_TYPE_RcsID'),
      ('AVTransportID', 'out', 'A_ARG_TYPE_AVTransportID'),
      ('ProtocolInfo', 'out', 'A_ARG_TYPE_ProtocolInfo'),
      ('PeerConnectionManager', 'out', 'A_ARG_TYPE_ConnectionManager'),
      ('PeerConnectionID', 'out', 'A_ARG_TYPE_ConnectionID'),
      ('Direction', 'out', 'A_ARG_TYPE_Direction'),
      ('Status', 'out', 'A_ARG_TYPE_ConnectionStatus'),
    ]),
  ].join(),
  [
    _var('SourceProtocolInfo', 'string', events: true),
    _var('SinkProtocolInfo', 'string', events: true),
    _var('CurrentConnectionIDs', 'string', events: true),
    _var('A_ARG_TYPE_ConnectionStatus', 'string'),
    _var('A_ARG_TYPE_ConnectionManager', 'string'),
    _var('A_ARG_TYPE_Direction', 'string'),
    _var('A_ARG_TYPE_ProtocolInfo', 'string'),
    _var('A_ARG_TYPE_ConnectionID', 'i4'),
    _var('A_ARG_TYPE_AVTransportID', 'i4'),
    _var('A_ARG_TYPE_RcsID', 'i4'),
  ].join(),
);
