import 'package:flutter/cupertino.dart';
import '../../core/theme/adaptive_theme.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import 'account_ledger_screen.dart';
import 'ledger_home_view.dart';

final _chart = FutureProvider.autoDispose((ref) async {
  ref.watch(ledgerFinancialUpdatesProvider);
  final ledger = ref.watch(driftLedgerRepositoryProvider);
  final accounts = await ledger.getAccounts();
  final openings = await ledger.getOpeningHistory();
  final companyId = ref.watch(activeCompanyIdProvider);
  final db = ref.watch(appDatabaseProvider);
  final historical =
      await (db.selectOnly(db.journalLines, distinct: true)
            ..addColumns([db.journalLines.accountId])
            ..where(db.journalLines.companyId.equals(companyId)))
          .map((row) => row.read(db.journalLines.accountId)!)
          .get();
  final visible = accounts
      .where(
        (account) =>
            account.currentBalanceInCents != 0 ||
            !DefaultAccounts.isOptionalSystemAccount(companyId, account.id) ||
            historical.contains(account.id),
      )
      .toList();
  return (accounts: visible, openings: openings);
});

class ChartOfAccountsScreen extends ConsumerStatefulWidget {
  const ChartOfAccountsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  ConsumerState<ChartOfAccountsScreen> createState() =>
      _ChartOfAccountsScreenState();
}

class _ChartOfAccountsScreenState extends ConsumerState<ChartOfAccountsScreen> {
  String _query = "";
  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final ledger = ref.watch(driftLedgerRepositoryProvider);
    final editable = company.isLedger && company.isActive;
    final dashboard = ref.watch(ledgerDashboardProvider).value;
    String money(int value) =>
        CurrencyFormatter.format(value, currencyCode: company.currencyCode);
    final body = ref
        .watch(_chart)
        .when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(
            child: TextButton(
              onPressed: () => ref.invalidate(_chart),
              child: const Text('Reload accounts'),
            ),
          ),
          data: (chart) {
            Future<void> edit([AccountModel? existing]) async {
              final saved = await showDialog<bool>(
                context: context,
                builder: (_) => _AccountDialog(
                  company: company.id,
                  accounts: chart.accounts,
                  existing: existing,
                  save: (account) async {
                    if (ref.read(activeCompanyIdProvider) != company.id) {
                      throw StateError('Workspace changed.');
                    }
                    if (existing == null) {
                      await ledger.addAccount(account);
                    } else {
                      await ledger.updateAccount(account);
                    }
                  },
                ),
              );
              if (saved == true && context.mounted) ref.invalidate(_chart);
            }

            Future<void> importOpening([JournalModel? original]) async {
              final saved = await showDialog<bool>(
                context: context,
                builder: (_) => _OpeningDialog(
                  original: original,
                  money: money,
                  preview: (csv, date) {
                    if (ref.read(activeCompanyIdProvider) != company.id) {
                      throw StateError('Workspace changed.');
                    }
                    return ledger.previewOpeningImport(
                      csv,
                      date,
                      replaces: original?.id,
                    );
                  },
                  post: (journal) async {
                    if (ref.read(activeCompanyIdProvider) != company.id) {
                      throw StateError('Workspace changed.');
                    }
                    await ledger.postOpeningImport(
                      journal,
                      replaces: original?.id,
                    );
                  },
                ),
              );
              if (saved == true && context.mounted) ref.invalidate(_chart);
            }

            final isIos = AdaptiveThemeHelper.isIos(context);
            final matches = chart.accounts.where(
              (a) => "${a.code} ${a.name}".toLowerCase().contains(_query),
            );
            void search(String value) =>
                setState(() => _query = value.trim().toLowerCase());
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (editable)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: () => edit(),
                      icon: const Icon(Icons.add),
                      label: const Text('Add account'),
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  child: isIos
                      ? CupertinoSearchTextField(
                          placeholder: "Search accounts",
                          onChanged: search,
                        )
                      : SearchBar(
                          hintText: "Search accounts",
                          leading: const Icon(Icons.search),
                          onChanged: search,
                        ),
                ),
                if (_query.isNotEmpty && matches.isEmpty)
                  const ListTile(title: Text("No matching accounts")),
                for (final type in AccountType.values)
                  if (_query.isEmpty || matches.any((a) => a.type == type))
                    ExpansionTile(
                      key: ValueKey((type, _query)),
                      initiallyExpanded:
                          _query.isNotEmpty || type == AccountType.asset,
                      title: Text(type.displayName),
                      children: [
                        for (final account in matches.where(
                          (a) => a.type == type,
                        ))
                          ListTile(
                            dense: true,
                            title: Text(account.name),
                            subtitle: Text(switch (account.id) {
                              final id
                                  when id ==
                                          "${company.id}_${DefaultAccounts.arId}" &&
                                      dashboard != null &&
                                      dashboard.customerAdvances != 0 =>
                                "Receivables ${money(dashboard.receivablesCents)} \nCustomer advances ${money(dashboard.customerAdvances)}",
                              final id
                                  when id ==
                                          "${company.id}_${DefaultAccounts.apId}" &&
                                      dashboard != null &&
                                      dashboard.supplierAdvances != 0 =>
                                "Payables ${money(dashboard.payablesCents)} \nSupplier advances ${money(dashboard.supplierAdvances)}",
                              _ =>
                                account.isActive
                                    ? account.code
                                    : "${account.code} \u00b7 Inactive",
                            }),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(money(account.currentBalanceInCents)),
                                if (editable)
                                  IconButton(
                                    tooltip: "Edit ${account.name}",
                                    icon: Icon(
                                      isIos
                                          ? CupertinoIcons.pencil
                                          : Icons.edit_outlined,
                                    ),
                                    onPressed: () => edit(account),
                                  ),
                              ],
                            ),
                            onTap: () => Navigator.of(context).push(
                              createAdaptivePageRoute(
                                builder: (_) => AccountLedgerScreen(
                                  accountId: account.id,
                                  accountName: account.name,
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                const Divider(height: 32),
                ListTile(
                  title: const Text('Opening balances'),
                  trailing: editable
                      ? TextButton(
                          onPressed: () => importOpening(),
                          child: const Text('Import CSV'),
                        )
                      : null,
                ),
                if (chart.openings.isEmpty)
                  const ListTile(subtitle: Text('No opening balances posted.')),
                for (final journal in chart.openings)
                  ListTile(
                    title: Text(DateFormatter.formatFull(journal.date)),
                    subtitle: Text(
                      journal.status == 'voided'
                          ? 'Adjusted'
                          : money(journal.totalDebit),
                    ),
                    trailing: editable && journal.status == 'posted'
                        ? TextButton(
                            onPressed: () => importOpening(journal),
                            child: const Text('Adjust'),
                          )
                        : null,
                  ),
              ],
            );
          },
        );
    return widget.embedded
        ? body
        : AdaptiveScaffold(title: 'Chart of accounts', body: body);
  }
}

