import 'package:streambox/data/cast/dlna_controller.dart';
import 'package:streambox/data/cast/dlna_device.dart';
import 'package:streambox/data/cast/dlna_xml.dart';
import 'package:streambox/data/cast/ssdp_discovery.dart';

/// 局域网里的一台假设备（`192.168.1.<id>`）
DlnaRenderer fakeRenderer(String id, String name, {String maker = ''}) =>
    DlnaRenderer(
      udn: 'uuid:$id',
      name: name,
      manufacturer: maker,
      location: Uri.parse('http://192.168.1.$id:49152/description.xml'),
      avTransport: Uri.parse('http://192.168.1.$id:49152/AVTransport/control'),
    );

/// 不碰网络的设备发现：一开始就找到这些设备
class FakeCastDiscovery extends CastDiscovery {
  FakeCastDiscovery(this.found);
  final List<DlnaRenderer> found;

  /// 打开选设备时先问的那台（上次投过的）
  Uri? remembered;

  @override
  List<DlnaRenderer> get renderers => [
    ...found.where((r) => r.isStreamBox),
    ...found.where((r) => !r.isStreamBox),
  ];

  @override
  bool get searching => false;

  @override
  Future<void> start({Uri? remembered, bool repeat = true}) async {
    this.remembered = remembered;
  }

  @override
  Future<void> refresh() async {}

  @override
  Future<void> close() async {}
}

/// 假电视：记下收到的命令，状态由测试推着走
class FakeTv implements CastControl {
  FakeTv([DlnaRenderer? renderer])
    : renderer = renderer ?? fakeRenderer('20', '客厅电视');

  @override
  final DlnaRenderer renderer;

  final calls = <String>[];
  CastTransport state = CastTransport.noMedia;
  Duration pos = Duration.zero, dur = Duration.zero;
  String? uri;

  /// 接下来这么多次 setUri 报错（电视正在放，不让换）
  int rejectUri = 0;

  @override
  Future<void> setUri(String url, String metadata) async {
    calls.add('setUri $url');
    if (rejectUri > 0) {
      rejectUri--;
      throw UpnpError.transitionNotAvailable;
    }
    uri = url;
    state = CastTransport.stopped;
  }

  @override
  Future<void> play() async {
    calls.add('play');
    state = CastTransport.playing;
  }

  @override
  Future<void> pause() async {
    calls.add('pause');
    state = CastTransport.paused;
  }

  @override
  Future<void> stop() async {
    calls.add('stop');
    state = CastTransport.stopped;
  }

  @override
  Future<void> seek(Duration to) async {
    calls.add('seek ${to.inSeconds}');
    pos = to;
  }

  @override
  Future<CastTransport> transport() async => state;

  @override
  Future<CastPosition> position() async => CastPosition(pos, dur, uri: uri);

  @override
  Future<int?> volume() async => 30;

  @override
  Future<void> setVolume(int v) async => calls.add('volume $v');

  @override
  void close() => calls.add('close');
}
