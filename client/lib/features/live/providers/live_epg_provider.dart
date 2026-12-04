import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../data/live/live_repository.dart';
import '../../../data/live/xmltv.dart';
import '../../../data/local/live_storage.dart';
import '../../../data/models/live_channel.dart';
import '../../../ui/overlays.dart';
import 'live_provider.dart';

/// 当前时间（测试里换成可控的时钟）
final liveClockProvider = Provider<DateTime Function()>((_) => DateTime.now);

/// 节目单在内存里保留多久后重新下载
const liveEpgRefresh = Duration(hours: 4);

/// 节目单下载失败后多久再试
const liveEpgRetry = Duration(minutes: 30);

/// 正在看的订阅的节目单。订阅头里没有节目单地址、或者还没下载完时为 null，
/// 界面保持没有节目单的样子；下载失败不提示（节目单是可选的）。
final liveEpgProvider = StateNotifierProvider<LiveEpgNotifier, LiveEpg?>((ref) {
  final notifier = LiveEpgNotifier(
    ref.watch(liveRepositoryProvider),
    ref.watch(liveClockProvider),
  );
  // 直播配置里给订阅指定的节目单地址优先，M3U 头里的地址作后备
  ref.listen<(LivePlaylist?, List<String>)>(
    liveProvider.select((s) => (s.playlist, s.selected?.epgUrls ?? const [])),
    (_, v) => notifier.load(v.$1?.withPreferredEpg(v.$2)),
    fireImmediately: true,
  );
  return notifier;
});

class LiveEpgNotifier extends StateNotifier<LiveEpg?> {
  LiveEpgNotifier(this.repository, this.now) : super(null);

  final LiveRepository repository;
  final DateTime Function() now;

  /// 按节目单地址 + 频道列表缓存（内存），最多留 3 份
  final _cache = <String, (LiveEpg, DateTime)>{};
  final _failedAt = <String, DateTime>{};
  LivePlaylist? _playlist;
  String? _key;
  CancelToken? _token;

  static String _keyOf(LivePlaylist playlist) =>
      '${playlist.epgUrls.join('\n')}\u0000'
      '${Object.hashAll(playlist.channels.map(liveEpgKey))}';

  /// 换了订阅或频道列表刷新了
  void load(LivePlaylist? playlist) {
    if (!mounted) return;
    final key = playlist == null || playlist.epgUrls.isEmpty
        ? null
        : _keyOf(playlist);
    _playlist = playlist;
    if (key != _key) {
      _token?.cancel('订阅已切换');
      _token = null;
      _key = key;
      state = key == null ? null : _cache[key]?.$1;
    }
    refreshIfStale();
  }

  /// 没下载过或已经过了几个小时：后台重新下载（直播页、播放器定时调用）
  void refreshIfStale() {
    final key = _key;
    final playlist = _playlist;
    if (!mounted || key == null || playlist == null || _token != null) return;
    final time = now();
    final cached = _cache[key];
    if (cached != null && time.difference(cached.$2) < liveEpgRefresh) return;
    final failed = _failedAt[key];
    if (failed != null && time.difference(failed) < liveEpgRetry) return;
    final token = CancelToken();
    _token = token;
    repository
        .fetchEpg(
          playlist.epgUrls,
          playlist.channels,
          cancelToken: token,
          now: time,
        )
        .then(
          (epg) {
            if (!mounted || token.isCancelled) return;
            _failedAt.remove(key);
            _cache.remove(key);
            _cache[key] = (epg, time);
            while (_cache.length > 3) {
              _cache.remove(_cache.keys.first);
            }
            if (_key == key) state = epg;
          },
          onError: (Object error, StackTrace _) {
            if (!mounted || token.isCancelled) return;
            _failedAt[key] = time;
            debugPrint('节目单加载失败（不影响看直播）: $error');
          },
        )
        .whenComplete(() {
          if (identical(_token, token)) _token = null;
        });
  }

