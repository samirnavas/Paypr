import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../data/accounting/accounting_period_service.dart';
import '../../data/models/accounting_period_model.dart';
import '../../data/models/company_model.dart';
import '../../data/models/rbac_model.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/rbac_providers.dart';

final accountingPeriodsProvider =
    FutureProvider.family<List<AccountingPeriod>, String>((ref, companyId) async {
  final db = ref.watch(appDatabaseProvider);
  return AccountingPeriodService(db).listPeriods(companyId);
});

class BusinessAccountingSettingsScreen extends ConsumerStatefulWidget {
  const BusinessAccountingSettingsScreen({super.key});

  @override
  ConsumerState<BusinessAccountingSettingsScreen> createState() =>
      _BusinessAccountingSettingsScreenState();
}

class _BusinessAccountingSettingsScreenState
    extends ConsumerState<BusinessAccountingSettingsScreen> {
  final _legalNameCtrl = TextEditingController();
  final _gstinCtrl = TextEditingController();
  final _stateCodeCtrl = TextEditingController();
  final _signatoryCtrl = TextEditingController();
  final _bankNameCtrl = TextEditingController();
  final _bankAccountCtrl = TextEditingController();
  final _bankIfscCtrl = TextEditingController();
  final _upiCtrl = TextEditingController();

  late String _dealerType;
  late int _fyStartMonth;
  late String _dateFormat;
  late String _numberFormat;
  late VoucherNumberingConfig _numberingConfig;
  VoucherType _selectedVoucherType = VoucherType.sales;
  String? _loadedCompanyId;
  bool _saving = false;

  static const _months = [
    (1, 'January - December'),
    (2, 'February - January'),
    (3, 'March - February'),
    (4, 'April - March (India FY)'),
    (5, 'May - April'),
    (6, 'June - May'),
    (7, 'July - June'),
    (8, 'August - July'),
    (9, 'September - August'),
    (10, 'October - September'),
    (11, 'November - October'),
    (12, 'December - November'),
  ];

  void _syncFromCompany(Company c) {
    if (_loadedCompanyId == c.id) return;
    _loadedCompanyId = c.id;
    _legalNameCtrl.text = c.legalName;
    _gstinCtrl.text = c.gstin ?? '';
    _stateCodeCtrl.text = c.stateCode ?? '';
    _signatoryCtrl.text = c.signatoryName ?? '';
    _bankNameCtrl.text = c.bankName ?? '';
    _bankAccountCtrl.text = c.bankAccountNumber ?? '';
    _bankIfscCtrl.text = c.bankIfsc ?? '';
    _upiCtrl.text = c.upiId ?? '';
    _dealerType = c.dealerType;
    _fyStartMonth = c.financialYearStartMonth;
    _dateFormat = c.dateFormat;
    _numberFormat = c.numberFormat;
    _numberingConfig = c.voucherNumberingConfig;
  }

  @override
  void dispose() {
    _legalNameCtrl.dispose();
    _gstinCtrl.dispose();
    _stateCodeCtrl.dispose();
    _signatoryCtrl.dispose();
    _bankNameCtrl.dispose();
    _bankAccountCtrl.dispose();
    _bankIfscCtrl.dispose();
    _upiCtrl.dispose();
    super.dispose();
  }

  Future<void> _saveSettings(Company company) async {
    setState(() => _saving = true);
    try {
      final updated = company.copyWith(
        legalName: _legalNameCtrl.text.trim().isEmpty
            ? company.name
            : _legalNameCtrl.text.trim(),
        gstin: _gstinCtrl.text.trim().isEmpty ? null : _gstinCtrl.text.trim().toUpperCase(),
        stateCode:
            _stateCodeCtrl.text.trim().isEmpty ? null : _stateCodeCtrl.text.trim(),
        dealerType: _dealerType,
        signatoryName: _signatoryCtrl.text.trim().isEmpty
            ? null
            : _signatoryCtrl.text.trim(),
        bankName:
            _bankNameCtrl.text.trim().isEmpty ? null : _bankNameCtrl.text.trim(),
        bankAccountNumber: _bankAccountCtrl.text.trim().isEmpty
            ? null
            : _bankAccountCtrl.text.trim(),
        bankIfsc: _bankIfscCtrl.text.trim().isEmpty
            ? null
            : _bankIfscCtrl.text.trim().toUpperCase(),
        upiId: _upiCtrl.text.trim().isEmpty ? null : _upiCtrl.text.trim(),
        financialYearStartMonth: _fyStartMonth,
        dateFormat: _dateFormat,
        numberFormat: _numberFormat,
        voucherNumberingJson: _numberingConfig.toJsonString(),
        modifiedBy: ref.read(activeUserIdProvider),
      );
      await ref.read(companyControllerProvider.notifier).updateCompany(updated);
      DateFormatter.defaultDateFormat = _dateFormat;
      CurrencyFormatter.defaultNumberFormat = _numberFormat;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Business & accounting settings saved.')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Failed to save settings: $e')),
        );
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _editNumberingSeries(VoucherType type) async {
    final current = _numberingConfig.seriesFor(type);
    final prefixCtrl = TextEditingController(text: current.prefix);
    final sepCtrl = TextEditingController(text: current.separator);
    int padding = current.paddingLength;
    int startNum = current.startingNumber;
    bool includeFy = current.includeFiscalYear;
    bool resetFy = current.resetPerFiscalYear;

    final saved = await showDialog<VoucherNumberingSeries>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          final preview = VoucherNumberingSeries(
            prefix: prefixCtrl.text,
            separator: sepCtrl.text,
            paddingLength: padding,
            startingNumber: startNum,
            includeFiscalYear: includeFy,
            resetPerFiscalYear: resetFy,
          ).formatNumber(
            startNum,
            date: DateTime.now(),
            financialYearStartMonth: _fyStartMonth,
          );
          return AlertDialog(
            title: Text('${type.name.toUpperCase()} Numbering'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: prefixCtrl,
                    decoration: const InputDecoration(labelText: 'Prefix'),
                    onChanged: (_) => setDialogState(() {}),
                  ),
                  TextField(
                    controller: sepCtrl,
                    decoration: const InputDecoration(labelText: 'Separator (- or /)'),
                    onChanged: (_) => setDialogState(() {}),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Text('Digits: '),
                      DropdownButton<int>(
                        value: padding,
                        items: [2, 3, 4, 5, 6]
                            .map((n) => DropdownMenuItem(value: n, child: Text('$n')))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setDialogState(() => padding = v);
                        },
                      ),
                      const SizedBox(width: 16),
                      const Text('Start #: '),
                      SizedBox(
                        width: 72,
                        child: TextFormField(
                          initialValue: '$startNum',
                          keyboardType: TextInputType.number,
                          onChanged: (v) {
                            final parsed = int.tryParse(v);
                            if (parsed != null && parsed >= 1) {
                              setDialogState(() => startNum = parsed);
                            }
                          },
                        ),
                      ),
                    ],
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Include Financial Year'),
                    value: includeFy,
                    onChanged: (v) => setDialogState(() => includeFy = v),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Reset Sequence Each FY'),
                    value: resetFy,
                    onChanged: (v) => setDialogState(() => resetFy = v),
                  ),
                  const SizedBox(height: 8),
                  Chip(label: Text('Preview: $preview')),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(
                  ctx,
                  VoucherNumberingSeries(
                    prefix: prefixCtrl.text.trim(),
                    separator: sepCtrl.text,
                    paddingLength: padding,
                    startingNumber: startNum,
                    includeFiscalYear: includeFy,
                    resetPerFiscalYear: resetFy,
                  ),
                ),
                child: const Text('Apply'),
              ),
            ],
          );
        },
      ),
    );
    prefixCtrl.dispose();
    sepCtrl.dispose();

    if (saved != null && mounted) {
      setState(() {
        _numberingConfig = _numberingConfig.withSeries(type, saved);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    _syncFromCompany(company);
    final canEdit = ref.watch(rbacPermissionProvider(UserAction.editCompanySettings));
    final role = ref.watch(activeUserRoleProvider);
    final userId = ref.watch(activeUserIdProvider);
    final periodsAsync = ref.watch(accountingPeriodsProvider(company.id));

    return Scaffold(
      appBar: AppBar(
        title: const Text('Business & Accounting Settings'),
        actions: [
          if (canEdit)
            TextButton.icon(
              onPressed: _saving ? null : () => _saveSettings(company),
              icon: const Icon(Icons.save_outlined),
              label: Text(_saving ? 'Saving...' : 'Save'),
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (!canEdit)
            Card(
              color: Theme.of(context).colorScheme.errorContainer,
              child: const Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  'Read-only mode: Only Admin users can modify business settings or lock financial periods.',
                ),
              ),
            ),
          const Text('Business & Tax Details',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          TextField(
            controller: _legalNameCtrl,
            enabled: canEdit,
            decoration: const InputDecoration(labelText: 'Legal Name'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _gstinCtrl,
                  enabled: canEdit,
                  decoration: const InputDecoration(labelText: 'GSTIN / Tax ID'),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                width: 110,
                child: TextField(
                  controller: _stateCodeCtrl,
                  enabled: canEdit,
                  decoration: const InputDecoration(labelText: 'State Code'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: _dealerType,
            decoration: const InputDecoration(labelText: 'GST Dealer Type'),
            items: const [
              DropdownMenuItem(value: 'regular', child: Text('Regular')),
              DropdownMenuItem(value: 'composition', child: Text('Composition')),
              DropdownMenuItem(value: 'unregistered', child: Text('Unregistered')),
            ],
            onChanged: canEdit ? (v) => setState(() => _dealerType = v ?? 'regular') : null,
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _signatoryCtrl,
            enabled: canEdit,
            decoration: const InputDecoration(labelText: 'Authorized Signatory Name'),
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _bankNameCtrl,
            enabled: canEdit,
            decoration: const InputDecoration(labelText: 'Bank Name (for Invoices)'),
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _bankAccountCtrl,
                  enabled: canEdit,
                  decoration: const InputDecoration(labelText: 'Bank Account No.'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: TextField(
                  controller: _bankIfscCtrl,
                  enabled: canEdit,
                  decoration: const InputDecoration(labelText: 'IFSC / Routing'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          TextField(
            controller: _upiCtrl,
            enabled: canEdit,
            decoration: const InputDecoration(labelText: 'UPI ID'),
          ),
          const Divider(height: 32),
          const Text('Financial Year, Currency & Formats',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Base Currency'),
            subtitle: Text(CurrencyFormatter.workspaceCurrencyLabel(company.currencyCode)),
            trailing: const Chip(label: Text('Workspace Locked')),
          ),
          DropdownButtonFormField<int>(
            initialValue: _fyStartMonth,
            decoration: const InputDecoration(labelText: 'Financial Year'),
            items: _months
                .map((m) => DropdownMenuItem(value: m.$1, child: Text(m.$2)))
                .toList(),
            onChanged: canEdit ? (v) => setState(() => _fyStartMonth = v ?? 4) : null,
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: DateFormatter.supportedDateFormats.containsKey(_dateFormat)
                ? _dateFormat
                : 'dd/MM/yyyy',
            decoration: const InputDecoration(labelText: 'Date Format'),
            items: DateFormatter.supportedDateFormats.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged:
                canEdit ? (v) => setState(() => _dateFormat = v ?? 'dd/MM/yyyy') : null,
          ),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue:
                CurrencyFormatter.supportedNumberFormats.containsKey(_numberFormat)
                    ? _numberFormat
                    : 'auto',
            decoration: const InputDecoration(labelText: 'Number Format'),
            items: CurrencyFormatter.supportedNumberFormats.entries
                .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                .toList(),
            onChanged:
                canEdit ? (v) => setState(() => _numberFormat = v ?? 'auto') : null,
          ),
          const Divider(height: 32),
          const Text('Invoice & Voucher Numbering',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<VoucherType>(
                  initialValue: _selectedVoucherType,
                  decoration: const InputDecoration(labelText: 'Voucher Type'),
                  items: const [
                    VoucherType.sales,
                    VoucherType.purchase,
                    VoucherType.receipt,
                    VoucherType.payment,
                    VoucherType.contra,
                    VoucherType.journal,
                    VoucherType.salesOrder,
                    VoucherType.estimate,
                    VoucherType.purchaseOrder,
                  ]
                      .map((t) => DropdownMenuItem(
                            value: t,
                            child: Text('${t.name.toUpperCase()} (${_numberingConfig.seriesFor(t).formatNumber(1, date: DateTime.now(), financialYearStartMonth: _fyStartMonth)})'),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setState(() => _selectedVoucherType = v);
                  },
                ),
              ),
              const SizedBox(width: 8),
              OutlinedButton(
                onPressed:
                    canEdit ? () => _editNumberingSeries(_selectedVoucherType) : null,
                child: const Text('Configure'),
              ),
            ],
          ),
          const Divider(height: 32),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              const Text('Financial Periods & Locking',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              if (canEdit)
                TextButton.icon(
                  onPressed: () async {
                    final now = DateTime.now();
                    final startYear = now.month >= _fyStartMonth ? now.year : now.year - 1;
                    final db = ref.read(appDatabaseProvider);
                    await AccountingPeriodService(db).generateFiscalYearPeriod(
                      companyId: company.id,
                      startYear: startYear,
                      financialYearStartMonth: _fyStartMonth,
                      actorRole: role,
                      actorUserId: userId,
                    );
                    ref.invalidate(accountingPeriodsProvider(company.id));
                  },
                  icon: const Icon(Icons.add),
                  label: const Text('Add FY Period'),
                ),
            ],
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Books Locked On or Before'),
            subtitle: Text(
              company.booksLockedBefore == null
                  ? 'Not locked'
                  : DateFormatter.formatShortDate(
                      company.booksLockedBefore!,
                      pattern: _dateFormat,
                    ),
            ),
            trailing: canEdit
                ? Wrap(
                    spacing: 8,
                    children: [
                      if (company.booksLockedBefore != null)
                        TextButton(
                          onPressed: () async {
                            final db = ref.read(appDatabaseProvider);
                            await AccountingPeriodService(db).setBooksLockedBefore(
                              companyId: company.id,
                              lockDate: null,
                              actorRole: role,
                              actorUserId: userId,
                            );
                            ref.invalidate(companiesProvider);
                          },
                          child: const Text('Unlock'),
                        ),
                      OutlinedButton(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: context,
                            initialDate: company.booksLockedBefore ?? DateTime.now(),
                            firstDate: DateTime(2000),
                            lastDate: DateTime(2100),
                          );
                          if (picked != null) {
                            final db = ref.read(appDatabaseProvider);
                            await AccountingPeriodService(db).setBooksLockedBefore(
                              companyId: company.id,
                              lockDate: picked,
                              actorRole: role,
                              actorUserId: userId,
                            );
                            ref.invalidate(companiesProvider);
                          }
                        },
                        child: const Text('Set Lock Date'),
                      ),
                    ],
                  )
                : null,
          ),
          periodsAsync.when(
            data: (periods) {
              if (periods.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text('No accounting periods configured yet.'),
                );
              }
              return Column(
                children: periods.map((p) {
                  return Card(
                    child: ListTile(
                      title: Text(p.name),
                      subtitle: Text(
                        '${DateFormatter.formatShortDate(p.startDate, pattern: _dateFormat)} - ${DateFormatter.formatShortDate(p.endDate, pattern: _dateFormat)} · ${p.status.name.toUpperCase()}',
                      ),
                      trailing: canEdit && p.status != AccountingPeriodStatus.locked
                          ? PopupMenuButton<AccountingPeriodStatus>(
                              onSelected: (status) async {
                                final db = ref.read(appDatabaseProvider);
                                await AccountingPeriodService(db).updatePeriodStatus(
                                  periodId: p.id,
                                  newStatus: status,
                                  actorRole: role,
                                  actorUserId: userId,
                                );
                                ref.invalidate(accountingPeriodsProvider(company.id));
                              },
                              itemBuilder: (_) => const [
                                PopupMenuItem(
                                  value: AccountingPeriodStatus.open,
                                  child: Text('Reopen Period'),
                                ),
                                PopupMenuItem(
                                  value: AccountingPeriodStatus.closed,
                                  child: Text('Close Period'),
                                ),
                                PopupMenuItem(
                                  value: AccountingPeriodStatus.locked,
                                  child: Text('Lock Period Permanently'),
                                ),
                              ],
                            )
                          : Icon(
                              p.status == AccountingPeriodStatus.open
                                  ? Icons.lock_open
                                  : Icons.lock,
                            ),
                    ),
                  );
                }).toList(),
              );
            },
            loading: () => const LinearProgressIndicator(),
            error: (e, _) => Text('Error loading periods: $e'),
          ),
        ],
      ),
    );
  }
}
