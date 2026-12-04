import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../../data/lan/phone_input_server.dart';
import '../../ui/controls.dart';
import '../../ui/overlays.dart';
import '../../ui/tokens.dart';

/// 打开一次手机输入（测试里换成假的，不开真实端口）
typedef PhoneInputStarter =
    Future<PhoneInputSession> Function(PhoneInputKind kind);

final phoneInputStarterProvider = Provider<PhoneInputStarter>(
  (ref) => PhoneInputServer.start,
);

/// 手机输入弹层的结果：手机提交的文字，或者选了「改用电视输入」
class PhoneInputResult {
  const PhoneInputResult.text(String this.text) : fallback = false;
  const PhoneInputResult.fallback() : text = null, fallback = true;

  final String? text;
  final bool fallback;
}

/// 手机输入（设计稿 `phoneSheet` / `addCfg`）：二维码 + 电脑上也能打开的地址
/// + 一行「改用电视输入」。手机提交后弹层自动关闭并返回文字；返回键关闭
/// 返回 null。没有局域网时二维码换成说明，只留改用电视输入。
Future<PhoneInputResult?> showPhoneInputSheet(
  BuildContext context, {
  required PhoneInputKind kind,
  required String fallbackTitle,
  String? fallbackSubtitle,
  BuildContext? from,
}) => showSbSheet<PhoneInputResult>(
  context,
  from: from,
  width: 760,
  builder: (_) => _PhoneInputSheet(
    kind: kind,
    fallbackTitle: fallbackTitle,
    fallbackSubtitle: fallbackSubtitle,
  ),
);

class _PhoneInputSheet extends ConsumerStatefulWidget {
  const _PhoneInputSheet({
    required this.kind,
    required this.fallbackTitle,
    this.fallbackSubtitle,
  });

  final PhoneInputKind kind;
  final String fallbackTitle;
  final String? fallbackSubtitle;

  @override
  ConsumerState<_PhoneInputSheet> createState() => _PhoneInputSheetState();
}

class _PhoneInputSheetState extends ConsumerState<_PhoneInputSheet> {
  PhoneInputSession? _session;
  StreamSubscription<String>? _sub;
  String? _error;
  bool _disposed = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final s = await ref.read(phoneInputStarterProvider)(widget.kind);
      if (_disposed) {
        unawaited(s.close());
        return;
      }
      _sub = s.submissions.listen(_received);
      setState(() => _session = s);
    } catch (e) {
      if (_disposed) return;
      setState(
        () =>
            _error = e is PhoneInputUnavailable ? e.message : '无法打开手机输入，请稍后再试',
      );
    }
  }

  void _received(String text) {
    if (_done || !mounted) return;
    _done = true;
    Navigator.of(context).pop(PhoneInputResult.text(text));
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_sub?.cancel());
    unawaited(_session?.close());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final search = widget.kind == PhoneInputKind.search;
    final url = _session?.url;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SbSheetHeader(
          title: search ? '手机输入' : '添加配置源',
          lead: search
              ? '用手机相机扫码，在手机网页里输入片名，电视会马上开始搜索。'
              : '用手机相机扫描二维码，在手机上粘贴配置地址，电视会自动收到。',
        ),
        const SizedBox(height: 6),
        Center(
          child: _error != null
              ? _Unavailable(message: _error!)
              : _QrBox(data: url?.toString()),
        ),
        const SizedBox(height: 20),
        Text(
          _error != null
              ? '手机和电视需要连在同一个局域网里'
              : url == null
              ? '正在打开手机输入…'
              : '手机和电视要在同一个局域网。没有手机时，也可以在电脑上打开 '
                    '${url.host}:${url.port}${url.path}',
          textAlign: TextAlign.center,
          style: const TextStyle(
            fontSize: 22,
            height: 1.5,
            color: SbColors.text2,
          ),
        ),
        const SizedBox(height: 24),
        SbOptionList(
          children: [
            SbOptionRow(
              debugLabel: 'phone-fallback',
              autofocus: true,
              icon: Icons.keyboard_alt_outlined,
              title: widget.fallbackTitle,
              subtitle: widget.fallbackSubtitle,
              trailing: const Icon(
                Icons.chevron_right_rounded,
                size: 32,
                color: SbColors.text2,
              ),
              onPressed: () =>
                  Navigator.of(context).pop(const PhoneInputResult.fallback()),
            ),
          ],
        ),
      ],
    );
  }
}

/// 白底圆角的二维码（`.qr`：260 见方，内边距 18，圆角 28）
class _QrBox extends StatelessWidget {
  const _QrBox({required this.data});
  final String? data;

  @override
  Widget build(BuildContext context) => Container(
    width: 260,
    height: 260,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: Colors.white,
      borderRadius: BorderRadius.circular(28),
    ),
    child: data == null
        ? const Center(
            child: SizedBox(
              width: 40,
              height: 40,
              child: CircularProgressIndicator(
                strokeWidth: 3,
                color: SbColors.ink,
              ),
            ),
          )
        : QrImageView(
            key: const ValueKey('phone-qr'),
            data: data!,
            padding: EdgeInsets.zero,
            backgroundColor: Colors.white,
            errorCorrectionLevel: QrErrorCorrectLevel.M,
            semanticsLabel: '手机输入二维码',
            eyeStyle: const QrEyeStyle(
              eyeShape: QrEyeShape.square,
              color: SbColors.ink,
            ),
            dataModuleStyle: const QrDataModuleStyle(
              dataModuleShape: QrDataModuleShape.square,
              color: SbColors.ink,
            ),
          ),
  );
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Container(
    width: 420,
    padding: const EdgeInsets.symmetric(horizontal: 30, vertical: 34),
    decoration: BoxDecoration(
      color: const Color(0x14FFFFFF),
      borderRadius: BorderRadius.circular(28),
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.wifi_off_rounded, size: 48, color: SbColors.text2),
        const SizedBox(height: 14),
        Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 24, height: 1.4),
        ),
      ],
    ),
  );
}
