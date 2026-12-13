import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../data/accounting/voucher_posting_engine.dart';
import '../providers/company_providers.dart';
import '../providers/voucher_providers.dart';

class AccountLedgerScreen extends ConsumerStatefulWidget {
  const AccountLedgerScreen({
    super.key,
    required this.accountId,
    this.accountName,
    this.embedded = false,
  });

  final String accountId;
  final String? accountName;
  final bool embedded;

  @override
  ConsumerState<AccountLedgerScreen> createState() =>
      _AccountLedgerScreenState();
}

class _AccountLedgerScreenState extends ConsumerState<AccountLedgerScreen> {
  DateTimeRange? _range;
  String _search = '';
  final TextEditingController _searchController = TextEditingController();

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _pickDates() async {
    final now = DateTime.now();
    final picked = await showDateRangePicker(
      context: context,
      firstDate: DateTime(2000),
      lastDate: DateTime(now.year + 5),
      initialDateRange: _range,
    );
    if (picked != null && mounted) {
      setState(() => _range = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final reportAsync = ref.watch(
      accountLedgerProvider((
        accountId: widget.accountId,
        start: _range?.start,
        end: _range?.end,
        search: _search,
      )),
    );

    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);

    return AdaptiveScaffold(
      title: widget.accountName ?? 'Account ledger',
      automaticallyImplyLeading: !widget.embedded,
      body: reportAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Could not load account ledger: $err'),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => ref.invalidate(accountLedgerProvider),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (report) {
          return Column(
            children: [
              _SummaryHeader(report: report, money: money),
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                child: isIos
                    ? CupertinoSearchTextField(
                        controller: _searchController,
                        placeholder: 'Search journal, voucher, party, ref...',
                        onChanged: (v) => setState(() => _search = v),
                      )
                    : TextField(
                        controller: _searchController,
                        decoration: InputDecoration(
                          hintText: 'Search journal, voucher, party, ref...',
                          prefixIcon: const Icon(Icons.search),
                          suffixIcon: _search.isEmpty
                              ? null
                              : IconButton(
                                  icon: const Icon(Icons.close),
                                  onPressed: () {
                                    _searchController.clear();
                                    setState(() => _search = '');
                                  },
                                ),
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                        onChanged: (v) => setState(() => _search = v),
                      ),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 4,
                ),
                child: Row(
                  children: [
                    ActionChip(
                      avatar: const Icon(
                        Icons.calendar_today_outlined,
                        size: 16,
                      ),
                      label: Text(
                        _range == null
                            ? 'All dates'
                            : '${DateFormatter.formatShortDate(_range!.start)} – ${DateFormatter.formatShortDate(_range!.end)}',
                      ),
                      onPressed: _pickDates,
                    ),
                    if (_range != null) ...[
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'Clear date filter',
                        icon: const Icon(Icons.close, size: 18),
                        onPressed: () => setState(() => _range = null),
                      ),
                    ],
                  ],
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: report.entries.isEmpty
                    ? const Center(
                        child: Text('No posted journal lines in this range.'),
                      )
                    : ListView.separated(
                        padding: const EdgeInsets.all(16),
                        itemCount: report.entries.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (context, index) {
                          final entry = report.entries[index];
                          return _LedgerLineCard(entry: entry, money: money);
                        },
                      ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _SummaryHeader extends StatelessWidget {
  const _SummaryHeader({required this.report, required this.money});

  final AccountLedgerReport report;
  final String Function(int) money;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: scheme.outlineVariant.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  '${report.accountCode} · ${report.accountName}',
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              Chip(
                label: Text(report.accountType.displayName),
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: _BalanceStat(
                  label: 'Opening',
                  value: money(report.openingBalanceInCents),
                ),
              ),
              Expanded(
                child: _BalanceStat(
                  label: 'Closing',
                  value: money(report.closingBalanceInCents),
                  emphasize: true,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BalanceStat extends StatelessWidget {
  const _BalanceStat({
    required this.label,
    required this.value,
    this.emphasize = false,
  });

  final String label;
  final String value;
  final bool emphasize;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: theme.textTheme.titleMedium?.copyWith(
            fontWeight: emphasize ? FontWeight.w800 : FontWeight.w600,
          ),
        ),
      ],
    );
  }
}

class _LedgerLineCard extends StatelessWidget {
  const _LedgerLineCard({required this.entry, required this.money});

  final AccountLedgerEntry entry;
  final String Function(int) money;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final isDebit = entry.debitInCents > 0;
    final amount = isDebit ? entry.debitInCents : entry.creditInCents;
    final sourceLabel = [
      entry.journalNumber,
      if (entry.voucherNumber != null) entry.voucherNumber!,
      if (entry.referenceNumber != null && entry.referenceNumber!.isNotEmpty)
        'Ref ${entry.referenceNumber!}',
    ].join(' · ');

    return Card(
      elevation: 0,
      color: scheme.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.4)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    entry.narration?.isNotEmpty == true
                        ? entry.narration!
                        : (entry.partyName ?? sourceLabel),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  '${isDebit ? 'Dr' : 'Cr'} ${money(amount)}',
                  style: TextStyle(
                    fontWeight: FontWeight.w700,
                    color: isDebit ? scheme.primary : scheme.tertiary,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${DateFormatter.formatShortDate(entry.date)} · $sourceLabel'
                    '${entry.partyName != null ? ' · ${entry.partyName}' : ''}',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
                Text(
                  'Bal ${money(entry.runningBalanceInCents)}',
                  style: Theme.of(context).textTheme.labelMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
