import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/hot/hot_search_repository.dart';

void main() {
  test('解析豆瓣热门：去掉空片名，空评分为 null，格式不对返回空列表', () {
    const raw =
        '{"subjects":[{"title":" 两京十五日 ","rate":"6.6"},'
        '{"title":"","rate":"7"},{"title":"峡湾","rate":""},{"rate":"1"}]}';
    final list = parseHotTitles(raw, '剧集');
    expect(list.map((h) => h.title), ['两京十五日', '峡湾']);
    expect(list.first.rate, '6.6');
    expect(list.last.rate, isNull);
    expect(list.first.kind, '剧集');
    expect(parseHotTitles('<html>', '电影'), isEmpty);
    expect(parseHotTitles('{"subjects":1}', '电影'), isEmpty);
  });

  test('剧集和电影交替排列、按片名去重、限制条数', () {
    HotTitle h(String t, String k) => HotTitle(title: t, kind: k);
    final merged = mergeHotTitles(
      [h('甲', '剧集'), h('乙', '剧集'), h('丙', '剧集')],
      [h('子', '电影'), h('乙', '电影')],
      limit: 4,
    );
    expect(merged.map((m) => '${m.title}${m.kind}'), [
      '甲剧集',
      '子电影',
      '乙剧集',
      '丙剧集',
    ]);
  });
}
