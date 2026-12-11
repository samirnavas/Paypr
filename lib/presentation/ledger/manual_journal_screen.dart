import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../data/models/party_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/voucher_providers.dart';
import 'widgets/account_form_dialog.dart';

class ManualJournalScreen extends ConsumerStatefulWidget {
  const ManualJournalScreen({super.key});

  @override
  ConsumerState<ManualJournalScreen> createState() =>
      _ManualJournalScreenState();
}

class _DraftLine {
  String? accountId;
  String? partyId;
  final TextEditingController debitController = TextEditingController();
  final TextEditingController creditController = TextEditingController();
  final TextEditingController narrationController = TextEditingController();

  int get debitCents => _parseCents(debitController.text);
  int get creditCents => _parseCents(creditController.text);

  static int _parseCents(String raw) {
    final cleaned = raw.trim().replaceAll(',', '');
    if (cleaned.isEmpty) return 0;
    final parsed = double.tryParse(cleaned);
    if (parsed == null || parsed <= 0) return 0;
    return (parsed * 100).round();
  }

  void dispose() {
    debitController.dispose();
    creditController.dispose();
    narrationController.dispose();
  }
}

class _ManualJournalScreenState extends ConsumerState<ManualJournalScreen> {
  final _narrationController = TextEditingController();
  late final TextEditingController _numberController;
  DateTime _date = DateTime.now();
  final List<_DraftLine> _lines = [_DraftLine(), _DraftLine()];
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final now = DateTime.now();
    final stamp =
        '${now.year}${now.month.toString().padLeft(2, '0')}${now.day.toString().padLeft(2, '0')}';
    final suffix = (now.millisecondsSinceEpoch % 10000).toString().padLeft(
      4,
      '0',
    );
    _numberController = TextEditingController(text: 'JNL-$stamp-$suffix');
  }

  @override
  void dispose() {
    _narrationController.dispose();
    _numberController.dispose();
    for (final line in _lines) {
      line.dispose();
    }
    super.dispose();
  }

  int get _totalDebit => _lines.fold(0, (sum, l) => sum + l.debitCents);
  int get _totalCredit => _lines.fold(0, (sum, l) => sum + l.creditCents);
  bool get _isBalanced => _totalDebit > 0 && _totalDebit == _totalCredit;

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _date,
      firstDate: DateTime(2000),
      lastDate: DateTime(DateTime.now().year + 5),
    );
    if (picked != null && mounted) {
      setState(() => _date = picked);
    }
  }

  Future<void> _post(List<AccountModel> accounts) async {
    final company = ref.read(activeCompanyProvider);
    final validLines = <_DraftLine>[];
    for (final line in _lines) {
      if (line.debitCents == 0 && line.creditCents == 0) continue;
      if (line.accountId == null) {
        setState(() => _error = 'Select an account for every non-zero line.');
        return;
      }
      if (line.debitCents > 0 && line.creditCents > 0) {
        setState(
          () => _error = 'A line cannot have both a debit and a credit.',
        );
        return;
      }
      validLines.add(line);
    }
    if (validLines.length < 2) {
      setState(() => _error = 'Enter at least two balanced journal lines.');
      return;
    }
    if (!_isBalanced) {
      setState(() => _error = 'Total debits must equal total credits.');
      return;
    }

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final now = DateTime.now();
      final journalId = const Uuid().v4();
      final byId = {for (final a in accounts) a.id: a};
      final journal = JournalModel(
        id: journalId,
        companyId: company.id,
        journalNumber: _numberController.text.trim(),
        date: _date,
        narration: _narrationController.text.trim().isEmpty
            ? 'Manual journal entry'
            : _narrationController.text.trim(),
        totalAmountInCents: _totalDebit,
        lines: [
          for (final line in validLines)
            JournalLineModel(
              id: '${journalId}_${const Uuid().v4().substring(0, 8)}',
              companyId: company.id,
              journalId: journalId,
              accountId: line.accountId!,
              accountCode: byId[line.accountId!]?.code,
              accountName: byId[line.accountId!]?.name,
              partyId: line.partyId,
              debitInCents: line.debitCents,
              creditInCents: line.creditCents,
              narration: line.narrationController.text.trim().isEmpty
                  ? null
                  : line.narrationController.text.trim(),
              createdAt: now,
              updatedAt: now,
            ),
        ],
        createdAt: now,
        updatedAt: now,
      );

      await ref.read(driftLedgerRepositoryProvider).postJournalEntry(journal);
      ref.invalidate(accountsListProvider);
      ref.invalidate(accountLedgerProvider);
      ref.invalidate(partyListProvider);
      ref.invalidate(businessSummaryProvider);
      if (!mounted) return;
      Navigator.of(context).pop(true);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _saving = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final accountsFuture = ref.watch(accountsListProvider);
    final parties =
        ref.watch(entitiesProvider).asData?.value ?? const <Party>[];
    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);

    return AdaptiveScaffold(
      title: 'Manual journal',
      body: accountsFuture.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Error loading accounts: $err')),
        data: (allAccounts) {
          final accounts = allAccounts.where((a) => a.isActive).toList();
          return Column(
            children: [
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.all(16),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _numberController,
                            decoration: const InputDecoration(
                              labelText: 'Journal #',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: _pickDate,
                            icon: const Icon(
                              Icons.calendar_today_outlined,
                              size: 18,
                            ),
                            label: Text(DateFormatter.formatShortDate(_date)),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: _narrationController,
                      decoration: const InputDecoration(
                        labelText: 'Narration / Memo',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 16),
                    for (var i = 0; i < _lines.length; i++)
                      _JournalLineEditor(
                        index: i,
                        line: _lines[i],
                        accounts: accounts,
                        parties: parties,
                        canRemove: _lines.length > 2,
                        onCreateAccount: () async {
                          final ledger = ref.read(driftLedgerRepositoryProvider);
                          final created = await showAccountFormDialog(
                            context: context,
                            companyId: company.id,
                            currencyCode: company.currencyCode,
                            accounts: allAccounts,
                            onSave: (
                              account, {
                              int openingBalanceInCents = 0,
                              DateTime? openingDate,
                              bool? openingIsDebit,
                            }) async {
                              await ledger.addAccount(account);
                              if (openingBalanceInCents > 0) {
                                await ledger.postAccountOpeningBalance(
                                  accountId: account.id,
                                  amountInCents: openingBalanceInCents,
                                  date: openingDate ?? DateTime.now(),
                                  isDebit: openingIsDebit,
                                );
                              }
                            },
                          );
                          if (created != null && mounted) {
                            ref.invalidate(accountsListProvider);
                            setState(() {
                              _lines[i].accountId = created.id;
                              _error = null;
                            });
                          }
                        },
                        onChanged: () => setState(() => _error = null),
                        onRemove: () => setState(() {
                          _lines[i].dispose();
                          _lines.removeAt(i);
                        }),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed: () =>
                            setState(() => _lines.add(_DraftLine())),
                        icon: const Icon(Icons.add),
                        label: const Text('Add line'),
                      ),
                    ),
                    if (_error != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          _error!,
                          style: TextStyle(
                            color: Theme.of(context).colorScheme.error,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerLow,
                  border: Border(
                    top: BorderSide(
                      color: Theme.of(context).colorScheme.outlineVariant,
                    ),
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Text('Dr ${money(_totalDebit)}'),
                          Text('Cr ${money(_totalCredit)}'),
                          Text(
                            _isBalanced
                                ? 'Balanced'
                                : 'Diff ${money((_totalDebit - _totalCredit).abs())}',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: _isBalanced
                                  ? Colors.green.shade700
                                  : Theme.of(context).colorScheme.error,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton(
                          onPressed: _saving || !_isBalanced
                              ? null
                              : () => _post(accounts),
                          child: Text(_saving ? 'Posting...' : 'Post journal'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _JournalLineEditor extends StatelessWidget {
  const _JournalLineEditor({
    required this.index,
    required this.line,
    required this.accounts,
    required this.parties,
    required this.canRemove,
    required this.onCreateAccount,
    required this.onChanged,
    required this.onRemove,
  });

  final int index;
  final _DraftLine line;
  final List<AccountModel> accounts;
  final List<Party> parties;
  final bool canRemove;
  final VoidCallback onCreateAccount;
  final VoidCallback onChanged;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: 0.5),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          children: [
            Row(
              children: [
                Text(
                  'Line ${index + 1}',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
                const Spacer(),
                if (canRemove)
                  IconButton(
                    tooltip: 'Remove line',
                    icon: const Icon(Icons.delete_outline, size: 18),
                    onPressed: onRemove,
                  ),
              ],
            ),
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    initialValue:
                        accounts.any((a) => a.id == line.accountId)
                        ? line.accountId
                        : null,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Account',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: [
                      for (final a in accounts)
                        DropdownMenuItem(
                          value: a.id,
                          child: Text(
                            '${a.name} (${a.type.displayName})',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: (v) {
                      line.accountId = v;
                      onChanged();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                IconButton.filledTonal(
                  tooltip: 'New account',
                  icon: const Icon(Icons.add, size: 18),
                  visualDensity: VisualDensity.compact,
                  onPressed: onCreateAccount,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: line.debitController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Debit',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) {
                      if (v.trim().isNotEmpty &&
                          line.creditController.text.isNotEmpty) {
                        line.creditController.clear();
                      }
                      onChanged();
                    },
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: line.creditController,
                    keyboardType: const TextInputType.numberWithOptions(
                      decimal: true,
                    ),
                    decoration: const InputDecoration(
                      labelText: 'Credit',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onChanged: (v) {
                      if (v.trim().isNotEmpty &&
                          line.debitController.text.isNotEmpty) {
                        line.debitController.clear();
                      }
                      onChanged();
                    },
                  ),
                ),
              ],
            ),
            if (parties.isNotEmpty) ...[
              const SizedBox(height: 8),
              DropdownButtonFormField<String?>(
                initialValue: line.partyId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Entity',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                items: [
                  const DropdownMenuItem<String?>(
                    value: null,
                    child: Text('None'),
                  ),
                  for (final p in parties)
                    DropdownMenuItem<String?>(value: p.id, child: Text(p.name)),
                ],
                onChanged: (v) {
                  line.partyId = v;
                  onChanged();
                },
              ),
            ],
            const SizedBox(height: 8),
            TextField(
              controller: line.narrationController,
              decoration: const InputDecoration(
                labelText: 'Line note (optional)',
                border: OutlineInputBorder(),
                isDense: true,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
