import 'package:dynamic_color/dynamic_color.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../constants/colors.dart';

/// Paypr's Deep Teal palette for both appearance modes.
abstract final class AppColorTheme {
  static const seedColor = Color(0xFF006B60);

  static const light = ColorScheme(
    brightness: Brightness.light,
    primary: seedColor,
    onPrimary: Color(0xFFFFFFFF),
    primaryContainer: Color(0xFFA0F2DF),
    onPrimaryContainer: Color(0xFF00201B),
    secondary: Color(0xFF4A635E),
    onSecondary: Color(0xFFFFFFFF),
    secondaryContainer: Color(0xFFCCE8DF),
    onSecondaryContainer: Color(0xFF08201B),
    tertiary: Color(0xFF53647B),
    onTertiary: Color(0xFFFFFFFF),
    tertiaryContainer: Color(0xFFD7E4FD),
    onTertiaryContainer: Color(0xFF101D30),
    error: FinancialColors.lightExpense,
    onError: Color(0xFFFFFFFF),
    errorContainer: Color(0xFFF9DEDC),
    onErrorContainer: Color(0xFF410E0B),
    surface: Color(0xFFF7F9F8),
    onSurface: Color(0xFF191C1B),
    onSurfaceVariant: Color(0xFF404945),
    surfaceDim: Color(0xFFD6DEDA),
    surfaceBright: Color(0xFFF7F9F8),
    surfaceContainerLowest: Color(0xFFFFFFFF),
    surfaceContainerLow: Color(0xFFF0F4F2),
    surfaceContainer: Color(0xFFEBEFED),
    surfaceContainerHigh: Color(0xFFE3E9E6),
    surfaceContainerHighest: Color(0xFFDCE4E0),
    outline: Color(0xFF707974),
    outlineVariant: Color(0xFFC0C9C4),
    inverseSurface: Color(0xFF2D3431),
    onInverseSurface: Color(0xFFEFF4F1),
    inversePrimary: Color(0xFF80D5C4),
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
    surfaceTint: seedColor,
    primaryFixed: Color(0xFFA0F2DF),
    primaryFixedDim: Color(0xFF80D5C4),
    onPrimaryFixed: Color(0xFF00201B),
    onPrimaryFixedVariant: Color(0xFF005047),
    secondaryFixed: Color(0xFFCCE8DF),
    secondaryFixedDim: Color(0xFFB1CCC4),
    onSecondaryFixed: Color(0xFF08201B),
    onSecondaryFixedVariant: Color(0xFF334C46),
    tertiaryFixed: Color(0xFFD7E4FD),
    tertiaryFixedDim: Color(0xFFBBC8E1),
    onTertiaryFixed: Color(0xFF101D30),
    onTertiaryFixedVariant: Color(0xFF3B4B62),
  );

