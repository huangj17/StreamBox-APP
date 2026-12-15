import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'magnet_cache.dart';
import 'magnet_file_pick.dart';
import 'magnet_link.dart';
import 'magnet_models.dart';
import 'magnet_pieces.dart';
import 'rqbit/rqbit_client.dart';
import 'rqbit/rqbit_process.dart';

/// 准备一条资源时走到了哪一步
enum MagnetPrepareStage {
  /// 启动磁力引擎
  engine,

  /// 从节点取元数据（文件列表）
  metadata,

  /// 元数据已就绪，正在校验本机已有分片。
  checking,
}

/// 为什么这条资源播不了（播放器据此决定换下一条、回传什么结果）
enum MagnetPrepareFailure {
  /// 磁力链接无效
  badLink,

  /// 等不到元数据
  noMetadata,

  /// 种子里没有这一集 / 没有能播的视频
  noFile,

  /// 只有光盘结构
  disc,

  /// 磁力引擎回了错误（这条资源它处理不了）
  rejected,

  /// 引擎本身出了问题（没有组件、启动失败）：换资源也没用
  engine,
}

class MagnetPrepareException implements Exception {
  const MagnetPrepareException(this.kind, this.message);

  final MagnetPrepareFailure kind;

  /// 可以直接给用户看
  final String message;

  @override
  String toString() => 'MagnetPrepareException(${kind.name}, $message)';
}

/// 准备好的一条流：rqbit 上的地址和认证（交给 `PrivateRelay`，播放器只看到
/// 本机令牌地址）
class MagnetStream {
  const MagnetStream({
    required this.infoHash,
    required this.fileIndex,
    required this.filePath,
    required this.fileLength,
    required this.endpoint,
    required this.media,
    this.pieceLayout,
  });

  final String infoHash;
  final int fileIndex;
  final String filePath;
  final int fileLength;
  final RqbitEndpoint endpoint;
  final Future<MagnetPieceLayout?>? pieceLayout;

  /// `http://127.0.0.1:<端口>/torrents/<hash>/stream/<文件>`
  final Uri media;

  Map<String, String> get headers => {'authorization': endpoint.authorization};

  String get extension => filePath.split('.').last.toLowerCase();
  bool get matroska => extension == 'mkv' || extension == 'webm';

  static const _headerBytes = 256 << 10, _indexBytes = 1 << 20;

  bool isPayloadOffset(int offset) =>
      offset >= _headerBytes && offset < fileLength - _indexBytes;
}

/// 只有正常播完才自动清理。主动退出和切换、失败、取消、投屏交接都要保留。
enum MagnetRelease { other, stopped, completed }

/// 同一下载可能同时被本机播放、投屏和下一集的准备流程持有。
class _TorrentUse {
  final streams = Set<MagnetStream>.identity();
  final pendingRemoval = <int, String>{};
  int preparing = 0;
  int generation = 0;
  RqbitClient? client;
  List<String>? resumePeers;

  bool get busy => preparing != 0 || streams.isNotEmpty;
}

/// 把索引给的一条资源变成可以播的流：启动引擎、取元数据、挑文件、只下载这一个
/// 文件；播完暂停并按缓存上限淘汰；没有在播的 10 分钟后关掉引擎（不一直做种）。
class MagnetStreamService {
  MagnetStreamService({
    required this.engine,
    required this.cache,
    required this.cacheLimit,
    this.deleteAfterPlayback,
    RqbitClient Function(RqbitEndpoint endpoint)? client,
    this.metadataTimeout = const Duration(seconds: 90),
    this.initializationTimeout = const Duration(minutes: 2),
    this.idleShutdown = const Duration(minutes: 10),
  }) : _client = client ?? RqbitClient.new;

  final MagnetEngine engine;
  final MagnetCache cache;

  /// 缓存上限（字节），淘汰时读（设置里随时会改）
  final int Function() cacheLimit;
  final bool Function()? deleteAfterPlayback;
  final Duration metadataTimeout;
  final Duration initializationTimeout;
  final Duration idleShutdown;
  final RqbitClient Function(RqbitEndpoint) _client;

  final _uses = <String, _TorrentUse>{};
  final _writes = <String, Future<void>>{};
  Future<void> _maintenance = Future.value();
  Timer? _eviction;
  bool _disposed = false;

