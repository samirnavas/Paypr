import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../constants/colors.dart';
import '../theme/adaptive_theme.dart';

enum AdaptiveButtonType { primary, secondary, destructive, success, text }

class AdaptiveButton extends StatelessWidget {
  final VoidCallback? onPressed;
  final Widget child;
  final AdaptiveButtonType type;
  final bool isFullWidth;
  final double? height;
  final EdgeInsetsGeometry? padding;
  final bool isLoading;

  const AdaptiveButton({
    super.key,
    required this.onPressed,
    required this.child,
    this.type = AdaptiveButtonType.primary,
    this.isFullWidth = false,
    this.height = 50,
    this.padding,
    this.isLoading = false,
  });

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final colorScheme = Theme.of(context).colorScheme;

    Color backgroundColor;
    Color foregroundColor = Colors.white;

    switch (type) {
      case AdaptiveButtonType.primary:
        backgroundColor = isIos ? AppColors.primaryBlue : colorScheme.primary;
        foregroundColor = isIos ? Colors.white : colorScheme.onPrimary;
        break;
      case AdaptiveButtonType.success:
        backgroundColor = isDark
            ? const Color(0xFF16A34A)
            : AppColors.receivableGreen;
        foregroundColor = Colors.white;
        break;
      case AdaptiveButtonType.destructive:
        backgroundColor = isDark
            ? const Color(0xFFDC2626)
            : AppColors.payableRed;
        foregroundColor = Colors.white;
        break;
      case AdaptiveButtonType.secondary:
        backgroundColor = isIos
            ? (isDark ? CupertinoColors.systemGrey5 : AppColors.borderLight)
            : colorScheme.surfaceContainerHighest;
        foregroundColor = isIos
            ? (isDark ? AppColors.textPrimaryDark : AppColors.textPrimaryLight)
            : colorScheme.onSurface;
        break;
      case AdaptiveButtonType.text:
        backgroundColor = Colors.transparent;
        foregroundColor = isIos ? AppColors.primaryBlue : colorScheme.primary;
        break;
    }

    final effectiveOnPressed = isLoading ? null : onPressed;
    final content = Stack(
      alignment: Alignment.center,
      children: [
        Visibility(
          visible: !isLoading,
          maintainSize: true,
          maintainAnimation: true,
          maintainState: true,
          child: child,
        ),
        if (isLoading)
          Semantics(
            liveRegion: true,
            label: 'In progress',
            child: SizedBox.square(
              dimension: 18,
              child: isIos
                  ? CupertinoActivityIndicator(color: foregroundColor)
                  : CircularProgressIndicator(
                      strokeWidth: 2,
                      color: foregroundColor,
                    ),
            ),
          ),
      ],
    );

    Widget buttonWidget;

    if (isIos) {
      final button = CupertinoButton(
        padding:
            padding ?? const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        color: type == AdaptiveButtonType.text ? null : backgroundColor,
        disabledColor: isLoading
            ? backgroundColor
            : CupertinoColors.quaternarySystemFill,
        borderRadius: BorderRadius.circular(14),
        onPressed: effectiveOnPressed,
        child: DefaultTextStyle(
          style: TextStyle(
            color: foregroundColor,
            fontWeight: FontWeight.w600,
            fontSize: 16,
          ),
          child: content,
        ),
      );

      if (isFullWidth) {
        buttonWidget = SizedBox(
          width: double.infinity,
          height: height,
          child: button,
        );
      } else {
        buttonWidget = button;
      }
    } else {
      // Material Design 3 Expressive
      Widget m3Button;
      if (type == AdaptiveButtonType.text) {
        m3Button = TextButton(
          onPressed: effectiveOnPressed,
          style: TextButton.styleFrom(
            foregroundColor: foregroundColor,
            disabledForegroundColor: isLoading ? foregroundColor : null,
            padding:
                padding ??
                const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(24),
            ),
          ),
          child: content,
        );
      } else {
        m3Button = FilledButton(
          onPressed: effectiveOnPressed,
          style: FilledButton.styleFrom(
            backgroundColor: backgroundColor,
            disabledBackgroundColor: isLoading ? backgroundColor : null,
            foregroundColor: foregroundColor,
            disabledForegroundColor: isLoading ? foregroundColor : null,
            elevation: type == AdaptiveButtonType.secondary ? 0 : 1,
            padding:
                padding ??
                const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(
                28,
              ), // M3 Expressive Pill Radius
            ),
          ),
          child: content,
        );
      }

      if (isFullWidth) {
        buttonWidget = SizedBox(
          width: double.infinity,
          height: height,
          child: m3Button,
        );
      } else {
        buttonWidget = m3Button;
      }
    }

    return buttonWidget;
  }
}
