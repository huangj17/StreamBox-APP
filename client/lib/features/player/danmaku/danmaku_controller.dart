import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../data/danmaku/danmaku_api.dart';
import '../../../data/local/danmaku_settings.dart';

enum DanmakuStatus { off, idle, loading, ready, empty, failed }

/// 片源服务器自己的弹幕（私人服务器的弹幕插件、WebDAV 上的同名 .xml）。
/// 没有时返回 null；出错也当没有，不影响再去问弹幕服务器。
typedef DanmakuLocal = Future<DanmakuResult?> Function();

/// 一个播放器的弹幕：换集时 [load] 新的一集，找到的弹幕交给 `DanmakuLayer`。
///
/// 先看片源服务器自己有没有（[DanmakuLocal]），没有再问设置里填的弹幕服务器。
/// 关着弹幕时不去问弹幕服务器（打开后再问）；片源服务器是自己的，照样看一眼，
/// 这样它有弹幕时播放器里会出现弹幕入口，可以在那里打开。
class DanmakuController extends ChangeNotifier {
  DanmakuController({required this.settings, required DanmakuApi? api})
    : _api = api,
      _wasEnabled = settings.enabled {
    settings.addListener(_onSettings);
  }

  final DanmakuSettings settings;
  DanmakuApi? _api;

  DanmakuStatus _status = DanmakuStatus.idle;
  List<DanmakuComment> _comments = const [];
  DanmakuMatch? _match;
  String? _error;
  DanmakuQuery? _query;
  DanmakuLocal? _local;
  int _generation = 0;
  bool _disposed = false;
  bool _wasEnabled;

  /// 这个播放器里片源服务器给过弹幕（之后换集也一直显示入口）
  bool _serverHas = false;

  /// 关着弹幕，这一集还没问过弹幕服务器
  bool _apiSkipped = false;

  /// 有弹幕入口：设置里填了弹幕服务器，或者片源服务器自己有弹幕
  bool get available => _api != null || _serverHas;
  DanmakuStatus get status => available ? _status : DanmakuStatus.off;
  List<DanmakuComment> get comments => _comments;
  DanmakuMatch? get match => _match;
  String? get error => _error;

  /// 现在要画弹幕
  bool get showing =>
      status == DanmakuStatus.ready && settings.enabled && _comments.isNotEmpty;

  /// 播放器上的简短状态：「1234 条」「加载中」「没有弹幕」
  String get label {
    if (!settings.enabled) return '已关闭';
    return switch (status) {
      DanmakuStatus.off => '未设置',
      DanmakuStatus.idle || DanmakuStatus.loading => '加载中',
      DanmakuStatus.ready => '${_comments.length} 条',
      DanmakuStatus.empty => '没有弹幕',
      DanmakuStatus.failed => '获取失败',
    };
  }

  /// 弹幕抽屉里的说明：匹配到哪一集，或者为什么没有
  String get detail => switch (status) {
    DanmakuStatus.off => '在 设置 › 播放 › 弹幕 里填写弹幕服务器',
    DanmakuStatus.idle => settings.enabled ? '等片子开始播放后查找' : '打开弹幕后查找这一集',
    DanmakuStatus.loading => '正在查找「${_query?.label ?? ''}」的弹幕',
    DanmakuStatus.ready => '${_match?.label ?? ''} · ${_comments.length} 条',
    DanmakuStatus.empty =>
      _match == null
          ? '没有找到「${_query?.label ?? ''}」的弹幕'
          : '${_match!.label} 暂时没有弹幕',
    DanmakuStatus.failed => _error ?? '获取弹幕失败',
  };

  /// 换了弹幕服务器（设置里改的）
  set api(DanmakuApi? api) {
    if (identical(api, _api)) return;
    _api = api;
    _reset();
    unawaited(_run());
  }

