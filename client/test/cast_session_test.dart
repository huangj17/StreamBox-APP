import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/cast/dlna_controller.dart';
import 'package:streambox/data/cast/dlna_xml.dart';
import 'package:streambox/features/cast/cast_queue.dart';
import 'package:streambox/features/cast/cast_session.dart';

import 'support/fake_cast.dart';

class _DelayedTv extends FakeTv {
  final sent = Completer<void>();
  final reject = Completer<void>();

  @override
  Future<void> setUri(String url, String metadata) async {
    if (!sent.isCompleted) {
      sent.complete();
      await reject.future;
      throw UpnpError.transitionNotAvailable;
    }
    await super.setUri(url, metadata);
  }
}

class _Queue extends CastQueue {
  final log = <String>[];
  final released = <int>[];
  final completed = <int>[];
  bool cleanupOnCompletion = false;
  final hosts = <String>[];

  @override
  String get title => '测试剧';

  @override
  String? get cover => null;

  @override
  int get length => 3;

  @override
  String episodeName(int i) => '第 ${i + 1} 集';

  @override
  Future<CastMedia> resolve(int i, {required String host}) async {
    hosts.add(host);
    return CastMedia(
      url: Uri.parse('http://$host:9000/$i.mp4'),
      mime: 'video/mp4',
      release: () async => released.add(i),
      releaseCompleted: cleanupOnCompletion
          ? () async => completed.add(i)
          : null,
    );
  }

  @override
  Future<void> report(int i, Duration position, Duration duration) async =>
      log.add('report $i ${position.inSeconds}');

  @override
  Future<void> finish(int i, Duration position, Duration duration) async =>
      log.add('finish $i ${position.inSeconds}');
}

