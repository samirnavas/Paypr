import 'package:flutter/material.dart';

import '../../../core/constants/typography.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/widgets/adaptive_section_header.dart';
import '../../../core/widgets/adaptive_surface_card.dart';
import '../../../data/models/account_model.dart';
import 'category_icons.dart';

class CategoryBreakdownCard extends StatefulWidget {
  const CategoryBreakdownCard({
    super.key,
    required this.categoryTotalsInCents,
    required this.categories,
    required this.currencyCode,
    this.title = 'Category Breakdown',
    this.emptyMessage,
    this.fallbackCategoryNames = const {},
    this.onOverviewTap,
    this.onCategoryTap,
  });

  final Map<String, int> categoryTotalsInCents;
  final List<AccountModel> categories;
  final String currencyCode;
  final String title;
  final String? emptyMessage;
  final Map<String, String> fallbackCategoryNames;
  final VoidCallback? onOverviewTap;
  final ValueChanged<String>? onCategoryTap;

  @override
  State<CategoryBreakdownCard> createState() => _CategoryBreakdownCardState();
}

class _CategoryBreakdownCardState extends State<CategoryBreakdownCard> {
  static const _previewCount = 3;
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isRtl = Directionality.of(context) == TextDirection.rtl;
    final categories = {
      for (final category in widget.categories) category.id: category,
    };
    final ranked =
        widget.categoryTotalsInCents.entries
            .where((entry) => entry.value > 0)
            .toList()
          ..sort((a, b) {
            final byAmount = b.value.compareTo(a.value);
            return byAmount == 0 ? a.key.compareTo(b.key) : byAmount;
          });
    if (ranked.isEmpty) {
      final message = widget.emptyMessage;
      if (message == null) return const SizedBox.shrink();
      return AdaptiveSurfaceCard(
        child: Column(
          children: [
            AdaptiveSectionHeader(
              padding: EdgeInsets.zero,
              title: widget.title,
            ),
            Padding(
              padding: const EdgeInsets.all(24),
              child: Text(
                message,
                textAlign: TextAlign.center,
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: colors.onSurfaceVariant,
                ),
              ),
            ),
          ],
        ),
      );
    }

    String nameFor(String id) =>
        categories[id]?.name ?? widget.fallbackCategoryNames[id] ?? 'Other';

    final preview = ranked.take(_previewCount).toList();
    final remaining = ranked
        .skip(_previewCount)
        .fold(0, (sum, entry) => sum + entry.value);
    final segments = [
      for (final entry in preview)
        (name: nameFor(entry.key), amount: entry.value),
      if (remaining > 0) (name: 'Remaining categories', amount: remaining),
    ];
    final total = segments.fold(0, (sum, segment) => sum + segment.amount);
    String shareLabel(int amount) {
      final percentage = amount / total * 100;
      return percentage < 1 ? '<1%' : '${percentage.round()}%';
    }

    final tones = [
      (background: colors.primary, foreground: colors.onPrimary),
      (background: colors.tertiary, foreground: colors.onTertiary),
      (background: colors.secondary, foreground: colors.onSecondary),
      (background: colors.inverseSurface, foreground: colors.onInverseSurface),
    ];
    final visible = _expanded ? ranked : preview;

    return AdaptiveSurfaceCard(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
      child: Column(
        children: [
          Material(
            type: MaterialType.transparency,
            child: InkWell(
              borderRadius: BorderRadius.circular(12),
              onTap: widget.onOverviewTap,
              child: Column(
                children: [
                  AdaptiveSectionHeader(
                    padding: EdgeInsets.zero,
                    title: widget.title,
                    trailing: remaining == 0
                        ? null
                        : Semantics(
                            expanded: _expanded,
                            child: TextButton(
                              onPressed: () =>
                                  setState(() => _expanded = !_expanded),
                              style: TextButton.styleFrom(
                                padding: const EdgeInsetsDirectional.only(
                                  start: 8,
                                ),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(_expanded ? 'Show less' : 'Show more'),
                                  AnimatedRotation(
                                    turns: _expanded
                                        ? (isRtl ? -0.25 : 0.25)
                                        : 0,
                                    duration:
                                        MediaQuery.disableAnimationsOf(context)
                                        ? Duration.zero
                                        : const Duration(milliseconds: 200),
                                    curve: Curves.easeInOut,
                                    child: Icon(
                                      isRtl
                                          ? Icons.chevron_left
                                          : Icons.chevron_right,
                                      size: 18,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                  ),
                  const SizedBox(height: 8),
                  Semantics(
                    container: true,
                    label: 'Share of spending',
                    value: segments
                        .map(
                          (segment) =>
                              '${segment.name} ${shareLabel(segment.amount)}',
                        )
                        .join(', '),
                    excludeSemantics: true,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(10),
                      child: SizedBox(
                        height: 20,
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          spacing: 2,
                          children: [
                            for (
                              var index = 0;
                              index < segments.length;
                              index++
                            )
                              Expanded(
                                flex: segments[index].amount,
                                child: ColoredBox(
                                  color: tones[index].background,
                                  child: Tooltip(
                                    message:
                                        '${segments[index].name} ${shareLabel(segments[index].amount)}',
                                    child: Padding(
                                      padding: const EdgeInsets.symmetric(
                                        horizontal: 1,
                                      ),
                                      child: FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          shareLabel(segments[index].amount),
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: tones[index].foreground,
                                                fontWeight: FontWeight.w700,
                                              ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 6),
          for (final (index, entry) in visible.indexed)
            Builder(
              builder: (context) {
                final category = categories[entry.key];
                final tone =
                    tones[index < _previewCount ? index : _previewCount];
                final onTap = widget.onCategoryTap;
                return Material(
                  type: MaterialType.transparency,
                  child: InkWell(
                    borderRadius: BorderRadius.circular(12),
                    onTap: onTap == null ? null : () => onTap(entry.key),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 4),
                      child: Row(
                        spacing: 10,
                        children: [
                          Container(
                            width: 36,
                            height: 36,
                            decoration: BoxDecoration(
                              color: tone.background,
                              shape: BoxShape.circle,
                            ),
                            child: Icon(
                              categoryIcon(category),
                              color: tone.foreground,
                              size: 19,
                            ),
                          ),
                          Expanded(
                            flex: 3,
                            child: Text(
                              nameFor(entry.key),
                              style: theme.textTheme.bodyMedium,
                            ),
                          ),
                          Flexible(
                            flex: 2,
                            child: Align(
                              alignment: AlignmentDirectional.centerEnd,
                              child: Text(
                                CurrencyFormatter.format(
                                  entry.value,
                                  currencyCode: widget.currencyCode,
                                  showDecimalsAlways: false,
                                ),
                                textAlign: TextAlign.end,
                                style: AppTypography.amountSmall.copyWith(
                                  color: colors.onSurface,
                                ),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}
