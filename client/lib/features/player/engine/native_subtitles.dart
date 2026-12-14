import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'video_engine.dart';

/// 锚点：起点 / 中间 / 终点（取值和 Media3 `Cue.ANCHOR_TYPE_*` 一致）。
enum CueAnchor { start, middle, end }

/// 字幕行位置的单位（Media3 `Cue.LINE_TYPE_*`）：画面高度的比例，或第几行（负数从底下数）。
enum CueLineType { fraction, number }

/// 字幕文字里的一段样式，[start, end) 是文字下标。
@immutable
class SubtitleSpanStyle {
  const SubtitleSpanStyle({
    required this.start,
    required this.end,
    this.bold = false,
    this.italic = false,
    this.underline = false,
    this.strike = false,
    this.color,
  });

  factory SubtitleSpanStyle.fromMap(Map<Object?, Object?> m) =>
      SubtitleSpanStyle(
        start: _int(m['start']) ?? 0,
        end: _int(m['end']) ?? 0,
        bold: m['bold'] == true,
        italic: m['italic'] == true,
        underline: m['underline'] == true,
        strike: m['strike'] == true,
        color: switch (_int(m['color'])) {
          // Android 的颜色是有符号 32 位 ARGB
          final c? => Color(c & 0xFFFFFFFF),
          null => null,
        },
      );

  final int start;
  final int end;
  final bool bold;
  final bool italic;
  final bool underline;
  final bool strike;
  final Color? color;
}

/// 一条正在显示的字幕（原生播放器解出来的）。文字和图片二选一；
/// 位置都是相对画面的比例，没写的用默认值（底部居中）。
@immutable
class SubtitleCue {
  const SubtitleCue({
    this.text,
    this.spans = const [],
    this.align = TextAlign.center,
    this.textSize,
    this.bitmap,
    this.bitmapWidth = 0,
    this.bitmapHeight = 0,
    this.height,
    this.line,
    this.lineType = CueLineType.fraction,
    this.lineAnchor,
    this.position,
    this.positionAnchor,
    this.size,
  });

  factory SubtitleCue.fromMap(Map<Object?, Object?> m) {
    final bitmap = m['bitmap'];
    final textSizeType = _int(m['textSizeType']);
    return SubtitleCue(
      text: m['text'] as String?,
      spans: [
        for (final s in (m['spans'] as List?) ?? const [])
          if (s is Map) SubtitleSpanStyle.fromMap(s),
      ],
      align: switch (m['align']) {
        'start' => TextAlign.start,
        'end' => TextAlign.end,
        _ => TextAlign.center,
      },
      // Media3：0 / 1 是画面高度的比例；2 是原生像素，换算不了，用默认字号
      textSize: textSizeType == 0 || textSizeType == 1
          ? _double(m['textSize'])
          : null,
      bitmap: bitmap is Uint8List ? bitmap : null,
      bitmapWidth: _int(m['bitmapWidth']) ?? 0,
      bitmapHeight: _int(m['bitmapHeight']) ?? 0,
      height: _double(m['height']),
      line: _double(m['line']),
      lineType: _int(m['lineType']) == 1
          ? CueLineType.number
          : CueLineType.fraction,
      lineAnchor: _anchor(m['lineAnchor']),
      position: _double(m['position']),
      positionAnchor: _anchor(m['positionAnchor']),
      size: _double(m['size']),
    );
  }

  final String? text;
  final List<SubtitleSpanStyle> spans;
  final TextAlign align;

  /// 字号占画面高度的比例；null 用默认字号
  final double? textSize;

  /// PNG（PGS / VobSub 等图片字幕）
  final Uint8List? bitmap;
  final int bitmapWidth;
  final int bitmapHeight;

  /// 图片高度占画面高度的比例；null 时按图片比例
  final double? height;

  final double? line;
  final CueLineType lineType;
  final CueAnchor? lineAnchor;
  final double? position;
  final CueAnchor? positionAnchor;

  /// 宽度占画面宽度的比例
  final double? size;
}

int? _int(Object? v) => v is num ? v.toInt() : null;
double? _double(Object? v) => v is num ? v.toDouble() : null;
CueAnchor? _anchor(Object? v) => switch (_int(v)) {
  0 => CueAnchor.start,
  1 => CueAnchor.middle,
  2 => CueAnchor.end,
  _ => null,
};

