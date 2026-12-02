import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../../core/theme/adaptive_theme.dart';
import '../../../core/widgets/adaptive_button.dart';
import '../../../core/widgets/amount_text.dart';
import '../../../data/models/account_model.dart';
import '../../../data/models/expense/expense_wallet_model.dart';

enum WalletKind {
  cash('Cash', Icons.payments_rounded, CupertinoIcons.money_dollar),
  bank(
    'Bank Account',
    Icons.account_balance_rounded,
    CupertinoIcons.building_2_fill,
  ),
  debit('Debit Card', Icons.credit_card_rounded, CupertinoIcons.creditcard),
  other(
    'Other wallets',
    Icons.account_balance_wallet_rounded,
    CupertinoIcons.money_dollar_circle,
  ),
  credit('Credit Card', Icons.credit_card_rounded, CupertinoIcons.creditcard),
  liability(
    'Liability Card',
    Icons.credit_card_rounded,
    CupertinoIcons.creditcard,
  );

  const WalletKind(this.label, this.materialIcon, this.iosIcon);

  final String label;
  final IconData materialIcon;
  final IconData iosIcon;

  static WalletKind of(AccountModel wallet) {
    if (wallet.walletType case final String type) {
      return switch (ExpenseWalletType.fromString(type)) {
        ExpenseWalletType.cash => cash,
        ExpenseWalletType.bank => bank,
        ExpenseWalletType.debitCard => debit,
        ExpenseWalletType.creditCard => credit,
        ExpenseWalletType.liabilityCard => liability,
        ExpenseWalletType.digitalWallet || ExpenseWalletType.savings => other,
      };
    }
    if (wallet.type == AccountType.liability) return credit;
    final name = wallet.name.toLowerCase();
    if (name.contains('cash')) return cash;
    if (name.contains('bank')) return bank;
    return other;
  }

  IconData icon(BuildContext context) =>
      AdaptiveThemeHelper.isIos(context) ? iosIcon : materialIcon;

  Color color(BuildContext context) {
    if (AdaptiveThemeHelper.isIos(context)) {
      return switch (this) {
        cash => CupertinoColors.systemGreen,
        bank || debit => CupertinoColors.systemBlue,
        other => CupertinoColors.systemIndigo,
        credit || liability => CupertinoColors.systemRed,
      }.resolveFrom(context);
    }
    final colors = Theme.of(context).colorScheme;
    return switch (this) {
      cash => colors.primary,
      bank || debit => colors.secondary,
      other => colors.tertiary,
      credit || liability => colors.error,
    };
  }
}

class WalletBalanceVisibilityButton extends StatelessWidget {
  const WalletBalanceVisibilityButton({
    super.key,
    required this.hideBalances,
    required this.tooltip,
    required this.onPressed,
  });

  final bool hideBalances;
  final String tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final icon = isIos
        ? (hideBalances ? CupertinoIcons.eye_slash : CupertinoIcons.eye)
        : (hideBalances
              ? Icons.visibility_off_outlined
              : Icons.visibility_outlined);
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: AnimatedSwitcher(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 220),
        switchInCurve: Curves.easeOutCubic,
        switchOutCurve: Curves.easeInCubic,
        transitionBuilder: (child, animation) => FadeTransition(
          opacity: animation,
          child: ScaleTransition(
            scale: Tween(begin: 0.72, end: 1.0).animate(animation),
            child: RotationTransition(
              turns: Tween(begin: -0.07, end: 0.0).animate(animation),
              child: child,
            ),
          ),
        ),
        child: Icon(icon, key: ValueKey(icon)),
      ),
    );
  }
}

/// Animates the current wallet content without keeping unmasked amounts on screen.
class WalletAmountTransition extends StatelessWidget {
  const WalletAmountTransition({
    super.key,
    required this.hideBalances,
    required this.child,
    this.alignment = AlignmentDirectional.topStart,
  });

  final bool hideBalances;
  final Widget child;
  final AlignmentGeometry alignment;

  @override
  Widget build(BuildContext context) {
    if (MediaQuery.disableAnimationsOf(context)) return child;

    return AnimatedSize(
      duration: const Duration(milliseconds: 320),
      reverseDuration: const Duration(milliseconds: 260),
      curve: Curves.easeInOutCubic,
      alignment: alignment,
      child: TweenAnimationBuilder<double>(
        key: ValueKey(hideBalances),
        tween: Tween(begin: 0, end: 1),
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOutCubic,
        builder: (context, progress, child) => Opacity(
          opacity: 0.35 + 0.65 * progress,
          child: Transform.translate(
            offset: Offset(0, 5 * (1 - progress)),
            child: child,
          ),
        ),
        child: child,
      ),
    );
  }
}

class WalletOverview extends StatelessWidget {
  const WalletOverview({
    super.key,
    required this.wallets,
    required this.currency,
    required this.hideBalances,
    required this.onToggleBalances,
    required this.onAdd,
    required this.onTransfer,
    required this.onActivity,
  });

