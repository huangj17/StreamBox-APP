import 'dart:async';

import 'package:streambox/data/lan/phone_input_server.dart';

/// 假的手机输入：不开真实端口，测试里用 [controller] 模拟手机提交
class FakePhoneSession implements PhoneInputSession {
  FakePhoneSession(this.kind);
  final PhoneInputKind kind;
  final controller = StreamController<String>.broadcast();
  bool closed = false;
  @override
  Uri get url => Uri.parse('http://192.168.1.20:7788/abc123');
  @override
  Stream<String> get submissions => controller.stream;
  @override
  Future<void> close() async {
    closed = true;
  }
}
