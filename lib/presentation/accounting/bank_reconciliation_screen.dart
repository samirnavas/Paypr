import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../data/accounting/brs_engine.dart';
import '../../data/models/bank_reconciliation_model.dart';
import '../../data/models/rbac_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/rbac_providers.dart';

class BankReconciliationScreen extends ConsumerStatefulWidget {
  const BankReconciliationScreen({super.key});

  @override
  ConsumerState<BankReconciliationScreen> createState() =>
      _BankReconciliationScreenState();
}

class _BankReconciliationScreenState
    extends ConsumerState<BankReconciliationScreen> {
  List<AccountModel> _bankAccounts = const [];
  String? _selectedBankId;
  List<BankStatement> _statements = const [];
  BankStatement? _selectedStatement;
  List<BankStatementLine> _lines = const [];
  List<BookBankEntry> _bookEntries = const [];
  BankReconciliationSummary? _summary;
  bool _loading = true;
  String? _loadedCompanyId;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final company = ref.watch(activeCompanyProvider);
    if (_loadedCompanyId != company.id) {
      _loadedCompanyId = company.id;
      _loadData();
    }
  }

  Future<void> _loadData() async {
    setState(() => _loading = true);
    try {
      final company = ref.read(activeCompanyProvider);
      final engine = BrsEngine(ref.read(appDatabaseProvider));
      final banks = await engine.listBankAccounts(company.id);
      _bankAccounts = banks;
      _selectedBankId ??= banks.isNotEmpty ? banks.first.id : null;

      if (_selectedBankId != null) {
        _statements = await engine.listStatements(
          company.id,
          bankAccountId: _selectedBankId,
        );
        if (_statements.isNotEmpty) {
          _selectedStatement = _statements.firstWhere(
            (s) => s.id == _selectedStatement?.id,
            orElse: () => _statements.first,
          );
          await _loadStatementDetails(_selectedStatement!);
        } else {
          _selectedStatement = null;
          _lines = const [];
          _bookEntries = await engine.listBookEntries(
            companyId: company.id,
            bankAccountId: _selectedBankId!,
          );
          _summary = null;
        }
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadStatementDetails(BankStatement stmt) async {
    final engine = BrsEngine(ref.read(appDatabaseProvider));
    _lines = await engine.listStatementLines(stmt.id);
    _bookEntries = await engine.listBookEntries(
      companyId: stmt.companyId,
      bankAccountId: stmt.bankAccountId,
      statementId: stmt.id,
    );
    _summary = await engine.computeSummary(stmt.id);
  }

  Future<void> _importCsvDialog() async {
    if (_selectedBankId == null) return;
    final nameCtrl = TextEditingController(text: 'Bank Statement');
    final csvCtrl = TextEditingController();
    final closingCtrl = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Import Bank Statement (CSV)'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'Statement Name'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: closingCtrl,
                keyboardType: const TextInputType.numberWithOptions(decimal: true),
                decoration: const InputDecoration(
                  labelText: 'Statement Closing Balance',
                  hintText: 'e.g. 12500.00',
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () async {
                  final files = await FilePicker.pickFiles(
                    type: FileType.custom,
                    allowedExtensions: ['csv', 'txt'],
                  );
                  if (files.isNotEmpty) {
                    final file = files.first;
                    final bytes = await file.readAsBytes();
                    csvCtrl.text = utf8.decode(bytes, allowMalformed: true);
                  }
                },
                icon: const Icon(Icons.upload_file),
                label: const Text('Choose CSV File'),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: csvCtrl,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'CSV Content',
                  hintText: 'Date,Description,Reference,Debit,Credit,Balance',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Import'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        final company = ref.read(activeCompanyProvider);
        final role = ref.read(activeUserRoleProvider);
        final userId = ref.read(activeUserIdProvider);
        final engine = BrsEngine(ref.read(appDatabaseProvider));
        final rows = engine.parseStatementCsv(csvCtrl.text);
        final dates = rows.map((r) => r.transactionDate).toList()..sort();
        final closingCents = closingCtrl.text.trim().isNotEmpty
            ? CurrencyFormatter.parseToCents(closingCtrl.text)
            : (rows.last.balanceInCents ?? 0);

        final stmt = await engine.importStatement(
          companyId: company.id,
          bankAccountId: _selectedBankId!,
          statementName: nameCtrl.text,
          startDate: dates.first,
          endDate: dates.last,
          openingBalanceInCents: 0,
          closingBalanceInCents: closingCents,
          rows: rows,
          actorRole: role,
          actorUserId: userId,
        );
        _selectedStatement = stmt;
        await _loadData();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Import failed: $e')),
          );
        }
      }
    }

    nameCtrl.dispose();
    csvCtrl.dispose();
    closingCtrl.dispose();
  }

  Future<void> _showManualMatchDialog(BankStatementLine line) async {
    final candidates = _bookEntries
        .where((b) => !b.isMatched && b.netAmountInCents == line.netAmountInCents)
        .toList();

    final picked = await showDialog<BookBankEntry>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Match Book Entry'),
        content: SizedBox(
          width: 400,
          child: candidates.isEmpty
              ? const Text('No unmatched book entries with matching amount.')
              : ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (_, i) {
                    final b = candidates[i];
                    return ListTile(
                      title: Text('${b.journalNumber} · ${b.narration}'),
                      subtitle: Text(DateFormatter.formatShortDate(b.date)),
                      trailing: Text(CurrencyFormatter.format(b.netAmountInCents)),
                      onTap: () => Navigator.pop(ctx, b),
                    );
                  },
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );

    if (picked != null) {
      final engine = BrsEngine(ref.read(appDatabaseProvider));
      await engine.manualMatch(
        lineId: line.id,
        journalLineId: picked.journalLineId,
        actorRole: ref.read(activeUserRoleProvider),
        actorUserId: ref.read(activeUserIdProvider),
      );
      await _loadData();
    }
  }

  Future<void> _showAdjustmentDialog(BankStatementLine line) async {
    final company = ref.read(activeCompanyProvider);
    final counterAccountId = line.creditInCents > 0
        ? '${company.id}_${DefaultAccounts.salesId}'
        : '${company.id}_${DefaultAccounts.indirectExpensesId}';
    final narrationCtrl = TextEditingController(text: line.description);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Create Adjustment Journal'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              'Amount: ${CurrencyFormatter.format(line.netAmountInCents.abs(), currencyCode: company.currencyCode)}',
            ),
            const SizedBox(height: 8),
            TextField(
              controller: narrationCtrl,
              decoration: const InputDecoration(labelText: 'Narration'),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Post Adjustment'),
          ),
        ],
      ),
    );

    if (confirmed == true) {
      try {
        final engine = BrsEngine(ref.read(appDatabaseProvider));
        await engine.createAdjustmentJournal(
          lineId: line.id,
          counterAccountId: counterAccountId,
          narration: narrationCtrl.text,
          actorRole: ref.read(activeUserRoleProvider),
          actorUserId: ref.read(activeUserIdProvider),
        );
        await _loadData();
      } catch (e) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Adjustment failed: $e')),
          );
        }
      }
    }
    narrationCtrl.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final canReconcile = ref.watch(rbacPermissionProvider(UserAction.updateEntry));

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Bank Reconciliation'),
          actions: [
            if (canReconcile)
              IconButton(
                icon: const Icon(Icons.upload_file_outlined),
                tooltip: 'Import Statement CSV',
                onPressed: _importCsvDialog,
              ),
          ],
          bottom: const TabBar(
            tabs: [
              Tab(text: 'Statement Lines'),
              Tab(text: 'Book Entries'),
            ],
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: _selectedBankId,
                            decoration: const InputDecoration(labelText: 'Bank Account'),
                            items: _bankAccounts
                                .map((a) => DropdownMenuItem(
                                      value: a.id,
                                      child: Text(a.name),
                                    ))
                                .toList(),
                            onChanged: (v) {
                              _selectedBankId = v;
                              _selectedStatement = null;
                              _loadData();
                            },
                          ),
                        ),
                        const SizedBox(width: 8),
                        if (_statements.isNotEmpty)
                          Expanded(
                            child: DropdownButtonFormField<String>(
                              initialValue: _selectedStatement?.id,
                              decoration: const InputDecoration(labelText: 'Statement'),
                              items: _statements
                                  .map((s) => DropdownMenuItem(
                                        value: s.id,
                                        child: Text('${s.statementName} (${s.status.name})'),
                                      ))
                                  .toList(),
                              onChanged: (id) async {
                                final found = _statements.firstWhere((s) => s.id == id);
                                _selectedStatement = found;
                                await _loadStatementDetails(found);
                                setState(() {});
                              },
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_summary != null)
                    Card(
                      margin: const EdgeInsets.symmetric(horizontal: 12),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          children: [
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Book Balance: ${CurrencyFormatter.format(_summary!.bookBalanceInCents, currencyCode: company.currencyCode, numberFormat: company.numberFormat)}',
                                ),
                                Text(
                                  'Statement: ${CurrencyFormatter.format(_summary!.statementClosingBalanceInCents, currencyCode: company.currencyCode, numberFormat: company.numberFormat)}',
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  'Matched: ${_summary!.matchedStatementCount} · Adjusted: ${_summary!.adjustedStatementCount} · Unmatched: ${_summary!.unmatchedStatementCount}',
                                ),
                                Text(
                                  'Diff: ${CurrencyFormatter.format(_summary!.differenceInCents, currencyCode: company.currencyCode, numberFormat: company.numberFormat)}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: _summary!.isBalanced
                                        ? Colors.green
                                        : Colors.orange,
                                  ),
                                ),
                              ],
                            ),
                            if (canReconcile &&
                                _selectedStatement?.status !=
                                    BankStatementStatus.reconciled) ...[
                              const SizedBox(height: 8),
                              Row(
                                mainAxisAlignment: MainAxisAlignment.end,
                                children: [
                                  OutlinedButton(
                                    onPressed: () async {
                                      final engine = BrsEngine(
                                          ref.read(appDatabaseProvider));
                                      final count = await engine.autoMatch(
                                        statementId: _selectedStatement!.id,
                                        actorRole:
                                            ref.read(activeUserRoleProvider),
                                        actorUserId:
                                            ref.read(activeUserIdProvider),
                                      );
                                      await _loadData();
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(context)
                                            .showSnackBar(
                                          SnackBar(
                                            content: Text(
                                                'Auto-matched $count transaction(s).'),
                                          ),
                                        );
                                      }
                                    },
                                    child: const Text('Auto-Match'),
                                  ),
                                  const SizedBox(width: 8),
                                  FilledButton(
                                    onPressed: _summary!.isBalanced
                                        ? () async {
                                            final engine = BrsEngine(
                                                ref.read(appDatabaseProvider));
                                            await engine.finalizeReconciliation(
                                              statementId:
                                                  _selectedStatement!.id,
                                              actorRole: ref.read(
                                                  activeUserRoleProvider),
                                              actorUserId: ref
                                                  .read(activeUserIdProvider),
                                            );
                                            await _loadData();
                                          }
                                        : null,
                                    child: const Text('Finalize'),
                                  ),
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  Expanded(
                    child: TabBarView(
                      children: [
                        _lines.isEmpty
                            ? const Center(
                                child: Text(
                                  'No statement lines. Tap the upload icon to import a CSV statement.',
                                ),
                              )
                            : ListView.builder(
                                itemCount: _lines.length,
                                itemBuilder: (_, i) {
                                  final l = _lines[i];
                                  return ListTile(
                                    title: Text(l.description),
                                    subtitle: Text(
                                      '${DateFormatter.formatShortDate(l.transactionDate, pattern: company.dateFormat)} · ${l.matchStatus.name.toUpperCase()}',
                                    ),
                                    trailing: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          CurrencyFormatter.format(
                                            l.netAmountInCents,
                                            currencyCode: company.currencyCode,
                                            numberFormat: company.numberFormat,
                                            showSign: true,
                                          ),
                                        ),
                                        if (canReconcile &&
                                            l.matchStatus ==
                                                BankLineMatchStatus.unmatched)
                                          PopupMenuButton<String>(
                                            onSelected: (action) {
                                              if (action == 'match') {
                                                _showManualMatchDialog(l);
                                              } else if (action == 'adjust') {
                                                _showAdjustmentDialog(l);
                                              }
                                            },
                                            itemBuilder: (_) => const [
                                              PopupMenuItem(
                                                value: 'match',
                                                child: Text('Manual Match'),
                                              ),
                                              PopupMenuItem(
                                                value: 'adjust',
                                                child: Text('Adjustment Journal'),
                                              ),
                                            ],
                                          ),
                                      ],
                                    ),
                                  );
                                },
                              ),
                        _bookEntries.isEmpty
                            ? const Center(child: Text('No book bank entries found.'))
                            : ListView.builder(
                                itemCount: _bookEntries.length,
                                itemBuilder: (_, i) {
                                  final b = _bookEntries[i];
                                  return ListTile(
                                    title: Text('${b.journalNumber} · ${b.narration}'),
                                    subtitle: Text(
                                      '${DateFormatter.formatShortDate(b.date, pattern: company.dateFormat)} · ${b.isMatched ? "MATCHED" : "UNMATCHED"}',
                                    ),
                                    trailing: Text(
                                      CurrencyFormatter.format(
                                        b.netAmountInCents,
                                        currencyCode: company.currencyCode,
                                        numberFormat: company.numberFormat,
                                        showSign: true,
                                      ),
                                    ),
                                  );
                                },
                              ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