/// 字幕格式的简称（菜单里区分同名轨道用）。Android 给 MIME，iOS 给四字符编码。
String? subtitleFormatName(String? codec) {
  final c = codec?.trim().toLowerCase() ?? '';
  if (c.isEmpty) return null;
  return switch (c) {
    'application/x-subrip' || 'subrip' => 'SRT',
    'text/x-ssa' || 'ssa' || 'ass' => 'ASS',
    'application/pgs' => 'PGS',
    'application/vobsub' => 'VobSub',
    'application/dvbsubs' => 'DVB',
    'text/vtt' || 'wvtt' => 'WebVTT',
    'application/x-quicktime-tx3g' || 'tx3g' => 'TX3G',
    'application/ttml+xml' || 'stpp' => 'TTML',
    'application/cea-608' || 'application/x-mp4-cea-608' || 'c608' => 'CEA-608',
    'application/cea-708' || 'c708' => 'CEA-708',
    _ => null,
  };
}

/// 原生上报的文本轨 → 菜单里的选项。同名的轨道补上格式，再同名补序号。
List<SubtitleChoice> nativeSubtitleChoices(List<Object?> raw) {
  final tracks = [
    for (final (i, t) in raw.whereType<Map<Object?, Object?>>().indexed)
      (
        id: '${t['id']}',
        label: [
          trackLabel(
            t['label'] as String?,
            t['language'] as String?,
            '字幕 ${i + 1}',
          ),
          if (t['forced'] == true) '（强制）',
        ].join(),
        format: subtitleFormatName(t['codec'] as String?),
      ),
  ];
  Map<String, int> counts(Iterable<String> labels) {
    final n = <String, int>{};
    for (final l in labels) {
      n[l] = (n[l] ?? 0) + 1;
    }
    return n;
  }

  final plain = counts(tracks.map((t) => t.label));
  final labels = [
    for (final t in tracks)
      plain[t.label]! > 1 && t.format != null
          ? '${t.label} · ${t.format}'
          : t.label,
  ];
  final total = counts(labels);
  final seen = <String, int>{};
  final choices = <SubtitleChoice>[];
  for (final (i, t) in tracks.indexed) {
    var label = labels[i];
    if (total[label]! > 1) {
      final n = seen[label] = (seen[label] ?? 0) + 1;
      label = '$label $n';
    }
    choices.add(SubtitleChoice(id: t.id, label: label));
  }
  return choices;
}

/// 原生播放器（Android ExoPlayer / iOS AVPlayer）的内嵌字幕。
///
/// video_player 不能选文本轨，也不输出字幕：这里通过自己的平台通道拿到它的
/// 播放器（Android `player/NativeSubtitlePlugin.kt`，iOS `NativeSubtitles.swift`），
/// 列轨道、选轨，把要显示的字幕取回来交给 `SubtitleCueView` 画。
/// 平台没实现时列表一直为空，播放器隐藏字幕入口。
class NativeSubtitles {
  NativeSubtitles({BinaryMessenger? messenger}) : _messenger = messenger;

  static const channelName = 'com.streambox/subtitles';

  final BinaryMessenger? _messenger;
  late final _channel = MethodChannel(
    channelName,
    const StandardMethodCodec(),
    _messenger,
  );

  /// 现在要显示的字幕
  final cues = ValueNotifier<List<SubtitleCue>>(const []);

  final _tracksCtrl = StreamController<List<SubtitleChoice>>.broadcast();
  final _currentCtrl = StreamController<SubtitleChoice?>.broadcast();

  Stream<List<SubtitleChoice>> get tracks => _tracksCtrl.stream;
  Stream<SubtitleChoice?> get current => _currentCtrl.stream;

  int? _playerId;
  int _attachToken = 0;
  StreamSubscription<Object?>? _events;
  List<SubtitleChoice> _choices = const [];
  bool _disposed = false;

  // 用户选的字幕：重开同一片子的地址（切画质）后再选回来；打开新片子时 [reset]
  SubtitleChoice? _wanted = const SubtitleChoice.auto();

