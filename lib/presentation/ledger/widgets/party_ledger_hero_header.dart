import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../core/constants/colors.dart';
import '../../../core/constants/strings.dart';
import '../../../core/constants/typography.dart';
import '../../../core/theme/adaptive_theme.dart';
import '../../../core/widgets/amount_text.dart';
import '../../../data/models/party_model.dart';
import '../../../data/models/journal_model.dart';
import '../../../core/utils/currency_formatter.dart';

/// Top sticky header for PartyLedgerScreen displaying initials/avatar, phone, call button, and net balance.
class PartyLedgerHeroHeader extends StatelessWidget {
  final Party party;
  final VoidCallback onCall;
  final TradeBalances? balances;
  final String currencyCode;

  const PartyLedgerHeroHeader({
    super.key,
    required this.party,
    required this.onCall,
    this.balances,
    this.currencyCode = "INR",
  });

  String _getInitials(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return 'P';
    final parts = trimmed.split(RegExp(r'\s+'));
    if (parts.length == 1) return parts[0].substring(0, 1).toUpperCase();
    return (parts[0][0] + parts[1][0]).toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final colors = Theme.of(context).colorScheme;
    final isDark = colors.brightness == Brightness.dark;
    final balanceColor = party.netBalanceInCents > 0
        ? colors.transfer
        : party.netBalanceInCents < 0
        ? colors.warning
        : colors.adjustment;

    final trade = balances;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: isIos
            ? (isDark
                  ? colors.surfaceContainerHigh.withValues(alpha: 0.6)
                  : Colors.white.withValues(alpha: 0.8))
            : (isDark
                  ? colors.surface
                  : Theme.of(context).colorScheme.surfaceContainerLow),
        border: Border(
          bottom: BorderSide(
            color: Theme.of(
              context,
            ).colorScheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.5),
            width: 1,
          ),
        ),
      ),
      child: Wrap(
        alignment: WrapAlignment.spaceBetween,
        runSpacing: 12,
        spacing: 12,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!isIos) ...[
                Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    _getInitials(party.name),
                    style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      color: Theme.of(context).colorScheme.onPrimaryContainer,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              // Phone & Quick Call Action
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  GestureDetector(
                    onTap: onCall,
                    child: Text(
                      party.phoneNumber,
                      style: AppTypography.bodyMedium.copyWith(
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                  const SizedBox(height: 6),
                  GestureDetector(
                    onTap: onCall,
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 5,
                      ),
                      decoration: BoxDecoration(
                        color: Theme.of(context).colorScheme.primary.withValues(
                          alpha: isDark ? 0.2 : 0.1,
                        ),
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            isIos
                                ? CupertinoIcons.phone_fill
                                : Icons.call_rounded,
                            size: 13,
                            color: Theme.of(context).colorScheme.primary,
                          ),
                          const SizedBox(width: 5),
                          Text(
                            AppStrings.callParty,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w800,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),

          if (trade == null)
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(party.balanceLabel),
                AmountText(
                  amountInCents: party.netBalanceInCents,
                  variant: AmountVariant.large,
                  absolute: true,
                  overrideColor: balanceColor,
                ),
              ],
            )
          else if (!trade.hasOutstanding)
            const Text('Settled')
          else
            Wrap(
              spacing: 16,
              runSpacing: 8,
              children: [
                for (final (label, amount) in trade.amounts)
                  if (amount > 0)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(label),
                        Text(
                          CurrencyFormatter.format(
                            amount,
                            currencyCode: currencyCode,
                          ),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                      ],
                    ),
              ],
            ),
        ],
      ),
    );
  }
}
