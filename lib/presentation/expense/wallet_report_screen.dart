import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/adaptive_surface_card.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_list_row.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_section_header.dart';
import '../../core/widgets/amount_text.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/skeleton_list_tile.dart';
import '../../data/models/account_model.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/expense_providers.dart';
import 'transaction_details_screen.dart';
import 'widgets/wallet_overview.dart';

final _walletBalanceProvider = StreamProvider.autoDispose
    .family<AccountModel?, String>((ref, id) {
      return ref.watch(expenseRepositoryProvider).watchWallet(id);
    });

final _walletTransactionsProvider = StreamProvider.autoDispose
    .family<List<VoucherModel>, String>((ref, id) {
      return ref
          .watch(expenseRepositoryProvider)
          .watchTransactions(walletIds: [id]);
    });

class WalletReportScreen extends ConsumerStatefulWidget {
  const WalletReportScreen({
    super.key,
    required this.wallet,
    this.embedded = false,
  });

  final bool embedded;

  final AccountModel wallet;

  @override
  ConsumerState<WalletReportScreen> createState() => _WalletReportScreenState();
}

class _WalletReportScreenState extends ConsumerState<WalletReportScreen> {
  bool _walletRevealed = false;

  @override
  Widget build(BuildContext context) {
    final wallet = widget.wallet;
    final hideOverall = ref.watch(hideWalletBalancesProvider);
    ref.listen(hideWalletBalancesProvider, (_, _) {
      if (_walletRevealed) setState(() => _walletRevealed = false);
    });
    final hideBalances = hideOverall && !_walletRevealed;
    final workspace = ref.watch(activeCompanyProvider);
    if (workspace.id != wallet.companyId) {
      return const AdaptiveScaffold(
        title: 'Wallet report',
        body: Center(child: Text('Wallet unavailable in this workspace')),
      );
    }
    final wallets =
        ref.watch(walletsProvider).asData?.value ?? const <AccountModel>[];
    final archived =
        ref.watch(archivedWalletsProvider).asData?.value ??
        const <AccountModel>[];
    final walletState = ref.watch(_walletBalanceProvider(wallet.id));
    final currentWallet = walletState.value;
    final categories =
        ref.watch(categoriesProvider).asData?.value ?? const <AccountModel>[];
    final names = {
      for (final account in [...wallets, ...archived, ...categories])
        account.id: account.name,
    };
    final currency = workspace.currencyCode;
    final transactions = ref.watch(_walletTransactionsProvider(wallet.id));
    final isIos = AdaptiveThemeHelper.isIos(context);

    return AdaptiveScaffold(
      title: currentWallet?.name ?? wallet.name,
      automaticallyImplyLeading: !widget.embedded,
      body: Material(
        type: MaterialType.transparency,
        child: walletState.hasValue && currentWallet == null
            ? const Center(child: Text('Wallet unavailable'))
            : transactions.when(
                loading: () => const Column(
                  children: [
                    SkeletonLedgerTile(),
                    SkeletonLedgerTile(),
                    SkeletonLedgerTile(),
                  ],
                ),
                error: (_, _) => const Center(
                  child: Text('Could not load wallet transactions'),
                ),
                data: (items) => ListView.builder(
                  key: PageStorageKey((wallet.id, 'wallet-detail')),
                  primary: false,
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
                  itemCount: items.isEmpty ? 2 : items.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      final spent = items
                          .where((item) => item.type == VoucherType.expense)
                          .fold(
                            0,
                            (sum, item) => sum + item.totalAmountInCents,
                          );
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (currentWallet != null)
                            _WalletSummary(
                              wallet: currentWallet,
                              spent: spent,
                              currency: currency,
                              hideBalances: hideBalances,
                              onToggleBalances: hideOverall
                                  ? () => setState(
                                      () => _walletRevealed = !_walletRevealed,
                                    )
                                  : null,
                            )
                          else if (walletState.hasError)
                            const Text(
                              'Could not load the current wallet balance.',
                            ),
                          const AdaptiveSectionHeader(
                            title: 'All Transactions',
                          ),
                        ],
                      );
                    }
                    if (items.isEmpty) {
                      return EmptyStateView(
                        title: 'No wallet transactions',
                        subtitle:
                            'Transactions using this wallet will appear here.',
                        fallbackIcon: isIos
                            ? CupertinoIcons.list_bullet
                            : Icons.receipt_long_outlined,
                        animationSize: 72,
                      );
                    }
                    final item = items[index - 1];
                    final isTransfer = item.type == VoucherType.transfer;
                    final incoming = isTransfer
                        ? item.toWalletAccountId == wallet.id
                        : item.type == VoucherType.income;
                    final String typeLabel;
                    if (isTransfer) {
                      final otherId = incoming
                          ? item.walletAccountId
                          : item.toWalletAccountId;
                      final otherWallet = names[otherId] ?? 'wallet';
                      typeLabel = incoming
                          ? 'From $otherWallet'
                          : 'To $otherWallet';
                    } else {
                      typeLabel =
                          names[item.categoryAccountId] ??
                          (incoming ? 'Income' : 'Expense');
                    }
                    final note = item.narration?.trim() ?? '';
                    return AdaptiveListRow(
                      key: ValueKey('wallet_transaction_${item.id}'),
                      showLeading: false,
                      title: note.isEmpty ? typeLabel : note,
                      subtitle: [
                        if (note.isNotEmpty) typeLabel,
                        DateFormatter.formatFull(item.date),
                      ].join(' · '),
                      trailing: WalletAmountTransition(
                        hideBalances: hideBalances,
                        alignment: AlignmentDirectional.topEnd,
                        child: hideBalances
                            ? const Text(
                                '••••',
                                semanticsLabel: 'Amount hidden',
                              )
                            : AmountText(
                                amountInCents: incoming
                                    ? item.totalAmountInCents
                                    : -item.totalAmountInCents,
                                currencyCode: currency,
                                showSign: true,
                                variant: AmountVariant.small,
                                overrideColor: Theme.of(
                                  context,
                                ).colorScheme.onSurface,
                              ),
                      ),
                      showDivider: index < items.length,
                      onTap: hideBalances
                          ? null
                          : () => TransactionDetailsScreen.show(
                              context,
                              item,
                              ref,
                            ),
                    );
                  },
                ),
              ),
      ),
    );
  }
}

