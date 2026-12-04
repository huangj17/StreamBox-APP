import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:xml/xml.dart' show XmlException;
import 'package:xml/xml_events.dart';

import '../models/live_channel.dart';

/// 节目单（XMLTV）里的一档节目。时间都是 UTC，显示时转本地时间。
class EpgProgramme {
  const EpgProgramme({
    required this.title,
    required this.start,
    required this.stop,
  });

  final String title;
  final DateTime start;
  final DateTime stop;

  /// [time] 时是否正在播出
  bool airingAt(DateTime time) => !time.isBefore(start) && time.isBefore(stop);

  /// 已播出的比例（0–1）
  double progressAt(DateTime time) {
    final total = stop.difference(start).inSeconds;
    if (total <= 0) return 0;
    return (time.difference(start).inSeconds / total).clamp(0.0, 1.0);
  }

  @override
  String toString() => 'EpgProgramme($title, $start–$stop)';
}

/// 正在播出的节目和后面几档
class EpgNowNext {
  const EpgNowNext(this.now, this.next);
  final EpgProgramme now;
  final List<EpgProgramme> next;

  /// 正在播出 + 后面几档，按时间顺序
  List<EpgProgramme> get slots => [now, ...next];
}

/// 一个订阅的节目单：只包含播放列表里出现的频道、时间窗口内的节目。
class LiveEpg {
  const LiveEpg(this.programmes);

  /// 按 [liveEpgKey] 分组，每组按开始时间排序
  final Map<String, List<EpgProgramme>> programmes;

  bool get isEmpty => programmes.isEmpty;

  /// 这个频道的全部节目
  List<EpgProgramme> of(LiveChannel channel) =>
      programmes[liveEpgKey(channel)] ?? const [];

  /// [time] 时正在播出的节目和后面 [next] 档。没有正在播出的节目（节目单
  /// 过期、中间有空档）时返回 null。
  EpgNowNext? nowNext(LiveChannel channel, DateTime time, {int next = 2}) {
    final list = of(channel);
    for (var i = 0; i < list.length; i++) {
      final p = list[i];
      if (!p.stop.isAfter(time)) continue;
      if (p.start.isAfter(time)) return null;
      return EpgNowNext(
        p,
        list.sublist(i + 1, math.min(list.length, i + 1 + next)),
      );
    }
    return null;
  }
}

/// 频道在节目单里的查找键：同样的 tvg-id、tvg-name、台名共用一份节目
String liveEpgKey(LiveChannel channel) =>
    '${channel.tvgId ?? ''}\u0000${channel.tvgName ?? ''}\u0000${channel.name}';

/// 要找节目的频道（传给后台 isolate，只含字符串）
class EpgLookup {
  const EpgLookup({
    required this.key,
    required this.name,
    this.tvgId,
    this.tvgName,
  });

  final String key;
  final String name;
  final String? tvgId;
  final String? tvgName;
}

/// 播放列表里的频道去重后的查找请求
List<EpgLookup> epgLookupsFor(Iterable<LiveChannel> channels) {
  final seen = <String>{};
  return [
    for (final c in channels)
      if (seen.add(liveEpgKey(c)))
        EpgLookup(
          key: liveEpgKey(c),
          name: c.name,
          tvgId: c.tvgId,
          tvgName: c.tvgName,
        ),
  ];
}

/// 台名归一化：忽略大小写、空格、`-` `_` `·` 和结尾的“高清 / HD”，
/// 所以 CCTV-1 = CCTV1 = cctv 1 = CCTV1 HD。
String epgNormalize(String value) {
  var s = value.trim().toLowerCase().replaceAll('＋', '+');
  s = s.replaceAll(RegExp(r'[\s\-_·•]+'), '');
  for (final suffix in const ['高清', '超清', '标清', 'fhd', 'uhd', 'hd']) {
    if (s.length > suffix.length && s.endsWith(suffix)) {
      s = s.substring(0, s.length - suffix.length);
      break;
    }
  }
  return s;
}

/// XMLTV 时间：`20261204190000 +0800`（秒和时区都可以省略；省略时区时按本机
/// 时区——国内节目单省略时区时基本都是北京时间，和设备时区一致）。
DateTime? parseXmltvTime(String raw) {
  final m = RegExp(
    r'^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})?\s*(Z|UTC|GMT|[+-]\d{2}:?\d{2})?',
  ).firstMatch(raw.trim());
  if (m == null) return null;
  final parts = [for (var i = 1; i <= 6; i++) int.parse(m[i] ?? '0')];
  final [year, month, day, hour, minute, second] = parts;
  if (month < 1 || month > 12 || day < 1 || day > 31) return null;
  if (hour > 23 || minute > 59 || second > 59) return null;
  final zone = m[7];
  if (zone == null) {
    return DateTime(year, month, day, hour, minute, second).toUtc();
  }
  final utc = DateTime.utc(year, month, day, hour, minute, second);
  if (zone == 'Z' || zone == 'UTC' || zone == 'GMT') return utc;
  final digits = zone.replaceAll(':', '');
  final offset = Duration(
    hours: int.parse(digits.substring(1, 3)),
    minutes: int.parse(digits.substring(3, 5)),
  );
  return digits.startsWith('-') ? utc.add(offset) : utc.subtract(offset);
}

