import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

class AdaptiveThemeHelper {
  /// Automatically checks whether iOS Cupertino style should be rendered based on host device OS.
  static bool isIos(BuildContext context) {
    if (kIsWeb) return false;
    try {
      final platform = Theme.of(context).platform;
      if (platform == TargetPlatform.iOS || platform == TargetPlatform.macOS) {
        return true;
      }
    } catch (_) {
      // Fallback to defaultTargetPlatform if context lacks Theme widget (e.g. unmounted in unit tests)
    }
    return defaultTargetPlatform == TargetPlatform.iOS ||
        defaultTargetPlatform == TargetPlatform.macOS;
  }
}

/// Durations for app-owned transitions. Routes use their platform defaults.
abstract final class AppMotion {
  static const fast = Duration(milliseconds: 120);
  static const selection = Duration(milliseconds: 160);
  static const content = Duration(milliseconds: 220);
  static const layout = Duration(milliseconds: 320);

  static Duration duration(BuildContext context, Duration preferred) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : preferred;
}