class _WalletSummary extends StatelessWidget {
  const _WalletSummary({
    required this.wallet,
    required this.spent,
    required this.currency,
    required this.hideBalances,
    required this.onToggleBalances,
  });

  final AccountModel wallet;
  final int spent;
  final String currency;
  final bool hideBalances;
  final VoidCallback? onToggleBalances;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final isIos = AdaptiveThemeHelper.isIos(context);
    final foreground = isIos
        ? CupertinoColors.label.resolveFrom(context)
        : scheme.onPrimaryContainer;
    final isLiability = wallet.type == AccountType.liability;
    final balance = wallet.currentBalanceInCents;
    return AdaptiveSurfaceCard(
      padding: const EdgeInsets.all(20),
      color: isIos ? null : scheme.primaryContainer,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  isLiability
                      ? (hideBalances
                            ? 'Credit card balance'
                            : (balance < 0 ? 'Credit balance' : 'Amount owed'))
                      : 'Remaining balance',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: foreground,
                  ),
                ),
              ),
              WalletBalanceVisibilityButton(
                hideBalances: hideBalances,
                tooltip: onToggleBalances == null
                    ? 'Wallet balance visible with overall balances'
                    : hideBalances
                    ? 'Show wallet amounts'
                    : 'Hide wallet amounts',
                onPressed: onToggleBalances,
              ),
            ],
          ),
          const SizedBox(height: 4),
          WalletAmountTransition(
            hideBalances: hideBalances,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (hideBalances)
                  const Text('••••', semanticsLabel: 'Balance hidden')
                else
                  AmountText(
                    amountInCents: isLiability ? balance.abs() : balance,
                    currencyCode: currency,
                    variant: AmountVariant.large,
                    overrideColor: foreground,
                  ),
                const SizedBox(height: 16),
                Text(
                  'Total spent',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: foreground,
                  ),
                ),
                const SizedBox(height: 4),
                if (hideBalances)
                  const Text('••••', semanticsLabel: 'Amount hidden')
                else
                  AmountText(
                    amountInCents: spent,
                    currencyCode: currency,
                    overrideColor: foreground,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
