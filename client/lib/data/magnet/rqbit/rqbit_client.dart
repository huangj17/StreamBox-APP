import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio/io.dart';

/// 本机 rqbit 的 HTTP API 地址和认证。只在 App 里用，不交给播放器
/// （播放器经 `PrivateRelay` 的令牌地址读流，认证头由中转补上）。
class RqbitEndpoint {
  const RqbitEndpoint({required this.base, required this.authorization});

  /// `http://127.0.0.1:<端口>/`
  final Uri base;

  /// `Basic …`
  final String authorization;
}

/// rqbit 返回的错误
class RqbitException implements Exception {
  const RqbitException(
    this.message, {
    this.status,
    this.kind,
    this.timeout = false,
  });

  final String message;
  final int? status;

  /// 在限定时间内没有等到回应（添加磁力时就是没取到元数据）
  final bool timeout;

  /// rqbit 的 `error_kind`，例如 `torrent_not_found`
  final String? kind;

  bool get notFound => status == 404 || kind == 'torrent_not_found';

  bool get initializingConflict =>
      message.toLowerCase().contains("can't update initializing torrent");

  @override
  String toString() => 'RqbitException($status, $kind, $message)';
}

/// 种子里的一个文件
class RqbitFile {
  const RqbitFile({
    required this.index,
    required this.path,
    required this.length,
    this.padding = false,
    this.included,
  });

  /// 种子 info 里 files 的原始顺序（`/stream/{index}`）
  final int index;

  /// 目录用 `/` 连起来的相对路径
  final String path;
  final int length;

  /// BEP 47 的填充文件，不是真文件
  final bool padding;

  /// 添加返回的是引擎当前的选择（复用旧种子时可能不是这次要求的文件）。
  final bool? included;
}

/// 添加（或只列文件）的结果
class RqbitTorrent {
  const RqbitTorrent({
    required this.infoHash,
    required this.name,
    required this.files,
    this.seenPeers = const [],
  });

  factory RqbitTorrent.fromJson(Map<String, dynamic> j) {
    final details = j['details'];
    final d = details is Map<String, dynamic> ? details : j;
    final files = d['files'];
    final peers = j['seen_peers'];
    return RqbitTorrent(
      infoHash: (d['info_hash'] as String? ?? '').toLowerCase(),
      name: d['name'] as String? ?? '',
      files: [
        if (files is List)
          for (final (i, f) in files.indexed)
            if (f is Map<String, dynamic>)
              RqbitFile(
                index: i,
                path: switch (f['components']) {
                  final List c when c.isNotEmpty => c.join('/'),
                  _ => f['name'] as String? ?? '',
                },
                length: (f['length'] as num?)?.toInt() ?? 0,
                included: f['included'] is bool ? f['included'] as bool : null,
                padding: switch (f['attributes']) {
                  final Map a => a['padding'] == true,
                  _ => false,
                },
              ),
      ],
      seenPeers: [
        if (peers is List)
          for (final p in peers)
            if (p is String) p,
      ],
    );
  }

  final String infoHash;
  final String name;
  final List<RqbitFile> files;

  bool selectsOnly(int index) =>
      files.every((f) => f.padding || f.included == (f.index == index));

  /// 只列文件（list_only）时找到的节点，正式添加时交回去能更快连上
  final List<String> seenPeers;
}

/// `/torrents/{id}/stats/v1`
class RqbitStats {
  const RqbitStats({
    required this.state,
    this.initializingPaused = false,
    this.progressBytes = 0,
    this.totalBytes = 0,
    this.fileProgress = const [],
    this.finished = false,
    this.livePeers,
    this.seenPeers,
    this.downloadSpeed,
    this.error,
  });

