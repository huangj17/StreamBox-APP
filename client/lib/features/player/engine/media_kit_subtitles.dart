import 'package:media_kit/media_kit.dart';

import 'video_engine.dart';

/// media_kit 的轨道列表包含 auto / no 占位项；即使两项都有，也不代表有字幕。
class MediaKitSubtitles {
  MediaKitSubtitles(List<SubtitleTrack> tracks)
    : _tracks = {
        for (final t in tracks)
          if (t.id != 'auto' && t.id != 'no') t.id: t,
      };

  final Map<String, SubtitleTrack> _tracks;
  late final List<SubtitleChoice> embedded = List.unmodifiable([
    for (final (i, t) in _tracks.values.indexed)
      SubtitleChoice(id: t.id, label: _label(t, i)),
  ]);

  SubtitleChoice? selection(SubtitleTrack current) => switch (current.id) {
    'no' => null,
    'auto' => const SubtitleChoice.auto(),
    // 当前轨可能先于轨道列表到达；不能因为暂时找不到名称就报成「关闭」。
    _ =>
      embedded.where((s) => s.id == current.id).firstOrNull ??
          SubtitleChoice(id: current.id, label: _label(current, null)),
  };

  /// open/EOF 会让 media_kit 重发 Track(auto)，但 libmpv 的 sid 仍保留用户
  /// 之前的选择。读取配置选项而非当前实际解码轨，才能区分自动、固定轨和关闭。
  Future<SubtitleChoice?> current(Player player) async {
    final reported = player.state.track.subtitle;
    final native = player.platform;
    if (reported.id == 'auto' && native is NativePlayer) {
      final sid = await native.getProperty('options/sid');
      if (sid.isNotEmpty && sid != reported.id) {
        return selection(SubtitleTrack(sid, null, null));
      }
    }
    return selection(reported);
  }

  SubtitleTrack trackFor(SubtitleChoice? choice) {
    if (choice == null) return SubtitleTrack.no();
    if (choice.isAuto) return SubtitleTrack.auto();
    return _tracks[choice.id] ?? (throw StateError('该字幕轨已不可用'));
  }

  static String _label(SubtitleTrack t, int? index) => trackLabel(
    t.title,
    t.language,
    '字幕 ${index == null ? t.id : index + 1}',
  );
}