  /// 最近放手的种子：淘汰时也留着（刚看到一半，马上可能接着看）
  String? _lastReleased;
  RqbitClient? _rq;
  RqbitEndpoint? _rqFor;
  Timer? _idle;

  RqbitClient _clientFor(RqbitEndpoint ep) {
    if (_rq == null || !identical(_rqFor, ep)) {
      _rq = _client(ep);
      _rqFor = ep;
    }
    return _rq!;
  }

  /// 正在播放的种子
  Set<String> get active => {
    for (final entry in _uses.entries)
      if (entry.value.streams.isNotEmpty) entry.key,
  };

  // 对同一目录的写入、暂停、forget 和删除排队。prepare 先占位，再等已经发出的
  // 操作结束；耗时的 stats、元数据请求和缓存扫描都不持有这个队列。
  Future<void> _write(String hash, Future<void> Function() action) {
    final previous = _writes[hash];
    late final Future<void> next;
    next = Future<void>.value(previous).then((_) => action()).whenComplete(() {
      if (identical(_writes[hash], next)) _writes.remove(hash);
    });
    _writes[hash] = next;
    return next;
  }

  /// 磁力详情页打开时先把引擎启动起来：DHT 先连上，点播放时少等一步。
  /// 没有在播的照样 [idleShutdown] 后关掉；启动失败不管（播放时会再试、再报错）。
  Future<void> warmUp() async {
    if (!engine.available) return;
    try {
      await engine.ensureStarted();
    } catch (_) {
      return;
    }
    _scheduleIdle();
  }

