import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../constants/typography.dart';
import '../theme/adaptive_theme.dart';

/// Platform-adaptive swipe action background builder extracted from [PartyListTab].
class AdaptiveSwipeBackgrounds {
  /// Left-to-right swipe background (typically for Edit/Archive).
  static Widget edit(
    BuildContext context, {
    String label = 'Edit',
    IconData? icon,
    bool? isIos,
  }) {
    final useIos = isIos ?? AdaptiveThemeHelper.isIos(context);

    if (useIos) {
      return Container(
        color: CupertinoColors.systemBlue,
        alignment: Alignment.centerLeft,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon ?? CupertinoIcons.pencil, color: Colors.white, size: 22),
            const SizedBox(width: 8),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 15,
                letterSpacing: -0.2,
              ),
            ),
          ],
        ),
      );
    }

    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(18),
      ),
      alignment: Alignment.centerLeft,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(
            icon ?? Icons.edit_rounded,
            color: theme.colorScheme.onPrimaryContainer,
            size: 22,
          ),
          const SizedBox(width: 8),
          Text(
            label,
            style: TextStyle(
              color: theme.colorScheme.onPrimaryContainer,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
        ],
      ),
    );
  }

  /// Right-to-left swipe background (typically for Delete/Void).
  static Widget delete(
    BuildContext context, {
    String label = 'Delete',
    IconData? icon,
    bool? isIos,
    bool? trashOpen,
  }) {
    final useIos = isIos ?? AdaptiveThemeHelper.isIos(context);

    if (useIos) {
      return Container(
        color: CupertinoColors.destructiveRed,
        alignment: Alignment.centerRight,
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
                fontSize: 15,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(width: 8),
            if (trashOpen != null)
              _SwipeTrashIcon(isOpen: trashOpen, color: Colors.white)
            else
              Icon(icon ?? CupertinoIcons.trash, color: Colors.white, size: 22),
          ],
        ),
      );
    }

    final theme = Theme.of(context);
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(18),
      ),
      alignment: Alignment.centerRight,
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            label,
            style: TextStyle(
              color: theme.colorScheme.onErrorContainer,
              fontWeight: FontWeight.bold,
              fontSize: 14,
            ),
          ),
          const SizedBox(width: 8),
          if (trashOpen != null)
            _SwipeTrashIcon(
              isOpen: trashOpen,
              color: theme.colorScheme.onErrorContainer,
            )
          else
            Icon(
              icon ?? Icons.delete_outline_rounded,
              color: theme.colorScheme.onErrorContainer,
              size: 22,
            ),
        ],
      ),
    );
  }
}

/// A swipe action that arms its destructive side at the dismissal threshold.
class AdaptiveDestructiveDismissible extends StatefulWidget {
  const AdaptiveDestructiveDismissible({
    required super.key,
    required this.confirmDestructive,
    required this.child,
    this.onEdit,
    this.destructiveLabel = 'Delete',
    this.threshold = 0.4,
  });

  final Future<bool> Function() confirmDestructive;
  final VoidCallback? onEdit;
  final String destructiveLabel;
  final double threshold;
  final Widget child;

  @override
  State<AdaptiveDestructiveDismissible> createState() =>
      _AdaptiveDestructiveDismissibleState();
}

class _AdaptiveDestructiveDismissibleState
    extends State<AdaptiveDestructiveDismissible> {
  bool _destructiveArmed = false;

  void _updateSwipe(DismissUpdateDetails details) {
    final armed =
        details.direction == DismissDirection.endToStart && details.reached;
    if (_destructiveArmed == armed) return;
    setState(() => _destructiveArmed = armed);
    if (armed) HapticFeedback.mediumImpact();
  }

  @override
  Widget build(BuildContext context) {
    final onEdit = widget.onEdit;
    return ClipRect(
      child: Dismissible(
        key: ObjectKey(this),
        direction: onEdit == null
            ? DismissDirection.endToStart
            : DismissDirection.horizontal,
        dismissThresholds: {
          DismissDirection.startToEnd: widget.threshold,
          DismissDirection.endToStart: widget.threshold,
        },
        onUpdate: _updateSwipe,
        background: onEdit == null
            ? const SizedBox.shrink()
            : AdaptiveSwipeBackgrounds.edit(context),
        secondaryBackground: AdaptiveSwipeBackgrounds.delete(
          context,
          label: widget.destructiveLabel,
          trashOpen: _destructiveArmed,
        ),
        confirmDismiss: (direction) async {
          if (direction == DismissDirection.endToStart) {
            return widget.confirmDestructive();
          }
          if (onEdit != null) {
            HapticFeedback.lightImpact();
            onEdit();
          }
          return false;
        },
        child: widget.child,
      ),
    );
  }
}

