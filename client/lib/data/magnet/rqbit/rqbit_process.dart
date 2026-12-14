import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'rqbit_client.dart';
import 'rqbit_trackers.dart';

/// 磁力引擎为什么用不了
enum MagnetEngineError {
  /// 不是 macOS / Windows
  unsupported,

  /// 安装包里没有 rqbit
  missing,

  /// 启动后很快退出了，或者半路退出
  crashed,

  /// 启动了但一直没准备好
  notReady,
}

class MagnetEngineException implements Exception {
  const MagnetEngineException(this.kind, this.message);

  final MagnetEngineError kind;

  /// 可以直接给用户看
  final String message;

  @override
  String toString() => 'MagnetEngineException(${kind.name}, $message)';
}

/// 边下边播的引擎：用到时才启动，空闲或退出 App 时关掉。测试里换成假的。
abstract class MagnetEngine {
  /// 这个平台、这个安装包能不能用（同步检查文件，详情页用）
  bool get available;

  /// 已经在运行
  bool get running;

  /// 启动（已经在运行时直接返回）。失败抛 [MagnetEngineException]。
  Future<RqbitEndpoint> ensureStarted();

  Future<void> shutdown();
}

/// 找随包附带的 rqbit：和 App 的可执行文件放在同一个目录
/// （macOS：`StreamBox.app/Contents/MacOS/rqbit`；Windows：`streambox.exe` 旁边）。
abstract final class RqbitBinary {
  static File? locate({String? executable}) {
    if (kIsWeb || !(Platform.isMacOS || Platform.isWindows)) return null;
    final exe = File(executable ?? Platform.resolvedExecutable);
    final name = Platform.isWindows ? 'rqbit.exe' : 'rqbit';
    final file = File('${exe.parent.path}${Platform.pathSeparator}$name');
    return file.existsSync() ? file : null;
  }
}

typedef ProcessStarter =
    Future<Process> Function(
      String executable,
      List<String> arguments,
      Map<String, String> environment,
    );

Future<Process> _startProcess(
  String executable,
  List<String> arguments,
  Map<String, String> environment,
) => Process.start(
  executable,
  arguments,
  environment: environment,
  includeParentEnvironment: false,
);

/// 随包附带的 rqbit 子进程。
///
/// - 只听 127.0.0.1 的随机端口，随机 Basic 认证（只经环境变量传给它）。
/// - 不做会话持久化（App 自己管缓存目录，再添加时 rqbit 会校验已下载的部分），
///   不做局域网广播，上传限速 1 MB/s。
/// - 起播快一些：在路由器上用 UPnP 映射节点端口（内网里的节点也能连进来，
///   引擎关掉时撤掉），每个种子都多问一组公共 tracker（[rqbitPublicTrackers]，
///   写在 state 目录的 `trackers.txt`，写不了就不带）。
/// - stdout / stderr 一直读着（不读满了会卡住 rqbit），只留最后 50 行用来报错。
/// - macOS：上次 App 崩溃留下的 rqbit 用 pid 文件里的凭据确认是自己的再结束；
///   Windows：启动后交给 runner 放进 Job Object，App 退出时系统一起结束它。
class RqbitProcess implements MagnetEngine {
  RqbitProcess({
    required this.downloads,
    required this.state,
    File? Function()? locate,
    ProcessStarter? start,
    RqbitClient Function(RqbitEndpoint endpoint)? client,
    MethodChannel? windowsChannel,
    bool? supported,
    this.readyTimeout = const Duration(seconds: 8),
  }) : _supported =
           supported ?? (!kIsWeb && (Platform.isMacOS || Platform.isWindows)),
       _locate = locate ?? RqbitBinary.locate,
       _start = start ?? _startProcess,
       _client = client ?? RqbitClient.new,
       _windows = windowsChannel ?? const MethodChannel('com.streambox/magnet');

  /// 下载目录（rqbit 的默认 output folder；每个种子另有自己的子目录）
  final Future<Directory> Function() downloads;

  /// 放 pid 文件的目录
  final Future<Directory> Function() state;
  final Duration readyTimeout;

  final bool _supported;
  final File? Function() _locate;
  final ProcessStarter _start;
  final RqbitClient Function(RqbitEndpoint) _client;
  final MethodChannel _windows;

  static const _user = 'streambox';
  static const uploadLimit = 1 << 20;

  Process? _process;
  RqbitEndpoint? _endpoint;
  Future<RqbitEndpoint>? _starting;
  Completer<void>? _cancel;
  Future<void>? _stopping;
  bool _closed = false;
  Future<void> Function()? _removePid;
  Future<void>? _reaping;
  final _log = ListQueue<String>();

  @override
  bool get available => _supported && _locate() != null;

  @override
  bool get running => _process != null && _endpoint != null;

  /// 最后几行输出（报错用）
  String get recentLog => _log.join('\n');

  @override
  Future<RqbitEndpoint> ensureStarted() {
    if (_closed) return Future.error(_cancelled);
    final stopping = _stopping;
    if (stopping != null) return stopping.then((_) => ensureStarted());
    final ep = _endpoint;
    if (ep != null && _process != null) return Future.value(ep);
    if (_starting != null) return _starting!;
    _cancel = Completer<void>();
    return _starting = _launch().whenComplete(() {
      _starting = null;
      _cancel = null;
    });
  }