  /// 准备 [source] 的这一集（电影 [episode] 为 null）。失败抛
  /// [MagnetPrepareException]；[cancel] 取消时抛 `DioException`（cancel）。
  ///
  /// 本机还没有这个种子的种子文件时先试 [torrentFile]（索引存下的）：拿到了
  /// 就不用等节点给元数据；拿不到、和这条资源对不上时照常用磁力。
  Future<MagnetStream> prepare(
    MagnetSource source, {
    int? season,
    int? episode,
    void Function(MagnetPrepareStage stage)? onStage,
    CancelToken? cancel,
    Future<Uint8List?> Function()? torrentFile,
  }) async {
    final hash = source.infoHash.toLowerCase();
    final magnet = MagnetLink.sanitize(source.magnet, hash);
    if (magnet == null) {
      throw const MagnetPrepareException(
        MagnetPrepareFailure.badLink,
        '这条资源的磁力链接无效',
      );
    }
    if (source.disc) {
      throw const MagnetPrepareException(
        MagnetPrepareFailure.disc,
        '这条资源是光盘原盘，没法边下边播',
      );
    }
    // 链接本身不行时上面直接抛：空闲关引擎的计时不受影响
    _idle?.cancel();
    final use = _uses.putIfAbsent(hash, _TorrentUse.new);
    use.preparing++;
    use.generation++;
    _strays.remove(hash)?.cancel();
    try {
      onStage?.call(MagnetPrepareStage.engine);
      final RqbitEndpoint ep;
      try {
        ep = await engine.ensureStarted();
      } on MagnetEngineException catch (e) {
        throw MagnetPrepareException(MagnetPrepareFailure.engine, e.message);
      }
      final client = _clientFor(ep);
      await _writes[hash];
      _checkCancel(cancel);
      final folder = await cache.folderFor(hash);
      final local = await cache.torrentFile(hash);
      onStage?.call(MagnetPrepareStage.metadata);
      var cached = local ?? await _fromIndex(torrentFile);
      _checkCancel(cancel);

      var hint = source.file;
      RqbitTorrent? hinted;
      if (cached == null && hint != null) {
        // 索引已经知道是哪个文件：直接添加，只下这个文件
        use.client = client;
        try {
          hinted = await _add(
            client,
            magnet: magnet,
            folder: folder.path,
            onlyFile: hint.index,
            cancel: cancel,
          );
        } on MagnetPrepareException catch (e) {
          // rqbit 不认这个文件序号（索引算序号时没算填充文件之类）：
          // 不用这个提示，退回先列文件再挑
          if (e.kind != MagnetPrepareFailure.rejected) rethrow;
          hint = null;
        }
      }
      final RqbitTorrent torrent;
      final int pick;
      if (hinted != null) {
        torrent = hinted;
        pick = _pick(torrent.files, hint, season, episode);
      } else {
        Future<RqbitTorrent> listFiles() => _add(
          client,
          magnet: cached == null ? magnet : null,
          torrent: cached,
          listOnly: true,
          cancel: cancel,
        );

        // 先核对本机 / 索引的种子。纯磁力只向节点解析一次，列文件和正式
        // 添加共用这份种子；旧引擎才需要第二次把磁力连同已知节点交给它。
        var listed = cached == null ? null : await listFiles();
        if (listed == null || listed.infoHash != hash) {
          try {
            cached = await client.resolveMagnet(
              magnet,
              timeout: metadataTimeout,
              cancel: cancel,
            );
          } on RqbitException catch (e) {
            throw _failure(e);
          }
          _checkCancel(cancel);
          listed = await listFiles();
          if (listed.infoHash != hash) {
            throw const MagnetPrepareException(
              MagnetPrepareFailure.rejected,
              '取到的种子与磁力链接不匹配',
            );
          }
        }
        pick = _pick(listed.files, hint, season, episode);
        use.client = client;
        torrent = await _add(
          client,
          magnet: cached == null ? magnet : null,
          torrent: cached,
          folder: folder.path,
          onlyFile: pick,
          initialPeers: listed.seenPeers,
          cancel: cancel,
        );
      }
      if (pick >= torrent.files.length) {
        throw const MagnetPrepareException(
          MagnetPrepareFailure.noFile,
          '这条资源的文件列表对不上',
        );
      }
      final file = torrent.files[pick];
      await _activate(
        client,
        hash,
        pick,
        select: !torrent.selectsOnly(pick),
        onStage: onStage,
        cancel: cancel,
      );
      _checkCancel(cancel);

      // 和缓存写入复用同一份种子，不为绘制分片延迟开流。文件偏移包括填充文件。
      final metadata = cached == null
          ? client.metadata(hash)
          : Future.value(cached);
      final layout = metadata.then<MagnetPieceLayout?>(
        (bytes) => MagnetPieceLayout.fromTorrent(
          bytes,
          offset: torrent.files.take(pick).fold<int>(0, (n, f) => n + f.length),
          length: file.length,
          total: torrent.files.fold<int>(0, (n, f) => n + f.length),
        ),
        onError: (Object _) => null,
      );
      final stream = MagnetStream(
        infoHash: hash,
        fileIndex: pick,
        filePath: file.path,
        fileLength: file.length,
        endpoint: ep,
        media: client.streamUri(hash, pick),
        pieceLayout: layout,
      );
      // 新会话重新使用了同一个文件，旧会话的删除请求失效。
      use.pendingRemoval.remove(pick);
      use.streams.add(stream);
      unawaited(_write(hash, () => cache.touch(hash)));
      if (local == null || !identical(local, cached)) {
        unawaited(
          _quietly(() async {
            final bytes = await metadata;
            // 网络请求回来时，缓存可能已被清空，不能重新创建已删的目录。
            if (identical(_uses[hash], use)) {
              await _write(hash, () => cache.saveTorrentFile(hash, bytes));
            }
          }),
        );
      }
      return stream;
    } finally {
      use.preparing--;
      if (!use.busy) {
        // 最后一个准备请求失败或取消。即使它尚未 add，也可能接手了上一集的下载。
        unawaited(_finish(hash, use, failed: true));
      }
    }
  }

