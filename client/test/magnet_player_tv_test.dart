import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/magnet/magnet_cache.dart';
import 'package:streambox/data/magnet/magnet_index_api.dart';
import 'package:streambox/data/magnet/magnet_models.dart';
import 'package:streambox/data/magnet/magnet_progress_store.dart';
import 'package:streambox/data/magnet/magnet_providers.dart';
import 'package:streambox/data/magnet/magnet_stream_service.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_client.dart';
import 'package:streambox/data/magnet/rqbit/rqbit_process.dart';
import 'package:streambox/features/home/providers/categories_provider.dart';
import 'package:streambox/features/magnet/magnet_detail_rows.dart';
import 'package:streambox/features/magnet/magnet_player_screen.dart';
import 'package:streambox/features/player/engine/video_engine.dart';
import 'package:streambox/ui/appearance.dart';
import 'package:streambox/ui/controls.dart';

import 'support/fake_live.dart';
import 'support/sb_harness.dart';

Duration _s(int seconds) => Duration(seconds: seconds);
final _a = 'a' * 40, _b = 'b' * 40, _c = 'c' * 40;
final _loopback = Uri.parse('http://127.0.0.1:12345/session');
const _show = MagnetMedia(id: 'm1', title: '某剧', movie: false);
const _movie = MagnetMedia(id: 'm2', title: '某电影', movie: true);
const _eps = [
  MagnetEpisode(episode: 1, sources: 2, best: '1080P'),
  MagnetEpisode(episode: 2, sources: 2, best: '1080P'),
  MagnetEpisode(episode: 3, sources: 1, best: '720P'),
];

MagnetSource _src(String hash, [String resolution = '1080P']) => MagnetSource(
  infoHash: hash,
  magnet: 'magnet:?xt=urn:btih:$hash',
  title: 'Show.$resolution',
  resolution: resolution,
  group: '组${hash[0]}',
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
  Object? error;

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
  final released = <String>[];
  Completer<void>? gate;
  final failures = <String, MagnetPrepareException>{};
  RqbitStats now = const RqbitStats(state: 'live', fileProgress: [0]);

  static const length = 100 << 20;

  @override
  Future<MagnetStream> prepare(
    MagnetSource source, {
    int? season,
    int? episode,
    void Function(MagnetPrepareStage stage)? onStage,
    CancelToken? cancel,
  }) async {
    prepared.add((source.infoHash, episode));
    onStage?.call(MagnetPrepareStage.engine);
    onStage?.call(MagnetPrepareStage.metadata);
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
      fileIndex: 0,
      filePath: 'Show/E0${episode ?? 0}.mkv',
      fileLength: length,
      endpoint: RqbitEndpoint(base: base, authorization: 'Basic secret'),
      media: base.resolve('torrents/${source.infoHash}/stream/0'),
    );
  }

  @override
  Future<RqbitStats> stats(MagnetStream stream) async => now;

  @override
  Future<void> release(MagnetStream stream) async =>
      released.add(stream.infoHash);
}

class _Settings extends FakeLiveSettings {
  @override
  bool autoNext = true;
}

class _Engine extends FakeLiveEngine implements AudioTrackControl {
  final subtitleList = StreamController<List<SubtitleChoice>>.broadcast();
  final audioList = StreamController<List<AudioChoice>>.broadcast();
  final currentAudio = StreamController<AudioChoice?>.broadcast();
  final durations = StreamController<Duration>.broadcast();
  final completed = StreamController<bool>.broadcast();
  final seeks = <Duration>[];
  final starts = <Duration>[];
  final rates = <double>[];
  bool sendMetadata = true;

  @override
  Stream<List<SubtitleChoice>> get subtitlesStream => subtitleList.stream;
  @override
  Stream<List<AudioChoice>> get audioTracksStream => audioList.stream;
  @override
  Stream<AudioChoice?> get currentAudioStream => currentAudio.stream;
  @override
  Stream<Duration> get durationStream => durations.stream;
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
    await completed.close();
  }
}

