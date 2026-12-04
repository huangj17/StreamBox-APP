/// 首页滚轮翻排（对应原型 `wheelStep`）。
///
/// 首页的内容行始终对齐在同一个位置，所以滚轮不做连续滚动，而是「滚一下
/// 翻一排」：
/// - 先攒够一点距离再翻，碰一下触控板不会误翻；
/// - 翻完锁 0.3 秒，这一排的动画大半已经走完；
/// - 触控板松手后的惯性会连着发很多次越来越小的事件，同一次滑动里只有手指
///   又加了力（数值变大），或是一格一格的鼠标滚轮（每次数值都不小），才继续
///   翻下一排；停顿 0.16 秒以上算新的一次。
class HomeWheelStepper {
  static const _gap = Duration(milliseconds: 160);
  static const _lockFor = Duration(milliseconds: 300);

  double _acc = 0;
  double _prev = 0;
  Duration? _last;
  Duration _lock = Duration.zero;
  bool _went = false;

  /// 喂一次竖向滚动量 [dy]（向下为正）。返回 1 = 下一排，-1 = 上一排，0 = 不翻。
  int feed(double dy, Duration now) {
    final a = dy.abs();
    if (_last == null || now - _last! > _gap) {
      _acc = 0;
      _went = false;
      _prev = 0;
    }
    final push = (a > _prev * 1.3 && a > 12) || (a >= 40 && a >= _prev);
    _last = now;
    _prev = a;
    if (a == 0 || now < _lock || (_went && !push)) return 0;
    if (dy.sign != _acc.sign) _acc = 0;
    _acc += dy;
    if (_acc.abs() < (_went ? 30 : 8)) return 0;
    _acc = 0;
    _went = true;
    _lock = now + _lockFor;
    return dy > 0 ? 1 : -1;
  }
}