  factory RqbitStats.fromJson(Map<String, dynamic> j) {
    int? asInt(Object? v) => v is num ? v.toInt() : null;
    final live = j['live'];
    Map<String, dynamic>? peers;
    double? speed;
    if (live is Map<String, dynamic>) {
      final snapshot = live['snapshot'];
      if (snapshot is Map<String, dynamic> &&
          snapshot['peer_stats'] is Map<String, dynamic>) {
        peers = snapshot['peer_stats'] as Map<String, dynamic>;
      }
      final s = live['download_speed'];
      // 字段叫 mbps，实际单位是 MiB/s（human_readable 是「6.88 MiB/s」）
      if (s is Map && s['mbps'] is num) {
        speed = (s['mbps'] as num).toDouble() * 1024 * 1024;
      }
    }
    final fp = j['file_progress'];
    return RqbitStats(
      state: j['state'] as String? ?? '',
      initializingPaused: j['initializing_paused'] == true,
      progressBytes: asInt(j['progress_bytes']) ?? 0,
      totalBytes: asInt(j['total_bytes']) ?? 0,
      fileProgress: [
        if (fp is List)
          for (final v in fp) asInt(v) ?? 0,
      ],
      finished: j['finished'] == true,
      livePeers: asInt(peers?['live']),
      seenPeers: asInt(peers?['seen']),
      downloadSpeed: speed,
      error: j['error'] as String?,
    );
  }

  /// initializing（校验已有数据）/ live / paused / error
  final String state;
  final bool initializingPaused;
  final int progressBytes;
  final int totalBytes;

  /// 每个文件已下载（并校验）的字节数；校验中时为空
  final List<int> fileProgress;
  final bool finished;

  /// 正在连着的节点（下载中才有）
  final int? livePeers;
  final int? seenPeers;

  /// 下载速度（字节 / 秒，下载中才有）
  final double? downloadSpeed;
  final String? error;

  bool get initializing => state == 'initializing';

  int fileBytes(int index) =>
      index >= 0 && index < fileProgress.length ? fileProgress[index] : 0;
}

/// 本机 rqbit 的 HTTP API。所有请求都带 Basic 认证、不走系统代理。
///
/// 实测（9.1.0）：
/// - `POST /torrents` 的正文可以是磁力链接或 .torrent 文件内容；同一个种子
///   再添加时返回已有的那个；`list_only=true` 只取文件列表不添加；`paused`
///   查询参数不起作用。
/// - `forget` 后再添加，已下载的部分先校验（state = initializing）再继续。
/// - `delete` 连 output_folder 一起删掉。
/// - 已经暂停 / 已经在下载时再 pause / start 回 400。
/// - `/stream/{i}` 立刻回 206 和响应头，正文等对应的数据块下载到了才给。
class RqbitClient {
  RqbitClient(this.endpoint, {Dio? dio}) : _dio = dio ?? _direct();

  final RqbitEndpoint endpoint;
  final Dio _dio;