class _Harness {
  final index = _Index();
  final service = _Service();
  final store = MagnetProgressStore.memory();
  final settings = _Settings();
  final engines = <_Engine>[];
  final relays = <(Uri, Uri, Map<String, String>)>[];
  var closedRelays = 0;
  void Function(_Engine engine)? setupEngine;

  Future<void> open(
    WidgetTester t, {
    MagnetMedia media = _show,
    int? episode = 2,
    MagnetSource? preferred,
    bool start = true,
  }) async {
    useTvScreen(t);
    final request = MagnetPlayRequest(
      media: media,
      displayTitle: media.title,
      season: media.movie ? null : 1,
      episode: media.movie ? null : episode,
      episodes: media.movie ? const [] : _eps,
      preferred: preferred,
    );
    await t.pumpWidget(
      ProviderScope(
        overrides: [
          // 关掉动效：起播进度环按真实步骤走，不让 pumpAndSettle 把假时钟推过超时
          coverResolverProvider.overrideWithValue(SbNoCover()),
          appearanceProvider.overrideWith(
            (ref) => AppearanceNotifier(null)..setReduceMotion(true),
          ),
          magnetIndexApiProvider.overrideWithValue(index),
          magnetStreamServiceProvider.overrideWithValue(service),
          magnetProgressStoreProvider.overrideWith((_) => store),
          playerSettingsStorageProvider.overrideWithValue(settings),
          magnetPlayerRelayProvider.overrideWithValue((
            base,
            media,
            headers,
          ) async {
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
        ],
        child: sbTestApp(
          home: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => MagnetPlayerScreen(
                      request: request,
                      timeouts: const MagnetPlayerTimeouts(
                        noPeers: 5,
                        firstFrame: 8,
                      ),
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
  testWidgets('起播：查资源、等元数据、连节点、缓冲百分比，开播后收起；中转带认证、播放器只拿令牌地址', (t) async {
    final h = _Harness()
      ..service.gate = Completer()
      ..setupEngine = (e) => e.sendMetadata = false;
    await h.open(t, start: false);
    expect(find.text('正在打开磁力资源'), findsOneWidget);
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
    expect(_textHas('正在连接节点'), findsOneWidget);

    h.service.now = const RqbitStats(
      state: 'live',
      fileProgress: [4 << 20],
      livePeers: 5,
      downloadSpeed: 2.5 * 1024 * 1024,
    );
    await _seconds(t, 1);
    expect(_textHas('正在缓冲 50% · 5 个节点 · 2.5 MB/s'), findsOneWidget);

    h.engines.single.durations.add(const Duration(minutes: 40));
    await t.pumpAndSettle();
    expect(_textHas('即将开始播放'), findsOneWidget);
    await h.advance(t);
    expect(find.text('正在打开磁力资源'), findsNothing);
    expect(tester(t), isNull);
  });

  testWidgets('先试挑好的资源；没挑时先试上次播的那条，从上次的位置接着播', (t) async {
    final h = _Harness();
    await h.store.save(
      'm1',
      1,
      2,
      MagnetProgress(
        positionMs: 90000,
        durationMs: 2400000,
        updatedAt: DateTime(2026),
        infoHash: _b,
      ),
    );
    await h.open(t);
    expect(h.service.prepared, [(_b, 2)]);
    expect(h.engines.single.starts, [_s(90)]);
    await _key(t, LogicalKeyboardKey.escape);
    expect(find.text('打开磁力'), findsOneWidget);

    final again = _Harness();
    await again.open(t, preferred: _src(_c));
    expect(again.service.prepared, [(_c, 2)]);
  });

  testWidgets('连不上节点、下载停住：报原因，重试同一条', (t) async {
    final h = _Harness()..setupEngine = (e) => e.sendMetadata = false;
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

    h.index.error = null;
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
    final saved = h.store.get('m1', 1, 2)!;
    expect(saved.infoHash, _a);
    expect(saved.positionMs, greaterThan(0));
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
    expect(tester(t), isNull);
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
    expect(h.store.get('m2', null, null), isNotNull);
  });
}

Object? tester(WidgetTester t) => t.takeException();
