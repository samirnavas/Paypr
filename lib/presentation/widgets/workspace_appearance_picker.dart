import 'package:flutter/material.dart';

import '../providers/workspace_appearance.dart';

class WorkspaceAppearancePicker extends StatelessWidget {
  const WorkspaceAppearancePicker({
    super.key,
    required this.value,
    required this.defaultIcon,
    required this.onChanged,
  });

  final WorkspaceAppearance value;
  final WorkspaceProfileIcon defaultIcon;
  final ValueChanged<WorkspaceAppearance>? onChanged;

  Future<void> _pickProfileIcon(BuildContext context) async {
    final icon = await showDialog<WorkspaceProfileIcon>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Change profile icon'),
        content: Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final option in WorkspaceProfileIcon.values)
              IconButton(
                tooltip: option.label,
                isSelected: (value.profileIcon ?? defaultIcon) == option,
                icon: Icon(option.icon),
                onPressed: () => Navigator.pop(context, option),
              ),
          ],
        ),
      ),
    );
    if (context.mounted && icon != null) {
      onChanged?.call((color: value.color, profileIcon: icon));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (background, foreground) = value.color.resolve(colors);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Column(
              children: [
                IconButton.filledTonal(
                  tooltip: 'Change profile icon',
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(64),
                    backgroundColor: background,
                    foregroundColor: foreground,
                  ),
                  onPressed: onChanged == null
                      ? null
                      : () => _pickProfileIcon(context),
                  icon: Icon((value.profileIcon ?? defaultIcon).icon, size: 28),
                ),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 96),
                  child: Text(
                    'Change profile icon',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Workspace color', style: theme.textTheme.labelLarge),
                  Wrap(
                    children: [
                      for (final color in WorkspaceColor.values)
                        Semantics(
                          selected: value.color == color,
                          child: IconButton(
                            tooltip: '${color.label} workspace color',
                            onPressed: onChanged == null
                                ? null
                                : () => onChanged!((
                                    color: color,
                                    profileIcon: value.profileIcon,
                                  )),
                            icon: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: color.resolve(colors).$1,
                                border: Border.all(
                                  color: value.color == color
                                      ? colors.outline
                                      : colors.outlineVariant,
                                ),
                              ),
                              child: value.color == color
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 16,
                                      color: color.resolve(colors).$2,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
