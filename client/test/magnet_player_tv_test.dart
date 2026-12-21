import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/magnet/magnet_cache.dart';
import 'package:streambox/data/magnet/magnet_index_api.dart';
import 'package:streambox/data/magnet/magnet_models.dart';
import 'package:streambox/data/magnet/magnet_pieces.dart';
import 'package:streambox/data/magnet/magnet_providers.dart';
import 'package:streambox/data/magnet/magnet_source_adapter.dart';
import 'package:streambox/data/magnet/magnet_stream_service.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_client.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_process.dart';
import 'package:streambox/data/private_media/models.dart';
import 'package:streambox/data/private_media/relay.dart';
import 'package:streambox/data/private_media/runtime.dart';
import 'package:streambox/data/private_media/store.dart';
import 'package:streambox/features/cast/cast_control_screen.dart';
import 'package:streambox/features/cast/cast_picker_sheet.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/magnet/magnet_play_request.dart';
import 'package:streambox/features/magnet/magnet_player_screen.dart';
import 'package:streambox/features/player/engine/video_engine.dart';
import 'package:streambox/features/player/player_seek_bar.dart';
import 'package:streambox/ui/appearance.dart';
import 'package:streambox/ui/controls.dart';
import 'package:streambox/ui/overlays.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

import 'support/fake_cast.dart';
import 'support/fake_live.dart';
import 'support/sb_harness.dart';

Duration _s(int seconds) => Duration(seconds: seconds);
final _a = 'a' * 40, _b = 'b' * 40, _c = 'c' * 40;
final _loopback = Uri.parse('http://127.0.0.1:12345/session');
typedef _Media = ({String id, String title, bool movie});
const _Media _show = (id: 'm1', title: '某剧', movie: false);
const _Media _movie = (id: 'm2', title: '某电影', movie: true);
final _index = PrivateConnection(
  id: 'idx',
  name: '索引',
  kind: PrivateKind.magnet,
  base: Uri.parse('https://index.test'),
);

/// 片源的本机播放记录（内存里）
class _Records extends PrivateStore {
  final items = <PrivateItem>[];
  final saved = <String>[];

  PrivateItem? get(String id) => items.where((i) => i.id == id).firstOrNull;

  @override
  List<PrivateItem> history(String id) => List.unmodifiable(items);

  @override
  Future<void> checkpoint(String id, PrivateItem item) async {
    saved.add(id);
    items
      ..removeWhere((i) => i.id == item.id)
      ..insert(0, item);
  }
}

const _eps = [
  MagnetEpisode(episode: 1, sources: 2, best: '1080P'),
  MagnetEpisode(episode: 2, sources: 2, best: '1080P'),
  MagnetEpisode(episode: 3, sources: 1, best: '720P'),
];

MagnetSource _src(
  String hash, [
  String resolution = '1080P',
  bool torrent = false,
]) => MagnetSource(
  infoHash: hash,
  magnet: 'magnet:?xt=urn:btih:$hash',
  title: 'Show.$resolution',
  resolution: resolution,
  group: '组${hash[0]}',
  hasTorrent: torrent,
);

class _Index extends MagnetIndexApi {
  _Index() : super(Uri.parse('https://index.test'));

  Map<int?, List<MagnetSource>> sources = {
    null: [_src(_a), _src(_b, '720P')],
    1: [_src(_a), _src(_b, '720P')],
    2: [_src(_a), _src(_b, '720P')],
    3: [_src(_c)],
  };
  final asked = <int?>[];
  final reports = <MagnetPlaybackReport>[];
  final torrentsAsked = <String>[];
  Object? error;

  @override
  Future<Uint8List?> torrentFile(String infoHash, {CancelToken? cancel}) async {
    torrentsAsked.add(infoHash);
    return Uint8List.fromList('d4:infod4:name4:showee'.codeUnits);
  }

  @override
  Future<bool> report(MagnetPlaybackReport r) async {
    reports.add(r);
    return true;
  }

  List<(String, String)> get outcomes => [
    for (final r in reports) (r.infoHash, r.outcome.wire),
  ];

  @override
  Future<MagnetPlaySources> playSources(
    String mediaId, {
    int? season,
    int? episode,
    int limit = 20,
  }) async {
    asked.add(episode);
    if (error != null) throw error!;
    return MagnetPlaySources(
      mediaId: mediaId,
      title: '某剧',
      season: season,
      episode: episode,
      items: sources[episode] ?? const [],
    );
  }
}

class _NoEngine implements MagnetEngine {
  @override
  bool get available => true;
  @override
  bool get running => true;
  @override
  Future<RqbitEndpoint> ensureStarted() => throw UnimplementedError();
  @override
  Future<void> shutdown() async {}
}

class _Service extends MagnetStreamService {
  _Service()
    : super(
        engine: _NoEngine(),
        cache: MagnetCache(() async => Directory.systemTemp),
        cacheLimit: () => 0,
      );

  final prepared = <(String, int?)>[];

  /// 每条资源准备时拿到的索引种子文件（没给取种子文件的办法时不记）
  final torrents = <String, Uint8List?>{};
  final released = <String>[];
  final releaseReasons = <MagnetRelease>[];
  final priming = <String>[];
  final hints = <(Duration, Duration, MagnetPieces?)>[];
  final probes = <(int, CancelToken)>[];
  final requeues = <int>[];
  Completer<void>? gate;
  bool checking = false;
  final failures = <String, MagnetPrepareException>{};
  RqbitStats now = const RqbitStats(state: 'live', fileProgress: [0]);
  int fileIndex = 0;
  MagnetPieces? pieces;
  Completer<MagnetPieces?>? pendingPieces;

  static const length = 100 << 20;

  @override
  Future<MagnetStream> prepare(
    MagnetSource source, {
    int? season,
    int? episode,
    void Function(MagnetPrepareStage stage)? onStage,
    CancelToken? cancel,
    Future<Uint8List?> Function()? torrentFile,
  }) async {
    prepared.add((source.infoHash, episode));
    if (torrentFile != null) torrents[source.infoHash] = await torrentFile();
    onStage?.call(MagnetPrepareStage.engine);
    onStage?.call(MagnetPrepareStage.metadata);
    if (checking) onStage?.call(MagnetPrepareStage.checking);
    await gate?.future;
    if (cancel?.isCancelled ?? false) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(),
        reason: null,
      );
    }
    final failure = failures[source.infoHash];
    if (failure != null) throw failure;
    final base = Uri.parse('http://127.0.0.1:9/');
    return MagnetStream(
      infoHash: source.infoHash,
      fileIndex: fileIndex,
      filePath: 'Show/E0${episode ?? 0}.mkv',
      fileLength: length,
      endpoint: RqbitEndpoint(base: base, authorization: 'Basic secret'),
      media: base.resolve('torrents/${source.infoHash}/stream/$fileIndex'),
    );
  }

  @override
  Future<void> prioritizeStartup(
    MagnetStream stream, {
    required Future<void> until,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    MagnetPieces? pieces,
  }) async {
    hints.add((position, duration, pieces));
    priming.add(stream.infoHash);
    await until;
    priming.remove(stream.infoHash);
  }

  @override
  Future<void> prioritizeGap(
    MagnetStream stream,
    int offset, {
    required CancelToken cancel,
  }) async {
    probes.add((offset, cancel));
    await cancel.whenCancel;
  }

  @override
  Future<void> requeueGap(
    MagnetStream stream,
    int offset, {
    required bool Function() stillBlocked,
  }) async {
    if (stillBlocked()) requeues.add(offset);
  }

  @override
  Future<RqbitStats> stats(MagnetStream stream) async => now;

  @override
  Future<MagnetPieces?> cachedPieces(
    MagnetStream stream, {
    CancelToken? cancel,
  }) async {
    return pendingPieces == null ? pieces : await pendingPieces!.future;
  }

  @override
  Future<void> release(
    MagnetStream stream, {
    MagnetRelease reason = MagnetRelease.other,
  }) async {
    released.add(stream.infoHash);
    releaseReasons.add(reason);
  }
}