  void _onSettings() {
    final enabled = settings.enabled;
    // 关着时没问弹幕服务器、片源服务器也没有：打开后去问
    if (enabled &&
        !_wasEnabled &&
        _apiSkipped &&
        _status != DanmakuStatus.ready &&
        _status != DanmakuStatus.loading) {
      _reset();
      unawaited(_run());
    }
    _wasEnabled = enabled;
    _notify();
  }

  void _reset() {
    _generation++;
    _status = DanmakuStatus.idle;
    _comments = const [];
    _match = null;
    _error = null;
    _apiSkipped = false;
    _notify();
  }

  /// 换了一集：清掉上一集的弹幕，找这一集的。[local] 是片源服务器自己的弹幕。
  Future<void> load(
    DanmakuQuery? query, {
    DanmakuLocal? local,
    bool refresh = false,
  }) async {
    // 换线路、重试播放还是这一集：已经有（或正在找）就不再找
    final same = query != null && query.key == _query?.key;
    if (same &&
        !refresh &&
        (_status == DanmakuStatus.loading ||
            _status == DanmakuStatus.ready ||
            _status == DanmakuStatus.empty)) {
      return;
    }
    _query = query;
    _local = local;
    _reset();
    await _run(refresh: refresh);
  }

  Future<void> _run({bool refresh = false}) async {
    final query = _query;
    if (query == null) return;
    final local = _local;
    final api = settings.enabled ? _api : null;
    _apiSkipped = _api != null && !settings.enabled;
    if (api == null && local == null) return;
    final generation = _generation;
    bool stale() => _disposed || generation != _generation;
    _status = DanmakuStatus.loading;
    _notify();
    try {
      DanmakuResult? result;
      if (local != null) {
        try {
          result = await local();
        } catch (e) {
          debugPrint('片源服务器的弹幕取不到: $e');
        }
        if (stale()) return;
        if (result != null && result.comments.isNotEmpty) _serverHas = true;
      }
      if ((result == null || result.comments.isEmpty) && api != null) {
        result = await api.find(query, refresh: refresh);
        if (stale()) return;
      }
      _match = result?.match;
      _comments = result?.comments ?? const [];
      _status = _comments.isEmpty ? DanmakuStatus.empty : DanmakuStatus.ready;
    } catch (e) {
      if (stale()) return;
      _error = e is DanmakuException ? e.message : '获取弹幕失败';
      _status = DanmakuStatus.failed;
    }
    _notify();
  }

  /// 抽屉里的「重新查找」
  Future<void> retry() => load(_query, local: _local, refresh: true);

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    settings.removeListener(_onSettings);
    super.dispose();
  }
}

/// 播放位置时钟：播放器每 0.25–0.3 秒报一次位置，弹幕每帧都要动，这里按
/// 倍速补出中间的时间。暂停、缓冲时停住。
class DanmakuClock extends ChangeNotifier {
  final _watch = Stopwatch();
  double _base = 0;
  bool _playing = false;
  double _rate = 1;
  double _last = 0;

  bool get playing => _playing;

  void update({Duration? position, bool? playing, double? rate}) {
    final now = seconds;
    if (position != null) _base = position.inMicroseconds / 1e6;
    if (position == null) _base = now;
    if (rate != null) _rate = rate;
    final changedPlaying = playing != null && playing != _playing;
    if (playing != null) _playing = playing;
    _watch
      ..reset()
      ..start();
    if (changedPlaying || position != null) notifyListeners();
  }

  /// 现在的片子时间（秒）。小的回退（报上来的位置比补出来的略早）不往回走，
  /// 免得弹幕抖；大的回退是拖动进度条，照实返回。
  double get seconds {
    var t = _base;
    if (_playing) {
      // 位置太久没更新（卡住缓冲）时最多往前补 1 秒
      final elapsed = _watch.elapsedMicroseconds / 1e6;
      t += (elapsed > 1 ? 1 : elapsed) * _rate;
    }
    if (t < _last && _last - t < 0.5) return _last;
    _last = t;
    return t;
  }
}
