import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'app_color_theme.dart';

class IosTheme {
  static CupertinoThemeData get lightTheme => _fromScheme(AppColorTheme.light);
  static CupertinoThemeData get darkTheme => _fromScheme(AppColorTheme.dark);

  static CupertinoThemeData _fromScheme(ColorScheme scheme) {
    return CupertinoThemeData(
      brightness: scheme.brightness,
      primaryColor: scheme.primary,
      primaryContrastingColor: scheme.onPrimary,
      scaffoldBackgroundColor: scheme.surface,
      barBackgroundColor: scheme.surface.withValues(alpha: 0.8),
      textTheme: CupertinoTextThemeData(
        primaryColor: scheme.primary,
        textStyle: TextStyle(
          fontFamily: '.SF Pro Text',
          fontSize: 16,
          color: scheme.onSurface,
        ),
        navTitleTextStyle: TextStyle(
          fontFamily: '.SF Pro Display',
          fontSize: 17,
          fontWeight: FontWeight.w600,
          color: scheme.onSurface,
          letterSpacing: -0.4,
        ),
        navLargeTitleTextStyle: TextStyle(
          fontFamily: '.SF Pro Display',
          fontSize: 34,
          fontWeight: FontWeight.w700,
          color: scheme.onSurface,
          letterSpacing: -0.8,
        ),
      ),
    );
  }
}