/// 节目单解压后的上限：全国几千个台、几天的 XMLTV 也在这以内；再大的在
/// 低内存电视上解析会有风险，直接放弃（节目单是可选的）
const epgMaxXmlBytes = 64 * 1024 * 1024;

/// gzip 压缩的节目单（`.gz`，或服务器没有自动解压）先解压，再按 UTF-8 解码。
String decodeEpgBytes(Uint8List bytes, {int maxBytes = epgMaxXmlBytes}) {
  var data = bytes;
  if (data.length >= 2 && data[0] == 0x1f && data[1] == 0x8b) {
    final out = _BoundedSink(maxBytes);
    final input = gzip.decoder.startChunkedConversion(out);
    const chunk = 64 * 1024;
    for (var i = 0; i < data.length; i += chunk) {
      input.add(
        Uint8List.sublistView(data, i, math.min(data.length, i + chunk)),
      );
    }
    input.close();
    data = out.takeBytes();
  } else if (data.length > maxBytes) {
    throw const FormatException('节目单过大');
  }
  return utf8.decode(data, allowMalformed: true).replaceFirst('﻿', '');
}

class _BoundedSink implements Sink<List<int>> {
  _BoundedSink(this.max);
  final int max;
  final _builder = BytesBuilder(copy: false);

  @override
  void add(List<int> data) {
    if (_builder.length + data.length > max) {
      throw const FormatException('节目单解压后过大');
    }
    _builder.add(data);
  }

  @override
  void close() {}

  Uint8List takeBytes() => _builder.takeBytes();
}

