import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/features/private_media/private_cast_queue.dart';

class _Adapter extends Fake implements PrivateAdapter {
  _Adapter({this.slowProgress = Duration.zero});

  /// 进度上报要这么久才回（慢的服务器）
  final Duration slowProgress;
  final reports = <String>[];

  @override
  Uri get requestRoot => Uri.parse('https://nas.example/emby/');

  @override
  Map<String, String> get headers => const {'X-Emby-Token': 'secret'};

  @override
  Future<PrivateStream> resolve(PrivateItem item) async => PrivateStream(
    Uri.parse('https://nas.example/emby/Videos/${item.id}/stream.mkv'),
    sessionId: 'play-${item.id}',
  );

  @override
  Future<void> report(
    PrivateItem item,
    PrivateStream stream,
    ReportEvent event,
    Duration position,
    bool paused,
  ) async {
    if (event == ReportEvent.progress) await Future<void>.delayed(slowProgress);
    reports.add('${event.name} ${item.id} ${position.inSeconds}');
  }
}

PrivateItem _episode(int n) => PrivateItem(
  id: 'e$n',
  title: '集名 $n',
  kind: MediaKind.episode,
  seriesName: '测试剧',
  episode: n,
  duration: const Duration(minutes: 45),
);

void main() {
  test('私人服务器投屏：局域网中转、服务器上报开始 / 进度 / 停止、本机记录', () async {
    final adapter = _Adapter();
    final saved = <PrivateItem>[];
    var refreshed = 0;
    final queue = PrivateCastQueue(
      title: '测试剧',
      episodes: [_episode(1), _episode(2)],
      adapter: adapter,
      checkpoint: (it) async => saved.add(it),
      refresh: () => refreshed++,
    );
    expect(queue.episodeName(1), '第 2 集');

    final media = await queue.resolve(1, host: '192.168.1.5');
    addTearDown(media.release);
    // 电视拿到的是本机中转的令牌地址，没有服务器地址和凭据
    expect(media.url.host, '192.168.1.5');
    expect(media.url.toString(), isNot(contains('nas.example')));
    expect(media.url.toString(), isNot(contains('secret')));
    expect(media.mime, 'video/x-matroska');
    expect(media.duration, const Duration(minutes: 45));
    // 局域网中转不是本机播放器能用的会话
    expect(PrivateRelay.owns(media.url), isFalse);

    await queue.report(
      1,
      const Duration(minutes: 3),
      const Duration(minutes: 45),
    );
    await queue.report(
      1,
      const Duration(minutes: 4),
      const Duration(minutes: 45),
    );
    await queue.finish(
      1,
      const Duration(minutes: 5),
      const Duration(minutes: 45),
    );
    expect(adapter.reports, [
      'start e2 180',
      'progress e2 180',
      'progress e2 240',
      'stop e2 300',
    ]);
    expect(saved.map((i) => (i.id, i.position.inMinutes)), [
      ('e2', 3),
      ('e2', 4),
      ('e2', 5),
    ]);
    expect(refreshed, 1);
  });

  test('服务器慢：进度不会晚于停止到达，本机记录不会被旧进度盖掉', () async {
    final adapter = _Adapter(slowProgress: const Duration(milliseconds: 200));
    final saved = <PrivateItem>[];
    final queue = PrivateCastQueue(
      title: '测试剧',
      episodes: [_episode(1)],
      adapter: adapter,
      checkpoint: (it) async {
        // 本机记录也有快有慢：先来的那条写得慢
        if (it.position.inMinutes == 3) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
        }
        saved.add(it);
      },
    );
    final media = await queue.resolve(0, host: '192.168.1.5');
    addTearDown(media.release);

    // 投屏页定时上报不等结果，紧接着退出投屏
    unawaited(
      queue.report(0, const Duration(minutes: 3), const Duration(minutes: 45)),
    );
    await queue.finish(
      0,
      const Duration(minutes: 5),
      const Duration(minutes: 45),
    );
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(adapter.reports, ['start e1 180', 'progress e1 180', 'stop e1 300']);
    expect(saved.map((i) => i.position.inMinutes), [3, 5]);
  });
}