class _SwipeTrashIcon extends StatelessWidget {
  const _SwipeTrashIcon({required this.isOpen, required this.color});

  final bool isOpen;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: isOpen ? 0.45 : 0),
      duration: MediaQuery.disableAnimationsOf(context)
          ? Duration.zero
          : const Duration(milliseconds: 180),
      curve: Curves.easeOutCubic,
      builder: (context, angle, _) => CustomPaint(
        size: const Size.square(24),
        painter: _SwipeTrashPainter(color, angle),
      ),
    );
  }
}

class _SwipeTrashPainter extends CustomPainter {
  const _SwipeTrashPainter(this.color, this.lidAngle);

  final Color color;
  final double lidAngle;

  @override
  void paint(Canvas canvas, Size size) {
    final stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.7
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final bin = Path()
      ..moveTo(6, 10)
      ..lineTo(7, 20)
      ..quadraticBezierTo(7.2, 22, 9, 22)
      ..lineTo(15, 22)
      ..quadraticBezierTo(16.8, 22, 17, 20)
      ..lineTo(18, 10);
    canvas.drawPath(bin, stroke);
    canvas.drawLine(const Offset(10, 13), const Offset(10, 18), stroke);
    canvas.drawLine(const Offset(14, 13), const Offset(14, 18), stroke);

    // Rotate the lid around its right edge so the handle moves with it.
    canvas.save();
    canvas.translate(20, 9);
    canvas.rotate(lidAngle);
    canvas.drawLine(const Offset(-16, 0), Offset.zero, stroke);
    canvas.drawPath(
      Path()
        ..moveTo(-11, 0)
        ..lineTo(-10, -3)
        ..lineTo(-6, -3)
        ..lineTo(-5, 0),
      stroke,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_SwipeTrashPainter oldDelegate) =>
      color != oldDelegate.color || lidAngle != oldDelegate.lidAngle;
}

/// Platform-adaptive list tile primitive matching the exact visuals of the ledger's party tile.
/// - Leading: iOS circle 44 tinted, Android rounded-16 48 primaryContainer.
/// - Title: [AppTypography.titleMedium].
/// - Subtitle: [AppTypography.labelSmall] with `onSurfaceVariant`.
/// - Trailing: widget (e.g. AmountText).
/// - Divider: indented 76, endIndent 16.
class AdaptiveListRow extends StatelessWidget {
  final Widget? leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final Color? avatarColor;
  final String? initials;
  final bool showLeading;
  final bool showDivider;
  final EdgeInsetsGeometry padding;

  const AdaptiveListRow({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.onLongPress,
    this.avatarColor,
    this.initials,
    this.showLeading = true,
    this.showDivider = true,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
  });

  Widget _buildLeading(BuildContext context, bool isIos) {
    if (leading != null) return leading!;

    final theme = Theme.of(context);
    final text = initials ?? (title.isNotEmpty ? title.substring(0, 1).toUpperCase() : '');
    final color = avatarColor ?? theme.colorScheme.primary;

    if (isIos) {
      return CircleAvatar(
        radius: 22,
        backgroundColor: color.withValues(alpha: 0.15),
        child: Text(
          text,
          style: TextStyle(
            color: color,
            fontWeight: FontWeight.w700,
            fontSize: 15,
          ),
        ),
      );
    }

    return Container(
      width: 48,
      height: 48,
      decoration: BoxDecoration(
        color: avatarColor != null
            ? avatarColor!.withValues(alpha: 0.18)
            : theme.colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(16),
      ),
      alignment: Alignment.center,
      child: Text(
        text,
        style: theme.textTheme.titleMedium?.copyWith(
          color: avatarColor ?? theme.colorScheme.onPrimaryContainer,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final row = InkWell(
      onTap: onTap != null
          ? () {
              HapticFeedback.lightImpact();
              onTap!();
            }
          : null,
      onLongPress: onLongPress != null
          ? () {
              HapticFeedback.mediumImpact();
              onLongPress!();
            }
          : null,
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            if (showLeading) ...[
              _buildLeading(context, isIos),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    title,
                    style: AppTypography.titleMedium,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  if (subtitle != null) ...[
                    const SizedBox(height: 3),
                    Text(
                      subtitle!,
                      style: AppTypography.labelSmall.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ],
              ),
            ),
            if (trailing != null) ...[
              const SizedBox(width: 8),
              trailing!,
            ],
          ],
        ),
      ),
    );

    if (!showDivider) return row;

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        row,
        Divider(
          height: 1,
          thickness: 0.5,
          indent: showLeading ? 76 : 16,
          endIndent: 16,
          color: theme.colorScheme.outlineVariant.withValues(
            alpha: isDark ? 0.2 : 0.35,
          ),
        ),
      ],
    );
  }
}