class _AccountDialog extends StatefulWidget {
  const _AccountDialog({
    required this.company,
    required this.accounts,
    required this.existing,
    required this.save,
  });
  final String company;
  final List<AccountModel> accounts;
  final AccountModel? existing;
  final Future<void> Function(AccountModel) save;

  @override
  State<_AccountDialog> createState() => _AccountDialogState();
}

class _AccountDialogState extends State<_AccountDialog> {
  late final TextEditingController code = TextEditingController(
    text: widget.existing?.code,
  );
  late final TextEditingController name = TextEditingController(
    text: widget.existing?.name,
  );
  late final TextEditingController description = TextEditingController(
    text: widget.existing?.description,
  );
  late AccountType type = widget.existing?.type ?? AccountType.asset;
  late String? parent = widget.existing?.parentAccountId;
  late bool active = widget.existing?.isActive ?? true;
  bool busy = false;
  String? error;

  @override
  void dispose() {
    code.dispose();
    name.dispose();
    description.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final now = DateTime.now();
      await widget.save(
        AccountModel(
          id: widget.existing?.id ?? '',
          companyId: widget.company,
          code: code.text,
          name: name.text,
          description: description.text,
          type: type,
          parentAccountId: parent,
          isActive: active,
          createdAt: widget.existing?.createdAt ?? now,
          updatedAt: now,
        ),
      );
      if (mounted) Navigator.pop(context, true);
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = widget.existing?.isSystem == true;
    return AlertDialog(
      title: Text(widget.existing == null ? 'Add account' : 'Edit account'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: code,
              enabled: !busy,
              decoration: const InputDecoration(labelText: 'Account code'),
            ),
            TextField(
              controller: name,
              enabled: !busy,
              decoration: const InputDecoration(labelText: 'Name'),
            ),
            TextField(
              controller: description,
              enabled: !busy,
              decoration: const InputDecoration(labelText: 'Description'),
            ),
            DropdownButtonFormField<AccountType>(
              initialValue: type,
              decoration: const InputDecoration(labelText: 'Account type'),
              items: [
                for (final type in AccountType.values)
                  DropdownMenuItem(value: type, child: Text(type.displayName)),
              ],
              onChanged: busy || locked
                  ? null
                  : (value) => setState(() {
                      type = value!;
                      parent = null;
                    }),
            ),
            DropdownButtonFormField<String>(
              key: ValueKey(type),
              initialValue: parent ?? '',
              decoration: const InputDecoration(labelText: 'Parent account'),
              isExpanded: true,
              items: [
                const DropdownMenuItem(value: '', child: Text('None')),
                for (final account in widget.accounts.where(
                  (account) =>
                      account.type == type &&
                      account.id != widget.existing?.id &&
                      (account.isActive || account.id == parent),
                ))
                  DropdownMenuItem(
                    value: account.id,
                    child: Text('${account.code} ${account.name}'),
                  ),
              ],
              onChanged: busy || locked
                  ? null
                  : (value) =>
                        setState(() => parent = value == '' ? null : value),
            ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: active,
              title: const Text('Active'),
              onChanged: busy || locked
                  ? null
                  : (value) => setState(() => active = value!),
            ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: busy ? null : submit,
          child: const Text('Save account'),
        ),
      ],
    );
  }
}