class _Settings extends FakeLiveSettings {
  @override
  bool autoNext = true;
}

class _WakeLock extends WakelockPlusMacOSPlugin {
  final toggles = <bool>[];
  @override
  Future<void> toggle({required bool enable}) async => toggles.add(enable);
}

class _Engine extends FakeLiveEngine
    implements AudioTrackControl, AudioPresence {
  final audioStatus = StreamController<AudioStatus>.broadcast();
  @override
  Stream<AudioStatus> get audioStatusStream => audioStatus.stream;

  final subtitleList = StreamController<List<SubtitleChoice>>.broadcast();
  final audioList = StreamController<List<AudioChoice>>.broadcast();
  final currentAudio = StreamController<AudioChoice?>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final buffered = StreamController<Duration>.broadcast();
  final completed = StreamController<bool>.broadcast();
  final seeks = <Duration>[];
  final starts = <Duration>[];
  final rates = <double>[];
  bool sendMetadata = true;
  bool playing = false;
  int plays = 0;

  @override
  Future<void> play() async {
    playing = true;
    plays++;
  }

  @override
  Future<void> pause() async {
    playing = false;
    await super.pause();
  }

  @override
  Stream<List<SubtitleChoice>> get subtitlesStream => subtitleList.stream;
  @override
  Stream<List<AudioChoice>> get audioTracksStream => audioList.stream;
  @override
  Stream<AudioChoice?> get currentAudioStream => currentAudio.stream;
  @override
  Stream<Duration> get durationStream => durations.stream;
  @override
  Stream<Duration> get bufferedStream => buffered.stream;
  @override
  Stream<bool> get completedStream => completed.stream;
  @override
  Future<void> setRate(double rate) async => rates.add(rate);
  @override
  Future<void> setVolume(double v01) async {}
  @override
  Future<void> setSubtitle(SubtitleChoice? s) async {}
  @override
  Future<void> setAudioTrack(AudioChoice a) async {}

  @override
  Future<void> open(
    String url, {
    Map<String, String>? headers,
    Duration start = Duration.zero,
  }) async {
    starts.add(start);
    await super.open(url, headers: headers, start: start);
    playing = true;
    if (sendMetadata && !durations.isClosed) {
      durations.add(const Duration(minutes: 40));
    }
  }

  @override
  Future<void> seek(Duration p) async => seeks.add(p);

  @override
  Future<void> dispose() async {
    await super.dispose();
    await subtitleList.close();
    await audioList.close();
    await currentAudio.close();
    await durations.close();
    await buffered.close();
    await completed.close();
    await audioStatus.close();
  }
}

class _Harness {
  final index = _Index();
  final service = _Service();
  final store = _Records();
  final settings = _Settings();
  final engines = <_Engine>[];
  final relays = <(Uri, Uri, Map<String, String>)>[];
  late RelayBody mapBody;
  var closedRelays = 0;
  void Function(_Engine engine)? setupEngine;
  List<Override> extra = const [];
  MagnetPlayerTimeouts timeouts = const MagnetPlayerTimeouts(
    noPeers: 5,
    downloadStall: 8,
    firstFrame: 12,
    stallHint: 3,
  );

  Future<void> open(
    WidgetTester t, {
    _Media media = _show,
    int? episode = 2,
    MagnetSource? preferred,
    bool start = true,
  }) async {
    useTvScreen(t);
    final request = MagnetPlayRequest(
      connection: _index,
      media: media.id,
      title: media.title,
      season: media.movie ? null : 1,
      episode: media.movie ? null : episode,
      episodes: media.movie ? const [] : _eps,
      preferred: preferred,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          // 关掉动效，不让起播动画把 pumpAndSettle 的假时钟推过超时
          coverResolverProvider.overrideWithValue(SbNoCover()),
          appearanceProvider.overrideWith(
            (ref) => AppearanceNotifier(null)..setReduceMotion(true),
          ),
          privateAdapterProvider(
            _index,
          ).overrideWith((_) => MagnetIndexAdapter(_index, api: index)),
          privateStoreProvider.overrideWithValue(store),
          magnetStreamServiceProvider.overrideWithValue(service),
          magnetAppVersionProvider.overrideWith((ref) async => '9.9.9'),
          playerSettingsStorageProvider.overrideWithValue(settings),
          magnetPlayerRelayProvider.overrideWithValue((
            base,
            media,
            headers,
            transform,
          ) async {
            mapBody = transform;
            relays.add((base, media, headers));
            return (uri: _loopback, close: () async => closedRelays++);
          }),
          magnetPlayerEngineFactoryProvider.overrideWithValue(({
            required hardwareDecode,
            required sessionUri,
          }) {
            final e = _Engine();
            setupEngine?.call(e);
            engines.add(e);
            return e;
          }),
          ...extra,
        ],
        child: sbTestApp(
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MagnetPlayerScreen(
                      request: request,
                      timeouts: timeouts,
                    ),
                  ),
                ),
                child: const Text('打开磁力'),
              ),
            ),
          ),
        ),
      ),
    );
    await t.tap(find.text('打开磁力'));
    await t.pumpAndSettle();
    if (start) await advance(t);
  }

  /// 播放时钟走起来：算开播
  Future<void> advance(WidgetTester t) async {
    final e = engines.last;
    final from = e.seeks.lastOrNull ?? e.starts.lastOrNull ?? Duration.zero;
    for (final second in [0, 1, 2]) {
      e.positions.add(from + _s(second));
    }
    await t.pumpAndSettle();
  }
}

Future<void> _key(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyEvent(key);
  await t.pumpAndSettle();
}

Future<void> _pick(WidgetTester t, String key) async {
  await t.tap(find.byKey(ValueKey(key)));
  await t.pump(const Duration(milliseconds: 200));
  await t.pumpAndSettle();
}