  @override
  void dispose() {
    _token?.cancel('直播已关闭');
    super.dispose();
  }
}

/// 预约的节目提前多久提醒
const liveReminderLead = Duration(minutes: 1);

/// 预约的节目：持久化在直播存储里。App 在运行时开播前 1 分钟用 Toast 提醒
/// （设备睡眠错过了、节目还在播时提醒“开始了”），过期的预约启动时清掉。
///
/// 直播的 Provider（App 启动时就会创建）一起监听它，所以不用先进直播页，
/// 到点也会提醒。
final liveReservationsProvider =
    StateNotifierProvider<LiveReservationsNotifier, List<LiveReservation>>(
      (ref) => LiveReservationsNotifier(
        ref.watch(liveStorageProvider),
        ref.watch(liveClockProvider),
      ),
    );

class LiveReservationsNotifier extends StateNotifier<List<LiveReservation>> {
  LiveReservationsNotifier(this.storage, this.now) : super(const []) {
    final time = now();
    final all = storage.reservations;
    final kept = [
      for (final r in all)
        if (r.start.isAfter(time)) r,
    ];
    state = List.unmodifiable(kept);
    if (kept.length != all.length) unawaited(storage.saveReservations(kept));
    _schedule();
  }

  final LiveStorage storage;
  final DateTime Function() now;
  Timer? _timer;

  bool has(String channel, DateTime start) {
    final id = liveReservationId(channel, start);
    return state.any((r) => r.id == id);
  }

  /// 预约或取消预约 [channel] 台的 [programme]，返回之后是否已预约
  bool toggle(String channel, EpgProgramme programme) {
    final id = liveReservationId(channel, programme.start);
    final exists = state.any((r) => r.id == id);
    final next = exists
        ? [
            for (final r in state)
              if (r.id != id) r,
          ]
        : ([
            ...state,
            LiveReservation(
              channel: channel,
              title: programme.title,
              start: programme.start,
              stop: programme.stop,
            ),
          ]..sort((a, b) => a.start.compareTo(b.start)));
    state = List.unmodifiable(next);
    unawaited(storage.saveReservations(next));
    // 一分钟内就开播的节目：先让「已预约」的提示显示完再提醒
    _schedule(min: exists ? Duration.zero : const Duration(seconds: 3));
    return !exists;
  }

  /// 到提醒时间了（开播前 [liveReminderLead]）
  bool _due(LiveReservation r, DateTime time) =>
      !r.start.subtract(liveReminderLead).isAfter(time);

  void _schedule({Duration min = Duration.zero}) {
    _timer?.cancel();
    _timer = null;
    if (!mounted || state.isEmpty) return;
    var wait = state.first.start.subtract(liveReminderLead).difference(now());
    if (wait < min) wait = min;
    // 最多等 5 分钟再看一次：电脑睡眠、改了系统时间也不会错过太久
    if (wait > const Duration(minutes: 5)) wait = const Duration(minutes: 5);
    _timer = Timer(wait, _fire);
  }

  void _fire() {
    if (!mounted) return;
    final time = now();
    final due = [
      for (final r in state)
        if (_due(r, time)) r,
    ];
    if (due.isNotEmpty) {
      final rest = [
        for (final r in state)
          if (!_due(r, time)) r,
      ];
      state = List.unmodifiable(rest);
      unawaited(storage.saveReservations(rest));
      // 已经播完的（设备睡眠错过了）不再提醒；同时开始的几个合并成一条
      final airing = [
        for (final r in due)
          if (r.stop.isAfter(time)) r,
      ];
      if (airing.isNotEmpty) {
        final first = airing.first;
        final started = !first.start.isAfter(time);
        SbToast.show(
          '${started ? '预约的节目开始了' : '预约的节目马上开始'}：'
          '${first.channel} · ${first.title}'
          '${airing.length > 1 ? ' 等 ${airing.length} 个' : ''}',
          icon: Icons.notifications_active_rounded,
          tone: SbTone.ok,
        );
      }
    }
    _schedule();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}
