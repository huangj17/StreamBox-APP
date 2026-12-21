import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/app_release.dart';
import '../../data/updates/app_update_repository.dart';

final appUpdateRepositoryProvider = Provider<AppUpdateRepository>((ref) {
  final AppUpdateRepository repository = Platform.isAndroid
      ? AndroidAppUpdateRepository()
      : DesktopAppUpdateRepository();
  ref.onDispose(repository.dispose);
  return repository;
});

final appUpdateProvider =
    StateNotifierProvider<AppUpdateController, AppUpdateState>(
      (ref) => AppUpdateController(ref.watch(appUpdateRepositoryProvider)),
    );

enum UpdatePhase {
  idle,
  checking,
  current,
  available,
  downloading,
  verifying,
  ready,
  permissionRequired,
  installing,
  error,
}

class AppUpdateState {
  final bool supported;
  final UpdatePhase phase;
  final AppRelease? release;
  final String? apkPath;
  final String? message;
  final String? installedVersion;
  final int received;

  const AppUpdateState({
    this.supported = true,
    this.phase = UpdatePhase.idle,
    this.release,
    this.apkPath,
    this.message,
    this.installedVersion,
    this.received = 0,
  });

  bool get busy => {
    UpdatePhase.checking,
    UpdatePhase.downloading,
    UpdatePhase.verifying,
    UpdatePhase.installing,
  }.contains(phase);

  String get status =>
      message ??
      switch (phase) {
        UpdatePhase.idle => '可检查新版本',
        UpdatePhase.checking => '正在检查更新…',
        UpdatePhase.current => '当前已是最新版本',
        UpdatePhase.available => '发现新版本 v${release?.versionName}',
        UpdatePhase.downloading => '正在下载安装包…',
        UpdatePhase.verifying => '正在校验安装包…',
        UpdatePhase.ready => '安装包已校验，可以安装',
        UpdatePhase.permissionRequired => '请允许 StreamBox 安装应用，返回后继续升级',
        UpdatePhase.installing => '请在系统安装界面确认升级',
        UpdatePhase.error => '更新失败，请重试',
      };

  AppUpdateState copyWith({
    required UpdatePhase phase,
    String? message,
    int? received,
    String? apkPath,
  }) => AppUpdateState(
    supported: supported,
    phase: phase,
    release: release,
    installedVersion: installedVersion,
    apkPath: apkPath ?? this.apkPath,
    received: received ?? this.received,
    message: message,
  );
}

class AppUpdateController extends StateNotifier<AppUpdateState> {
  final AppUpdateRepository _repository;
  CancelToken? _token;
  int _operation = 0;
  bool _waitingForPermission = false;
  bool _openingSettings = false;
  late final StreamSubscription<LateInstallResult> _lateResults;

  AppUpdateController(this._repository)
    : super(AppUpdateState(supported: _repository.supported)) {
    _lateResults = _repository.lateInstallResults.listen(_onLateResult);
  }

  bool _active(int operation) => mounted && operation == _operation;

  Future<void> check() async {
    if (!state.supported || state.busy) return;
    final previousPath = state.apkPath;
    final operation = ++_operation;
    final token = _token = CancelToken();
    state = AppUpdateState(
      phase: UpdatePhase.checking,
      installedVersion: state.installedVersion,
    );
    try {
      if (previousPath != null) await _repository.remove(previousPath);
      final result = await _repository.check(token);
      if (!_active(operation)) return;
      state = AppUpdateState(
        phase: result.release == null
            ? UpdatePhase.current
            : UpdatePhase.available,
        release: result.release,
        installedVersion: result.installedVersion,
      );
    } catch (error) {
      if (_active(operation)) {
        state = state.copyWith(
          phase: UpdatePhase.error,
          message: _message(error),
        );
      }
    }
  }

  /// 电脑版：用浏览器打开新版本的下载页面，面板留着显示结果。
  Future<void> openDownloadPage() async {
    final release = state.release;
    if (release == null || state.busy) return;
    final operation = ++_operation;
    try {
      await _repository.openDownloadPage(release);
      if (_active(operation)) {
        state = state.copyWith(
          phase: UpdatePhase.available,
          message: '已在浏览器打开下载页面',
        );
      }
    } catch (error) {
      if (_active(operation)) {
        state = state.copyWith(
          phase: UpdatePhase.error,
          message: _message(error),
        );
      }
    }
  }

  void leaveDialog() {
    _waitingForPermission = false;
    cancelTransfer();
  }

