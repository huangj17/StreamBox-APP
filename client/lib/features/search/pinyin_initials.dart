import 'pinyin_table.dart';

/// 片名的拼音首字母（本机计算，用来在遥控器键盘上按首字母联想片名）。
///
/// 片源（CMS）只认中文片名，所以首字母只在本地联想：汉字取拼音首字母，
/// 英文字母和数字原样保留（输入 AVATAR 也能联想到「Avatar」），标点和空格跳过。
/// 常见多音字（长、重、行、乐……）的每个读音都能命中。

/// 常见多音字的其他读音首字母（片名里常见的那些）
const _polyphones = <String, String>{
  '长': 'CZ',
  '重': 'ZC',
  '行': 'XH',
  '乐': 'LY',
  '传': 'CZ',
  '曾': 'ZC',
  '朝': 'CZ',
  '降': 'JX',
  '藏': 'CZ',
  '调': 'DT',
  '单': 'DS',
  '解': 'JX',
  '会': 'HK',
  '校': 'XJ',
  '弹': 'DT',
  '省': 'SX',
  '系': 'XJ',
  '参': 'CS',
  '便': 'BP',
  '奇': 'QJ',
  '盛': 'SC',
  '石': 'SD',
  '尾': 'WY',
  '区': 'QO',
  '仇': 'CQ',
  '查': 'CZ',
  '翟': 'ZD',
  '秘': 'MB',
  '给': 'GJ',
  '识': 'SZ',
  '属': 'SZ',
  '叶': 'YX',
  '宿': 'SX',
  '卡': 'KQ',
  '恶': 'EW',
  '夹': 'JG',
  '贾': 'JG',
  '圈': 'QJ',
  '率': 'LS',
  '期': 'QJ',
  '祭': 'JZ',
  '差': 'CS',
  '都': 'D',
  '还': 'H',
  '着': 'Z',
  '大': 'D',
  '了': 'L',
  '露': 'L',
};

/// 一个字的可能首字母（大写）；不参与联想的字符返回 null
String? initialsOf(int rune) {
  // 全角字母、数字转半角
  if (rune >= 0xFF10 && rune <= 0xFF19) rune -= 0xFEE0;
  if (rune >= 0xFF21 && rune <= 0xFF3A) rune -= 0xFEE0;
  if (rune >= 0xFF41 && rune <= 0xFF5A) rune -= 0xFEE0;
  if ((rune >= 0x30 && rune <= 0x39) || (rune >= 0x41 && rune <= 0x5A)) {
    return String.fromCharCode(rune);
  }
  if (rune >= 0x61 && rune <= 0x7A) return String.fromCharCode(rune - 32);
  if (rune < 0x4E00 || rune > 0x9FA5) return null;
  final extra = _polyphones[String.fromCharCode(rune)];
  if (extra != null) return extra;
  final c = pinyinInitialTable.codeUnitAt(rune - 0x4E00);
  if (c == 0x5F) return null; // `_`：没有读音
  return String.fromCharCode(c - 32);
}

/// 片名的首字母序列：每个元素是这个字可能的首字母（多音字有多个）
class TitleInitials {
  TitleInitials._(this.tokens);

  final List<String> tokens;

  static final _cache = <String, TitleInitials>{};

  factory TitleInitials.of(String title) {
    final hit = _cache[title];
    if (hit != null) return hit;
    final tokens = <String>[for (final r in title.runes) ?initialsOf(r)];
    if (_cache.length > 2000) _cache.clear();
    return _cache[title] = TitleInitials._(tokens);
  }

  /// 默认读音拼成的首字母（「星海来信」→ XHLX）
  String get primary => tokens.map((t) => t[0]).join();

  /// 在首字母里找 [query]（大写字母 / 数字）。找不到返回 null。
  ///
  /// 优先从开头命中；多音字按命中的那个读音显示。
  InitialsMatch? match(String query) {
    final q = query.toUpperCase();
    if (q.isEmpty || q.length > tokens.length) return null;
    for (var start = 0; start + q.length <= tokens.length; start++) {
      var ok = true;
      for (var j = 0; j < q.length; j++) {
        if (!tokens[start + j].contains(q[j])) {
          ok = false;
          break;
        }
      }
      if (!ok) continue;
      final letters = [
        for (var i = 0; i < tokens.length; i++)
          i >= start && i < start + q.length ? q[i - start] : tokens[i][0],
      ];
      return InitialsMatch(letters.join(), start, q.length);
    }
    return null;
  }
}

/// 一次命中：[letters] 是显示用的首字母串，命中部分从 [start] 起 [length] 个
class InitialsMatch {
  const InitialsMatch(this.letters, this.start, this.length);

  final String letters;
  final int start;
  final int length;

  bool get atStart => start == 0;

  /// 显示窗口：首字母太长时只显示命中部分附近的 [max] 个，前后用省略号
  ({String before, String hit, String after}) window({int max = 10}) {
    var from = 0;
    var to = letters.length;
    if (to > max) {
      from = (start + length - max).clamp(0, start);
      to = from + max;
    }
    final lead = from > 0 ? '…' : '';
    final tail = to < letters.length ? '…' : '';
    return (
      before: lead + letters.substring(from, start),
      hit: letters.substring(start, start + length),
      after: letters.substring(start + length, to) + tail,
    );
  }
}
