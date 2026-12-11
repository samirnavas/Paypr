import 'package:flutter/material.dart';
import 'package:real_liquid_glass/real_liquid_glass.dart';

import '../../../core/constants/colors.dart';
import '../../../core/constants/typography.dart';
import '../../../core/theme/adaptive_theme.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../data/models/party_model.dart';
import '../../../data/models/journal_model.dart';

/// Statement Header Card displaying Party name, type, phone, and total gave/got stats.
class StatementHeaderCard extends StatelessWidget {
  final Party party;
  final int totalGave;
  final int totalGot;
  final TradeBalances? balances;
  final String currencyCode;

  const StatementHeaderCard({
    super.key,
    required this.party,
    required this.totalGave,
    required this.totalGot,
    this.balances,
    this.currencyCode = "INR",
  });

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);

    if (isIos) {
      return LiquidGlassContainer(
        padding: const EdgeInsets.all(16),
        borderRadius: 18,
        child: _buildContent(context),
      );
    }

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(28),
        border: Border.all(
          color: Theme.of(context).colorScheme.outlineVariant.withValues(
            alpha: Theme.of(context).brightness == Brightness.dark ? 0.35 : 0.5,
          ),
          width: 1,
        ),
      ),
      child: _buildContent(context),
    );
  }

  Widget _buildContent(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(party.name, style: AppTypography.headlineMedium),
        const SizedBox(height: 4),
        Text(party.phoneNumber, style: AppTypography.bodyMedium),
        const Divider(height: 24),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Total Gave',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.adjustment,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  CurrencyFormatter.format(
                    totalGave,
                    currencyCode: currencyCode,
                  ),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.adjustment,
                  ),
                ),
              ],
            ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  'Total Got',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                    color: Theme.of(context).colorScheme.transfer,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  CurrencyFormatter.format(
                    totalGot,
                    currencyCode: currencyCode,
                  ),
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.transfer,
                  ),
                ),
              ],
            ),
          ],
        ),
        if (balances case final trade?) ...[
          const Divider(height: 24),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              for (final (label, amount) in trade.amounts)
                Text(
                  '$label ${CurrencyFormatter.format(amount, currencyCode: currencyCode)}',
                ),
            ],
          ),
        ],
      ],
    );
  }
}
