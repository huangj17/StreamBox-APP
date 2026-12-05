import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import '../../core/config/live_sources.dart';
import '../models/live_source_catalog.dart';
import 'package:dio/dio.dart';
import '../../core/network/bounded_response.dart';
import '../../core/network/url_policy.dart';
import '../models/live_channel.dart';
import 'm3u_parser.dart';
import 'xmltv.dart';

class LiveRepository {
  final Dio dio;
  LiveRepository(this.dio);

  Future<LiveSourceCatalog> fetchCatalog({
    required CancelToken cancelToken,
  }) async {
    final uri = UrlPolicy.requireLiveConfigUrl(LiveSources.url);
    var secure = uri.scheme == 'https';
    final response = await getBoundedTextResponse(
      dio,
      uri.toString(),
      cancelToken: cancelToken,
      headers: const {'Cache-Control': 'no-cache'},
      extra: const {'skipRetry': true},
      receiveTimeout: const Duration(seconds: 10),
      redirectValidator: (next) {
        if (secure && next.scheme != 'https') {
          throw const FormatException('直播配置不允许从 HTTPS 降级到 HTTP');
        }
        UrlPolicy.requireLiveConfigUrl(next.toString());
        secure = next.scheme == 'https';
      },
      maxBytes: 256 * 1024,
    ).timeout(const Duration(seconds: 15));
    return LiveSourceCatalog.fromJson(jsonDecode(response.text));
  }

  Future<LivePlaylist> fetch(
    String url, {
    required CancelToken cancelToken,
    List<String> fallbackUrls = const [],
  }) async {
    final uri = UrlPolicy.requireConfigUrl(url);
    final response = await _fetchWithFallback(
      uri,
      cancelToken,
      fallbackUrls,
    ).timeout(const Duration(seconds: 25));
    return LivePlaylist(
      channels: parseLiveM3u(response.text, base: response.uri),
      epgUrls: parseLiveM3uEpgUrls(response.text, base: response.uri),
      updatedAt: DateTime.now(),
    );
  }

  /// 节目单（XMLTV，可以是 `.gz`）：按顺序试 [urls]，前面的节目单里没有的
  /// 频道再到后面的里面找。最多尝试 [LivePlaylist.maxEpgUrls] 个不同地址。
  /// 只保留 [channels] 里出现的频道、[now] 前 3 小时到
  /// 后 24 小时的节目。全部地址都失败时抛出最后一个错误。
  Future<LiveEpg> fetchEpg(
    List<String> urls,
    List<LiveChannel> channels, {
    required CancelToken cancelToken,
    DateTime? now,
  }) async {
    final lookups = epgLookupsFor(channels);
    final merged = <String, List<EpgProgramme>>{};
    Object? failure;
    var loaded = false;
    final seen = <String>{};
    for (final url in urls.where(seen.add).take(LivePlaylist.maxEpgUrls)) {
      final pending = [
        for (final l in lookups)
          if (!merged.containsKey(l.key)) l,
      ];
      if (pending.isEmpty) break;
      try {
        final bytes = await _fetchEpgBytes(
          url,
          cancelToken,
        ).timeout(const Duration(seconds: 60));
        final epg = await parseEpgInBackground(
          bytes,
          pending,
          now ?? DateTime.now(),
        );
        merged.addAll(epg.programmes);
        loaded = true;
      } catch (error) {
        if (cancelToken.isCancelled) rethrow;
        failure = error;
      }
    }
    if (!loaded && failure != null) throw failure;
    return LiveEpg(merged);
  }

  /// 下载节目单原始字节：限制大小，逐跳检查重定向（不能跳进本机 / 私网）
  Future<Uint8List> _fetchEpgBytes(String url, CancelToken cancelToken) async {
    var uri = UrlPolicy.requireCatalogApiUrl(url);
    for (var redirects = 0; ; redirects++) {
      final response = await dio.get<ResponseBody>(
        uri.toString(),
        options: Options(
          responseType: ResponseType.stream,
          extra: const {'skipRetry': true},
          receiveTimeout: const Duration(seconds: 30),
          followRedirects: false,
          validateStatus: (status) =>
              status != null && status >= 200 && status < 400,
        ),
        cancelToken: cancelToken,
      );
      final status = response.statusCode ?? 0;
      if (status >= 300) {
        await response.data?.stream.listen(null).cancel();
        final location = response.headers.value('location')?.trim() ?? '';
        if (location.isEmpty || redirects >= 5) {
          throw const FormatException('节目单地址重定向无效');
        }
        uri = UrlPolicy.requireCatalogApiUrl(uri.resolve(location).toString());
        continue;
      }
      const maxBytes = 24 * 1024 * 1024;
      final declared = int.tryParse(
        response.headers.value(Headers.contentLengthHeader) ?? '',
      );
      if (declared != null && declared > maxBytes) {
        throw const ResponseTooLargeException(maxBytes);
      }
      final bytes = BytesBuilder(copy: false);
      final body = response.data;
      if (body != null) {
        await for (final chunk in body.stream) {
          if (bytes.length + chunk.length > maxBytes) {
            throw const ResponseTooLargeException(maxBytes);
          }
          bytes.add(chunk);
        }
      }
      return bytes.takeBytes();
    }
  }

  Future<BoundedTextResponse> _fetchWithFallback(
    Uri uri,
    CancelToken token,
    List<String> fallbackUrls,
  ) async {
    final candidates = [uri, ...fallbackUrls.map(requireLiveCatalogUrl)];
    for (var i = 0; i < candidates.length; i++) {
      try {
        return await _fetchDocument(candidates[i], token);
      } catch (error) {
        final networkFailure =
            error is TimeoutException ||
            (error is DioException &&
                {
                  DioExceptionType.connectionTimeout,
                  DioExceptionType.receiveTimeout,
                  DioExceptionType.sendTimeout,
                  DioExceptionType.connectionError,
                }.contains(error.type));
        if (!networkFailure ||
            token.isCancelled ||
            i == candidates.length - 1) {
          rethrow;
        }
      }
    }
    throw StateError('缺少直播订阅下载地址');
  }

  Future<BoundedTextResponse> _fetchDocument(
    Uri uri,
    CancelToken cancelToken,
  ) => getBoundedTextResponse(
    dio,
    uri.toString(),
    cancelToken: cancelToken,
    headers: const {'Cache-Control': 'no-cache'},
    // Fail over rather than spending the entire request budget retrying the
    // same inaccessible origin. Other clients retain their existing retry.
    extra: const {'skipRetry': true},
    receiveTimeout: const Duration(seconds: 15),
    redirectValidator: (next) {
      UrlPolicy.requireConfigUrl(next.toString());
      // Remote redirects cannot enter a local/private service. An explicitly
      // entered local origin is retained for local development.
      if (next.host != uri.host) {
        UrlPolicy.requireCatalogApiUrl(next.toString());
      }
    },
    maxBytes: 5 * 1024 * 1024,
  );
}