  static const _cancelled = MagnetEngineException(
    MagnetEngineError.notReady,
    '磁力引擎启动已取消',
  );

  void _checkCancelled() {
    if (_cancel!.isCompleted) throw _cancelled;
  }

  /// App 启动时调用一次（macOS）：上次崩溃留下的 rqbit 马上结束，不等到下次
  /// 磁力播放。
  Future<void> reapStale() => _reaping ??= () async {
    if (!_supported || !Platform.isMacOS) return;
    try {
      final dir = await state();
      // 已经在启动了：启动时自己会清
      if (_process != null || _starting != null) return;
      await _reapStale(File('${dir.path}${Platform.pathSeparator}rqbit.pid'));
    } catch (_) {}
  }();

  /// 启动出的非预期错误（沙盒不让运行、目录建不了……）也算引擎的问题
  Future<RqbitEndpoint> _launch() async {
    try {
      return await _launchChecked();
    } on MagnetEngineException {
      rethrow;
    } catch (e) {
      final why = switch (e) {
        ProcessException(:final message) => message,
        FileSystemException(:final message) => message,
        _ => '',
      };
      throw MagnetEngineException(
        MagnetEngineError.crashed,
        why.isEmpty ? '磁力引擎启动失败' : '磁力引擎启动失败：$why',
      );
    }
  }

  Future<RqbitEndpoint> _launchChecked() async {
    if (!_supported) {
      throw const MagnetEngineException(
        MagnetEngineError.unsupported,
        '磁力播放只支持 macOS 和 Windows',
      );
    }
    final bin = _locate();
    if (bin == null) {
      throw MagnetEngineException(
        MagnetEngineError.missing,
        kDebugMode
            ? '没有找到 rqbit：先在 client/ 下运行 tool/fetch_rqbit.sh，再重新构建'
            : '这个安装包缺少磁力播放组件，请重新下载安装最新版本',
      );
    }
    final dir = await state();
    await dir.create(recursive: true);
    final pidFile = File('${dir.path}${Platform.pathSeparator}rqbit.pid');
    await _reaping;
    _checkCancelled();
    if (Platform.isMacOS) await _reapStale(pidFile);
    final out = await downloads();
    await out.create(recursive: true);
    final trackers = File('${dir.path}${Platform.pathSeparator}trackers.txt');
    final withTrackers = await _writeQuietly(
      trackers,
      '${rqbitPublicTrackers.join('\n')}\n',
    );

    MagnetEngineException? last;
    for (var attempt = 0; attempt < 3; attempt++) {
      _checkCancelled();
      try {
        return await _spawn(
          bin,
          out,
          pidFile,
          trackers: withTrackers ? trackers : null,
        );
      } on MagnetEngineException catch (e) {
        // 端口刚好被别人占了之类：换个端口再试
        last = e;
        if (e.kind != MagnetEngineError.crashed) rethrow;
      }
    }
    throw last!;
  }

  Future<RqbitEndpoint> _spawn(
    File bin,
    Directory out,
    File pidFile, {
    File? trackers,
  }) async {
    final api = await _freePort();
    final peer = await _freePort();
    final random = Random.secure();
    final pass = base64Url
        .encode(List.generate(24, (_) => random.nextInt(256)))
        .replaceAll('=', '');
    final env = {
      for (final e in Platform.environment.entries)
        if (!e.key.toUpperCase().startsWith('RQBIT_')) e.key: e.value,
      'RQBIT_HTTP_BASIC_AUTH_USERPASS': '$_user:$pass',
    };
    _log.clear();
    _checkCancelled();
    final process = await _start(bin.path, [
      '-v',
      'warn',
      '--http-api-listen-addr',
      '127.0.0.1:$api',
      '--listen-port',
      '$peer',
      '--disable-lsd',
      if (trackers != null) ...['--trackers-filename', trackers.path],
      '--ratelimit-upload',
      '$uploadLimit',
      'server',
      'start',
      '--disable-persistence',
      out.path,
    ], env);
    // Process.start 返回即接管，不能等到 HTTP 就绪才允许退出逻辑找到它。
    _process = process;
    try {
      _checkCancelled();
      final endpoint = RqbitEndpoint(
        base: Uri.parse('http://127.0.0.1:$api/'),
        authorization: 'Basic ${base64.encode(utf8.encode('$_user:$pass'))}',
      );
      final cancelled = _cancel!.future;
      await Future.any([_watch(process, endpoint, pidFile), cancelled]);
      _checkCancelled();
      await Future.any([_waitReady(process, endpoint), cancelled]);
      _checkCancelled();
      _checkAlive(process);
      _endpoint = endpoint;
      return endpoint;
    } catch (_) {
      await _terminate(force: true);
      await _reaping;
      rethrow;
    }
  }

