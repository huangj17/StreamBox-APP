import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/config/app_updates.dart';
import '../../core/network/bounded_response.dart';
import '../models/app_release.dart';

class UpdateCheckResult {
  final String installedVersion;
  final AppRelease? release;
  const UpdateCheckResult(this.installedVersion, this.release);
}

/// [AppUpdateRepository.install] 已经按「没等到结果」返回，之后系统才给的结果。
/// [error] 为 null 表示装上了。
class LateInstallResult {
  final PlatformException? error;
  const LateInstallResult([this.error]);
}

abstract interface class AppUpdateRepository {
  bool get supported;

  /// true：在 App 里下载、校验并调起系统安装（Android）。
  /// false：只检查新版本，下载交给浏览器（电脑版发布的是压缩包，不能覆盖安装）。
  bool get installsInApp;
  Future<UpdateCheckResult> check(CancelToken token);

  /// 用系统浏览器打开新版本的发布页面（只在 [installsInApp] 为 false 时使用）。
  Future<void> openDownloadPage(AppRelease release);
  Future<String> download(
    AppRelease release,
    CancelToken token,
    void Function(int bytes) onProgress,
  );
  Future<void> verify(AppRelease release, String path);

  /// 打开「安装未知应用」授权页。false：这台设备没有授权页，只在安装时询问。
  Future<bool> openPermissionSettings();
  Future<bool> install(AppRelease release, String path);
  Stream<LateInstallResult> get lateInstallResults;
  Future<void> remove(String path);
  void dispose();
}

class AndroidAppUpdateRepository implements AppUpdateRepository {
  static const _channel = MethodChannel('com.streambox/updates');
  final Dio _dio;
  final String manifestUrl;
  String? _cacheDirectory;
  late final _lateResults = StreamController<LateInstallResult>.broadcast(
    onListen: () => _channel.setMethodCallHandler(_onNativeCall),
  );

