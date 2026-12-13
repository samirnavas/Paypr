import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../core/widgets/adaptive_sheet.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../data/models/voucher_model.dart';

const _moneyMovement = <(String, String, IconData, VoucherType)>[
  (
    'Received',
    'Money coming in',
    Icons.south_west_rounded,
    VoucherType.receipt,
  ),
  ('Paid', 'Money going out', Icons.north_east_rounded, VoucherType.payment),
];
const _outstanding = <(String, String, IconData, VoucherType)>[
  ('To Receive', 'Customer invoice', Icons.schedule_rounded, VoucherType.sales),
  ('To Pay', 'Supplier bill', Icons.event_note_rounded, VoucherType.purchase),
];
const _other = <(String, String, IconData, VoucherType)>[
  (
    'Transfer',
    'Between cash and bank accounts',
    Icons.swap_horiz_rounded,
    VoucherType.contra,
  ),
  (
    'Journal',
    'Manual accounting entries',
    Icons.menu_book_outlined,
    VoucherType.journal,
  ),
];

/// Shared entry point for the six ledger transaction types.
Future<VoucherType?> showTransactionTypeSheet(
  BuildContext context, {
  bool includeOther = true,
}) {
  if (AdaptiveThemeHelper.isIos(context)) {
    return showCupertinoModalPopup<VoucherType>(
      context: context,
      builder: (sheet) => CupertinoPopupSurface(
        child: SafeArea(
          top: false,
          child: _TransactionTypeSheet(
            includeOther: includeOther,
            onSelected: (type) => Navigator.pop(sheet, type),
            onCancel: () => Navigator.pop(sheet),
          ),
        ),
      ),
    );
  }
  return showAdaptiveSheet<VoucherType>(
    context: context,
    useSafeArea: true,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (sheet) => _TransactionTypeSheet(
      includeOther: includeOther,
      onSelected: (type) => Navigator.pop(sheet, type),
      onCancel: () => Navigator.pop(sheet),
    ),
  );
}

class _TransactionTypeSheet extends StatelessWidget {
  const _TransactionTypeSheet({
    required this.includeOther,
    required this.onSelected,
    required this.onCancel,
  });

  final bool includeOther;
  final ValueChanged<VoucherType> onSelected;
  final VoidCallback onCancel;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final ios = AdaptiveThemeHelper.isIos(context);
    final surface = ios
        ? (Theme.of(context).brightness == Brightness.dark
              ? CupertinoColors.systemBackground.darkColor
              : CupertinoColors.systemGroupedBackground)
        : colors.surface;
    return Material(
      color: surface,
      clipBehavior: Clip.antiAlias,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: SafeArea(
        top: false,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * (ios ? .88 : .9),
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 5,
                    decoration: BoxDecoration(
                      color: colors.onSurfaceVariant.withValues(alpha: .35),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 22),
                Text(
                  'Add transaction',
                  style: text.titleLarge?.copyWith(fontWeight: FontWeight.w700),
                ),
                const SizedBox(height: 18),
                _Group(
                  title: 'Money movement',
                  items: _moneyMovement,
                  colors: colors,
                  text: text,
                  cardColor: colors.primaryContainer,
                  onSelected: onSelected,
                  grid: true,
                ),
                const SizedBox(height: 18),
                _Group(
                  title: 'Outstanding payments',
                  items: _outstanding,
                  colors: colors,
                  text: text,
                  cardColor: colors.secondaryContainer,
                  onSelected: onSelected,
                  grid: true,
                ),
                if (includeOther) ...[
                  const SizedBox(height: 18),
                  _Group(
                    title: 'Other entries',
                    items: _other,
                    colors: colors,
                    text: text,
                    cardColor: colors.surfaceContainerHigh,
                    onSelected: onSelected,
                    grid: false,
                  ),
                ],
                if (ios)
                  Align(
                    alignment: Alignment.center,
                    child: CupertinoButton(
                      onPressed: onCancel,
                      child: const Text('Cancel'),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Group extends StatelessWidget {
  const _Group({
    required this.title,
    required this.items,
    required this.colors,
    required this.text,
    required this.cardColor,
    required this.onSelected,
    required this.grid,
  });

  final String title;
  final List<(String, String, IconData, VoucherType)> items;
  final ColorScheme colors;
  final TextTheme text;
  final Color cardColor;
  final ValueChanged<VoucherType> onSelected;
  final bool grid;

  @override
  Widget build(BuildContext context) {
    final onCard =
        ThemeData.estimateBrightnessForColor(cardColor) == Brightness.dark
        ? Colors.white
        : colors.onSurface;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text(
            title,
            style: text.titleSmall?.copyWith(color: colors.onSurfaceVariant),
          ),
        ),
        if (grid)
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (var i = 0; i < items.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(
                  child: _TransactionCard(
                    item: items[i],
                    color: cardColor,
                    foreground: onCard,
                    text: text,
                    onTap: () => onSelected(items[i].$4),
                    compact: false,
                  ),
                ),
              ],
            ],
          )
        else
          for (final item in items) ...[
            _TransactionCard(
              item: item,
              color: cardColor,
              foreground: onCard,
              text: text,
              onTap: () => onSelected(item.$4),
              compact: true,
            ),
            if (item != items.last) const SizedBox(height: 10),
          ],
      ],
    );
  }
}

class _TransactionCard extends StatelessWidget {
  const _TransactionCard({
    required this.item,
    required this.color,
    required this.foreground,
    required this.text,
    required this.onTap,
    required this.compact,
  });

  final (String, String, IconData, VoucherType) item;
  final Color color;
  final Color foreground;
  final TextTheme text;
  final VoidCallback onTap;
  final bool compact;

  @override
  Widget build(BuildContext context) {
    final borderRadius = BorderRadius.circular(20);
    return Material(
      color: color,
      borderRadius: borderRadius,
      child: InkWell(
        borderRadius: borderRadius,
        onTap: onTap,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: compact ? 16 : 15,
            vertical: compact ? 13 : 16,
          ),
          child: Row(
            children: [
              if (compact) ...[
                Icon(
                  item.$3,
                  color: foreground.withValues(alpha: .82),
                  size: 23,
                ),
                const SizedBox(width: 14),
              ],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (!compact) ...[
                      Icon(
                        item.$3,
                        color: foreground.withValues(alpha: .82),
                        size: 22,
                      ),
                      const SizedBox(height: 16),
                    ],
                    Text(
                      item.$1,
                      style: text.titleSmall?.copyWith(
                        color: foreground,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Text(
                      item.$2,
                      style: text.bodyMedium?.copyWith(
                        color: foreground.withValues(alpha: .72),
                      ),
                      maxLines: compact ? 1 : 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              if (compact) ...[
                const SizedBox(width: 8),
                Icon(Icons.chevron_right_rounded, color: foreground),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
