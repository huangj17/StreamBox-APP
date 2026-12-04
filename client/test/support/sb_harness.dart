import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:streambox/core/theme/app_theme.dart';
import 'package:streambox/data/cover/cover_resolver.dart';
import 'package:streambox/core/platform/voice_input.dart';
import 'package:streambox/data/cover/providers.dart';
import 'package:streambox/data/hot/hot_search_repository.dart';
import 'package:streambox/features/search/providers/search_provider.dart';
import 'package:streambox/ui/appearance.dart';
import 'package:streambox/ui/root.dart';

/// 电视设计画布尺寸（1080p 电视的逻辑分辨率 960×540 在画布里正好是 1920×1080）
const sbTvSize = Size(1920, 1080);

/// 把测试窗口设成电视 1080p（设计像素 1:1），测试结束自动复原。
void useTvScreen(WidgetTester tester, {Size size = sbTvSize}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
}

/// 用 v3 根组件包一层（外观、设计画布、焦点策略、全局按键、背景、Toast）。
///
/// [router] 传了就用 `MaterialApp.router`，否则 [home] 作为首页。
Widget sbTestApp({
  Widget? home,
  RouterConfig<Object>? router,
  bool mobile = false,
  bool rootRouter = false,
}) {
  Widget builder(BuildContext context, Widget? child) => SbRoot(
    startHint: false,
    mobile: mobile,
    router: rootRouter && router is GoRouter ? router : null,
    child: child!,
  );
  if (router != null) {
    return MaterialApp.router(
      theme: AppTheme.dark,
      debugShowCheckedModeBanner: false,
      routerConfig: router,
      builder: builder,
    );
  }
  return MaterialApp(
    theme: AppTheme.dark,
    debugShowCheckedModeBanner: false,
    home: home,
    builder: builder,
  );
}

/// 截图调试用：加载真实中文字体和图标字体（只在本机 macOS 上有效，CI 上跳过）。
Future<void> loadSbFonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    final bytes = f.readAsBytesSync();
    final loader = FontLoader(family)
      ..addFont(Future.value(ByteData.view(bytes.buffer)));
    await loader.load();
  }

  await load('Roboto', '/Library/Fonts/Arial Unicode.ttf');
  final root = Platform.environment['FLUTTER_ROOT'];
  if (root != null) {
    await load(
      'MaterialIcons',
      '$root/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
  }
}

/// 不查封面（测试里没有网络）：`coverResolverProvider.overrideWithValue(SbNoCover())`
class SbNoCover extends CoverResolver {
  @override
  Future<ResolvedCover?> resolve(String title, String? year) async => null;
}

/// v3 组件测试常用覆盖：不查封面；界面效果固定为「均衡」（测试主机是 macOS，
/// 自动档会选「完整」，背景推拉是无限循环动画，pumpAndSettle 等不到结束）。
List<Override> sbTestOverrides({
  FxSetting fx = FxSetting.mid,
  List<HotTitle> hot = const [],
  VoiceInput? voice,
}) => [
  coverResolverProvider.overrideWithValue(SbNoCover()),
  // 热搜走豆瓣网络请求，测试里默认为空（搜索页退回最近更新）
  hotSearchProvider.overrideWith((ref) async => hot),
  voiceInputProvider.overrideWithValue(voice ?? SbNoVoice()),
  appearanceProvider.overrideWith((ref) => AppearanceNotifier(null)..setFx(fx)),
];

/// 测试里没有系统语音识别
class SbNoVoice extends VoiceInput {
  @override
  Future<bool> available() async => false;
  @override
  Future<String?> listen() async => null;
}