  AndroidAppUpdateRepository({
    Dio? dio,
    this.manifestUrl = AppUpdates.manifestUrl,
  }) : _dio =
           dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15)));

  @override
  bool get supported => Platform.isAndroid;

  @override
  bool get installsInApp => true;

  @override
  Future<UpdateCheckResult> check(CancelToken token) async {
    AppUpdates.requireHttps(manifestUrl);
    final info = await _channel.invokeMapMethod<String, dynamic>('deviceInfo');
    if (info == null) throw const FormatException('无法读取当前应用版本');
    _cacheDirectory = info['cacheDirectory'] as String;
    final release = await fetchAppRelease(_dio, manifestUrl, token);
    if (release.packageName != info['packageName']) {
      throw const FormatException('更新包与当前应用不匹配');
    }
    final installed = info['versionName'] as String;
    if (release.versionCode <= (info['versionCode'] as num).toInt()) {
      return UpdateCheckResult(installed, null);
    }
    if (release.minSdk > (info['sdkInt'] as num).toInt()) {
      throw const FormatException('新版本不支持当前 Android 系统');
    }
    final certificates = (info['certificates'] as List).cast<String>();
    if (!certificates.contains(release.certificateSha256)) {
      throw const FormatException('发布签名与当前应用不同，无法覆盖安装');
    }
    return UpdateCheckResult(installed, release);
  }

  /// Stream to a private, unique directory so cancelled transfers cannot delete
  /// or overwrite a later retry. Never buffer the entire APK in memory.
  @override
  Future<String> download(
    AppRelease release,
    CancelToken token,
    void Function(int bytes) onProgress,
  ) async {
    final root = _cacheDirectory;
    if (root == null) throw const FormatException('请先检查更新');
    final directory = await Directory(root).create(recursive: true);
    final transfer = await directory.createTemp('download-');
    final partial = File('${transfer.path}/update.part');
    RandomAccessFile? output;
    var completed = false;
    try {
      var uri = AppUpdates.requireHttps(release.downloadUrl);
      Response<ResponseBody> response;
      for (var redirects = 0; ; redirects++) {
        response = await _dio.get<ResponseBody>(
          uri.toString(),
          cancelToken: token,
          options: Options(
            responseType: ResponseType.stream,
            followRedirects: false,
            receiveTimeout: const Duration(seconds: 30),
            validateStatus: (status) =>
                status == 200 || {301, 302, 303, 307, 308}.contains(status),
          ),
        );
        if (response.statusCode == 200) break;
        await response.data?.stream.listen(null).cancel();
        final location = response.headers.value('location');
        if (redirects >= 5 || location == null) {
          throw const FormatException('安装包下载地址重定向无效');
        }
        uri = AppUpdates.requireHttps(uri.resolve(location).toString());
      }
      final body = response.data;
      if (body == null) throw const FormatException('安装包为空');
      final length = int.tryParse(
        response.headers.value('content-length') ?? '',
      );
      if (length != null && length != release.size) {
        await body.stream.listen(null).cancel();
        throw const FormatException('安装包大小与发布信息不一致');
      }
      output = await partial.open(mode: FileMode.write);
      var received = 0;
      await for (final chunk in body.stream) {
        _checkCancelled(token);
        received += chunk.length;
        if (received > release.size) {
          throw const FormatException('安装包超过预期大小');
        }
        await output.writeFrom(chunk);
        onProgress(received);
      }
      await output.close();
      output = null;
      _checkCancelled(token);
      if (received != release.size) {
        throw const FormatException('安装包下载不完整，请重试');
      }
      final digest = await sha256.bind(partial.openRead()).first;
      _checkCancelled(token);
      if (digest.toString() != release.sha256) {
        throw const FormatException('安装包校验失败，请重新下载');
      }
      final apk = await partial.rename('${transfer.path}/update.apk');
      completed = true;
      return apk.path;
    } finally {
      await output?.close();
      if (!completed) await transfer.delete(recursive: true);
    }
  }

  @override
  Future<void> verify(AppRelease release, String path) => _channel
      .invokeMethod<void>('verifyApk', release.installationArguments(path));

  @override
  Future<bool> openPermissionSettings() async =>
      await _channel.invokeMethod<bool>('openInstallPermissionSettings') ??
      false;

  @override
  Future<bool> install(AppRelease release, String path) async =>
      await _channel.invokeMethod<bool>(
        'installApk',
        release.installationArguments(path),
      ) ??
      false;

  @override
  Stream<LateInstallResult> get lateInstallResults => _lateResults.stream;

  Future<void> _onNativeCall(MethodCall call) async {
    if (call.method != 'lateInstallResult' || _lateResults.isClosed) return;
    final arguments = call.arguments as Map;
    final code = arguments['code'] as String?;
    _lateResults.add(
      LateInstallResult(
        code == null
            ? null
            : PlatformException(
                code: code,
                message: arguments['message'] as String?,
              ),
      ),
    );
  }

  @override
  Future<void> remove(String path) async {
    final file = File(path);
    if (await file.exists()) await file.parent.delete(recursive: true);
  }

  @override
  Future<void> openDownloadPage(AppRelease release) =>
      throw UnsupportedError('Android 在 App 内下载安装');

  @override
  void dispose() {
    unawaited(_lateResults.close());
    _dio.close(force: true);
  }

  static void _checkCancelled(CancelToken token) {
    if (token.isCancelled) throw token.cancelError!;
  }
}

/// 电脑版（macOS / Windows）：和 Android 读同一份 update.json，只比较版本号；
/// 有新版本时用浏览器打开发布页面，让用户下载对应平台的压缩包。
class DesktopAppUpdateRepository implements AppUpdateRepository {
  final Dio _dio;
  final String manifestUrl;
  final Future<PackageInfo> Function() _packageInfo;
  final Future<bool> Function(Uri url) _openUrl;

  DesktopAppUpdateRepository({
    Dio? dio,
    this.manifestUrl = AppUpdates.manifestUrl,
    Future<PackageInfo> Function()? packageInfo,
    Future<bool> Function(Uri url)? openUrl,
  }) : _dio =
           dio ?? Dio(BaseOptions(connectTimeout: const Duration(seconds: 15))),
       _packageInfo = packageInfo ?? PackageInfo.fromPlatform,
       _openUrl =
           openUrl ??
           ((url) => launchUrl(url, mode: LaunchMode.externalApplication));

