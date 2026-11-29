import 'dart:async';

import 'package:flutter/material.dart';

import '../theme/adaptive_theme.dart';

final _dismissFeedback = Expando<VoidCallback>();

/// Shows transient feedback without interrupting the current task.
void showAppFeedback(
  BuildContext context,
  String message, {
  bool isError = false,
  Duration duration = const Duration(seconds: 3),
}) {
  final colors = Theme.of(context).colorScheme;
  final background = isError ? colors.errorContainer : colors.inverseSurface;
  final foreground = isError ? colors.onErrorContainer : colors.onInverseSurface;
  final overlay = Overlay.maybeOf(context);
  if (AdaptiveThemeHelper.isIos(context) && overlay != null) {
    _dismissFeedback[overlay]?.call();
    late final Timer timer;
    late final OverlayEntry entry;
    void dismiss() {
      timer.cancel();
      _dismissFeedback[overlay] = null;
      entry.remove();
      entry.dispose();
    }

    entry = OverlayEntry(
      builder: (context) => Positioned(
        top: MediaQuery.paddingOf(context).top + 8,
        left: 16,
        right: 16,
        child: IgnorePointer(
          child: Semantics(
            liveRegion: true,
            child: Material(
              color: background,
              borderRadius: BorderRadius.circular(12),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                child: Text(message, style: TextStyle(color: foreground)),
              ),
            ),
          ),
        ),
      ),
    );
    overlay.insert(entry);
    timer = Timer(duration, dismiss);
    _dismissFeedback[overlay] = dismiss;
    return;
  }

  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    messenger?.hideCurrentSnackBar();
    messenger?.showSnackBar(
      SnackBar(
        content: Text(message, style: TextStyle(color: foreground)),
        behavior: SnackBarBehavior.floating,
        backgroundColor: background,
        duration: duration,
      ),
    );
  } on FlutterError {
    // A body-only surface may have no registered Scaffold.
  } on AssertionError {
    // A body-only surface may have no registered Scaffold.
  }
}