class _OpeningDialog extends StatefulWidget {
  const _OpeningDialog({
    required this.original,
    required this.money,
    required this.preview,
    required this.post,
  });
  final JournalModel? original;
  final String Function(int) money;
  final Future<JournalModel> Function(String, DateTime) preview;
  final Future<void> Function(JournalModel) post;

  @override
  State<_OpeningDialog> createState() => _OpeningDialogState();
}

class _OpeningDialogState extends State<_OpeningDialog> {
  final controller = TextEditingController();
  late DateTime effective = widget.original?.date ?? DateTime.now();
  JournalModel? preview;
  bool busy = false;
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> submit() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      if (preview case final journal?) {
        await widget.post(journal);
        if (mounted) Navigator.pop(context, true);
      } else {
        final result = await widget.preview(controller.text, effective);
        if (mounted) {
          setState(() {
            preview = result;
            busy = false;
          });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e.toString();
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(
      widget.original == null
          ? 'Import opening balances'
          : 'Adjust opening balances',
    ),
    content: SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            OutlinedButton.icon(
              icon: const Icon(Icons.calendar_today_outlined),
              label: Text(
                'Effective date · ${DateFormatter.formatFull(effective)}',
              ),
              onPressed: busy
                  ? null
                  : () async {
                      final selected = await showDatePicker(
                        context: context,
                        initialDate: effective,
                        firstDate: widget.original?.date ?? DateTime(1900),
                        lastDate: DateTime(2100),
                      );
                      if (selected != null && mounted) {
                        setState(() {
                          effective = selected;
                          preview = null;
                        });
                      }
                    },
            ),
            const Text(
              'Paste CSV with the header Account Code,Debit,Credit,Party ID. Use a party ID only for receivables and payables.',
            ),
            TextField(
              controller: controller,
              enabled: !busy,
              minLines: 4,
              maxLines: 8,
              onChanged: (_) => setState(() => preview = null),
              decoration: const InputDecoration(
                labelText: 'Opening balance CSV',
              ),
            ),
            if (preview case final journal?)
              Text(
                '${journal.lines.length} lines · Debits ${widget.money(journal.totalDebit)} · Credits ${widget.money(journal.totalCredit)}',
              ),
            if (error != null)
              Text(
                error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: busy ? null : () => Navigator.pop(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: busy ? null : submit,
        child: Text(preview == null ? 'Preview CSV' : 'Post opening balances'),
      ),
    ],
  );
}