  /// 发布流程只出 macOS 和 Windows 的压缩包
  @override
  bool get supported => Platform.isMacOS || Platform.isWindows;

  @override
  bool get installsInApp => false;

  @override
  Future<UpdateCheckResult> check(CancelToken token) async {
    AppUpdates.requireHttps(manifestUrl);
    final info = await _packageInfo();
    final release = await fetchAppRelease(_dio, manifestUrl, token);
    // 构建号就是 pubspec 的 +N，和 Android versionCode 同一个数
    final build = int.tryParse(info.buildNumber);
    final newer = build != null
        ? release.versionCode > build
        : compareVersionNames(release.versionName, info.version) > 0;
    return UpdateCheckResult(info.version, newer ? release : null);
  }

  @override
  Future<void> openDownloadPage(AppRelease release) async {
    if (!await _openUrl(releasePageOf(release))) {
      throw const FormatException('无法打开浏览器，请到 GitHub Releases 下载新版本');
    }
  }

  @override
  Future<String> download(
    AppRelease release,
    CancelToken token,
    void Function(int bytes) onProgress,
  ) => throw UnsupportedError('电脑版在浏览器下载');

  @override
  Future<void> verify(AppRelease release, String path) =>
      throw UnsupportedError('电脑版在浏览器下载');

  @override
  Future<bool> openPermissionSettings() async => false;

  @override
  Stream<LateInstallResult> get lateInstallResults => const Stream.empty();

  @override
  Future<bool> install(AppRelease release, String path) =>
      throw UnsupportedError('电脑版在浏览器下载');

  @override
  Future<void> remove(String path) async {}

  @override
  void dispose() => _dio.close(force: true);
}

/// 读取并解析发布的 update.json（只接受 HTTPS，最多 64 KB）。
Future<AppRelease> fetchAppRelease(
  Dio dio,
  String manifestUrl,
  CancelToken token,
) async {
  final text = await getBoundedText(
    dio,
    manifestUrl,
    headers: {'Cache-Control': 'no-cache'},
    maxBytes: 64 * 1024,
    receiveTimeout: const Duration(seconds: 15),
    cancelToken: token,
    redirectValidator: (uri) => AppUpdates.requireHttps(uri.toString()),
  );
  final decoded = jsonDecode(text);
  if (decoded is! Map<String, dynamic>) {
    throw const FormatException('更新信息不是 JSON 对象');
  }
  return AppRelease.fromJson(decoded);
}

/// 新版本的发布页面：update.json 里的 downloadUrl 是
/// `https://github.com/<owner>/<repo>/releases/download/<tag>/<file>`，
/// 发布页面是同一个 tag 的 `releases/tag/<tag>`，上面有各平台的压缩包。
Uri releasePageOf(AppRelease release) {
  final uri = AppUpdates.requireHttps(release.downloadUrl);
  final path = uri.pathSegments;
  if (uri.host != 'github.com' ||
      path.length != 6 ||
      path[2] != 'releases' ||
      path[3] != 'download') {
    throw const FormatException('更新信息里没有可用的下载页面');
  }
  return Uri(
    scheme: 'https',
    host: 'github.com',
    pathSegments: [path[0], path[1], 'releases', 'tag', path[4]],
  );
}

/// 比较 `1.2.3` 这样的版本名（忽略 `+构建号`，缺的段按 0 算）。
int compareVersionNames(String a, String b) {
  List<int> parts(String value) => value
      .split('+')
      .first
      .split('.')
      .map((part) => int.tryParse(part) ?? 0)
      .toList();
  final left = parts(a);
  final right = parts(b);
  final length = left.length > right.length ? left.length : right.length;
  for (var i = 0; i < length; i++) {
    final x = i < left.length ? left[i] : 0;
    final y = i < right.length ? right[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}
