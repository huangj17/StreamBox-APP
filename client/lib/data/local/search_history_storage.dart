import 'package:hive/hive.dart';

/// 搜索历史本地存储（Hive）
/// 最多保存 20 条关键词，最近搜索的排在前面。公共片源一份；每个私人服务器
/// 连接单独一份（`account` 系列方法），私人片名不会进公共的搜索记录。
class SearchHistoryStorage {
  static const _boxName = 'search_history';
  static const _key = 'keywords';
  static const _maxCount = 20;

  late Box<List> _box;

  Future<void> init() async {
    _box = await Hive.openBox<List>(_boxName);
  }

  /// 连接编号不会复用（换账号就是新编号），删掉连接时一起删掉它的记录
  static String _accountKey(String account) => 'private:$account';

  List<String> _read(String key) {
    final list = _box.get(key);
    if (list == null) return [];
    return list.cast<String>();
  }

  Future<void> _add(String key, String keyword) async {
    final list = _read(key);
    list.remove(keyword);
    list.insert(0, keyword);
    if (list.length > _maxCount) list.removeLast();
    await _box.put(key, list);
  }

  Future<void> _remove(String key, String keyword) async {
    final list = _read(key);
    list.remove(keyword);
    await _box.put(key, list);
  }

  /// 获取搜索历史（最新在前）
  List<String> getAll() => _read(_key);

  /// 添加关键词（已存在则提到最前）
  Future<void> add(String keyword) => _add(_key, keyword);

  /// 删除单条
  Future<void> remove(String keyword) => _remove(_key, keyword);

  /// 清空全部
  Future<void> clearAll() async {
    await _box.put(_key, <String>[]);
  }

  /// 这个私人服务器连接的搜索历史（最新在前）
  List<String> getAccount(String account) => _read(_accountKey(account));

  Future<void> addAccount(String account, String keyword) =>
      _add(_accountKey(account), keyword);

  Future<void> removeAccount(String account, String keyword) =>
      _remove(_accountKey(account), keyword);

  /// 清空这个连接的记录（删除连接时也调用）
  Future<void> clearAccount(String account) =>
      _box.delete(_accountKey(account));
}
