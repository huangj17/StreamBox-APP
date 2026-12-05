import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart';
import 'package:streambox/features/player/engine/media_kit_subtitles.dart';
import 'package:streambox/features/player/engine/video_engine.dart';

class _ReopenedPlayer extends Fake implements NativePlayer {
  String sid = 'no';

  @override
  PlayerState get state => const PlayerState();

  @override
  Future<String> getProperty(
    String property, {
    bool waitForInitialization = true,
  }) async {
    expect(property, 'options/sid');
    return sid;
  }
}

void main() {
  test('media_kit 自动与关闭能分别读写；占位轨不显示为内嵌字幕', () {
    final tracks = MediaKitSubtitles(const Tracks().subtitle);
    expect(tracks.embedded, isEmpty);
    expect(
      tracks.selection(const Track().subtitle),
      const SubtitleChoice.auto(),
    );
    expect(tracks.selection(SubtitleTrack.no()), isNull);
    expect(tracks.trackFor(null).id, 'no');
    expect(tracks.trackFor(const SubtitleChoice.auto()).id, 'auto');
  });

  test('换集后上层重报 auto 时，仍按 libmpv 保留的字幕模式显示', () async {
    final native = _ReopenedPlayer();
    final player = Player(platformPlayer: native);
    final tracks = MediaKitSubtitles([const SubtitleTrack('1', null, 'eng')]);
    expect(player.state.track.subtitle.id, 'auto');
    expect(await tracks.current(player), isNull);
    native.sid = '1';
    expect((await tracks.current(player))?.label, '英文');
    native.sid = 'auto';
    expect(await tracks.current(player), const SubtitleChoice.auto());
  });

  test('先收到选中轨也不误报关闭；列表更新后保留名称与原生轨道对象', () {
    const raw = SubtitleTrack('2', null, 'eng');
    final empty = MediaKitSubtitles(const []);
    final early = empty.selection(raw)!;
    expect(early.id, '2');
    final tracks = MediaKitSubtitles([
      SubtitleTrack.no(),
      SubtitleTrack.auto(),
      raw,
    ]);
    expect(tracks.embedded.single.label, '英文');
    expect(tracks.selection(raw), tracks.embedded.single);
    expect(tracks.trackFor(early), same(raw));
    expect(
      () => empty.trackFor(early),
      throwsStateError,
      reason: '失效的选择不能被当成关闭',
    );
  });
}