  static const dark = ColorScheme(
    brightness: Brightness.dark,
    primary: Color(0xFF80D5C4),
    onPrimary: Color(0xFF00382F),
    primaryContainer: Color(0xFF005047),
    onPrimaryContainer: Color(0xFFA0F2DF),
    secondary: Color(0xFFB1CCC4),
    onSecondary: Color(0xFF1C352F),
    secondaryContainer: Color(0xFF334C46),
    onSecondaryContainer: Color(0xFFCCE8DF),
    tertiary: Color(0xFFBBC8E1),
    onTertiary: Color(0xFF243349),
    tertiaryContainer: Color(0xFF3B4B62),
    onTertiaryContainer: Color(0xFFD7E4FD),
    error: FinancialColors.darkExpense,
    onError: Color(0xFF690005),
    errorContainer: Color(0xFF8C1D18),
    onErrorContainer: Color(0xFFFFDAD6),
    surface: Color(0xFF101412),
    onSurface: Color(0xFFE1E8E4),
    onSurfaceVariant: Color(0xFFBFC9C4),
    surfaceDim: Color(0xFF101412),
    surfaceBright: Color(0xFF373F3B),
    surfaceContainerLowest: Color(0xFF0B0F0D),
    surfaceContainerLow: Color(0xFF171D1A),
    surfaceContainer: Color(0xFF1D2421),
    surfaceContainerHigh: Color(0xFF282F2C),
    surfaceContainerHighest: Color(0xFF323B36),
    outline: Color(0xFF89948E),
    outlineVariant: Color(0xFF414A46),
    inverseSurface: Color(0xFFE1E8E4),
    onInverseSurface: Color(0xFF2D3431),
    inversePrimary: seedColor,
    shadow: Color(0xFF000000),
    scrim: Color(0xFF000000),
    surfaceTint: Color(0xFF80D5C4),
    primaryFixed: Color(0xFFA0F2DF),
    primaryFixedDim: Color(0xFF80D5C4),
    onPrimaryFixed: Color(0xFF00201B),
    onPrimaryFixedVariant: Color(0xFF005047),
    secondaryFixed: Color(0xFFCCE8DF),
    secondaryFixedDim: Color(0xFFB1CCC4),
    onSecondaryFixed: Color(0xFF08201B),
    onSecondaryFixedVariant: Color(0xFF334C46),
    tertiaryFixed: Color(0xFFD7E4FD),
    tertiaryFixedDim: Color(0xFFBBC8E1),
    onTertiaryFixed: Color(0xFF101D30),
    onTertiaryFixedVariant: Color(0xFF3B4B62),
  );

  static ColorScheme forBrightness(Brightness brightness) =>
      brightness == Brightness.dark ? dark : light;

  static Future<({ColorScheme light, ColorScheme dark})?>
  loadDeviceSchemes() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;

    try {
      final palette = await DynamicColorPlugin.getCorePalette().timeout(
        const Duration(seconds: 1),
      );
      if (palette == null) return null;

      ColorScheme buildScheme(Brightness brightness) {
        final scheme = palette.toColorScheme(brightness: brightness);
        final isDark = brightness == Brightness.dark;
        Color neutral(int tone) => Color(palette.neutral.get(tone));

        // The plugin conversion supplies the original Material roles. Fill the
        // newer tonal surfaces from the same system palette.
        return scheme.copyWith(
          surfaceDim: neutral(isDark ? 6 : 87),
          surfaceBright: neutral(isDark ? 24 : 98),
          surfaceContainerLowest: neutral(isDark ? 4 : 100),
          surfaceContainerLow: neutral(isDark ? 10 : 96),
          surfaceContainer: neutral(isDark ? 12 : 94),
          surfaceContainerHigh: neutral(isDark ? 17 : 92),
          surfaceContainerHighest: neutral(isDark ? 22 : 90),
          primaryFixed: Color(palette.primary.get(90)),
          primaryFixedDim: Color(palette.primary.get(80)),
          onPrimaryFixed: Color(palette.primary.get(10)),
          onPrimaryFixedVariant: Color(palette.primary.get(30)),
          secondaryFixed: Color(palette.secondary.get(90)),
          secondaryFixedDim: Color(palette.secondary.get(80)),
          onSecondaryFixed: Color(palette.secondary.get(10)),
          onSecondaryFixedVariant: Color(palette.secondary.get(30)),
          tertiaryFixed: Color(palette.tertiary.get(90)),
          tertiaryFixedDim: Color(palette.tertiary.get(80)),
          onTertiaryFixed: Color(palette.tertiary.get(10)),
          onTertiaryFixedVariant: Color(palette.tertiary.get(30)),
          surfaceTint: scheme.primary,
        );
      }

      final light = buildScheme(Brightness.light);
      final dark = buildScheme(Brightness.dark);
      if (light.primary == light.onPrimary ||
          dark.primary == dark.onPrimary ||
          light.surface == light.onSurface ||
          dark.surface == dark.onSurface) {
        return null;
      }
      return (light: light, dark: dark);
    } catch (error) {
      if (kDebugMode) debugPrint('Device colors unavailable: $error');
      return null;
    }
  }
}