  /// add 返回文件列表时，磁盘校验可能还未完成。此时 rqbit 允许恢复校验，
  /// 但拒绝 update_only_files。等待不占用同一哈希的写队列，也不消耗元数据时限。
  Future<void> _activate(
    RqbitClient client,
    String hash,
    int pick, {
    required bool select,
    required void Function(MagnetPrepareStage)? onStage,
    required CancelToken? cancel,
  }) async {
    final clock = Stopwatch()..start();
    var checking = false;
    var resumedCheck = false;
    try {
      while (true) {
        _checkCancel(cancel);
        if (checking && clock.elapsed >= initializationTimeout) {
          throw const MagnetPrepareException(
            MagnetPrepareFailure.engine,
            '校验本机缓存超时，请重试。',
          );
        }
        final stats = await client.stats(hash, cancel: cancel);
        _checkCancel(cancel);
        if (stats.state == 'error') {
          throw const MagnetPrepareException(
            MagnetPrepareFailure.engine,
            '磁力引擎校验缓存失败，请重试。',
          );
        }
        if (!stats.initializing) {
          try {
            if (select) await client.selectFiles(hash, [pick], cancel: cancel);
            if (stats.state == 'paused') {
              await client.start(hash, cancel: cancel);
            }
            return;
          } on RqbitException catch (e) {
            // 查询状态和提交选择之间仍可能发生状态切换。只重试这个明确的冲突。
            if (!e.initializingConflict) rethrow;
          }
        } else if (stats.initializingPaused && !resumedCheck) {
          await client.start(hash, cancel: cancel);
          resumedCheck = true;
        }
        if (!checking) {
          checking = true;
          onStage?.call(MagnetPrepareStage.checking);
        }
        _checkCancel(cancel);
        await Future<void>.delayed(const Duration(milliseconds: 250));
      }
    } on RqbitException catch (e) {
      if (e.timeout) {
        throw const MagnetPrepareException(
          MagnetPrepareFailure.engine,
          '磁力引擎准备播放超时，请重试。',
        );
      }
      throw _failure(e);
    }
  }

  final _strays = <String, Timer>{};