  Future<void> download() async {
    final release = state.release;
    if (release == null || state.busy || state.apkPath != null) return;
    final operation = ++_operation;
    final token = _token = CancelToken();
    state = state.copyWith(phase: UpdatePhase.downloading, received: 0);
    String? path;
    var keep = false;
    try {
      path = await _repository.download(release, token, (bytes) {
        if (_active(operation)) {
          state = state.copyWith(
            phase: UpdatePhase.downloading,
            received: bytes,
          );
        }
      });
      if (!_active(operation)) return;
      state = state.copyWith(phase: UpdatePhase.verifying);
      await _repository.verify(release, path);
      if (!_active(operation)) return;
      keep = true;
      state = state.copyWith(phase: UpdatePhase.ready, apkPath: path);
    } catch (error) {
      if (_active(operation)) {
        state = state.copyWith(
          phase: UpdatePhase.error,
          message: _message(error),
        );
      }
    } finally {
      if (!keep && path != null) await _repository.remove(path);
    }
  }

  void cancelTransfer() {
    if (!{
      UpdatePhase.checking,
      UpdatePhase.downloading,
      UpdatePhase.verifying,
    }.contains(state.phase)) {
      return;
    }
    ++_operation;
    _token?.cancel('用户取消');
    state = state.copyWith(
      phase: state.release == null ? UpdatePhase.idle : UpdatePhase.available,
      received: 0,
    );
  }

  Future<void> install() async {
    final release = state.release;
    final path = state.apkPath;
    if (release == null || path == null || state.busy) return;
    _waitingForPermission = false;
    final operation = ++_operation;
    state = state.copyWith(phase: UpdatePhase.installing);
    try {
      // 不先查「安装未知应用」权限：有的电视没有授权页，只有系统安装器会询问。
      // 系统没放行时原生端报 UPDATE_PERMISSION，再引导去设置。
      final installed = await _repository.install(release, path);
      if (!_active(operation)) return;
      state = state.copyWith(
        phase: UpdatePhase.ready,
        message: installed ? _installed : '已取消安装，可再次安装',
      );
    } catch (error) {
      if (_active(operation)) {
        if (error is PlatformException && error.code == 'UPDATE_INVALID_APK') {
          await _repository.remove(path);
          if (!_active(operation)) return;
          state = AppUpdateState(
            release: release,
            installedVersion: state.installedVersion,
            phase: UpdatePhase.error,
            message: _message(error),
          );
        } else {
          _installFailed(error);
        }
      }
    }
  }

  void _installFailed(Object error) => state = state.copyWith(
    phase: error is PlatformException && error.code == 'UPDATE_PERMISSION'
        ? UpdatePhase.permissionRequired
        : UpdatePhase.error,
    message: _message(error),
  );

  /// 已经提示过「没收到结果」，系统这时才说装成了还是没装成
  void _onLateResult(LateInstallResult result) {
    if (!mounted || state.apkPath == null || state.busy) return;
    _waitingForPermission = false;
    final error = result.error;
    if (error != null) return _installFailed(error);
    state = state.copyWith(phase: UpdatePhase.ready, message: _installed);
  }

  static const _installed = '安装完成，请重新打开 StreamBox';

  /// 去系统的授权页；设备没有授权页时直接再请求一次安装，由系统安装界面询问。
  Future<void> openPermissionSettings() async {
    if (state.phase != UpdatePhase.permissionRequired || _openingSettings) {
      return;
    }
    _openingSettings = true;
    _waitingForPermission = true;
    var opened = true;
    try {
      opened = await _repository.openPermissionSettings();
    } catch (error) {
      _waitingForPermission = false;
      if (mounted) {
        state = state.copyWith(
          phase: UpdatePhase.permissionRequired,
          message: _message(error),
        );
      }
    } finally {
      _openingSettings = false;
    }
    // 等待期间关掉了更新窗口就不装
    if (!opened && mounted && _waitingForPermission) await install();
  }

  Future<void> resumed() async {
    if (!_waitingForPermission ||
        state.phase != UpdatePhase.permissionRequired) {
      return;
    }
    _waitingForPermission = false;
    // Installation was already requested before opening system settings.
    await install();
  }

  static String _message(Object error) {
    if (error is FormatException) return error.message;
    if (error is PlatformException) return error.message ?? '系统安装失败，请重试';
    if (error is DioException) {
      if (error.response?.statusCode == 404) return '暂未发布更新信息，请稍后重试';
      return '网络连接失败，请检查网络后重试';
    }
    return '更新失败，请检查网络和可用存储空间后重试';
  }

  @override
  void dispose() {
    ++_operation;
    _token?.cancel('更新服务关闭');
    unawaited(_lateResults.cancel());
    super.dispose();
  }
}
