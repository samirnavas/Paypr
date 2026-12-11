import 'package:flutter/material.dart';

import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../data/models/voucher_model.dart';

/// Canonical everyday UI label for a [VoucherType].
String ledgerActionLabel(VoucherType type) => switch (type) {
  VoucherType.sales => 'To Receive',
  VoucherType.purchase => 'To Pay',
  VoucherType.receipt => 'Received',
  VoucherType.payment => 'Paid',
  VoucherType.contra || VoucherType.transfer => 'Transfer',
  VoucherType.journal => 'Journal',
  VoucherType.income => 'Income',
  VoucherType.expense => 'Expense',
  _ => type.displayName,
};

/// Shared entity-first transaction row used across Home, Transactions, and Entity details.
class LedgerTransactionRow extends StatelessWidget {
  const LedgerTransactionRow({
    super.key,
    required this.title,
    required this.actionLabel,
    required this.date,
    required this.amountInCents,
    required this.currencyCode,
    required this.isIncoming,
    required this.isObligation,
    this.voucherType,
    this.isTransfer = false,
    this.isVoided = false,
    this.isDraft = false,
    this.statusBadge,
    this.onTap,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
  });

  final String title;
  final String actionLabel;
  final DateTime date;
  final int amountInCents;
  final String currencyCode;
  final bool isIncoming;
  final bool isObligation;
  final VoucherType? voucherType;
  final bool isTransfer;
  final bool isVoided;
  final bool isDraft;
  final String? statusBadge;
  final VoidCallback? onTap;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final formatted = CurrencyFormatter.format(
      amountInCents,
      currencyCode: currencyCode,
    );
    final showPlus = isIncoming && !isObligation && !isTransfer;
    final amountText = showPlus ? '+ $formatted' : formatted;

    final IconData icon;
    final Color badgeBg;
    final Color badgeFg;
    Border? badgeBorder;

    if (voucherType == VoucherType.journal) {
      icon = Icons.menu_book_outlined;
      badgeBg = colorScheme.tertiaryContainer.withValues(alpha: 0.7);
      badgeFg = colorScheme.onTertiaryContainer;
    } else if (isTransfer ||
        voucherType == VoucherType.contra ||
        voucherType == VoucherType.transfer) {
      icon = Icons.swap_horiz_rounded;
      badgeBg = colorScheme.tertiaryContainer.withValues(alpha: 0.7);
      badgeFg = colorScheme.onTertiaryContainer;
    } else if (isObligation) {
      icon = voucherType == VoucherType.purchase
          ? Icons.request_quote_rounded
          : Icons.receipt_long_rounded;
      badgeBg = isIncoming
          ? colorScheme.secondaryContainer.withValues(alpha: 0.7)
          : colorScheme.surfaceContainerHighest;
      badgeFg = isIncoming
          ? colorScheme.onSecondaryContainer
          : colorScheme.onSurfaceVariant;
      badgeBorder = Border.all(
        color: colorScheme.outlineVariant.withValues(alpha: 0.8),
      );
    } else if (isIncoming) {
      icon = Icons.south_west_rounded;
      badgeBg = colorScheme.primaryContainer;
      badgeFg = colorScheme.onPrimaryContainer;
    } else {
      icon = Icons.north_east_rounded;
      badgeBg = colorScheme.surfaceContainerHighest;
      badgeFg = colorScheme.onSurfaceVariant;
    }

    final subtitleParts = <String>[
      DateFormatter.formatShortDate(date),
      actionLabel,
      if (statusBadge != null && statusBadge!.isNotEmpty) statusBadge!,
      if (isDraft) 'Draft',
      if (isVoided) 'Voided',
    ];

    final amountColor = isVoided
        ? colorScheme.onSurfaceVariant
        : (showPlus ? colorScheme.primary : colorScheme.onSurface);

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: padding,
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: badgeBg,
                shape: BoxShape.circle,
                border: badgeBorder,
              ),
              child: Icon(icon, size: 20, color: badgeFg),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyMedium?.copyWith(
                      fontWeight: FontWeight.w600,
                      decoration:
                          isVoided ? TextDecoration.lineThrough : null,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitleParts.join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  amountText,
                  style: textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                    color: amountColor,
                    decoration:
                        isVoided ? TextDecoration.lineThrough : null,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
                if (statusBadge != null) ...[
                  const SizedBox(height: 2),
                  Text(
                    statusBadge!,
                    style: textTheme.labelSmall?.copyWith(
                      color: statusBadge == 'Overdue'
                          ? colorScheme.error
                          : colorScheme.onSurfaceVariant,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
