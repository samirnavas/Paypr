import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../theme/adaptive_theme.dart';
import 'draggable_modal_sheet.dart';
import 'adaptive_sheet.dart';

/// Class wrapper for displaying and structuring platform-adaptive form bottom sheets.
class AdaptiveFormSheet {
  /// Displays a modal form sheet adaptively styled for Cupertino (iOS/macOS)
  /// and Material 3 (Android/web/desktop).
  static Future<T?> show<T>({
    required BuildContext context,
    required Widget Function(BuildContext sheetContext) builder,
    String? title,
    String? doneLabel,
    VoidCallback? onDone,
    bool isDismissible = true,
    bool enableDrag = true,
    bool useRootNavigator = false,
    Future<bool> Function()? confirmDismiss,
  }) {
    return showAdaptiveFormSheet<T>(
      context: context,
      builder: builder,
      title: title,
      doneLabel: doneLabel,
      onDone: onDone,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      useRootNavigator: useRootNavigator,
      confirmDismiss: confirmDismiss,
    );
  }
}

/// Helper function to show a platform-adaptive form modal sheet.
Future<T?> showAdaptiveFormSheet<T>({
  required BuildContext context,
  required Widget Function(BuildContext sheetContext) builder,
  String? title,
  String? doneLabel,
  VoidCallback? onDone,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = false,
  Future<bool> Function()? confirmDismiss,
}) {
  final isIos = AdaptiveThemeHelper.isIos(context);
  return showAdaptiveSheet<T>(
    context: context,
    isScrollControlled: true,
    resizable: true,
    confirmDismiss: confirmDismiss,
    isDismissible: isDismissible,
    enableDrag: enableDrag,
    useRootNavigator: useRootNavigator,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) => _AdaptiveFormSheetWrapper(
      isIos: isIos,
      showHandle: enableDrag,
      title: title,
      doneLabel: doneLabel,
      onDone: onDone,
      child: builder(sheetContext),
    ),
  );
}

class _AdaptiveFormSheetWrapper extends StatelessWidget {
  final bool isIos;
  final bool showHandle;
  final String? title;
  final String? doneLabel;
  final VoidCallback? onDone;
  final Widget child;

  const _AdaptiveFormSheetWrapper({
    required this.isIos,
    required this.showHandle,
    this.title,
    this.doneLabel,
    this.onDone,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    final side = isAdaptiveSideSheet(context);
    final mediaQuery = MediaQuery.of(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final bgColor = isIos
        ? (isDark ? const Color(0xFF1C1C1E) : CupertinoColors.systemBackground)
        : theme.colorScheme.surfaceContainerLow;

    return AnimatedPadding(
      padding: EdgeInsets.only(bottom: mediaQuery.viewInsets.bottom),
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      child: Container(
        constraints: BoxConstraints(
          maxHeight: side ? double.infinity : mediaQuery.size.height * 0.9,
        ),
        decoration: BoxDecoration(
          color: bgColor,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          boxShadow: [
            BoxShadow(
              color: Colors.black.withValues(alpha: 0.15),
              blurRadius: 16,
              offset: const Offset(0, -4),
            ),
          ],
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (showHandle && !side) const ModalDragHandle(),

              // Optional Header
              if (title != null || doneLabel != null)
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      if (!side && isIos)
                        CupertinoButton(
                          padding: EdgeInsets.zero,
                          minimumSize: const Size.square(32),
                          onPressed: () => Navigator.of(context).maybePop(),
                          child: const Text('Cancel'),
                        )
                      else if (!side)
                        IconButton(
                          tooltip: 'Close',
                          icon: const Icon(Icons.close_rounded, size: 20),
                          onPressed: () => Navigator.of(context).maybePop(),
                        ),
                      if (title != null)
                        Expanded(
                          child: Text(
                            title!,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              fontSize: isIos ? 17 : 18,
                              fontWeight: FontWeight.w600,
                              color: isIos
                                  ? (isDark
                                        ? CupertinoColors.white
                                        : CupertinoColors.black)
                                  : theme.colorScheme.onSurface,
                            ),
                          ),
                        ),
                      if (doneLabel != null)
                        if (isIos)
                          CupertinoButton(
                            padding: EdgeInsets.zero,
                            minimumSize: const Size.square(32),
                            onPressed:
                                onDone ?? () => Navigator.of(context).pop(),
                            child: Text(
                              doneLabel!,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          )
                        else
                          TextButton(
                            onPressed:
                                onDone ?? () => Navigator.of(context).pop(),
                            child: Text(
                              doneLabel!,
                              style: const TextStyle(
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          )
                      else
                        const SizedBox(width: 40),
                    ],
                  ),
                ),

              Flexible(child: child),
            ],
          ),
        ),
      ),
    );
  }
}
