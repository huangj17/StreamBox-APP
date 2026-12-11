import '../danmaku/danmaku_api.dart' show DanmakuQuery;
import '../models/video_aggregation.dart';

/// 在索引里找一部片子用的条件：片名（去掉「国语」「HD」之类的后缀）、年份、
/// 类型。值相等即同一个查询（详情页的 provider family 键）。
class MagnetLookupQuery {
  const MagnetLookupQuery({required this.title, this.year, this.type});

  /// [title] 是详情页上的片名，[work] 是这部片子归一化后的年份和类型
  factory MagnetLookupQuery.fromWork(String title, VideoWorkFacts work) {
    final year = int.tryParse(work.year ?? '');
    return MagnetLookupQuery(
      title: DanmakuQuery.cleanTitle(title),
      year: year != null && year >= 1870 && year <= 2100 ? year : null,
      type: switch (work.kind) {
        'movie' => 'MOVIE',
        'series' || 'short' => 'TV',
        'animation' => 'ANIME',
        'variety' => 'VARIETY',
        _ => null,
      },
    );
  }

  final String title;
  final int? year;

  /// MOVIE / TV / ANIME / VARIETY，不知道时为 null
  final String? type;

  bool get valid => title.isNotEmpty && title.length <= 200;

  /// 只带有值的参数（空参数会被索引站判为 400）
  Map<String, String> get params => {
    'title': title,
    if (year != null) 'year': '$year',
    'type': ?type,
  };

  @override
  bool operator ==(Object other) =>
      other is MagnetLookupQuery &&
      other.title == title &&
      other.year == year &&
      other.type == type;

  @override
  int get hashCode => Object.hash(title, year, type);

  @override
  String toString() => 'MagnetLookupQuery($title, $year, $type)';
}
