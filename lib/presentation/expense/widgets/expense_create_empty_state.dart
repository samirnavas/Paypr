import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../core/widgets/illustration_color_mapper.dart';

/// Shows an illustrated setup prompt or a compact empty list message.
class SliverExpenseCreateEmptyState extends StatelessWidget {
  const SliverExpenseCreateEmptyState({
    super.key,
    required this.title,
    required this.description,
    required this.createLabel,
    required this.onCreate,
    required this.quickActions,
    this.illustrationAsset,
    this.quickActionsLabel,
  });

  final String? illustrationAsset;
  final String title;
  final String description;
  final String createLabel;
  final VoidCallback onCreate;
  final Map<String, VoidCallback> quickActions;
  final String? quickActionsLabel;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final quickActionsLabel = this.quickActionsLabel;
    final illustrationAsset = this.illustrationAsset;

    final content = Material(
      type: MaterialType.transparency,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (illustrationAsset != null) ...[
                SvgPicture.asset(
                  illustrationAsset,
                  width: 192,
                  height: 144,
                  colorMapper: IllustrationColorMapper(colors),
                  excludeFromSemantics: true,
                ),
                const SizedBox(height: 16),
              ],
              Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style:
                      (illustrationAsset == null
                              ? theme.textTheme.titleMedium
                              : theme.textTheme.titleLarge)
                          ?.copyWith(color: colors.onSurface),
                ),
              ),
              const SizedBox(height: 8),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: Text(
                  description,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.bodyMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ),
              SizedBox(height: illustrationAsset == null ? 12 : 24),
              FilledButton.icon(
                onPressed: onCreate,
                style: FilledButton.styleFrom(
                  backgroundColor: colors.primary,
                  foregroundColor: colors.onPrimary,
                  shape: const StadiumBorder(),
                ),
                icon: const Icon(Icons.add),
                label: Text(createLabel),
              ),
              const SizedBox(height: 8),
              if (quickActionsLabel != null) ...[
                const SizedBox(height: 8),
                Text(
                  quickActionsLabel,
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  for (final action in quickActions.entries)
                    ActionChip(
                      avatar: Icon(Icons.add, color: colors.onSurfaceVariant),
                      label: Text(action.key),
                      labelStyle: theme.textTheme.labelLarge?.copyWith(
                        color: colors.onSurfaceVariant,
                      ),
                      shape: const RoundedRectangleBorder(
                        borderRadius: BorderRadius.all(Radius.circular(8)),
                      ),
                      side: BorderSide(color: colors.outlineVariant),
                      backgroundColor: colors.surfaceContainerLow,
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      labelPadding: const EdgeInsetsDirectional.only(
                        start: 4,
                        end: 4,
                      ),
                      onPressed: action.value,
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
    if (illustrationAsset == null) return SliverToBoxAdapter(child: content);

    return SliverLayoutBuilder(
      builder: (context, constraints) => SliverToBoxAdapter(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(
              0.0,
              constraints.viewportMainAxisExtent -
                  constraints.precedingScrollExtent,
            ),
          ),
          child: content,
        ),
      ),
    );
  }
}