Future<void> _until(bool Function() done, {String? reason}) async {
  final end = DateTime.now().add(const Duration(seconds: 3));
  while (!done()) {
    if (DateTime.now().isAfter(end)) fail('超时：${reason ?? '条件没满足'}');
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

void main() {
  late FakeTv tv;
  late _Queue queue;

  CastSession session({
    int index = 0,
    Duration start = Duration.zero,
    bool autoNext = true,
    Duration reportInterval = const Duration(seconds: 10),
    Duration startupTimeout = const Duration(seconds: 30),
  }) => CastSession(
    queue: queue,
    control: tv,
    index: index,
    start: start,
    autoNext: autoNext,
    hostFor: (_) async => '192.168.1.5',
    pollInterval: const Duration(milliseconds: 10),
    reportInterval: reportInterval,
    startupTimeout: startupTimeout,
  );

  setUp(() {
    tv = FakeTv();
    queue = _Queue();
  });

  test('投一集：设地址、播放，第一次播放中后跳到接着的位置', () async {
    final s = session(index: 1, start: const Duration(minutes: 5));
    unawaited(s.load(1, start: const Duration(minutes: 5)));
    await _until(() => tv.calls.contains('seek 300'), reason: '跳到续播位置');
    expect(queue.hosts, ['192.168.1.5']);
    expect(tv.calls.take(2), ['setUri http://192.168.1.5:9000/1.mp4', 'play']);
    expect(s.phase, CastPhase.playing);
    expect(s.episodeTitle, '测试剧 第 2 集');
    await s.end();
    s.dispose();
  });

  test('电视正在放、不让换地址时先停再设', () async {
    tv.rejectUri = 1;
    final s = session();
    await s.load(0);
    expect(tv.calls.take(4), [
      'setUri http://192.168.1.5:9000/0.mp4',
      'stop',
      'setUri http://192.168.1.5:9000/0.mp4',
      'play',
    ]);
    await s.end();
    s.dispose();
  });

  test('连按换集：过期的换片失败不能发送 Stop 或重试旧地址', () async {
    final delayed = _DelayedTv();
    tv = delayed;
    final s = session();
    final first = s.load(0);
    await delayed.sent.future;
    final second = s.next();
    delayed.reject.complete();
    await Future.wait([first, second]);
    expect(tv.calls, ['setUri http://192.168.1.5:9000/1.mp4', 'play']);
    expect(queue.released, [0]);
    await s.end();
    s.dispose();
  });

  for (final status in [
    CastTransport.stopped,
    CastTransport.noMedia,
    CastTransport.transitioning,
    CastTransport.unknown,
  ]) {
    testWidgets('起播一直为 $status：限时释放，重试成功后不再超时', (tester) async {
      const timeout = Duration(seconds: 1);
      final s = session(startupTimeout: timeout);
      await s.load(0);
      tv.state = status;
      await tester.pump(const Duration(milliseconds: 500));
      expect(s.phase, CastPhase.loading);
      await tester.pump(timeout);
      expect(s.phase, CastPhase.failed);
      expect(s.error, contains('重试'));
      expect(queue.released, [0]);
      expect(queue.log, isEmpty);
      await s.playPause();
      await tester.pump(const Duration(milliseconds: 20));
      expect(s.phase, CastPhase.playing);
      await tester.pump(timeout);
      expect(s.phase, CastPhase.playing);
      await s.end();
      expect(queue.released, [0, 0]);
      s.dispose();
    });
  }

  test('停在片尾算放完：写进度、释放这一集、自动投下一集', () async {
    final s = session();
    await s.load(0);
    tv
      ..dur = const Duration(minutes: 40)
      ..pos = const Duration(minutes: 20);
    await _until(() => s.phase == CastPhase.playing);
    // 放到片尾前最后一次查到的位置，然后电视停下（有的电视停下后位置归零）
    tv.pos = const Duration(minutes: 39, seconds: 50);
    await _until(() => s.position == tv.pos);
    tv
      ..pos = Duration.zero
      ..state = CastTransport.stopped;
    await _until(
      () => tv.calls.contains('setUri http://192.168.1.5:9000/1.mp4'),
      reason: '自动下一集',
    );
    expect(queue.log, contains('finish 0 2400'));
    expect(queue.released, [0]);
    expect(s.index, 1);
    await s.end();
    s.dispose();
  });

  test('片尾清理只在投屏播完时触发，退出投屏不重复释放', () async {
    queue.cleanupOnCompletion = true;
    final s = session(autoNext: false);
    await s.load(0);
    tv
      ..dur = const Duration(minutes: 40)
      ..pos = const Duration(minutes: 39, seconds: 58);
    await _until(() => s.position == tv.pos);
    tv.state = CastTransport.stopped;
    await _until(() => s.phase == CastPhase.ended);
    expect(queue.completed, [0]);
    await s.end();
    expect(queue.released, isEmpty);
    expect(queue.completed, [0]);
    s.dispose();
  });

  test('中途被电视停掉：显示已停止，不自动下一集', () async {
    queue.cleanupOnCompletion = true;
    final s = session();
    await s.load(0);
    tv
      ..dur = const Duration(minutes: 40)
      ..pos = const Duration(minutes: 10);
    await _until(() => s.phase == CastPhase.playing);
    tv.state = CastTransport.stopped;
    await _until(() => s.phase == CastPhase.stopped);
    expect(s.notice, '电视已停止播放');
    expect(queue.log, ['finish 0 600']);
    expect(queue.completed, isEmpty);
    expect(tv.calls.where((c) => c.startsWith('setUri')), hasLength(1));
    await s.end();
    s.dispose();
  });

  test('电视在放别的地址：当作被别人占用', () async {
    final s = session();
    await s.load(0);
    tv.pos = const Duration(seconds: 30);
    await _until(() => s.phase == CastPhase.playing);
    tv.uri = 'http://192.168.1.9/other.mp4';
    await _until(() => s.phase == CastPhase.stopped);
    expect(s.notice, '电视在放别的内容');
    await s.changeVolume(5);
    await s.end();
    expect(tv.calls, isNot(contains('stop')));
    expect(tv.calls.where((c) => c.startsWith('volume ')), isEmpty);
    expect(queue.released, [0]);
    expect(queue.log, ['finish 0 30']);
    s.dispose();
  });

  testWidgets('起播前发现其他地址，退出只释放本机中转', (tester) async {
    final s = session();
    await s.load(0);
    tv.uri = 'http://192.168.1.9/other.mp4';
    await tester.pump(const Duration(milliseconds: 50));
    await s.end();
    expect(tv.calls, isNot(contains('stop')));
    expect(queue.log, isEmpty);
    expect(queue.released, [0]);
    s.dispose();
  });

  testWidgets('换集初期电视仍回报旧地址：不跳转、不写错进度', (tester) async {
    final s = session(reportInterval: Duration.zero);
    await s.load(1, start: const Duration(minutes: 5));
    final current = tv.uri;
    tv
      ..uri = 'http://192.168.1.5:9000/0.mp4'
      ..dur = const Duration(minutes: 20);
    await tester.pump(const Duration(milliseconds: 50));
    expect(s.phase, CastPhase.loading);
    expect(queue.log, isEmpty);
    expect(tv.calls, isNot(contains('seek 300')));
    tv.uri = current;
    await tester.pump(const Duration(milliseconds: 50));
    expect(s.phase, CastPhase.playing);
    expect(tv.calls, contains('seek 300'));
    await s.end();
    s.dispose();
  });

  test('播放中定期写进度', () async {
    final s = session(reportInterval: const Duration(milliseconds: 30));
    await s.load(0);
    tv
      ..dur = const Duration(minutes: 40)
      ..pos = const Duration(minutes: 3);
    await _until(() => queue.log.contains('report 0 180'));
    await s.end();
    s.dispose();
  });

  test('退出投屏：写进度、让电视停下、关中转，返回停下的集和位置', () async {
    final s = session();
    await s.load(0);
    tv
      ..dur = const Duration(minutes: 40)
      ..pos = const Duration(minutes: 12);
    await _until(() => s.position == const Duration(minutes: 12));
    final result = await s.end();
    expect(result.index, 0);
    expect(result.position, const Duration(minutes: 12));
    expect(queue.log, contains('finish 0 720'));
    expect(tv.calls, containsAllInOrder(['stop', 'close']));
    expect(queue.released, [0]);
    s.dispose();
  });

  test('准备失败显示片源给的原因', () async {
    final s = CastSession(
      queue: _FailingQueue(),
      control: tv,
      index: 0,
      hostFor: (_) async => '192.168.1.5',
    );
    await s.load(0);
    expect(s.phase, CastPhase.failed);
    expect(s.error, '第 1 集没有可以播的资源');
    s.dispose();
  });

  test('没有局域网地址时提示', () async {
    final s = CastSession(
      queue: queue,
      control: tv,
      index: 0,
      hostFor: (_) async => null,
    );
    await s.load(0);
    expect(s.phase, CastPhase.failed);
    expect(s.error, '这台设备没有连接局域网');
    expect(tv.calls, isEmpty);
    s.dispose();
  });
}

class _FailingQueue extends _Queue {
  @override
  Future<CastMedia> resolve(int i, {required String host}) async =>
      throw StateError('第 ${i + 1} 集没有可以播的资源');
}
