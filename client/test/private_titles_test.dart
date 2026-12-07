import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/features/private_media/private_titles.dart';

final _c = PrivateConnection(
  id: 'home',
  name: '家里的媒体库',
  kind: PrivateKind.emby,
  base: Uri.parse('https://media.example'),
);

void main() {
  test('集号标签：第 1 季不写季，季条目写季号，其他类型为空', () {
    PrivateItem item(MediaKind kind, {int? season, int? episode}) =>
        PrivateItem(
          id: 'x',
          title: 'x',
          kind: kind,
          season: season,
          episode: episode,
        );
    expect(privateEpisodeLabel(item(MediaKind.episode, episode: 3)), '第 3 集');
    expect(
      privateEpisodeLabel(item(MediaKind.episode, season: 1, episode: 3)),
      '第 3 集',
    );
    expect(
      privateEpisodeLabel(item(MediaKind.episode, season: 2, episode: 3)),
      '第 2 季 第 3 集',
    );
    expect(privateEpisodeLabel(item(MediaKind.episode)), '');
    // 季的 IndexNumber 是季号
    expect(privateEpisodeLabel(item(MediaKind.season, episode: 2)), '第 2 季');
    expect(privateEpisodeLabel(item(MediaKind.movie, episode: 2)), '');
  });

  test('映射成公共片子：单集用剧名做标题，附带原条目，不带封面地址', () {
    const ep = PrivateItem(
      id: 'e9',
      title: '再见',
      kind: MediaKind.episode,
      seriesName: '漫长的季节',
      season: 1,
      episode: 9,
      rating: 8.46,
      year: 2023,
      genres: ['剧情', '悬疑', '犯罪', '家庭'],
      overview: '简介',
    );
    final v = privateVideo(_c, ep);
    expect(v.title, '漫长的季节');
    expect(v.remarks, '第 9 集 · 再见');
    expect(v.mediaType, '剧集');
    expect(v.score, '8.5');
    expect(v.year, '2023');
    expect(v.category, '剧情 / 悬疑 / 犯罪');
    expect(v.cover, isEmpty); // 不会拿去查第三方封面
    expect(v.siteKey, '${privateSitePrefix}home');
    final t = privateTitleOf(v)!;
    expect(t.connection, same(_c));
    expect(t.item, same(ep));

    final h = privateHistory(
      _c,
      const PrivateItem(
        id: 'm',
        title: '电影',
        kind: MediaKind.movie,
      ).at(const Duration(minutes: 8), const Duration(hours: 1)),
    );
    expect(h.episodeName, '看到 8:00');
    expect(h.positionMs, const Duration(minutes: 8).inMilliseconds);
  });
}