/// 一秒一秒走，让播放器每秒的检查跑起来
Future<void> _seconds(WidgetTester t, int n) async {
  for (var i = 0; i < n; i++) {
    await t.pump(_s(1));
  }
  await t.pump();
}

Finder _textHas(String part) => find.byWidgetPredicate(
  (w) =>
      w is Text && (w.data ?? w.textSpan?.toPlainText() ?? '').contains(part),
);

void main() {
  testWidgets('起播：预读不阻塞开流，缓冲按播放器时间显示；中转带认证、播放器只拿令牌地址', (t) async {
    final h = _Harness()
      ..service.gate = Completer()
      ..setupEngine = (e) => e.sendMetadata = false;
    await h.open(t, start: false);
    expect(find.byType(PlayerSeekRail), findsOneWidget);
    expect(find.byType(PlayerSeekBar), findsNothing);
    expect(find.text('0:00  /  --:--'), findsOneWidget);
    expect(_textHas('某剧 · 第 2 集'), findsOneWidget);
    expect(_textHas('正在获取元数据'), findsOneWidget);
    await _seconds(t, 3);
    expect(_textHas('已等 3 秒'), findsOneWidget);

    h.service.gate!.complete();
    await t.pumpAndSettle();
    expect(h.service.prepared, [(_a, 2)]);
    final (base, media, headers) = h.relays.single;
    expect(base.toString(), 'http://127.0.0.1:9/');
    expect(media.path, '/torrents/$_a/stream/0');
    expect(headers, {'authorization': 'Basic secret'});
    expect(h.engines.single.opens, [_loopback.toString()]);
    expect(h.service.priming, [_a]);
    expect(_textHas('正在连接节点'), findsOneWidget);

    h.service.now = const RqbitStats(
      state: 'live',
      fileProgress: [50 << 20],
      livePeers: 5,
      downloadSpeed: 2.5 * 1024 * 1024,
    );
    await _seconds(t, 1);
    expect(_textHas('正在读取视频信息'), findsOneWidget);
    expect(_textHas('5 个节点 · 2.5 MB/s'), findsOneWidget);
    expect(
      t.widget<PlayerSeekRail>(find.byType(PlayerSeekRail)).cachedRanges,
      isEmpty,
    );
    expect(_textHas('已缓存 50 MB / 100 MB（50%）'), findsOneWidget);
    expect(_textHas('已缓冲'), findsNothing);

    h.engines.single.durations.add(const Duration(minutes: 40));
    await t.pumpAndSettle();
    expect(h.service.priming, isEmpty);
    expect(_textHas('正在等待首帧'), findsOneWidget);
    h.engines.single.buffered.add(_s(4));
    await _seconds(t, 2);
    expect(_textHas('已缓冲 4 秒，等待起播 · 已等 3 秒'), findsOneWidget);
    await h.advance(t);
    expect(find.byType(PlayerSeekRail), findsNothing);
    h.engines.single.buffered.add(_s(12));
    await _seconds(t, 1);
    await _key(t, LogicalKeyboardKey.select);
    expect(_textHas('已缓存 50 MB / 100 MB（50%） · 已缓冲 10 秒'), findsOneWidget);
    final bar = t.widget<PlayerSeekBar>(find.byType(PlayerSeekBar));
    expect(bar.buffered, closeTo(12 / 2400, 0.0001));
    expect(tester(t), isNull);
  });

  testWidgets('还没有时长就显示离散分片，换源与返回可聚焦；起播后在同一进度条跳转', (t) async {
    const ranges = [(0.0, .1), (.4, .6), (.9, 1.0)];
    final h = _Harness()
      ..service.now = const RqbitStats(state: 'live')
      ..service.pieces = (bytes: 40 << 20, ranges: ranges)
      ..setupEngine = (e) => e.sendMetadata = false;
    await h.open(t, start: false);
    PlayerSeekRail rail() =>
        t.widget<PlayerSeekRail>(find.byType(PlayerSeekRail));
    expect(rail().cachedRanges, ranges);
    expect(rail().buffered, 0);
    expect(_textHas('已缓存 40 MB / 100 MB（40%）'), findsOneWidget);
    expect(
      t.getCenter(find.byType(PlayerSeekRail)).dy,
      greaterThan(t.getCenter(find.byType(Scaffold).last).dy),
    );
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'magnetPlayer:back');
    await _key(t, LogicalKeyboardKey.arrowLeft);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'magnetPlayer:openingSources',
    );
    await _key(t, LogicalKeyboardKey.select);
    expect(_textHas('正在打开'), findsWidgets);
    await _key(t, LogicalKeyboardKey.escape);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'magnetPlayer:openingSources',
    );
    final e = h.engines.single;
    e.durations.add(const Duration(minutes: 40));
    await t.pumpAndSettle();
    await h.advance(t);
    expect(find.byType(PlayerSeekRail), findsNothing);
    e.buffers.add(true);
    await t.pump();
    await t.pump();
    expect(rail().cachedRanges, ranges);
    expect(find.byType(PlayerSeekBar), findsNothing);
    e.buffers.add(false);
    await t.pump();
    await _key(t, LogicalKeyboardKey.select);
    expect(find.byType(PlayerSeekBar), findsOneWidget);
    expect(rail().cachedRanges, ranges);
    expect(rail().played, closeTo(2 / 2400, 0.00001));
  });

  testWidgets('等待旧分片位图不阻塞切源，迟到的位图不会画到新资源', (t) async {
    final gate = Completer<MagnetPieces?>();
    final h = _Harness()..service.pendingPieces = gate;
    await h.open(t, start: false);
    await _key(t, LogicalKeyboardKey.contextMenu);
    h.service.pendingPieces = null;
    await _pick(t, 'magnet-source-1');
    expect(h.service.prepared.last, (_b, 2));
    gate.complete((bytes: 50 << 20, ranges: [(0.5, 1.0)]));
    await t.pumpAndSettle();
    expect(
      t.widget<PlayerSeekRail>(find.byType(PlayerSeekRail)).cachedRanges,
      isEmpty,
    );
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('合集只显示当前集已校验的数据，缺少统计不猜测，未下完不显示 100%', (t) async {
    final h = _Harness()
      ..service.fileIndex = 1
      ..service.now = const RqbitStats(
        state: 'live',
        progressBytes: _Service.length,
        fileProgress: [_Service.length],
      );
    await h.open(t, start: false);
    await _seconds(t, 1);
    expect(_textHas('已缓存'), findsNothing);
    for (final (bytes, value) in [
      (0, '0 B / 100 MB（0%）'),
      (1024, '1 KB / 100 MB（<0.1%）'),
      (512 << 10, '512 KB / 100 MB（0.5%）'),
      (_Service.length - 1, '99.9%'),
      (_Service.length, '100 MB / 100 MB（100%）'),
    ]) {
      h.service.now = RqbitStats(
        state: 'live',
        fileProgress: [_Service.length, bytes],
      );
      await _seconds(t, 1);
      expect(_textHas(value), findsOneWidget);
    }
    expect(_textHas('正在等待首帧'), findsOneWidget);
    await _key(t, LogicalKeyboardKey.escape);
  });

  testWidgets('本机校验不消耗元数据或起播时限，也不提前换源；返回可取消', (t) async {
    final h = _Harness()
      ..service.checking = true
      ..service.gate = Completer();
    await h.open(t, start: false);
    await _seconds(t, 35);
    expect(_textHas('正在校验已缓存的部分 · 已等 35 秒'), findsOneWidget);
    expect(h.service.prepared, [(_a, 2)]);
    expect(h.engines, isEmpty);
    await _key(t, LogicalKeyboardKey.escape);
    h.service.gate!.complete();
    await t.pumpAndSettle();
    expect(h.engines, isEmpty);
    expect(h.index.outcomes, isEmpty);
  });

  testWidgets('续播 11:33 预读复用位图，文件头尾探测不取消，正文定位后立即让路', (t) async {
    final h = _Harness()..setupEngine = (e) => e.sendMetadata = false;
    const cached = (bytes: 10 << 20, ranges: [(0.0, 0.1)]);
    h.service.pieces = cached;
    h.store.items.add(
      PrivateItem(
        id: 'm1:1:2',
        title: '第 2 集',
        kind: MediaKind.episode,
        position: _s(693),
        duration: _s(1440),
        source: _a,
      ),
    );
    await h.open(t, start: false);
    expect(h.service.hints.single, (_s(693), _s(1440), cached));
    expect(h.engines.single.starts.single, _s(693));
    const body = Stream<List<int>>.empty();
    h.mapBody(0, body);
    h.mapBody(_Service.length - 1024, body);
    await t.pump();
    expect(h.service.priming, [_a]);
    h.mapBody(43 << 20, body);
    await t.pump();
    expect(h.service.priming, isEmpty);
    h.engines.single.durations.add(_s(1440));
    await t.pump();
    await h.advance(t);
    expect(h.index.outcomes, [(_a, 'started')]);
  });

  testWidgets('先试挑好的资源；没挑时先试上次播的那条，从上次的位置接着播', (t) async {
    final h = _Harness();
    h.store.items.add(
      PrivateItem(
        id: 'm1:1:2',
        title: '第 2 集',
        kind: MediaKind.episode,
        position: _s(90),
        duration: const Duration(minutes: 40),
        source: _b,
      ),
    );
    await h.open(t, start: false);
    expect(h.service.prepared, [(_b, 2)]);
    expect(h.engines.single.starts, [_s(90)]);
    h.engines.single.buffered.add(_s(95));
    await _seconds(t, 1);
    expect(_textHas('已缓冲 5 秒'), findsOneWidget);
    await h.advance(t);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开磁力'), findsOneWidget);

    final again = _Harness();
    await again.open(t, preferred: _src(_c));
    expect(again.service.prepared, [(_c, 2)]);
  });

  testWidgets('索引存了种子文件的资源：准备时先拿种子文件，没存的不去要', (t) async {
    final h = _Harness();
    h.index.sources[2] = [_src(_a, '1080P', true), _src(_b, '720P')];
    await h.open(t);
    expect(h.service.prepared, [(_a, 2)]);
    expect(h.index.torrentsAsked, [_a]);
    expect(h.service.torrents.keys, [_a]);
    expect(h.service.torrents[_a], isNotEmpty);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开磁力'), findsOneWidget);

    final plain = _Harness();
    await plain.open(t, preferred: _src(_b, '720P'));
    expect(plain.service.prepared, [(_b, 2)]);
    expect(plain.index.torrentsAsked, isEmpty);
    expect(plain.service.torrents, isEmpty);
  });

  testWidgets('只有一条资源时连不上节点、下载停住：报原因，重试同一条', (t) async {
    final h = _Harness()..setupEngine = (e) => e.sendMetadata = false;
    h.index.sources[2] = [_src(_a)];
    await h.open(t, start: false);
    await _seconds(t, 5);
    expect(find.text('无法播放这条资源'), findsOneWidget);
    expect(_textHas('一个节点都没有连上'), findsOneWidget);
    expect(h.service.released, [_a]);
    expect(h.closedRelays, 1);

    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(h.service.prepared, [(_a, 2), (_a, 2)]);
    // 下载过一点之后停住
    h.service.now = const RqbitStats(
      state: 'live',
      fileProgress: [1 << 20],
      livePeers: 3,
    );
    await _seconds(t, 8);
    expect(find.text('无法播放这条资源'), findsNothing);
    await _seconds(t, 1);
    expect(_textHas('下载停住了'), findsOneWidget);
  });

  testWidgets('取不到资源列表、准备失败：错误页说明原因', (t) async {
    final h = _Harness()
      ..index.error = const MagnetIndexException('索引服务器繁忙，稍后再试');
    await h.open(t, start: false);
    expect(_textHas('取不到资源列表：索引服务器繁忙，稍后再试'), findsOneWidget);
    expect(h.service.prepared, isEmpty);

    h.index
      ..error = null
      ..sources[2] = [_src(_a)];
    h.service.failures[_a] = const MagnetPrepareException(
      MagnetPrepareFailure.noMetadata,
      '等了 90 秒还没取到元数据',
    );
    await t.tap(find.text('重试'));
    await t.pumpAndSettle();
    expect(_textHas('等了 90 秒还没取到元数据'), findsOneWidget);
  });

  testWidgets('上一集 / 下一集、选集抽屉、播完自动下一集；进度记在本机', (t) async {
    final h = _Harness();
    await h.open(t);
    await _key(t, LogicalKeyboardKey.select);
    expect(find.byKey(const ValueKey('magnet-player-next')), findsOneWidget);
    await t.tap(find.byKey(const ValueKey('magnet-player-next')));
    await t.pumpAndSettle();
    expect(h.index.asked, [2, 3]);
    expect(h.service.prepared.last, (_c, 3));
    expect(h.service.released, [_a]);
    expect(h.service.releaseReasons.single, MagnetRelease.stopped);
    // 进度记在片源的本机播放记录里：继续观看卡片要的封面、剧名、季和集都有
    final saved = h.store.get('m1:1:2')!;
    expect(saved.source, _a);
    expect(saved.position, greaterThan(Duration.zero));
    expect(
      (saved.kind, saved.title, saved.seriesName, saved.season, saved.episode),
      (MediaKind.episode, '第 2 集', '某剧', 1, 2),
    );
    expect(h.store.saved.toSet(), {'idx'});
    await h.advance(t);

    await _key(t, LogicalKeyboardKey.contextMenu);
    await _pick(t, 'magnet-setting-episodes');
    expect(find.text('选集'), findsWidgets);
    expect(_textHas('看到 0:0'), findsOneWidget);
    await _pick(t, 'magnet-episode-1');
    expect(h.service.prepared.last, (_a, 1));
    await h.advance(t);

    h.engines.last.completed.add(true);
    await t.pumpAndSettle();
    expect(h.service.prepared.last, (_a, 2));
    expect(h.service.releaseReasons.last, MagnetRelease.completed);
    await h.advance(t);
    h.engines.last.completed.add(true);
    await t.pumpAndSettle();
    expect(h.service.prepared.last, (_c, 3));
    await h.advance(t);
    // 最后一集播完：播放完毕
    h.engines.last.completed.add(true);
    await t.pumpAndSettle();
    expect(find.text('播放完毕'), findsOneWidget);
    expect(find.text('从头重看'), findsOneWidget);
    expect(h.service.releaseReasons.last, MagnetRelease.completed);
    expect(tester(t), isNull);
  });

  testWidgets('接近片尾退出不当作看完，正常 EOF 只触发一次清理并保留历史', (t) async {
    final h = _Harness();
    await h.open(t, media: _movie);
    h.engines.last.positions.add(const Duration(minutes: 39));
    await t.pump();
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.service.releaseReasons, [MagnetRelease.stopped]);
    expect(h.store.get('m2')?.position, const Duration(minutes: 39));
    await h.open(t, media: _movie);
    h.engines.last.completed
      ..add(true)
      ..add(true);
    await t.pumpAndSettle();
    expect(h.service.releaseReasons, [
      MagnetRelease.stopped,
      MagnetRelease.completed,
    ]);
    expect(h.store.get('m2')?.position, const Duration(minutes: 40));
  });

  testWidgets('开启连播时后台 EOF 只收尾一次，前台按确认才播下一集', (t) async {
    final h = _Harness();
    await h.open(t);
    final engine = h.engines.single;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    expect(engine.pauseCount, 1);
    expect(h.store.saved, hasLength(1)); // 退后台的暂停进度
    engine.completed
      ..add(true)
      ..add(true);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();

    expect(engine.disposed, isTrue);
    expect(engine.plays, 0);
    expect(h.closedRelays, 1);
    expect(h.index.asked, [2]);
    expect(find.text('播放完毕'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'magnetPlayer:play');
    await _key(t, LogicalKeyboardKey.select);
    expect(h.index.asked, [2, 3]);
    expect(h.service.released, [_a]);
    expect(h.store.saved, hasLength(2));
    expect(h.store.get('m1:1:2')!.position, const Duration(minutes: 40));
  });

  testWidgets('最小化期间能取完元数据、释放常亮，恢复后才打开播放器且不重复准备', (t) async {
    final old = wakelockPlusPlatformInstance;
    addTearDown(() => wakelockPlusPlatformInstance = old);
    final wake = _WakeLock();
    wakelockPlusPlatformInstance = wake;
    final h = _Harness()..service.gate = Completer();
    await h.open(t, start: false);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    h.service.gate!.complete();
    await _seconds(t, 10); // 最小化期间等待前台，不应被判成卡住而换源。
    expect(wake.toggles, [true, false]);
    expect(h.engines, isEmpty);
    expect(h.service.released, isEmpty);
    expect(h.store.saved, isEmpty);

    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(wake.toggles, [true, false, true]);
    expect(h.service.prepared, [(_a, 2)]);
    expect(h.engines.single.opens, [_loopback.toString()]);
    await h.advance(t);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'magnetPlayer:screen',
    );
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.service.released, [_a]);
  });

  testWidgets('已打开解码器但还未起播就最小化：先暂停，后台时长仍有效，恢复才确认开播', (t) async {
    final h = _Harness()..setupEngine = (e) => e.sendMetadata = false;
    await h.open(t, start: false);
    final e = h.engines.single;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    expect(e.pauseCount, 1);
    e.durations.add(_s(300));
    await t.pump();
    await h.advance(t);
    expect(h.index.reports, isEmpty);
    expect(e.plays, 0);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(e.plays, 1);
    await h.advance(t);
    expect(h.index.outcomes, [(_a, 'started')]);
    await _key(t, LogicalKeyboardKey.escape);
    expect(h.store.get('m1:1:2')!.duration, _s(300));
  });

  testWidgets('解码器 open 在后台才返回，自动播放不能覆盖最小化的暂停', (t) async {
    final opening = Completer<void>();
    final h = _Harness()..setupEngine = (e) => e.pendingOpen = opening;
    await h.open(t, start: false);
    final e = h.engines.single;
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    opening.complete();
    await t.pump();
    expect(e.playing, isFalse);
    expect(h.index.reports, isEmpty);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(e.playing, isTrue);
    await h.advance(t);
    await _key(t, LogicalKeyboardKey.mediaPause);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(e.playing, isFalse, reason: '恢复窗口不能取消手动暂停');
  });

  testWidgets('投屏接管期间恢复窗口不打开本机，退出投屏后再接着播', (t) async {
    final tv = FakeTv();
    final h = _Harness()
      ..extra = [
        castDiscoveryFactoryProvider.overrideWithValue(
          () => FakeCastDiscovery([tv.renderer]),
        ),
        castControlFactoryProvider.overrideWithValue((_) => tv),
        castHostProvider.overrideWithValue((_) async => null),
      ];
    await h.open(t);
    await _key(t, LogicalKeyboardKey.select);
    await t.tap(find.byKey(const ValueKey('magnet-player-cast')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(ValueKey('cast-device-${tv.renderer.udn}')));
    await t.pumpAndSettle();
    expect(find.byType(CastControlScreen), findsOneWidget);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await t.pump();
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await t.pumpAndSettle();
    expect(h.engines.single.disposed, isTrue);
    expect(h.service.prepared, hasLength(1));
    await t.tap(find.byKey(const ValueKey('cast-exit')));
    await t.pumpAndSettle();
    expect(h.engines, hasLength(2));
  });

  testWidgets('电影：没有选集；倍速跟着播放器走；退出时暂停下载', (t) async {
    final h = _Harness();
    await h.open(t, media: _movie);
    expect(h.index.asked, [null]);
    expect(h.service.prepared, [(_a, null)]);
    await _key(t, LogicalKeyboardKey.select);
    expect(find.byKey(const ValueKey('magnet-player-next')), findsNothing);
    expect(find.byKey(const ValueKey('magnet-player-episodes')), findsNothing);
    await _key(t, LogicalKeyboardKey.contextMenu);
    await _pick(t, 'magnet-setting-speed');
    await _pick(t, 'magnet-speed-1.5');
    expect(h.engines.single.rates, [1.5]);
    expect(
      find.byWidgetPredicate((w) => w is SbRoundButton && w.tooltip == '退出播放'),
      findsOneWidget,
    );
    await t.tap(
      find.byWidgetPredicate((w) => w is SbRoundButton && w.tooltip == '退出播放'),
    );
    await t.pumpAndSettle();
    expect(find.text('打开磁力'), findsOneWidget);
    expect(h.service.released, [_a]);
    expect(h.engines.single.disposed, isTrue);
    expect(h.store.get('m2')?.kind, MediaKind.movie);
  });

  group('连续读取窗口', () {
    _Harness fragmented() => _Harness()
      ..timeouts = const MagnetPlayerTimeouts()
      ..service.now = const RqbitStats(
        state: 'live',
        livePeers: 2,
        downloadSpeed: 2.9 * 1024 * 1024,
      )
      ..service.pieces = (bytes: 49 << 20, ranges: [(0.0, .06), (.07, .50)]);

    StreamController<List<int>> read(_Harness h, int offset) {
      final source = StreamController<List<int>>();
      final sub = h.mapBody(offset, source.stream).listen(null);
      addTearDown(() => unawaited(sub.cancel()));
      return source;
    }

    testWidgets('控制栏隐藏时每次只补一个远端缺口；跳转、片尾探测和退出撤销旧窗口', (t) async {
      final h = fragmented();
      await h.open(t);
      final first = read(h, 10 << 20);
      await _seconds(t, 4);
      expect(h.service.probes.single.$1, 50 << 20);
      h.service.pieces = (bytes: 59 << 20, ranges: [(0.0, .06), (.07, .60)]);
      await _seconds(t, 4);
      expect(h.service.probes.first.$2.isCancelled, isTrue);
      expect(h.service.probes.last.$1, 60 << 20);
      final tail = read(h, _Service.length - 512);
      expect(h.service.probes.last.$2.isCancelled, isTrue);
      unawaited(tail.close());
      await t.pump();
      await _seconds(t, 1);
      expect(h.service.probes.last.$2.isCancelled, isFalse);
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pump(const Duration(milliseconds: 700));
      expect(h.engines.single.seeks, [_s(12)]);
      expect(h.service.probes.last.$2.isCancelled, isTrue);
      read(h, 6 << 20);
      first.add([1, 2, 3]);
      await _seconds(t, 3);
      expect(h.service.probes, hasLength(3), reason: '近处交给正文流，旧流数据不可抢回优先级');
      read(h, 9 << 20);
      await _seconds(t, 1);
      expect(h.service.probes.last.$2.isCancelled, isFalse);
      await _key(t, LogicalKeyboardKey.escape);
      if (h.service.released.isEmpty) await _key(t, LogicalKeyboardKey.escape);
      expect(h.service.probes.last.$2.isCancelled, isTrue);
      expect(h.service.released, [_a]);
    });

    testWidgets('分散缓存继续增长时，在连续缓冲耗尽前重排；播放时钟推进不能触发切源', (t) async {
      final h = fragmented();
      await h.open(t);
      final engine = h.engines.single;
      final body = read(h, (6 << 20) - 3)..add([1, 2, 3]);
      engine.buffered.add(_s(32));
      await t.pump();
      for (var second = 3; second <= 18; second++) {
        engine.positions.add(_s(second));
        if (second == 7) {
          h.service.pieces = (
            bytes: 54 << 20,
            ranges: [(0.0, .06), (.07, .55)],
          );
        }
        await _seconds(t, 1);
        if (second < 17) expect(h.service.requeues, isEmpty);
      }
      expect(h.service.requeues, [6 << 20]);
      engine.buffers.add(true);
      await _seconds(t, 10);
      body.add([4]);
      engine.buffers.add(false);
      engine.positions.add(_s(19));
      h.service.pieces = (bytes: 55 << 20, ranges: [(0.0, .55)]);
      await _seconds(t, 40);
      expect(h.service.requeues, [6 << 20]);
      expect(h.service.prepared, [(_a, 2)]);
      expect(h.index.outcomes, [(_a, 'started')]);
    });

    testWidgets('同一缺片不因其他片增长而续期；重排无效时按实际进度切源，片尾也不归零', (t) async {
      final h = fragmented();
      await h.open(t);
      final engine = h.engines.single;
      engine.positions.add(_s(2300));
      engine.buffers.add(true);
      read(h, (6 << 20) - 1).add([0]);
      await t.pump();
      await _seconds(t, 6);
      expect(_textHas('等待当前分片 6 秒'), findsOneWidget);
      h.service.pieces = (bytes: 74 << 20, ranges: [(0.0, .06), (.07, .75)]);
      await _seconds(t, 6);
      expect(h.service.requeues, [6 << 20]);
      await _seconds(t, 22);
      expect(h.service.prepared, [(_a, 2)]);
      h.service.pieces = (bytes: 99 << 20, ranges: [(0.0, .06), (.07, 1.0)]);
      await _seconds(t, 1);
      expect(h.service.requeues, [6 << 20]);
      expect(h.service.released, [_a]);
      expect(h.service.releaseReasons, [MagnetRelease.other]);
      expect(h.service.prepared.last, (_b, 2));
      expect(h.engines.last.starts.single, _s(2300));
      expect(h.index.outcomes, [(_a, 'started'), (_a, 'stalled')]);
      SbToast.current.value = null;
    });

    testWidgets('手选资源不抢切；遥控器暂停、恢复和收到新字节重新计时', (t) async {
      final h = fragmented();
      await h.open(t, preferred: _src(_a));
      final engine = h.engines.single;
      final body = read(h, 6 << 20);
      engine.buffers.add(true);
      await _seconds(t, 8);
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPause);
      await _seconds(t, 65);
      expect(h.service.requeues, isEmpty);
      await t.sendKeyEvent(LogicalKeyboardKey.mediaPlay);
      await _seconds(t, 36);
      expect(h.service.requeues, [6 << 20]);
      expect(h.service.released, isEmpty);
      body.add([42]);
      await _seconds(t, 26);
      expect(h.service.released, isEmpty);
      expect(h.service.requeues, hasLength(1));
      engine.buffers.add(false);
      await t.pump();
      await _key(t, LogicalKeyboardKey.escape);
      expect(find.text('打开磁力'), findsOneWidget);
      SbToast.current.value = null;
    });

    testWidgets('只剩一条资源且缺片始终取不到，给出明确原因，确认键可原位重试', (t) async {
      final h = fragmented();
      await h.open(t, episode: 3);
      read(h, 6 << 20);
      h.engines.single.buffers.add(true);
      await _seconds(t, 60);
      await t.pumpAndSettle();
      expect(_textHas('当前播放位置的分片等了 60 秒'), findsOneWidget);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'magnetPlayer:retry',
      );
      await _key(t, LogicalKeyboardKey.select);
      expect(h.service.prepared, [(_c, 3), (_c, 3)]);
      expect(h.engines.last.starts.single, _s(2));
      SbToast.current.value = null;
    });
  });

  testWidgets('进度条：遥控器按住预览、松手才跳；鼠标悬停看时间、点哪跳哪、拖动松手才跳', (t) async {
    final h = _Harness();
    await h.open(t, media: _movie);
    final e = h.engines.single;
    final at = e.starts.single + _s(2);
    String? focus() => FocusManager.instance.primaryFocus?.debugLabel;

    // 控件隐藏时按住右键：唤出控件、焦点到进度条，只移动预览点
    await t.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    await t.sendKeyRepeatEvent(LogicalKeyboardKey.arrowRight);
    await t.pump();
    expect(focus(), 'magnetPlayer:seek');
    expect(find.text('前进 0:20'), findsOneWidget);
    expect(e.seeks, isEmpty);
    await t.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await t.pump(const Duration(milliseconds: 700));
    expect(e.seeks.single, at + _s(20));
    await t.pumpAndSettle();

    // 鼠标悬停：气泡显示那一点的时间（40 分钟的片子，正中间是 20:00）
    final rect = t.getRect(find.byType(PlayerSeekBar));
    Offset x(double f) => Offset(rect.left + rect.width * f, rect.center.dy);
    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: x(.5) - const Offset(0, 300));
    await mouse.moveTo(x(.5));
    await t.pump();
    expect(find.text('20:00'), findsOneWidget);
    expect(e.seeks.length, 1, reason: '悬停不跳转');
    await mouse.moveTo(x(.5) - const Offset(0, 300));
    await t.pumpAndSettle();
    expect(find.text('20:00'), findsNothing);

    // 点哪跳哪
    await mouse.moveTo(x(.75));
    await mouse.down(x(.75));
    await mouse.up();
    await t.pump();
    expect(e.seeks.last, const Duration(minutes: 30));

    // 拖动时只预览，松手才跳转
    await mouse.down(x(.25));
    await t.pump();
    await mouse.moveTo(x(.4));
    await t.pump();
    await mouse.moveTo(x(.5));
    await t.pump();
    expect(e.seeks.length, 2);
    expect(find.text('20:00'), findsOneWidget);
    await mouse.up();
    await t.pump();
    expect(e.seeks.length, 3);
    expect(e.seeks.last, const Duration(minutes: 20));
    await mouse.removePointer();
    await t.pumpAndSettle();
  });

  group('换资源', () {
    MagnetPrepareException noMeta() => const MagnetPrepareException(
      MagnetPrepareFailure.noMetadata,
      '等了 90 秒还没取到元数据',
    );

    testWidgets('自动选源取元数据等 30 秒后切换，最后一条继续等，提前放弃不报失败', (t) async {
      final h = _Harness()..service.gate = Completer();
      await h.open(t, start: false);
      await _seconds(t, 29);
      expect(h.service.prepared, [(_a, 2)]);
      await _seconds(t, 32);
      expect(h.service.prepared, [(_a, 2), (_b, 2)]);
      expect(h.index.outcomes, isEmpty);
      h.service.gate!.complete();
      await t.pumpAndSettle();
      await h.advance(t);
      expect(h.index.outcomes, [(_b, 'started')]);
    });

    testWidgets('手选资源不提前放弃，等待时遥控器仍能返回', (t) async {
      final h = _Harness()..service.gate = Completer();
      await h.open(t, preferred: _src(_b), start: false);
      await _seconds(t, 31);
      expect(h.service.prepared, [(_b, 2)]);
      await _key(t, LogicalKeyboardKey.escape);
      h.service.gate!.complete();
      await t.pumpAndSettle();
      expect(find.text('打开磁力'), findsOneWidget);
      expect(h.index.outcomes, isEmpty);
    });

    testWidgets('校验缓存不抢切，校验结束后连续 20 秒无节点才切换', (t) async {
      final h = _Harness()
        ..timeouts = const MagnetPlayerTimeouts()
        ..service.now = const RqbitStats(state: 'initializing')
        ..setupEngine = (e) => e.sendMetadata = false;
      await h.open(t, start: false);
      await _seconds(t, 22);
      h.service.now = const RqbitStats(state: 'live', livePeers: 0);
      await _seconds(t, 19);
      expect(h.service.prepared, [(_a, 2)]);
      await _seconds(t, 1);
      await t.pumpAndSettle();
      expect(h.service.prepared, [(_a, 2), (_b, 2)]);
      expect(h.service.released, [_a]);
      expect(h.index.outcomes, isEmpty);
    });

    testWidgets('持续高速下载但读不到视频信息，自动选源 45 秒换下一条并停止旧预读', (t) async {
      final h = _Harness()
        ..timeouts = const MagnetPlayerTimeouts()
        ..setupEngine = (e) => e.sendMetadata = false;
      await h.open(t, start: false);
      for (var i = 1; i <= 44; i++) {
        h.service.now = RqbitStats(
          state: 'live',
          livePeers: 36,
          downloadSpeed: 10.2 * 1024 * 1024,
          fileProgress: [i << 20],
        );
        await _seconds(t, 1);
      }
      expect(h.service.prepared, [(_a, 2)]);
      expect(_textHas('已等 44 秒'), findsOneWidget);
      expect(_textHas('已缓存 44 MB / 100 MB（44%）'), findsOneWidget);
      expect(_textHas('已缓冲'), findsNothing);
      await _seconds(t, 1);
      await t.pumpAndSettle();
      expect(h.service.prepared, [(_a, 2), (_b, 2)]);
      expect(h.service.priming, [_b]);
      expect(h.service.released, [_a]);
      expect(h.index.outcomes, isEmpty);
      await _key(t, LogicalKeyboardKey.escape);
      expect(h.service.priming, isEmpty);
      SbToast.current.value = null;
    });

    testWidgets('已下载完、拿到时长但没有首帧：后台和校验不计时，超时后遥控器可重试', (t) async {
      final h = _Harness()
        ..service.now = const RqbitStats(state: 'initializing');
      h.index.sources[2] = [_src(_a)];
      await h.open(t, start: false);
      await _seconds(t, 15);
      h.service.now = const RqbitStats(
        state: 'live',
        fileProgress: [_Service.length],
      );
      await _seconds(t, 5);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      await _seconds(t, 15);
      t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _seconds(t, 6);
      expect(_textHas('已缓存 100 MB / 100 MB（100%）'), findsOneWidget);
      expect(_textHas('正在等待首帧 · 已等 11 秒'), findsOneWidget);
      await _seconds(t, 1);
      await t.pumpAndSettle();
      expect(_textHas('已等 12 秒仍未开始播放'), findsOneWidget);
      expect(h.index.outcomes, [(_a, 'stalled')]);
      expect(h.service.released, [_a]);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'magnetPlayer:retry',
      );
      await _key(t, LogicalKeyboardKey.select);
      expect(h.service.prepared, [(_a, 2), (_a, 2)]);
      await h.advance(t);
      await _seconds(t, 13);
      expect(h.index.outcomes.last, (_a, 'started'));
      expect(find.text('无法播放这条资源'), findsNothing);
    });

    testWidgets('手选资源开流未返回：超时不抢走选源焦点，方向键和确认键仍可换源', (t) async {
      final opening = Completer<void>();
      final h = _Harness()..setupEngine = (e) => e.pendingOpen = opening;
      await h.open(t, preferred: _src(_a), start: false);
      h.setupEngine = null;
      for (var i = 1; i <= 11; i++) {
        h.service.now = RqbitStats(state: 'live', fileProgress: [i << 20]);
        await _seconds(t, 1);
      }
      await _key(t, LogicalKeyboardKey.contextMenu);
      await _key(t, LogicalKeyboardKey.arrowDown);
      await _seconds(t, 2);
      expect(h.service.released, isEmpty);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'magnetPlayerSource:1',
      );
      await _key(t, LogicalKeyboardKey.select);
      await t.pump(const Duration(milliseconds: 200));
      await t.pumpAndSettle();
      expect(h.service.released, [_a]);
      expect(h.service.prepared.last, (_b, 2));
      opening.complete();
      await h.advance(t);
      expect(h.index.outcomes, [(_b, 'started')]);
    });

    testWidgets('起播前资源不行自动换下一条；回传每条的结果和起播用时', (t) async {
      final h = _Harness();
      h.service.failures[_a] = noMeta();
      await h.open(t);
      expect(h.service.prepared, [(_a, 2), (_b, 2)]);
      expect(SbToast.current.value?.message, '这条资源没取到元数据，换下一条试试');
      expect(find.text('正在打开磁力资源'), findsNothing);
      await t.pump();
      expect(h.index.outcomes, [(_a, 'no_metadata'), (_b, 'started')]);
      final started = h.index.reports.last;
      expect(started.startupMs, isNotNull);
      expect(started.fileIndex, 0);
      expect(started.appVersion, '9.9.9');
      expect(started.toJson()['engine'], 'rqbit');
      SbToast.current.value = null;
    });

    testWidgets('一轮最多自动试 3 条；错误页换资源能看到每条的情况，选没试过的那条', (t) async {
      final h = _Harness();
      final d = 'd' * 40;
      h.index.sources[2] = [_src(_a), _src(_b), _src(_c), _src(d, '4K')];
      for (final hash in [_a, _b, _c]) {
        h.service.failures[hash] = noMeta();
      }
      await h.open(t, start: false);
      expect(h.service.prepared.map((p) => p.$1), [_a, _b, _c]);
      expect(find.text('无法播放这条资源'), findsOneWidget);
      expect(find.text('换资源'), findsOneWidget);

      await t.tap(find.text('换资源'));
      await t.pumpAndSettle();
      expect(_textHas('不行：没取到元数据'), findsNWidgets(3));
      expect(_textHas('没试过'), findsOneWidget);
      await _pick(t, 'magnet-source-3');
      expect(h.service.prepared.last, (d, 2));
      await h.advance(t);
      expect(find.text('无法播放这条资源'), findsNothing);
      SbToast.current.value = null;
    });

    testWidgets('引擎出错不换资源，直接停在错误页', (t) async {
      final h = _Harness();
      h.service.failures[_a] = const MagnetPrepareException(
        MagnetPrepareFailure.engine,
        '这个安装包缺少磁力播放组件',
      );
      await h.open(t, start: false);
      expect(h.service.prepared, [(_a, 2)]);
      expect(_textHas('缺少磁力播放组件'), findsOneWidget);
      expect(h.index.reports, isEmpty);
    });

    testWidgets('起播前解码失败也换下一条，报 decode_error', (t) async {
      final h = _Harness()..setupEngine = (e) => e.sendMetadata = false;
      await h.open(t, start: false);
      h.engines.single.errors.add('bad');
      await t.pumpAndSettle();
      expect(h.service.prepared, [(_a, 2), (_b, 2)]);
      expect(h.index.outcomes, [(_a, 'decode_error')]);
      SbToast.current.value = null;
    });

    testWidgets('有音轨但本机放不出来：只提示，不告诉索引没有声音', (t) async {
      final h = _Harness();
      await h.open(t);
      final e = h.engines.single;
      e.audioStatus.add(AudioStatus.undecodable);
      await t.pump();
      expect(SbToast.current.value?.message, '本机放不出这条资源的声音，可以按菜单键换资源');
      e.audioList.add(const [
        AudioChoice(id: 'a1', label: 'TrueHD'),
        AudioChoice(id: 'a2', label: 'AC3'),
      ]);
      await t.pump();
      e.audioStatus.add(AudioStatus.undecodable);
      await t.pump();
      expect(SbToast.current.value?.message, '这条音轨放不出声音，可以按菜单键换音轨');
      e.audioStatus.add(AudioStatus.deviceFailed);
      await t.pump();
      expect(SbToast.current.value?.message, '系统的声音输出打不开，请检查音频设备');
      expect(h.index.outcomes, [(_a, 'started')]);
      SbToast.current.value = null;
      await _key(t, LogicalKeyboardKey.escape);
    });

    testWidgets('播放中换资源：从当前位置接着播；卡住、没声音只提示', (t) async {
      final h = _Harness();
      await h.open(t);
      final e = h.engines.single;
      // 没有音轨
      e.audioStatus.add(AudioStatus.missing);
      await t.pump();
      expect(SbToast.current.value?.message, '这条资源没有声音，可以按菜单键换资源');
      // 卡住 3 秒
      e.buffers.add(true);
      await _seconds(t, 3);
      expect(SbToast.current.value?.message, '下载太慢，卡住了：可以按菜单键换资源');
      expect(h.index.outcomes, [
        (_a, 'started'),
        (_a, 'no_audio'),
        (_a, 'stalled'),
      ]);
      e.buffers.add(false);
      await t.pump();
      for (final second in [3, 4, 5, 6]) {
        e.positions.add(_s(second));
      }
      await t.pump();

      await _key(t, LogicalKeyboardKey.select);
      await t.tap(find.byKey(const ValueKey('magnet-player-sources')));
      await t.pumpAndSettle();
      expect(_textHas('正在播放'), findsOneWidget);
      await _pick(t, 'magnet-source-1');
      expect(h.service.prepared.last, (_b, 2));
      expect(h.service.released, [_a]);
      expect(h.engines.last.starts.last, _s(6));
      expect(h.store.get('m1:1:2')!.source, _a);
      await h.advance(t);
      expect(h.index.outcomes.last, (_b, 'started'));
      SbToast.current.value = null;
    });

    testWidgets('还在打开时菜单键直接换资源', (t) async {
      final h = _Harness()..service.gate = Completer();
      await h.open(t, start: false);
      await _key(t, LogicalKeyboardKey.contextMenu);
      expect(_textHas('正在打开'), findsWidgets);
      await _pick(t, 'magnet-source-1');
      h.service.gate!.complete();
      await t.pumpAndSettle();
      expect(h.service.prepared, [(_a, 2), (_b, 2)]);
      // 打开中的那条还没拿到流：取消后由服务自己收掉，播放器不 release
      expect(h.service.released, isEmpty);
      await h.advance(t);
      expect(h.index.outcomes, [(_b, 'started')]);
    });
  });
}

Object? tester(WidgetTester t) => t.takeException();