/// 解析 XMLTV，只留下 [lookups] 里能匹配上的频道、[now] 前 [before] 到后
/// [after] 之间的节目。
///
/// 频道匹配：先用 tvg-id 对 `<channel id>`，再把 tvg-id / tvg-name / 台名
/// 归一化（[epgNormalize]）后对 `<display-name>` 和 id，最后用台名第一段
/// （“CCTV-1 综合”里的 CCTV-1）再找一次。没有节目的频道不算匹配上。
LiveEpg parseXmltv(
  String xml,
  List<EpgLookup> lookups, {
  required DateTime now,
  Duration before = const Duration(hours: 3),
  Duration after = const Duration(hours: 24),
}) {
  final from = now.toUtc().subtract(before);
  final until = now.toUtc().add(after);
  // id → 显示名
  final names = <String, List<String>>{};
  // id → 时间窗口内的节目
  final byChannel = <String, List<EpgProgramme>>{};

  String? channelId; // 正在读的 <channel>
  var inDisplayName = false;
  final displayName = StringBuffer();
  String? progChannel; // 正在读的 <programme>
  DateTime? progStart;
  DateTime? progStop;
  var inTitle = false;
  var titleDone = false;
  final title = StringBuffer();

  void text(String value) {
    if (inDisplayName) displayName.write(value);
    if (inTitle) title.write(value);
  }

  final events = parseEvents(xml).iterator;
  var errors = 0;
  while (true) {
    final XmlEvent event;
    try {
      if (!events.moveNext()) break;
      event = events.current;
    } on XmlException {
      // 个别格式错误跳过，太多时放弃剩下的部分
      if (++errors > 200) break;
      continue;
    }
    if (event is XmlStartElementEvent) {
      final attributes = event.attributes;
      String? attr(String name) {
        for (final a in attributes) {
          if (a.name == name) return a.value;
        }
        return null;
      }

      switch (event.name) {
        case 'channel':
          channelId = event.isSelfClosing ? null : attr('id')?.trim();
        case 'display-name' when channelId != null && !event.isSelfClosing:
          inDisplayName = true;
          displayName.clear();
        case 'programme':
          if (event.isSelfClosing) break;
          progChannel = attr('channel')?.trim();
          progStart = parseXmltvTime(attr('start') ?? '');
          progStop = parseXmltvTime(attr('stop') ?? '');
          titleDone = false;
          title.clear();
        case 'title'
            when progChannel != null && !titleDone && !event.isSelfClosing:
          inTitle = true;
      }
    } else if (event is XmlTextEvent) {
      text(event.value);
    } else if (event is XmlCDATAEvent) {
      text(event.value);
    } else if (event is XmlEndElementEvent) {
      switch (event.name) {
        case 'display-name' when inDisplayName:
          inDisplayName = false;
          final name = displayName.toString().trim();
          if (name.isNotEmpty) {
            (names[channelId!] ??= []).add(name);
          }
        case 'channel':
          channelId = null;
        case 'title' when inTitle:
          inTitle = false;
          titleDone = true;
        case 'programme':
          final id = progChannel;
          final start = progStart;
          final stop = progStop;
          final name = title.toString().trim();
          progChannel = null;
          if (id == null || id.isEmpty || start == null || name.isEmpty) {
            break;
          }
          if (stop != null && !stop.isAfter(start)) break;
          if (stop != null && !stop.isAfter(from)) break;
          if (start.isAfter(until)) break;
          (byChannel[id] ??= []).add(
            EpgProgramme(
              title: name,
              start: start,
              // 没写结束时间的按下一档开始算（排序后补）
              stop: stop ?? start,
            ),
          );
      }
    }
  }

  // 排序，补上缺的结束时间，去掉重叠的重复节目
  for (final entry in byChannel.entries) {
    final list = entry.value..sort((a, b) => a.start.compareTo(b.start));
    final fixed = <EpgProgramme>[];
    for (var i = 0; i < list.length; i++) {
      var p = list[i];
      if (!p.stop.isAfter(p.start)) {
        if (i + 1 >= list.length) continue;
        p = EpgProgramme(
          title: p.title,
          start: p.start,
          stop: list[i + 1].start,
        );
        if (!p.stop.isAfter(p.start) || !p.stop.isAfter(from)) continue;
      }
      if (fixed.isNotEmpty && p.start.isBefore(fixed.last.stop)) {
        if (fixed.last.start == p.start) continue;
        final last = fixed.removeLast();
        fixed.add(
          EpgProgramme(title: last.title, start: last.start, stop: p.start),
        );
      }
      fixed.add(p);
    }
    entry.value
      ..clear()
      ..addAll(fixed);
  }
  byChannel.removeWhere((_, list) => list.isEmpty);

  // 匹配索引：只认有节目的频道
  final exact = <String, String>{};
  final normal = <String, String>{};
  for (final id in byChannel.keys) {
    exact.putIfAbsent(id.toLowerCase(), () => id);
  }
  // 先放显示名，再放 id：同名时 display-name 优先
  for (final id in byChannel.keys) {
    for (final name in names[id] ?? const <String>[]) {
      final n = epgNormalize(name);
      if (n.isNotEmpty) normal.putIfAbsent(n, () => id);
    }
  }
  for (final id in byChannel.keys) {
    final n = epgNormalize(id);
    if (n.isNotEmpty) normal.putIfAbsent(n, () => id);
  }

  String? match(EpgLookup l) {
    final tvgId = l.tvgId?.trim() ?? '';
    if (tvgId.isNotEmpty) {
      final hit = exact[tvgId.toLowerCase()];
      if (hit != null) return hit;
    }
    for (final candidate in [l.tvgId, l.tvgName, l.name]) {
      if (candidate == null) continue;
      final n = epgNormalize(candidate);
      if (n.isEmpty) continue;
      final hit = normal[n];
      if (hit != null) return hit;
    }
    // “CCTV-1 综合”“CCTV-5+ 体育赛事”：取第一段（要带数字，避免“湖南 卫视”
    // 这种被截成“湖南”误配）
    final first = l.name.trim().split(RegExp(r'\s+')).first;
    if (first.length < l.name.trim().length && RegExp(r'\d').hasMatch(first)) {
      final hit = normal[epgNormalize(first)];
      if (hit != null) return hit;
    }
    return null;
  }

  final result = <String, List<EpgProgramme>>{};
  for (final l in lookups) {
    final id = match(l);
    if (id != null) result[l.key] = List.unmodifiable(byChannel[id]!);
  }
  return LiveEpg(result);
}

/// 解压 + 解码 + 解析（在后台 isolate 里调用）
LiveEpg parseEpgBytes(Uint8List bytes, List<EpgLookup> lookups, DateTime now) =>
    parseXmltv(decodeEpgBytes(bytes), lookups, now: now);

/// 小文件直接解析，大文件（或压缩过的）放到后台 isolate，不卡界面
Future<LiveEpg> parseEpgInBackground(
  Uint8List bytes,
  List<EpgLookup> lookups,
  DateTime now,
) {
  final gzipped = bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;
  if (!gzipped && bytes.length < 128 * 1024) {
    return Future.sync(() => parseEpgBytes(bytes, lookups, now));
  }
  return Isolate.run(() => parseEpgBytes(bytes, lookups, now));
}
