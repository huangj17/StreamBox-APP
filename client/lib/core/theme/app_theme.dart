import 'package:flutter/material.dart';

import '../../ui/tokens.dart';

/// StreamBox 主题（v3 液态玻璃）。
///
/// 页面背景透明（舞台背景由 [SbRoot] 画在所有页面下面）；没有品牌强调色，
/// 焦点用白色点亮，状态只用 ok / warn / bad / live 四种颜色。
class AppTheme {
  static ThemeData get dark {
    final base = ThemeData(
      brightness: Brightness.dark,
      useMaterial3: true,
      splashFactory: NoSplash.splashFactory,
    );
    final text = base.textTheme.apply(
      bodyColor: SbColors.text,
      displayColor: SbColors.text,
    );
    return base.copyWith(
      scaffoldBackgroundColor: Colors.transparent,
      canvasColor: const Color(0xFF0E1218),
      colorScheme: const ColorScheme.dark(
        primary: Colors.white,
        onPrimary: SbColors.ink,
        secondary: Colors.white,
        onSecondary: SbColors.ink,
        surface: Color(0xFF0E1218),
        onSurface: SbColors.text,
        error: SbColors.bad,
        onError: SbColors.ink,
      ),
      textTheme: text,
      highlightColor: Colors.transparent,
      hoverColor: Colors.transparent,
      focusColor: Colors.transparent,
      splashColor: Colors.transparent,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.transparent,
        elevation: 0,
        scrolledUnderElevation: 0,
        foregroundColor: SbColors.text,
      ),
      iconTheme: const IconThemeData(color: SbColors.text),
      progressIndicatorTheme: const ProgressIndicatorThemeData(
        color: Colors.white,
        linearTrackColor: Color(0x33FFFFFF),
        circularTrackColor: Color(0x22FFFFFF),
      ),
      dividerTheme: const DividerThemeData(
        color: SbColors.hairline,
        thickness: 1,
      ),
      textSelectionTheme: const TextSelectionThemeData(
        cursorColor: Colors.white,
        selectionColor: Color(0x55FFFFFF),
        selectionHandleColor: Colors.white,
      ),
      snackBarTheme: const SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        backgroundColor: Color(0xE6141922),
        contentTextStyle: TextStyle(color: SbColors.text, fontSize: 22),
        shape: StadiumBorder(),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: const Color(0xF2121720),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(48)),
      ),
      pageTransitionsTheme: const PageTransitionsTheme(
        builders: {
          TargetPlatform.android: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.iOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.macOS: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.windows: FadeForwardsPageTransitionsBuilder(),
          TargetPlatform.linux: FadeForwardsPageTransitionsBuilder(),
        },
      ),
    );
  }
}