  /// 添加超时或取消时，rqbit 可能还在后台取元数据，取到后照样把种子加进来
  /// 开始下载：3 分钟内每 5 秒看一眼，出现了就暂停（这时没有在播它）
  void _pauseLater(RqbitClient client, String hash) {
    _strays.remove(hash)?.cancel();
    var left = 36;
    late final Timer timer;
    void stop() {
      timer.cancel();
      if (identical(_strays[hash], timer)) _strays.remove(hash);
    }

    timer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (--left < 0 || !engine.running || _uses.containsKey(hash)) {
        stop();
        return;
      }
      try {
        final present = (await client.list()).contains(hash);
        // 等回应时又开始播它了（计时已取消）：不动
        if (!present || !timer.isActive || _uses.containsKey(hash)) return;
        stop();
        await _write(hash, () async {
          if (!_uses.containsKey(hash)) {
            await _quietly(() => client.pause(hash));
          }
        });
      } catch (_) {}
    });
    _strays[hash] = timer;
  }

  /// rqbit 的报错：超时 = 没取到元数据；它回了错误码 = 这条资源它处理不了；
  /// 连不上 = 引擎出了问题
  MagnetPrepareException _failure(RqbitException e) {
    if (e.timeout) {
      return MagnetPrepareException(
        MagnetPrepareFailure.noMetadata,
        '等了 ${metadataTimeout.inSeconds} 秒还没取到元数据',
      );
    }
    if (e.status != null && e.status != 401) {
      return MagnetPrepareException(
        MagnetPrepareFailure.rejected,
        '磁力引擎处理不了这条资源：${e.message}',
      );
    }
    return MagnetPrepareException(MagnetPrepareFailure.engine, e.message);
  }

  static int _pick(
    List<RqbitFile> files,
    MagnetFileHint? hint,
    int? season,
    int? episode,
  ) {
    final pick = pickMagnetFile(
      files,
      hint: hint,
      season: season,
      episode: episode,
    );
    if (pick != null) return pick;
    if (isDiscLayout(files)) {
      throw const MagnetPrepareException(
        MagnetPrepareFailure.disc,
        '这条资源是光盘原盘，没法边下边播',
      );
    }
    throw MagnetPrepareException(
      MagnetPrepareFailure.noFile,
      episode == null ? '这条资源里没有能播的视频' : '这条资源里没有找到第 $episode 集',
    );
  }

  Future<RqbitTorrent> _add(
    RqbitClient client, {
    String? magnet,
    Uint8List? torrent,
    String? folder,
    int? onlyFile,
    bool listOnly = false,
    List<String> initialPeers = const [],
    CancelToken? cancel,
  }) async {
    try {
      final r = await client.add(
        magnet: magnet,
        torrent: torrent,
        outputFolder: folder,
        onlyFile: onlyFile,
        listOnly: listOnly,
        initialPeers: initialPeers,
        timeout: metadataTimeout,
        cancel: cancel,
      );
      if (r.files.isEmpty) {
        throw const MagnetPrepareException(
          MagnetPrepareFailure.noFile,
          '这条资源里没有文件',
        );
      }
      return r;
    } on RqbitException catch (e) {
      throw _failure(e);
    }
  }

  /// 索引存下的种子文件；出错、取消都当没有（取消由调用方随后检查）
  static Future<Uint8List?> _fromIndex(
    Future<Uint8List?> Function()? fetch,
  ) async {
    if (fetch == null) return null;
    try {
      return await fetch();
    } catch (_) {
      return null;
    }
  }

  static void _checkCancel(CancelToken? cancel) {
    if (cancel?.isCancelled ?? false) {
      throw DioException.requestCancelled(
        requestOptions: RequestOptions(),
        reason: cancel!.cancelError?.message,
      );
    }
  }

  /// rqbit 在活跃的读取窗口间轮流调度。只给播放区一个顺序流，另一个流
  /// 串行取文件头和尾部索引，避免为每个空洞建一个相互竞争的窗口。
  Future<void> prioritizeStartup(
    MagnetStream stream, {
    required Future<void> until,
    Duration position = Duration.zero,
    Duration duration = Duration.zero,
    MagnetPieces? pieces,
  }) async {
    final length = stream.fileLength;
    if (length <= 0 || pieces?.bytes == length) return;
    final client = _clientFor(stream.endpoint);
    final cancel = CancelToken();
    final deadline = Timer(const Duration(seconds: 12), cancel.cancel);
    unawaited(until.then((_) => cancel.cancel()));

    // 窗口为左闭右开，HTTP Range 则包含右端。从第一处缺口顺序读下去，
    // 窗口内部已校验的块由 rqbit 直接读本地，不会再向节点下载。
    Future<void> prime(int start, int end) async {
      if (start >= end || cancel.isCancelled) return;
      final gap = pieces == null
          ? start
          : pieces.firstMissing(length, start, end);
      if (gap == null) return;
      await _quietly(
        () => client.primeRange(
          stream.infoHash,
          stream.fileIndex,
          start: gap,
          end: end - 1,
          cancel: cancel,
        ),
      );
    }

    const ahead = 8 << 20;
    // 时间和字节并非线性对应。只用历史时长提供短期提示，并为前一个关键帧
    // 留出 1 MiB。实际播放仍由解码器按时间定位。
    final target = position > Duration.zero && position < duration
        ? (length * (position.inMicroseconds / duration.inMicroseconds)).floor()
        : 0;
    final start = (target - (1 << 20)).clamp(0, length);
    final end = (target + ahead).clamp(0, length);
    // MKV 从头播放时 Cues 可以延后到第一次跳转。不要让尾部窗口与片头抢节点。
    // MP4 则可能需要尾部的 moov 才能起播，仍然提前取尾部。
    const indexed = {'mp4', 'm4v', 'mov', '3gp', 'avi'};
    final needTail = stream.matroska
        ? position > Duration.zero
        : indexed.contains(stream.extension);
    Future<void> indexes() async {
      if (start > 0) await prime(0, start.clamp(0, MagnetStream._headerBytes));
      if (end < length && needTail) {
        await prime(
          (length - MagnetStream._indexBytes).clamp(end, length),
          length,
        );
      }
    }

    try {
      await Future.wait([prime(start, end), indexes()]);
    } finally {
      deadline.cancel();
    }
  }

  /// 正在播的这条流的下载情况
  Future<RqbitStats> stats(MagnetStream stream) async {
    final hash = stream.infoHash;
    final stats = await _clientFor(stream.endpoint).stats(hash);
    // 若重排时 start 的响应丢失，借用下一次在播轮询重试，只恢复、不再暂停。
    final use = _uses[hash];
    if (use != null &&
        use.resumePeers != null &&
        use.streams.contains(stream) &&
        !_writes.containsKey(hash)) {
      unawaited(_write(hash, () => _resumeGap(hash, use)));
    }
    return stats;
  }

  Future<MagnetPieces?> cachedPieces(
    MagnetStream stream, {
    CancelToken? cancel,
  }) async {
    final layout = await stream.pieceLayout;
    if (layout == null || cancel?.isCancelled == true) return null;
    final bits = await _clientFor(
      stream.endpoint,
    ).haves(stream.infoHash, count: layout.count, cancel: cancel);
    return bits == null ? null : layout.map(bits);
  }

  /// 一个字节就能让 rqbit 在缺口处保持流式窗口，校验通过便结束。
  /// 不把之后几十 MiB 已经缓存的正文再搬进 Dart。
  Future<void> prioritizeGap(
    MagnetStream stream,
    int offset, {
    required CancelToken cancel,
  }) => _clientFor(stream.endpoint).primeRange(
    stream.infoHash,
    stream.fileIndex,
    start: offset,
    end: offset,
    cancel: cancel,
  );

  /// rqbit 9.1 跳过已分配给节点的分片，重复发 Range 不能抢回它们。pause
  /// 将在途片重新排队，保留已校验数据和等待中的 FileStream；start 重建节点池。
  /// 这是整种操作，只能对独占、仍然卡在同一未校验字节的流执行。
  Future<void> requeueGap(
    MagnetStream stream,
    int offset, {
    required bool Function() stillBlocked,
  }) async {
    final hash = stream.infoHash;
    final use = _uses[hash];
    final client = use?.client;
    if (use == null || client == null) return;
    bool eligible() =>
        !_disposed &&
        engine.running &&
        identical(_uses[hash], use) &&
        use.preparing == 0 &&
        use.streams.length == 1 &&
        use.streams.contains(stream) &&
        stillBlocked();
    if (!eligible()) return;
    final peers = await client.connectedPeers(hash);
    // 只有入站连接时，断开后可能再也找不到它。保留原连接。
    if (peers.isEmpty || !eligible()) return;
    final fresh = await cachedPieces(stream);
    if (fresh?.firstMissing(stream.fileLength, offset, offset + 1) != offset) {
      return;
    }
    await _write(hash, () async {
      if (!eligible()) return;
      use.resumePeers = peers;
      await _quietly(
        () => client.pause(hash, timeout: const Duration(seconds: 2)),
      );
      // 即使 pause 的响应丢失，或等待期间发生 seek，也必须尝试恢复。
      await _resumeGap(hash, use);
    });
  }

  Future<void> _resumeGap(String hash, _TorrentUse use) async {
    final peers = use.resumePeers;
    final client = use.client;
    if (peers == null ||
        client == null ||
        !use.busy ||
        !engine.running ||
        _disposed ||
        _uses[hash] != use) {
      return;
    }
    await _quietly(() async {
      await client.start(hash, timeout: const Duration(seconds: 2));
      use.resumePeers = null;
      if (use.busy) await client.addPeers(hash, peers);
    });
  }

  /// 播放后按文件清理，整库的容量淘汰仍由后台合并处理。
  Future<void> release(
    MagnetStream stream, {
    MagnetRelease reason = MagnetRelease.other,
  }) async {
    final hash = stream.infoHash;
    final use = _uses[hash];
    if (use == null || !use.streams.remove(stream)) return;
    if (!_disposed &&
        reason == MagnetRelease.completed &&
        (deleteAfterPlayback?.call() ?? true)) {
      use.pendingRemoval[stream.fileIndex] = stream.filePath;
    }
    if (use.streams.isEmpty) {
      _lastReleased = hash;
      if (!use.busy) await _finish(hash, use);
    }
    _scheduleEviction();
  }

  Future<void> _finish(
    String hash,
    _TorrentUse use, {
    bool failed = false,
  }) async {
    final generation = use.generation;
    bool current() =>
        identical(_uses[hash], use) &&
        use.generation == generation &&
        !use.busy;
    final client = use.client;
    try {
      if (client == null) return;
      int? downloaded;
      List<int> progress = const [];
      if ((!failed || use.pendingRemoval.isNotEmpty) && engine.running) {
        try {
          // progress_bytes 可能只覆盖当前所选集；整季要累加各文件已校验的部分。
          final st = await client.stats(hash);
          if (!st.initializing) {
            progress = st.fileProgress;
            final files = st.fileProgress.fold<int>(
              0,
              (sum, bytes) => sum + bytes,
            );
            downloaded = files > st.progressBytes ? files : st.progressBytes;
          }
        } catch (_) {}
      }
      if (!current()) return;
      await _write(hash, () async {
        if (!current()) return;
        if (engine.running) await _quietly(() => client.pause(hash));
        var removed = false;
        if (current() && !_disposed && use.pendingRemoval.isNotEmpty) {
          // 只有最后一位使用者退出后才能 forget。下次添加会重新校验分片；
          // 不用 rqbit.delete，它连同一目录里其他集也会删除。
          if (engine.running) {
            try {
              await client.forget(hash);
            } on RqbitException {
              // 引擎可能仍持有文件，宁可保留也不要强删。
              if (!failed && current()) {
                await cache.touch(hash, downloaded: downloaded);
              }
              return;
            }
          }
          for (final entry in use.pendingRemoval.entries.toList()) {
            if (!current() || _disposed) return;
            if (await cache.removeVideo(hash, entry.value)) {
              removed = true;
              final index = entry.key;
              final total = downloaded;
              downloaded = total != null && index < progress.length
                  ? (total - progress[index]).clamp(0, total)
                  : null;
            }
          }
        }
        if ((!failed || removed) && current()) {
          await cache.touch(hash, downloaded: downloaded, resetSize: removed);
        }
      });
      if (failed && current() && !_disposed) _pauseLater(client, hash);
    } finally {
      if (current()) {
        _uses.remove(hash);
        _scheduleIdle();
      }
    }
  }

  /// 没有在播的了：过一会儿关掉引擎（不一直做种）
  void _scheduleIdle() {
    if (_disposed || _uses.isNotEmpty) return;
    _idle?.cancel();
    _idle = Timer(idleShutdown, () {
      if (_uses.isEmpty) unawaited(engine.shutdown());
    });
  }

  void _scheduleEviction() {
    if (_disposed) return;
    _eviction?.cancel();
    _eviction = Timer(const Duration(milliseconds: 300), () {
      unawaited(_quietly(evict));
    });
  }

  // 设置页的手动清理、调整上限和后台淘汰共享一条队列，避免重复删除旧快照。
  Future<T> _maintain<T>(Future<T> Function() action) {
    _eviction?.cancel();
    final result = _maintenance.then((_) => action());
    _maintenance = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// 超过缓存上限时删掉最久没看的（正在播的不动）
  Future<void> evict() => _maintain(() async {
    if (_disposed) return;
    final limit = cacheLimit();
    final over = await cache.overflow(
      limitBytes: limit,
      keep: {..._uses.keys, ?_lastReleased},
    );
    await _drop(over, limit: limit);
  });

  Future<int> cacheSize() => cache.size();

  /// 清空缓存；有资源在播或准备中时不清。
  Future<bool> clearCache() async {
    if (_uses.isNotEmpty) return false;
    return _maintain(() async {
      final all = await cache.entries();
      if (_uses.isNotEmpty) return false;
      return _drop(all.map((e) => e.infoHash));
    });
  }

  /// 传入上限时按 LRU 淘汰（保留最近放手的）；不传则是设置页的清空操作。
  Future<bool> _drop(Iterable<String> hashes, {int? limit}) async {
    var complete = true;
    for (final hash in hashes) {
      bool protected() =>
          _disposed ||
          _uses.containsKey(hash) ||
          (limit != null && (hash == _lastReleased || cacheLimit() != limit));
      if (protected()) {
        complete = false;
        continue;
      }
      await _write(hash, () async {
        final client = _rq;
        if (!protected() && engine.running && client != null) {
          try {
            await client.forget(hash);
          } catch (_) {
            // 引擎可能还在写入这个目录。
            complete = false;
            return;
          }
        }
        if (protected()) {
          complete = false;
          return;
        }
        await cache.remove(hash);
      });
    }
    return complete;
  }

  static Future<void> _quietly(Future<void> Function() f) async {
    try {
      await f();
    } catch (_) {}
  }

  void dispose() {
    _disposed = true;
    _eviction?.cancel();
    _idle?.cancel();
    for (final t in _strays.values) {
      t.cancel();
    }
    _strays.clear();
  }
}