  Future<void> _watch(
    Process process,
    RqbitEndpoint endpoint,
    File pidFile,
  ) async {
    for (final s in [process.stdout, process.stderr]) {
      s
          .transform(const Utf8Decoder(allowMalformed: true))
          .transform(const LineSplitter())
          .listen(_remember, onError: (_) {});
    }
    Future<bool>? writing;
    if (Platform.isMacOS) {
      writing = _writeQuietly(
        pidFile,
        jsonEncode({
          'pid': process.pid,
          'base': endpoint.base.toString(),
          'auth': endpoint.authorization,
        }),
      );
      _removePid = () async {
        await writing;
        await _deleteQuietly(pidFile);
      };
    }
    unawaited(
      process.exitCode.then((_) {
        if (identical(_process, process)) {
          _process = null;
          _endpoint = null;
          _reaping = _removePid?.call();
          _removePid = null;
        }
      }),
    );
    if (Platform.isWindows) {
      try {
        await _windows.invokeMethod<bool>('bindChild', process.pid);
      } catch (_) {
        // 没绑上也能用，只是 App 崩溃时 rqbit 不会跟着退出
      }
    }
    await writing;
  }

  void _checkAlive(Process process) {
    if (!identical(_process, process)) {
      throw MagnetEngineException(
        MagnetEngineError.crashed,
        '磁力引擎启动失败${_tail()}',
      );
    }
  }

  Future<void> _waitReady(Process process, RqbitEndpoint endpoint) async {
    final client = _client(endpoint);
    final deadline = DateTime.now().add(readyTimeout);
    while (true) {
      _checkAlive(process);
      try {
        final hello = await client.hello(
          timeout: const Duration(milliseconds: 800),
        );
        if (hello['server'] == 'rqbit') return;
      } on RqbitException catch (e) {
        if (e.status == 401) {
          throw const MagnetEngineException(
            MagnetEngineError.notReady,
            '磁力引擎认证不对',
          );
        }
      }
      if (DateTime.now().isAfter(deadline)) {
        throw MagnetEngineException(
          MagnetEngineError.notReady,
          '磁力引擎没有启动起来${_tail()}',
        );
      }
      await Future<void>.delayed(const Duration(milliseconds: 200));
    }
  }

  void _remember(String line) {
    _log.add(line);
    while (_log.length > 50) {
      _log.removeFirst();
    }
  }

  String _tail() {
    final lines = _log.where((l) => l.trim().isNotEmpty).toList();
    if (lines.isEmpty) return '';
    return '：${lines.last.trim()}';
  }

  static Future<int> _freePort() async {
    final s = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = s.port;
    await s.close();
    return port;
  }

  /// 上次 App 崩溃留下的 rqbit：用 pid 文件里的地址和凭据问一下，确实是它
  /// （回答 rqbit）才结束这个进程，免得误杀 pid 被复用的别的程序。
  Future<void> _reapStale(File pidFile) async {
    if (!await pidFile.exists()) return;
    try {
      final json = jsonDecode(await pidFile.readAsString());
      if (json is Map &&
          json['pid'] is int &&
          json['base'] is String &&
          json['auth'] is String) {
        final client = _client(
          RqbitEndpoint(
            base: Uri.parse(json['base'] as String),
            authorization: json['auth'] as String,
          ),
        );
        final hello = await client.hello(timeout: const Duration(seconds: 1));
        if (hello['server'] == 'rqbit') {
          final pid = json['pid'] as int;
          Process.killPid(pid);
          await Future<void>.delayed(const Duration(milliseconds: 500));
          Process.killPid(pid, ProcessSignal.sigkill);
        }
      }
    } catch (_) {
      // 问不通：要么早就退出了，要么不是我们的
    }
    await _deleteQuietly(pidFile);
  }

  /// App 退出后，即使有尚未完成的预热或换集回调，也不能再拉起子进程。
  Future<void> close() {
    _closed = true;
    return shutdown();
  }

  @override
  Future<void> shutdown() =>
      _stopping ??= _stop().whenComplete(() => _stopping = null);

  Future<void> _stop() async {
    final starting = _starting;
    _cancel?.complete();
    // 已有句柄立即结束；Process.start 还没返回时，由 _spawn 收到句柄后收尾。
    final stopping = _terminate(force: !running);
    if (starting != null) {
      try {
        await starting;
      } catch (_) {}
    }
    await stopping;
    await _reaping;
  }

  Future<void> _terminate({required bool force}) async {
    final process = _process;
    if (process == null) return;
    _process = null;
    _endpoint = null;
    final removePid = _removePid;
    _removePid = null;
    process.kill(force ? ProcessSignal.sigkill : ProcessSignal.sigterm);
    final done = await process.exitCode
        .then((_) => true)
        .timeout(const Duration(milliseconds: 1500), onTimeout: () => false);
    if (!done && !force) process.kill(ProcessSignal.sigkill);
    await removePid?.call();
  }

  static Future<void> _deleteQuietly(File f) async {
    try {
      if (await f.exists()) await f.delete();
    } catch (_) {}
  }

  static Future<bool> _writeQuietly(File f, String text) async {
    try {
      await f.writeAsString(text, flush: true);
      return true;
    } catch (_) {
      return false;
    }
  }
}
