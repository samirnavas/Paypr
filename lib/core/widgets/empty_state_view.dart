import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import '../constants/typography.dart';
import '../theme/adaptive_theme.dart';
import 'adaptive_button.dart';

/// Compact empty or unavailable content with an optional action.
class EmptyStateView extends StatelessWidget {
  final String title;
  final String subtitle;
  final IconData? fallbackIcon;
  final Widget? actionButton;
  final String? actionLabel;
  final VoidCallback? onActionPressed;
  final double animationSize;

  const EmptyStateView({
    super.key,
    required this.title,
    String? subtitle,
    String? message,
    IconData? fallbackIcon,
    IconData? icon,
    this.actionButton,
    this.actionLabel,
    VoidCallback? onActionPressed,
    VoidCallback? onAction,
    this.animationSize = 64,
  }) : subtitle = subtitle ?? message ?? '',
       fallbackIcon = fallbackIcon ?? icon,
       onActionPressed = onActionPressed ?? onAction;

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final effectiveActionButton =
        actionButton ??
        (actionLabel != null && onActionPressed != null
            ? AdaptiveButton(
                onPressed: onActionPressed!,
                child: Text(actionLabel!),
              )
            : null);

    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(child: _buildFallbackIcon(context, isDark)),
            const SizedBox(height: 12),
            Semantics(
              header: true,
              child: Text(
                title,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.titleMedium,
              ),
            ),
            if (subtitle.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                subtitle,
                textAlign: TextAlign.center,
                style: AppTypography.bodyMedium.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
            if (effectiveActionButton != null) ...[
              const SizedBox(height: 12),
              effectiveActionButton,
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFallbackIcon(BuildContext context, bool isDark) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    return Container(
      width: animationSize * 0.65,
      height: animationSize * 0.65,
      decoration: BoxDecoration(
        color: Theme.of(
          context,
        ).colorScheme.primary.withValues(alpha: isDark ? 0.15 : 0.08),
        shape: BoxShape.circle,
      ),
      child: Icon(
        fallbackIcon ?? (isIos ? CupertinoIcons.tray : Icons.inbox_rounded),
        size: animationSize * 0.35,
        color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.7),
      ),
    );
  }
}