  /// 换了片子：忘掉上一部的选择，入口先隐藏。
  void reset() {
    if (_disposed) return;
    _attachToken++;
    // 旧播放器的事件不再要：拆原生会话之前也不能让旧轨道列表冒出来
    final events = _events;
    _events = null;
    unawaited(events?.cancel());
    _wanted = const SubtitleChoice.auto();
    _choices = const [];
    cues.value = const [];
    _tracksCtrl.add(const []);
    _currentCtrl.add(const SubtitleChoice.auto());
  }

  /// 播放器打开文件后调用。平台不支持时返回 false。
  Future<bool> attach(int playerId) async {
    if (_disposed) return false;
    // 拆旧会话本身就可能让出执行权，必须先占用本次代次。
    final token = ++_attachToken;
    await _detachCurrent();
    if (token != _attachToken || _disposed) return false;
    var ok = false;
    try {
      ok =
          await _channel.invokeMethod<bool>('attach', {'playerId': playerId}) ??
          false;
    } on MissingPluginException {
      ok = false;
    } on PlatformException catch (e) {
      debugPrint('内嵌字幕不可用: $e');
    }
    if (token != _attachToken || _disposed) {
      if (ok && _playerId != playerId) await _release(playerId);
      return false;
    }
    if (!ok) return false;
    _playerId = playerId;
    _events =
        EventChannel(
          '$channelName/$playerId',
          const StandardMethodCodec(),
          _messenger,
        ).receiveBroadcastStream().listen((event) {
          if (token == _attachToken) _onEvent(event);
        }, onError: (Object e) => debugPrint('字幕事件出错: $e'));
    final wanted = _wanted;
    if (wanted == null || !wanted.isAuto) {
      try {
        await _select(playerId, wanted);
      } catch (_) {
        // 旧会话失败不能清掉新会话或用户刚选的字幕。
        if (token == _attachToken && _wanted == wanted) {
          _wanted = const SubtitleChoice.auto();
        }
      }
    }
    return token == _attachToken && !_disposed;
  }

  /// 播放器释放前调用。
  Future<void> detach() {
    _attachToken++;
    return _detachCurrent();
  }

  Future<void> _detachCurrent() async {
    final id = _playerId;
    final events = _events;
    _playerId = null;
    _events = null;
    if (!_disposed) cues.value = const [];
    // 先停事件流（原生还在时取消才不会报错），再拆原生会话
    await events?.cancel();
    if (id != null && _playerId != id) await _release(id);
  }

  /// 传 [SubtitleChoice.auto] 交还自动选轨，传 null 关闭。
  Future<void> select(SubtitleChoice? choice) async {
    _wanted = choice;
    final id = _playerId;
    if (id != null) await _select(id, choice);
  }

  Future<void> _select(int playerId, SubtitleChoice? choice) async {
    final ok = await _channel.invokeMethod<bool>('select', {
      'playerId': playerId,
      'track': choice?.id,
    });
    if (ok != true) throw StateError('该字幕轨已不可用');
  }

  Future<void> _release(int playerId) async {
    try {
      await _channel.invokeMethod<void>('detach', {'playerId': playerId});
    } catch (e) {
      debugPrint('释放字幕会话失败: $e');
    }
  }

  void _onEvent(Object? event) {
    if (event is! Map || _disposed) return;
    switch (event['type']) {
      case 'tracks':
        _choices = nativeSubtitleChoices(
          (event['tracks'] as List?) ?? const [],
        );
        _tracksCtrl.add(_choices);
        _currentCtrl.add(_selection(event['mode'] as String?));
      case 'cues':
        cues.value = [
          for (final c in (event['cues'] as List?) ?? const [])
            if (c is Map) SubtitleCue.fromMap(c),
        ];
    }
  }

  SubtitleChoice? _selection(String? mode) => switch (mode) {
    'off' => null,
    null || 'auto' => const SubtitleChoice.auto(),
    final id =>
      _choices.where((c) => c.id == id).firstOrNull ??
          SubtitleChoice(id: id, label: '字幕'),
  };

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await detach();
    cues.dispose();
    await _tracksCtrl.close();
    await _currentCtrl.close();
  }
}