  static Dio _direct() {
    final dio = Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 3),
        receiveTimeout: const Duration(seconds: 10),
      ),
    );
    dio.httpClientAdapter = IOHttpClientAdapter(
      createHttpClient: () => HttpClient()..findProxy = (_) => 'DIRECT',
    );
    return dio;
  }

  Map<String, String> get _auth => {'authorization': endpoint.authorization};

  Uri _uri(String path, [Map<String, String>? query]) =>
      endpoint.base.replace(path: '/$path', queryParameters: query);

  static String _id(String id) => Uri.encodeComponent(id);

  /// 播放器要读的流（不带认证，交给中转）
  Uri streamUri(String id, int fileIndex) =>
      _uri('torrents/${_id(id)}/stream/$fileIndex');

  /// rqbit 9.1 的活跃流会优先调度读取位置附近的分片。响应头会立即返回，
  /// 必须保持读取直到正文到达或取消，不能只发 HEAD。数据由 rqbit 自己缓存。
  Future<void> primeRange(
    String id,
    int fileIndex, {
    required int start,
    required int end,
    required CancelToken cancel,
  }) async {
    final response = await _dio.getUri<ResponseBody>(
      streamUri(id, fileIndex),
      cancelToken: cancel,
      options: Options(
        headers: {..._auth, HttpHeaders.rangeHeader: 'bytes=$start-$end'},
        followRedirects: false,
        validateStatus: (status) => status == HttpStatus.partialContent,
        receiveDataWhenStatusError: false,
        responseType: ResponseType.stream,
      ),
    );
    await response.data!.stream.drain<void>();
  }

  /// `GET /`：`{server: rqbit, version: 9.1.0}`
  Future<Map<String, dynamic>> hello({Duration? timeout}) =>
      _json('GET', '', timeout: timeout);

  /// 一次向节点取回完整种子。用返回的字节列文件、添加时都不必再解析磁力。
  /// 旧版没有这个接口，才退回 list_only + initial_peers。
  Future<Uint8List?> resolveMagnet(
    String magnet, {
    required Duration timeout,
    CancelToken? cancel,
  }) async {
    try {
      final res = await _send(
        'POST',
        'torrents/resolve_magnet',
        body: utf8.encode(magnet),
        contentType: 'text/plain',
        type: ResponseType.bytes,
        timeout: timeout,
        cancel: cancel,
      );
      final data = res.data as Uint8List;
      if (data.isEmpty || data.first != 0x64) {
        throw const RqbitException('没有取到有效的种子文件', status: 422);
      }
      return data;
    } on RqbitException catch (e) {
      if (e.status == 404 || e.status == 405) return null;
      rethrow;
    }
  }

  /// 添加磁力（[magnet]）或 .torrent 内容（[torrent]）。没有元数据时要等
  /// rqbit 从节点取到，可能很久：[timeout] 由调用方定。[onlyFile] 只下载这一个
  /// 文件；[listOnly] 只取文件列表、不添加。
  Future<RqbitTorrent> add({
    String? magnet,
    Uint8List? torrent,
    String? outputFolder,
    int? onlyFile,
    bool listOnly = false,
    List<String> initialPeers = const [],
    required Duration timeout,
    CancelToken? cancel,
  }) async {
    assert((magnet == null) != (torrent == null));
    final json = await _json(
      'POST',
      'torrents',
      query: {
        'overwrite': 'true',
        if (listOnly) 'list_only': 'true',
        'output_folder': ?outputFolder,
        if (onlyFile != null) 'only_files': '$onlyFile',
        if (initialPeers.isNotEmpty)
          'initial_peers': initialPeers.take(30).join(','),
      },
      body: torrent ?? utf8.encode(magnet!),
      contentType: torrent != null ? 'application/x-bittorrent' : 'text/plain',
      timeout: timeout,
      cancel: cancel,
    );
    return RqbitTorrent.fromJson(json);
  }

  /// 只下载这些文件
  Future<void> selectFiles(String id, List<int> files, {CancelToken? cancel}) =>
      _json(
        'POST',
        'torrents/${_id(id)}/update_only_files',
        body: utf8.encode(jsonEncode({'only_files': files})),
        contentType: 'application/json',
        cancel: cancel,
      );

  Future<RqbitStats> stats(String id, {CancelToken? cancel}) async =>
      RqbitStats.fromJson(
        await _json('GET', 'torrents/${_id(id)}/stats/v1', cancel: cancel),
      );

  /// 重新分派前记住本机连通过的节点。入站连接的对端端口不一定是监听端口。
  Future<List<String>> connectedPeers(String id) async {
    final json = await _json(
      'GET',
      'torrents/${_id(id)}/peer_stats',
      query: {'state': 'live'},
      timeout: const Duration(seconds: 2),
    );
    final peers = json['peers'];
    if (peers is! Map) return const [];
    return [
      for (final entry in peers.entries)
        if ((entry.key, entry.value) case (
          String address,
          {'counters': {'connections': int n}},
        ) when n > 0)
          address,
    ];
  }

  Future<void> addPeers(String id, List<String> peers) => _json(
    'POST',
    'torrents/${_id(id)}/add_peers',
    body: utf8.encode(peers.join('\n')),
    contentType: 'text/plain',
    timeout: const Duration(seconds: 2),
  );

  /// 默认响应是给网页画图用的 SVG，二进制响应才有逐片的校验状态。
  Future<Uint8List?> haves(
    String id, {
    required int count,
    CancelToken? cancel,
  }) async {
    const binary = 'application/octet-stream';
    final res = await _send(
      'GET',
      'torrents/${_id(id)}/haves',
      accept: binary,
      type: ResponseType.bytes,
      timeout: const Duration(seconds: 2),
      cancel: cancel,
    );
    if (res.headers.value(HttpHeaders.contentTypeHeader) != binary ||
        res.headers.value('x-bitfield-len') != '$count') {
      return null;
    }
    return res.data as Uint8List;
  }

  /// 种子文件内容（缓存起来，下次不用再等元数据）
  Future<Uint8List> metadata(String id) async {
    final res = await _send(
      'GET',
      'torrents/${_id(id)}/metadata',
      type: ResponseType.bytes,
    );
    return Uint8List.fromList(res.data as List<int>);
  }

  /// 继续下载；已经在下载时不算错
  Future<void> start(String id, {CancelToken? cancel, Duration? timeout}) =>
      _quiet(
        () => _json(
          'POST',
          'torrents/${_id(id)}/start',
          cancel: cancel,
          timeout: timeout,
        ),
        'already',
      );

  /// 暂停；已经暂停时不算错
  Future<void> pause(String id, {Duration? timeout}) => _quiet(
    () => _json('POST', 'torrents/${_id(id)}/pause', timeout: timeout),
    'already',
  );

  /// 不再管这个种子，留着文件；本来就没有时不算错
  Future<void> forget(String id) =>
      _quiet(() => _json('POST', 'torrents/${_id(id)}/forget'), null);

  /// 不再管这个种子，并删掉它的 output_folder；本来就没有时不算错
  Future<void> delete(String id) =>
      _quiet(() => _json('POST', 'torrents/${_id(id)}/delete'), null);

  /// rqbit 正在管的种子（info hash）
  Future<List<String>> list() async {
    final json = await _json('GET', 'torrents');
    final items = json['torrents'];
    return [
      if (items is List)
        for (final t in items)
          if (t is Map && t['info_hash'] is String)
            (t['info_hash'] as String).toLowerCase(),
    ];
  }

  static Future<void> _quiet(
    Future<Object?> Function() call,
    String? benign,
  ) async {
    try {
      await call();
    } on RqbitException catch (e) {
      if (e.notFound) return;
      if (benign != null && e.message.contains(benign)) return;
      rethrow;
    }
  }

  Future<Map<String, dynamic>> _json(
    String method,
    String path, {
    Map<String, String>? query,
    List<int>? body,
    String? contentType,
    Duration? timeout,
    CancelToken? cancel,
  }) async {
    final res = await _send(
      method,
      path,
      query: query,
      body: body,
      contentType: contentType,
      timeout: timeout,
      cancel: cancel,
    );
    // rqbit 回 application/json 时 Dio 已经解析好了（即使要的是纯文本）
    final data = res.data;
    if (data is Map<String, dynamic>) return data;
    if (data is String && data.isNotEmpty) {
      try {
        final json = jsonDecode(data);
        if (json is Map<String, dynamic>) return json;
      } on FormatException {
        // 落到下面
      }
      throw const RqbitException('磁力引擎返回的格式不对');
    }
    return const {};
  }

  Future<Response<Object?>> _send(
    String method,
    String path, {
    Map<String, String>? query,
    List<int>? body,
    String? contentType,
    String? accept,
    Duration? timeout,
    CancelToken? cancel,
    ResponseType type = ResponseType.plain,
  }) async {
    try {
      return await _dio.requestUri<Object?>(
        _uri(path, query),
        data: body == null ? null : Stream.value(body),
        cancelToken: cancel,
        options: Options(
          method: method,
          headers: {
            ..._auth,
            HttpHeaders.acceptHeader: ?accept,
            if (body != null) Headers.contentLengthHeader: body.length,
            Headers.contentTypeHeader: ?contentType,
          },
          responseType: type,
          receiveTimeout: timeout,
          sendTimeout: timeout,
        ),
      );
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      throw _error(e);
    }
  }

  static RqbitException _error(DioException e) {
    final res = e.response;
    final status = res?.statusCode;
    Object? json = res?.data;
    if (json is String) {
      try {
        json = jsonDecode(json);
      } on FormatException {
        json = null;
      }
    }
    if (json is Map) {
      final text = json['human_readable'];
      return RqbitException(
        text is String && text.isNotEmpty ? text : '磁力引擎出错（HTTP $status）',
        status: status,
        kind: json['error_kind'] as String?,
      );
    }
    if (status == 401) {
      return const RqbitException('磁力引擎拒绝访问', status: 401);
    }
    final timeout =
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout;
    return RqbitException(
      switch (e.type) {
        _ when timeout => '磁力引擎响应超时',
        DioExceptionType.connectionTimeout ||
        DioExceptionType.connectionError => '连不上磁力引擎',
        _ => status == null ? '磁力引擎出错' : '磁力引擎出错（HTTP $status）',
      },
      status: status,
      timeout: timeout,
    );
  }
}
