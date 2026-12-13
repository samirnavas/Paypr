import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../core/widgets/adaptive_sheet.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/utils/adaptive_page_route.dart';
import '../../providers/company_providers.dart';
import '../../providers/ledger_providers.dart';
import '../../providers/voucher_providers.dart';
import '../account_ledger_screen.dart';

Future<bool?> showAccountDetailSheet({
  required BuildContext context,
  required AccountModel account,
  required bool editable,
}) => showAdaptiveSheet<bool>(
  context: context,
  useSafeArea: true,
  isScrollControlled: true,
  backgroundColor: Colors.transparent,
  builder: (_) => AccountDetailView(account: account, editable: editable),
);

class AccountDetailView extends ConsumerWidget {
  const AccountDetailView({
    super.key,
    required this.account,
    required this.editable,
    this.onChanged,
  });

  final VoidCallback? onChanged;

  final AccountModel account;
  final bool editable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inline = onChanged != null || isAdaptiveSideSheet(context);
    final company = ref.watch(activeCompanyProvider);
    final colors = Theme.of(context).colorScheme;
    final report = ref.watch(
      accountLedgerProvider((
        accountId: account.id,
        start: null,
        end: null,
        search: null,
      )),
    );
    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
    return Material(
      color: colors.surface,
      clipBehavior: Clip.antiAlias,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
      child: DraggableScrollableSheet(
        expand: false,
        initialChildSize: inline ? 1 : .78,
        minChildSize: inline ? 1 : .48,
        maxChildSize: inline ? 1 : .94,
        shouldCloseOnMinExtent: !inline,
        builder: (context, controller) => Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 10, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!inline)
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
                  const SizedBox(height: 18),
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          account.name,
                          style: Theme.of(context).textTheme.titleLarge
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Full account ledger',
                        onPressed: () => Navigator.of(context).push(
                          createAdaptivePageRoute(
                            builder: (_) => AccountLedgerScreen(
                              accountId: account.id,
                              accountName: account.name,
                            ),
                          ),
                        ),
                        icon: const Icon(Icons.open_in_full_rounded),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  report.when(
                    skipLoadingOnReload: true,
                    loading: () => const LinearProgressIndicator(),
                    error: (error, _) =>
                        Text('Could not load account balance: $error'),
                    data: (value) => Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Current balance',
                          style: Theme.of(context).textTheme.labelLarge
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          money(value.closingBalanceInCents),
                          style: Theme.of(context).textTheme.headlineMedium
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ],
                    ),
                  ),
                  if (editable) ...[
                    const SizedBox(height: 14),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final changed = await _showOpeningDialog(
                                context,
                                ref,
                                account,
                                money,
                                company.currencyCode,
                              );
                              if (changed == true && context.mounted) {
                                if (onChanged != null) {
                                  onChanged!();
                                } else {
                                  Navigator.pop(context, true);
                                }
                              }
                            },
                            icon: const Icon(
                              Icons.account_balance_wallet_outlined,
                            ),
                            label: const Text('Set Opening Balance'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton.tonalIcon(
                            onPressed: () async {
                              final changed = await _showAdjustmentDialog(
                                context,
                                ref,
                                account,
                                money,
                              );
                              if (changed == true && context.mounted) {
                                if (onChanged != null) {
                                  onChanged!();
                                } else {
                                  Navigator.pop(context, true);
                                }
                              }
                            },
                            icon: const Icon(Icons.tune_rounded),
                            label: const Text('Adjust Balance'),
                          ),
                        ),
                      ],
                    ),
                  ],
                  const SizedBox(height: 10),
                  const Divider(height: 1),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 10),
                      child: Text(
                        'Transaction history',
                        style: Theme.of(context).textTheme.titleSmall,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: report.when(
                skipLoadingOnReload: true,
                loading: () => const Center(child: CircularProgressIndicator()),
                error: (_, _) => const SizedBox.shrink(),
                data: (value) => value.entries.isEmpty
                    ? const Center(
                        child: Text(
                          'No transactions recorded for this account.',
                        ),
                      )
                    : ListView.separated(
                        controller: controller,
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                        itemCount: value.entries.length,
                        separatorBuilder: (_, _) =>
                            const Divider(height: 1, indent: 56),
                        itemBuilder: (context, index) {
                          final entry =
                              value.entries[value.entries.length - index - 1];
                          final debit = entry.debitInCents;
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: CircleAvatar(
                              backgroundColor: colors.surfaceContainerHigh,
                              child: Icon(
                                Icons.receipt_long_outlined,
                                color: colors.onSurfaceVariant,
                                size: 19,
                              ),
                            ),
                            title: Text(
                              entry.narration?.trim().isNotEmpty == true
                                  ? entry.narration!
                                  : entry.journalNumber,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              '${DateFormatter.formatShortDate(entry.date)} · ${entry.journalNumber}',
                            ),
                            trailing: Text(
                              '${debit > 0 ? '+' : '−'}${money(debit > 0 ? debit : entry.creditInCents)}',
                              style: Theme.of(context).textTheme.labelLarge
                                  ?.copyWith(fontFeatures: const []),
                            ),
                          );
                        },
                      ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<bool?> _showOpeningDialog(
  BuildContext context,
  WidgetRef ref,
  AccountModel account,
  String Function(int) money,
  String currencyCode,
) async {
  final report = await ref.read(
    accountLedgerProvider((
      accountId: account.id,
      start: null,
      end: null,
      search: null,
    )).future,
  );
  if (!context.mounted) return null;
  final openingCents = report.entries
      .where(
        (entry) =>
            entry.journalNumber.startsWith('JNL-OPENING') ||
            entry.journalNumber.startsWith('OB-'),
      )
      .fold<int>(
        0,
        (sum, entry) => sum + entry.debitInCents - entry.creditInCents,
      );
  return showDialog<bool>(
    context: context,
    builder: (_) => _OpeningBalanceDialog(
      account: account,
      initialCents: openingCents,
      currencyCode: currencyCode,
    ),
  );
}

class _OpeningBalanceDialog extends ConsumerStatefulWidget {
  const _OpeningBalanceDialog({
    required this.account,
    required this.initialCents,
    required this.currencyCode,
  });
  final AccountModel account;
  final int initialCents;
  final String currencyCode;
  @override
  ConsumerState<_OpeningBalanceDialog> createState() =>
      _OpeningBalanceDialogState();
}

class _OpeningBalanceDialogState extends ConsumerState<_OpeningBalanceDialog> {
  late final TextEditingController _amount = TextEditingController(
    text: (widget.initialCents / 100).toStringAsFixed(2),
  );
  DateTime _date = DateTime.now();
  bool _saving = false;
  String? _error;

  @override
  void dispose() {
    _amount.dispose();
    super.dispose();
  }

  int? get _cents {
    final amount = double.tryParse(_amount.text.trim().replaceAll(',', ''));
    if (amount == null || !amount.isFinite || amount < 0) return null;
    return (amount * 100).round();
  }

  Future<void> _save() async {
    final cents = _cents;
    if (cents == null) {
      setState(() => _error = 'Enter a valid amount of zero or more.');
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(driftLedgerRepositoryProvider)
          .setAssetOpeningBalance(
            accountId: widget.account.id,
            amountInCents: cents,
            date: _date,
          );
      ref.invalidate(accountsListProvider);
      ref.invalidate(accountLedgerProvider);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Set Opening Balance'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _amount,
          autofocus: true,
          keyboardType: const TextInputType.numberWithOptions(decimal: true),
          decoration: InputDecoration(
            labelText: 'Opening balance',
            prefixText: '${CurrencyFormatter.getSymbol(widget.currencyCode)} ',
            border: const OutlineInputBorder(),
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: _saving
              ? null
              : () async {
                  final chosen = await showDatePicker(
                    context: context,
                    initialDate: _date,
                    firstDate: DateTime(1900),
                    lastDate: DateTime.now().add(const Duration(days: 3650)),
                  );
                  if (chosen != null && mounted) setState(() => _date = chosen);
                },
          icon: const Icon(Icons.calendar_today_outlined),
          label: Text('As of ${DateFormatter.formatShortDate(_date)}'),
        ),
        const SizedBox(height: 8),
        Text(
          'This is posted to Opening Balance Equity, not Income.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: _saving ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: _saving ? null : _save,
        child: Text(_saving ? 'Saving…' : 'Save'),
      ),
    ],
  );
}

Future<bool?> _showAdjustmentDialog(
  BuildContext context,
  WidgetRef ref,
  AccountModel account,
  String Function(int) money,
) async {
  final company = ref.read(activeCompanyProvider);
  final report = await ref.read(
    accountLedgerProvider((
      accountId: account.id,
      start: null,
      end: null,
      search: null,
    )).future,
  );
  if (!context.mounted) return null;
  return showDialog<bool>(
    context: context,
    builder: (_) => _AdjustmentDialog(
      account: account,
      currentBalance: report.closingBalanceInCents,
      currencyCode: company.currencyCode,
    ),
  );
}

class _AdjustmentDialog extends ConsumerStatefulWidget {
  const _AdjustmentDialog({
    required this.account,
    required this.currentBalance,
    required this.currencyCode,
  });
  final AccountModel account;
  final int currentBalance;
  final String currencyCode;
  @override
  ConsumerState<_AdjustmentDialog> createState() => _AdjustmentDialogState();
}

class _AdjustmentDialogState extends ConsumerState<_AdjustmentDialog> {
  late final TextEditingController _actual = TextEditingController(
    text: (widget.currentBalance / 100).toStringAsFixed(2),
  );
  bool _saving = false;
  String? _error;
  int? get _actualCents {
    final value = double.tryParse(_actual.text.trim().replaceAll(',', ''));
    return value == null || !value.isFinite ? null : (value * 100).round();
  }

  Future<void> _save() async {
    final actual = _actualCents;
    if (actual == null) {
      setState(() => _error = 'Enter a valid actual balance.');
      return;
    }
    final difference = actual - widget.currentBalance;
    if (difference == 0) {
      Navigator.pop(context, false);
      return;
    }
    setState(() {
      _saving = true;
      _error = null;
    });
    final company = ref.read(activeCompanyProvider);
    final now = DateTime.now();
    final id = const Uuid().v4();
    final magnitude = difference.abs();
    final addsAsset = difference > 0;
    final equityId = '${company.id}_${DefaultAccounts.openingBalanceEquityId}';
    final memo = 'Balance reconciliation adjustment · ${widget.account.name}';
    try {
      await ref
          .read(driftLedgerRepositoryProvider)
          .postJournalEntry(
            JournalModel(
              id: id,
              companyId: company.id,
              journalNumber: 'JNL-RECON-${now.millisecondsSinceEpoch}',
              date: DateTime(now.year, now.month, now.day),
              narration: memo,
              createdAt: now,
              updatedAt: now,
              lines: [
                JournalLineModel(
                  id: const Uuid().v4(),
                  companyId: company.id,
                  journalId: id,
                  accountId: widget.account.id,
                  debitInCents: addsAsset ? magnitude : 0,
                  creditInCents: addsAsset ? 0 : magnitude,
                  narration: memo,
                  createdAt: now,
                  updatedAt: now,
                ),
                JournalLineModel(
                  id: const Uuid().v4(),
                  companyId: company.id,
                  journalId: id,
                  accountId: equityId,
                  debitInCents: addsAsset ? 0 : magnitude,
                  creditInCents: addsAsset ? magnitude : 0,
                  narration: 'Opening Balance Equity reconciliation offset',
                  createdAt: now,
                  updatedAt: now,
                ),
              ],
            ),
          );
      ref.invalidate(accountsListProvider);
      ref.invalidate(accountLedgerProvider);
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error = e.toString();
        });
      }
    }
  }

  @override
  void dispose() {
    _actual.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final actual = _actualCents;
    final difference = actual == null ? null : actual - widget.currentBalance;
    String money(int cents) => CurrencyFormatter.format(
      cents.abs(),
      currencyCode: widget.currencyCode,
    );
    final color = difference == null || difference == 0
        ? Theme.of(context).colorScheme.onSurfaceVariant
        : difference > 0
        ? Theme.of(context).colorScheme.primary
        : Theme.of(context).colorScheme.error;
    return AlertDialog(
      title: const Text('Adjust Balance'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Current recorded balance: ${CurrencyFormatter.format(widget.currentBalance, currencyCode: widget.currencyCode)}',
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _actual,
            autofocus: true,
            keyboardType: const TextInputType.numberWithOptions(
              decimal: true,
              signed: true,
            ),
            onChanged: (_) => setState(() {}),
            decoration: InputDecoration(
              labelText: 'Actual balance',
              prefixText:
                  '${CurrencyFormatter.getSymbol(widget.currencyCode)} ',
              border: const OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 12),
          Text(
            difference == null
                ? 'Enter the actual balance to preview the adjustment.'
                : 'Adjustment: ${difference > 0
                      ? '+'
                      : difference < 0
                      ? '−'
                      : ''}${money(difference)}',
            style: TextStyle(color: color, fontWeight: FontWeight.w700),
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _saving ? null : _save,
          child: Text(_saving ? 'Saving…' : 'Save adjustment'),
        ),
      ],
    );
  }
}
