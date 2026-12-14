import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import 'magnet_models.dart';

/// 索引站出错。[message] 可以直接给用户看。
class MagnetIndexException implements Exception {
  const MagnetIndexException(this.message, {this.status});

  final String message;
  final int? status;

  /// 请求太频繁（429），稍后再试
  bool get busy => status == 429;

  @override
  String toString() => 'MagnetIndexException($status, $message)';
}

/// 影视索引站客户端（只读查询 + 匿名播放回传）。索引只管「哪里有磁力」，
/// 不经手视频数据。
class MagnetIndexApi {
  MagnetIndexApi(this.base, {Dio? dio})
    : _dio =
          dio ??
          Dio(
            BaseOptions(
              connectTimeout: const Duration(seconds: 8),
              // 搜索带 remote=1 时索引最多等 TMDB 8 秒
              receiveTimeout: const Duration(seconds: 15),
            ),
          );

  /// 索引服务器根地址（不含 `/api/v1`）
  final Uri base;
  final Dio _dio;

  Uri _uri(String path, [Map<String, String> query = const {}]) => base.replace(
    path: '${base.path}/api/v1$path',
    queryParameters: query.isEmpty ? null : query,
  );

  static String _id(String id) => Uri.encodeComponent(id);

  /// 剧集每一季每一集有几个资源；电影返回空列表
  Future<List<MagnetSeason>> episodes(String mediaId) async {
    final json = await _get(_uri('/media/${_id(mediaId)}/episodes'));
    final seasons = json['seasons'];
    return [
      if (seasons is List)
        for (final s in seasons)
          if (s is Map<String, dynamic>) MagnetSeason.fromJson(s),
    ]..sort((a, b) => a.season.compareTo(b.season));
  }

  /// 这一集（电影不传 [season] / [episode]）可以播的资源，按可播性排好序
  Future<MagnetPlaySources> playSources(
    String mediaId, {
    int? season,
    int? episode,
    int limit = 20,
  }) async {
    final json = await _get(
      _uri('/media/${_id(mediaId)}/play-sources', {
        if (season != null) 'season': '$season',
        if (episode != null) 'episode': '$episode',
        'device': 'desktop',
        'limit': '$limit',
      }),
    );
    return MagnetPlaySources.fromJson(json);
  }

  /// 确认地址指向的是索引站（新建配置源时）
  Future<void> ping() async {
    final json = await _get(_uri('/ping'));
    if (json['pong'] != true) {
      throw const MagnetIndexException('这个地址不是影视索引站');
    }
  }

  /// 首页的热门榜、高分榜和连载日历
  Future<MagnetHome> home() async =>
      MagnetHome.fromJson(await _get(_uri('/home')));

  /// 一页作品。[sort]：latest（最近更新）/ popular / rating；[resources]：
  /// 只要有资源的。
  Future<MagnetCardPage> list({
    MagnetType? type,
    String sort = 'latest',
    int page = 1,
    int limit = 24,
    bool resources = false,
  }) async => MagnetCardPage.fromJson(
    await _get(
      _uri('/media/list', {
        'type': ?type?.wire,
        'sort': sort,
        'page': '$page',
        'limit': '$limit',
        if (resources) 'has_resources': '1',
      }),
    ),
  );

  /// 一部作品的完整信息
  Future<MagnetMediaDetail> media(String mediaId) async =>
      MagnetMediaDetail.fromJson(
        await _get(_uri('/media/${_id(mediaId)}', {'streambox': '1'})),
      );

  /// 按片名、别名、演员搜索；索引里没有时让它去 TMDB 补录（最多多等 8 秒）
  Future<List<MagnetCard>> search(String query, {int limit = 30}) async {
    final res = await _getAny(
      _uri('/search', {'q': query, 'limit': '$limit', 'remote': '1'}),
    );
    return [
      if (res is List)
        for (final c in res)
          if (c is Map<String, dynamic>)
            if (MagnetCard.fromJson(c) case final card when card.id.isNotEmpty)
              card,
    ];
  }

