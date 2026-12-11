import 'magnet_models.dart';
import 'rqbit/rqbit_client.dart';

const _videoExtensions = {
  'mkv', 'mp4', 'm4v', 'avi', 'mov', 'wmv', 'flv', 'ts', 'm2ts', 'mts', //
  'webm', 'rmvb', 'rm', 'mpg', 'mpeg', 'vob', '3gp', 'ogv',
};

String _ext(String path) {
  final dot = path.lastIndexOf('.');
  return dot < 0 ? '' : path.substring(dot + 1).toLowerCase();
}

bool _video(RqbitFile f) =>
    !f.padding && _videoExtensions.contains(_ext(f.path)) && !_inDisc(f.path);

/// 原盘目录里的片段（BDMV/STREAM/*.m2ts、VIDEO_TS/*.vob）：正片常拆成好几段，
/// 要按播放列表拼，不当成普通视频
bool _inDisc(String path) {
  final p = path.toUpperCase();
  return p.contains('BDMV/') || p.contains('VIDEO_TS/');
}

final _sample = RegExp(
  r'(^|[\W_])(sample|trailer|预告|花絮)([\W_]|$)',
  caseSensitive: false,
);

/// 光盘结构（BDMV / VIDEO_TS / ISO）：边下边播基本不行
bool isDiscLayout(List<RqbitFile> files) =>
    files.any((f) => _inDisc(f.path) || f.path.toUpperCase().endsWith('.ISO'));

/// 从种子的文件列表里挑要播的那个文件：
/// 1. 索引给的文件（[hint]）大小对得上就用它；
/// 2. 剧集按集号认（S01E05、E05、EP05、第5集、[05]）；
/// 3. 电影（[episode] 为 null）挑最大的视频；
/// 样片、预告排除；只有光盘结构时返回 null。
int? pickMagnetFile(
  List<RqbitFile> files, {
  MagnetFileHint? hint,
  int? season,
  int? episode,
}) {
  if (hint != null && hint.index >= 0 && hint.index < files.length) {
    final f = files[hint.index];
    if (!f.padding && (hint.size == null || hint.size == f.length)) {
      return f.index;
    }
  }
  final videos = files.where(_video).toList();
  if (videos.isEmpty) return null;
  // 很小的视频（< 300 MB）只有在名字像样片时才排除，短片也可能很小
  final main = videos.where((f) {
    final name = f.path.split('/').last;
    return !(_sample.hasMatch(name) && f.length < 300 << 20);
  }).toList();
  final pool = main.isEmpty ? videos : main;
  if (episode == null) {
    return (pool..sort((a, b) => b.length.compareTo(a.length))).first.index;
  }
  final matches = pool.where((f) => _matches(f.path, season, episode)).toList();
  if (matches.isNotEmpty) {
    matches.sort((a, b) => b.length.compareTo(a.length));
    return matches.first.index;
  }
  // 只有一个正片文件的单集资源
  if (pool.length == 1) return pool.first.index;
  return null;
}

bool _matches(String path, int? season, int episode) {
  final name = path.split('/').last;
  final e = '0*$episode';
  if (season != null) {
    final se = RegExp(
      '(^|[^a-z0-9])s0*$season[ ._-]?e$e(?![0-9])',
      caseSensitive: false,
    );
    if (se.hasMatch(name)) return true;
    // 文件名里写了别的季：不算
    final other = RegExp(
      r'(^|[^a-z0-9])s(\d{1,2})[ ._-]?e\d',
      caseSensitive: false,
    ).firstMatch(name);
    if (other != null && int.parse(other.group(2)!) != season) return false;
  }
  final patterns = [
    RegExp('(^|[^a-z0-9])e(p)?$e(?![0-9])', caseSensitive: false),
    RegExp('第$e[集话話]'),
    RegExp('[\\[【(（ ._-]$e[\\]】)） ._-]'),
    RegExp('(^|[^0-9])$e[ ._-]?(end|完)', caseSensitive: false),
  ];
  return patterns.any((p) => p.hasMatch(name));
}