  final List<AccountModel> wallets;
  final String currency;
  final bool hideBalances;
  final VoidCallback onToggleBalances;
  final VoidCallback onAdd;
  final VoidCallback? onTransfer;
  final VoidCallback onActivity;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final colors = theme.colorScheme;
    final foreground = isIos
        ? CupertinoColors.label.resolveFrom(context)
        : colors.onSurface;
    final positiveWallets = <AccountModel>[];
    var assets = 0;
    var credit = 0;
    for (final wallet in wallets) {
      final balance = wallet.currentBalanceInCents;
      if (wallet.type == AccountType.liability) {
        credit += balance;
      } else {
        assets += balance;
        if (balance > 0) positiveWallets.add(wallet);
      }
    }
    positiveWallets.sort(
      (a, b) => b.currentBalanceInCents.compareTo(a.currentBalanceInCents),
    );
    final positiveHoldings = [
      for (final wallet in positiveWallets.take(3))
        (
          wallet.name,
          wallet.currentBalanceInCents,
          WalletKind.of(wallet).color(context),
        ),
      if (positiveWallets.length > 3)
        (
          'Other wallets',
          positiveWallets
              .skip(3)
              .fold(0, (total, wallet) => total + wallet.currentBalanceInCents),
          colors.outline,
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            color: isIos
                ? CupertinoColors.secondarySystemGroupedBackground.resolveFrom(
                    context,
                  )
                : colors.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(isIos ? 20 : 28),
          ),
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Row(
                        children: [
                          Flexible(
                            child: Text(
                              'Total balance',
                              style: theme.textTheme.titleSmall,
                            ),
                          ),
                          IconButton(
                            tooltip: 'About total balance',
                            iconSize: 18,
                            icon: Icon(
                              isIos ? CupertinoIcons.info : Icons.info_outline,
                            ),
                            onPressed: () => _showBalanceInfo(context, isIos),
                          ),
                        ],
                      ),
                    ),
                    WalletBalanceVisibilityButton(
                      hideBalances: hideBalances,
                      tooltip: hideBalances ? 'Show balances' : 'Hide balances',
                      onPressed: onToggleBalances,
                    ),
                  ],
                ),
                WalletAmountTransition(
                  hideBalances: hideBalances,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (hideBalances)
                        Text(
                          '••••',
                          semanticsLabel: 'Balance hidden',
                          style: theme.textTheme.headlineMedium,
                        )
                      else
                        AmountText(
                          key: const Key('wallets_total_balance'),
                          amountInCents: assets - credit,
                          currencyCode: currency,
                          variant: AmountVariant.large,
                          overrideColor: foreground,
                          style: const TextStyle(fontSize: 34),
                        ),
                      if (!hideBalances && positiveHoldings.isNotEmpty) ...[
                        const SizedBox(height: 16),
                        Text(
                          'Where your money is held',
                          style: theme.textTheme.labelMedium,
                        ),
                        const SizedBox(height: 8),
                        ExcludeSemantics(
                          child: ClipRRect(
                            borderRadius: BorderRadius.circular(8),
                            child: Row(
                              spacing: 2,
                              children: [
                                for (final (_, balance, color)
                                    in positiveHoldings)
                                  Expanded(
                                    flex: balance,
                                    child: ColoredBox(
                                      color: color,
                                      child: const SizedBox(height: 8),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 14,
                          runSpacing: 4,
                          children: [
                            for (final (name, balance, color)
                                in positiveHoldings)
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.circle, size: 8, color: color),
                                  const SizedBox(width: 5),
                                  Flexible(
                                    child: Text(
                                      name,
                                      style: theme.textTheme.labelSmall,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  AmountText(
                                    amountInCents: balance,
                                    currencyCode: currency,
                                    variant: AmountVariant.small,
                                    overrideColor: foreground,
                                  ),
                                ],
                              ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            _action(
              'Add wallet',
              isIos ? CupertinoIcons.add : Icons.add_rounded,
              onAdd,
              primary: true,
            ),
            _action(
              'Transfer',
              isIos
                  ? CupertinoIcons.arrow_right_arrow_left
                  : Icons.swap_horiz_rounded,
              onTransfer,
            ),
            _action(
              'Activity',
              isIos ? CupertinoIcons.time : Icons.history_rounded,
              onActivity,
            ),
          ],
        ),
        if (wallets.length == 1)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text('Add another wallet to transfer money.'),
          ),
      ],
    );
  }

  void _showBalanceInfo(BuildContext context, bool isIos) {
    showAdaptiveDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog.adaptive(
        title: const Text('About total balance'),
        scrollable: true,
        content: const Text.rich(
          TextSpan(
            children: [
              TextSpan(
                text: 'How your total balance is calculated',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              TextSpan(
                text:
                    '\n\nTotal balance adds up your active asset wallet '
                    'balances, including negative balances, and subtracts '
                    'what you owe on Credit Cards and Liability Cards. '
                    'A refund recorded on a card reduces what you owe. '
                    'A credit balance on either card type increases the total.\n\n'
                    'A payment recorded as a transfer from another wallet '
                    'reduces that wallet balance and your card debt by the '
                    'same amount, so your total stays the same.\n\n',
              ),
              TextSpan(
                text: 'Where your money is held',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              TextSpan(
                text:
                    '\nThis breakdown shows positive balances in active '
                    'asset wallets only. Archived wallets are excluded from both.',
              ),
            ],
          ),
        ),
        actions: [
          if (isIos)
            CupertinoDialogAction(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Done'),
            )
          else
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Done'),
            ),
        ],
      ),
    );
  }

  Widget _action(
    String label,
    IconData icon,
    VoidCallback? onPressed, {
    bool primary = false,
  }) {
    return AdaptiveButton(
      onPressed: onPressed,
      height: 48,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      type: primary ? AdaptiveButtonType.primary : AdaptiveButtonType.secondary,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [Icon(icon, size: 18), const SizedBox(width: 6), Text(label)],
      ),
    );
  }
}