  /// 回溯进度（索引正在全网找资源时轮询）
  Future<MagnetBackfillStatus> backfill(String mediaId) async {
    final json = await _get(_uri('/media/${_id(mediaId)}/backfill'));
    return MagnetBackfillStatus.fromJson(json);
  }

  /// 种子文件最大多少（索引站 `TORRENT_FILE_MAX_KB` 的上限）
  static const maxTorrentBytes = 16 << 20;
  static final _infoHash = RegExp(r'^[0-9a-f]{40}$');

  /// 索引存下的种子文件（play-sources 里 `torrent: true` 的资源）。有了它
  /// rqbit 不用再等节点给元数据。没有、太大、不像种子文件、连不上、超时都
  /// 返回 null（照常用磁力）；[cancel] 取消时抛 `DioException`。
  Future<Uint8List?> torrentFile(String infoHash, {CancelToken? cancel}) async {
    final hash = infoHash.toLowerCase();
    if (!_infoHash.hasMatch(hash)) return null;
    try {
      final res = await _dio.getUri<List<int>>(
        _uri('/torrents/$hash.torrent'),
        cancelToken: cancel,
        options: Options(
          responseType: ResponseType.bytes,
          receiveTimeout: const Duration(seconds: 6),
          validateStatus: (s) => s == 200,
        ),
      );
      final data = res.data;
      // bencode 的字典以 d 开头
      if (data == null ||
          data.isEmpty ||
          data.length > maxTorrentBytes ||
          data.first != 0x64) {
        return null;
      }
      return data is Uint8List ? data : Uint8List.fromList(data);
    } on DioException catch (e) {
      if (e.type == DioExceptionType.cancel) rethrow;
      return null;
    }
  }

  /// 匿名回传播放结果。失败（限流、索引里没这个种子、连不上）都不影响
  /// 播放，返回是否送达。
  Future<bool> report(MagnetPlaybackReport r) async {
    try {
      final res = await _dio.postUri<Object?>(
        _uri('/playback-reports'),
        data: jsonEncode(r.toJson()),
        options: Options(
          headers: {'Content-Type': 'application/json'},
          responseType: ResponseType.plain,
          validateStatus: (_) => true,
        ),
      );
      return res.statusCode == 201 || res.statusCode == 200;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> _get(Uri uri) async {
    final json = await _getAny(uri);
    if (json is! Map<String, dynamic>) {
      throw const MagnetIndexException('索引服务器返回的格式不对');
    }
    return json;
  }

  Future<Object> _getAny(Uri uri) async {
    final Response<Object?> res;
    try {
      res = await _dio.getUri<Object?>(
        uri,
        options: Options(responseType: ResponseType.plain),
      );
    } on DioException catch (e) {
      throw MagnetIndexException(_describe(e), status: e.response?.statusCode);
    }
    final json = _parse(res.data);
    if (json == null) throw const MagnetIndexException('索引服务器返回的格式不对');
    return json;
  }

  static Object? _parse(Object? data) {
    try {
      return data is String ? jsonDecode(data) : data;
    } on FormatException {
      return null;
    }
  }

  static Map<String, dynamic>? _decode(Object? data) {
    final json = _parse(data);
    return json is Map<String, dynamic> ? json : null;
  }

  static String _describe(DioException e) {
    final res = e.response;
    final code = res?.statusCode;
    final error = _decode(res?.data)?['error'];
    if (code == 429) return '索引服务器繁忙，稍后再试';
    if (error is String && error.isNotEmpty) return error;
    return switch (code) {
      null =>
        e.type == DioExceptionType.receiveTimeout ||
                e.type == DioExceptionType.connectionTimeout
            ? '索引服务器响应超时'
            : '连不上索引服务器',
      404 => '索引服务器上没有这个接口，检查地址',
      _ => '索引服务器出错（HTTP $code）',
    };
  }
}
