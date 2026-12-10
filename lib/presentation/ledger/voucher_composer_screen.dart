import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../data/accounting/voucher_posting_engine.dart';
import '../../data/models/party_model.dart';
import '../../data/models/rbac_model.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/rbac_providers.dart';
import '../providers/voucher_providers.dart';
import 'widgets/entry_attachment_picker_sheet.dart';

class VoucherComposerScreen extends ConsumerStatefulWidget {
  const VoucherComposerScreen({
    super.key,
    required this.initialType,
    this.existing,
    this.initialPartyId,
    this.initialAllocateVoucherId,
  });

  final VoucherType initialType;
  final VoucherModel? existing;
  final String? initialPartyId;
  final String? initialAllocateVoucherId;

  @override
  ConsumerState<VoucherComposerScreen> createState() =>
      _VoucherComposerScreenState();
}

class _VoucherComposerScreenState extends ConsumerState<VoucherComposerScreen> {
  late VoucherType _type;
  late DateTime _date;
  DateTime? _dueDate;
  late PaymentMode _paymentMode;
  String? _partyId;
  String? _walletAccountId;
  String? _toWalletAccountId;
  String? _categoryAccountId;
  String? _receiptUrl;
  bool _saveAsDraft = false;
  bool _saving = false;
  String? _error;
  List<VoucherModel> _duplicateRefs = const [];

  final _numberController = TextEditingController();
  final _amountController = TextEditingController();
  final _taxController = TextEditingController();
  final _discountController = TextEditingController();
  final _refController = TextEditingController();
  final _noteController = TextEditingController();
  final Map<String, TextEditingController> _allocControllers = {};

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _type = existing?.type ?? widget.initialType;
    _date = existing?.date ?? DateTime.now();
    _dueDate = existing?.dueDate ??
        ((_type == VoucherType.sales || _type == VoucherType.purchase)
            ? _date.add(const Duration(days: 30))
            : null);
    _paymentMode = existing?.paymentMode ??
        ((_type == VoucherType.sales || _type == VoucherType.purchase)
            ? PaymentMode.credit
            : PaymentMode.cash);
    _partyId = existing?.partyId ?? widget.initialPartyId;
    _walletAccountId = existing?.walletAccountId;
    _toWalletAccountId = existing?.toWalletAccountId;
    _categoryAccountId = existing?.categoryAccountId;
    _receiptUrl = existing?.receiptPhotoUrl;
    _saveAsDraft = existing?.status == VoucherStatus.draft;

    if (existing != null) {
      _numberController.text = existing.voucherNumber;
      _amountController.text =
          (existing.totalAmountInCents / 100).toStringAsFixed(2);
      if (existing.taxInCents > 0) {
        _taxController.text = (existing.taxInCents / 100).toStringAsFixed(2);
      }
      if (existing.discountInCents > 0) {
        _discountController.text =
            (existing.discountInCents / 100).toStringAsFixed(2);
      }
      _refController.text = existing.referenceNumber ?? '';
      _noteController.text = existing.narration ?? '';
      for (final alloc in existing.allocations) {
        _allocControllers[alloc.targetVoucherId] = TextEditingController(
          text: (alloc.amountInCents / 100).toStringAsFixed(2),
        );
      }
    } else {
      _loadNextNumber();
    }
  }

  @override
  void dispose() {
    _numberController.dispose();
    _amountController.dispose();
    _taxController.dispose();
    _discountController.dispose();
    _refController.dispose();
    _noteController.dispose();
    for (final c in _allocControllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _loadNextNumber() async {
    try {
      final next = await ref
          .read(voucherRepositoryProvider)
          .generateNextVoucherNumber(_type);
      if (mounted && widget.existing == null) {
        _numberController.text = next;
      }
    } catch (_) {}
  }

  int _parseCents(String raw) {
    final cleaned = raw.trim().replaceAll(',', '');
    if (cleaned.isEmpty) return 0;
    final val = double.tryParse(cleaned);
    if (val == null || val < 0) return 0;
    return (val * 100).round();
  }

  Future<void> _checkDuplicateRef(String value) async {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      if (_duplicateRefs.isNotEmpty) {
        setState(() => _duplicateRefs = const []);
      }
      return;
    }
    final matches = await ref
        .read(voucherRepositoryProvider)
        .findDuplicateReferenceVouchers(
          trimmed,
          excludeVoucherId: widget.existing?.id,
        );
    if (mounted && _refController.text.trim() == trimmed) {
      setState(() => _duplicateRefs = matches);
    }
  }

  List<AccountModel> _cashBankAccounts(List<AccountModel> all) {
    return all.where((a) {
      if (!a.isActive || a.type != AccountType.asset) return false;
      final n = a.name.toLowerCase();
      return a.code.startsWith('10') ||
          n.contains('cash') ||
          n.contains('bank') ||
          n.contains('wallet') ||
          n.contains('upi');
    }).toList();
  }

  void _autoAllocate(List<VoucherModel> openDocs, Map<String, VoucherSettlementSummary> summaries) {
    var remaining = _parseCents(_amountController.text);
    for (final doc in openDocs) {
      final open = summaries[doc.id]?.outstandingInCents ?? doc.totalAmountInCents;
      final alloc = remaining <= 0 ? 0 : (remaining < open ? remaining : open);
      final ctrl = _allocControllers.putIfAbsent(doc.id, () => TextEditingController());
      ctrl.text = alloc > 0 ? (alloc / 100).toStringAsFixed(2) : '';
      remaining -= alloc;
    }
    setState(() {});
  }

  Future<void> _submit(
    List<Party> parties,
    List<VoucherModel> openDocs,
    Map<String, VoucherSettlementSummary> summaries,
  ) async {
    final company = ref.read(activeCompanyProvider);
    final totalCents = _parseCents(_amountController.text);
    if (totalCents <= 0) {
      setState(() => _error = 'Enter an amount greater than zero.');
      return;
    }
    if ((_type == VoucherType.sales || _type == VoucherType.purchase) &&
        _partyId == null) {
      setState(() => _error = 'Select a customer or supplier.');
      return;
    }
    if (_type == VoucherType.contra &&
        (_walletAccountId == null ||
            _toWalletAccountId == null ||
            _walletAccountId == _toWalletAccountId)) {
      setState(
        () => _error = 'Select two different Cash/Bank accounts for Contra.',
      );
      return;
    }

    final partyName = _partyId == null
        ? null
        : parties.where((p) => p.id == _partyId).firstOrNull?.name;
    final now = DateTime.now();
    final existing = widget.existing;
    final isReplacingPosted =
        existing != null && existing.status == VoucherStatus.posted;
    final voucherId = existing?.id ?? const Uuid().v4();

    final allocations = <VoucherAllocationModel>[];
    if (_type == VoucherType.receipt || _type == VoucherType.payment) {
      for (final doc in openDocs) {
        final ctrl = _allocControllers[doc.id];
        if (ctrl == null) continue;
        final allocCents = _parseCents(ctrl.text);
        if (allocCents <= 0) continue;
        allocations.add(
          VoucherAllocationModel(
            id: '${voucherId}_${doc.id}',
            companyId: company.id,
            paymentVoucherId: voucherId,
            targetVoucherId: doc.id,
            partyId: _partyId,
            amountInCents: allocCents,
            createdAt: now,
            updatedAt: now,
          ),
        );
      }
    }

    final taxCents = _parseCents(_taxController.text);
    final discountCents = _parseCents(_discountController.text);
    final subtotalCents =
        (totalCents - taxCents + discountCents).clamp(0, totalCents + discountCents);

    final model = VoucherModel(
      id: voucherId,
      companyId: company.id,
      voucherNumber: _numberController.text.trim().isEmpty
          ? '${_type.prefix}-${now.millisecondsSinceEpoch % 10000}'
          : _numberController.text.trim(),
      type: _type,
      date: _date,
      dueDate: (_type == VoucherType.sales || _type == VoucherType.purchase)
          ? _dueDate
          : null,
      partyId: _type == VoucherType.contra ? null : _partyId,
      partyName: _type == VoucherType.contra ? null : partyName,
      status: _saveAsDraft ? VoucherStatus.draft : VoucherStatus.posted,
      paymentMode: _paymentMode,
      subtotalInCents: subtotalCents,
      taxInCents: taxCents,
      discountInCents: discountCents,
      totalAmountInCents: totalCents,
      narration: _noteController.text.trim().isEmpty
          ? null
          : _noteController.text.trim(),
      referenceNumber: _refController.text.trim().isEmpty
          ? null
          : _refController.text.trim(),
      sourceVoucherId: existing?.sourceVoucherId ??
          (allocations.length == 1 ? allocations.first.targetVoucherId : null),
      receiptPhotoUrl: _receiptUrl,
      categoryAccountId: _categoryAccountId,
      walletAccountId: _walletAccountId,
      toWalletAccountId: _toWalletAccountId,
      allocations: allocations,
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    );

    setState(() {
      _saving = true;
      _error = null;
    });

    try {
      final controller = ref.read(voucherControllerProvider.notifier);
      if (isReplacingPosted) {
        final nextNum = await ref
            .read(voucherRepositoryProvider)
            .generateNextVoucherNumber(_type);
        await controller.replaceVoucher(
          originalVoucherId: existing.id,
          replacement: model.copyWith(
            id: const Uuid().v4(),
            voucherNumber: nextNum,
          ),
        );
      } else if (existing != null) {
        await controller.editVoucher(model);
      } else {
        await controller.createVoucher(model);
      }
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
    final parties = ref.watch(partyListProvider).asData?.value ?? const <Party>[];
    final accounts =
        ref.watch(accountsListProvider).asData?.value ?? const <AccountModel>[];
    final cashBanks = _cashBankAccounts(accounts);
    final allVouchers =
        ref.watch(vouchersListProvider(null)).asData?.value ?? const <VoucherModel>[];
    final summaries =
        ref.watch(voucherSettlementSummariesProvider).asData?.value ??
            const <String, VoucherSettlementSummary>{};

    final canUpdate = ref.watch(rbacPermissionProvider(UserAction.updateEntry));
    final canVoid = ref.watch(rbacPermissionProvider(UserAction.voidEntry));
    final existing = widget.existing;
    final isReplacingPosted =
        existing != null && existing.status == VoucherStatus.posted;

    // Default cash/bank account selection
    if (_walletAccountId == null && cashBanks.isNotEmpty) {
      _walletAccountId = cashBanks.first.id;
    }
    if (_type == VoucherType.contra &&
        _toWalletAccountId == null &&
        cashBanks.length > 1) {
      _toWalletAccountId = cashBanks
          .firstWhere((a) => a.id != _walletAccountId, orElse: () => cashBanks.last)
          .id;
    }

    // Open invoices/bills for allocation
    final targetType =
        _type == VoucherType.receipt ? VoucherType.sales : VoucherType.purchase;
    final openDocs = (_type == VoucherType.receipt || _type == VoucherType.payment) &&
            _partyId != null
        ? allVouchers.where((v) {
            if (v.type != targetType || v.status != VoucherStatus.posted) {
              return false;
            }
            if (v.partyId != _partyId) return false;
            final outstanding =
                summaries[v.id]?.outstandingInCents ?? v.totalAmountInCents;
            return outstanding > 0 ||
                v.id == widget.initialAllocateVoucherId ||
                _allocControllers.containsKey(v.id);
          }).toList()
        : const <VoucherModel>[];

    if (widget.initialAllocateVoucherId != null &&
        !_allocControllers.containsKey(widget.initialAllocateVoucherId!)) {
      final target = openDocs
          .where((d) => d.id == widget.initialAllocateVoucherId)
          .firstOrNull;
      if (target != null) {
        final open =
            summaries[target.id]?.outstandingInCents ?? target.totalAmountInCents;
        _allocControllers[target.id] = TextEditingController(
          text: (open / 100).toStringAsFixed(2),
        );
        if (_amountController.text.isEmpty) {
          _amountController.text = (open / 100).toStringAsFixed(2);
        }
      }
    }

    final totalEntered = _parseCents(_amountController.text);
    final totalAllocated = openDocs.fold<int>(
      0,
      (sum, d) => sum + _parseCents(_allocControllers[d.id]?.text ?? ''),
    );
    final unallocatedAdvance =
        (totalEntered - totalAllocated).clamp(0, totalEntered);

    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);

    return AdaptiveScaffold(
      title: isReplacingPosted
          ? 'Replace ${_type.displayName}'
          : (existing != null ? 'Edit ${_type.displayName}' : _type.displayName),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (isReplacingPosted)
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.secondaryContainer,
                borderRadius: BorderRadius.circular(12),
              ),
              child: const Text(
                'Posted vouchers are immutable. Saving will void the original voucher and post an audited replacement.',
              ),
            ),
          if (existing == null)
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: SegmentedButton<VoucherType>(
                segments: const [
                  ButtonSegment(value: VoucherType.receipt, label: Text('Receipt')),
                  ButtonSegment(value: VoucherType.payment, label: Text('Payment')),
                  ButtonSegment(value: VoucherType.sales, label: Text('Invoice')),
                  ButtonSegment(value: VoucherType.purchase, label: Text('Bill')),
                  ButtonSegment(value: VoucherType.contra, label: Text('Contra')),
                ],
                selected: {_type},
                onSelectionChanged: (sel) {
                  setState(() {
                    _type = sel.first;
                    _dueDate = (_type == VoucherType.sales ||
                            _type == VoucherType.purchase)
                        ? _date.add(const Duration(days: 30))
                        : null;
                    _paymentMode = (_type == VoucherType.sales ||
                            _type == VoucherType.purchase)
                        ? PaymentMode.credit
                        : PaymentMode.cash;
                  });
                  _loadNextNumber();
                },
              ),
            ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _numberController,
                  decoration: const InputDecoration(
                    labelText: 'Voucher #',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: OutlinedButton.icon(
                  onPressed: () async {
                    final picked = await showDatePicker(
                      context: context,
                      initialDate: _date,
                      firstDate: DateTime(2000),
                      lastDate: DateTime(DateTime.now().year + 5),
                    );
                    if (picked != null && mounted) setState(() => _date = picked);
                  },
                  icon: const Icon(Icons.calendar_today_outlined, size: 18),
                  label: Text(DateFormatter.formatShortDate(_date)),
                ),
              ),
            ],
          ),
          if (_type == VoucherType.sales || _type == VoucherType.purchase) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () async {
                final picked = await showDatePicker(
                  context: context,
                  initialDate: _dueDate ?? _date.add(const Duration(days: 30)),
                  firstDate: _date,
                  lastDate: DateTime(DateTime.now().year + 5),
                );
                if (picked != null && mounted) setState(() => _dueDate = picked);
              },
              icon: const Icon(Icons.event_available_outlined, size: 18),
              label: Text(
                'Due date: ${_dueDate == null ? 'None' : DateFormatter.formatShortDate(_dueDate!)}',
              ),
            ),
          ],
          const SizedBox(height: 12),
          if (_type != VoucherType.contra)
            DropdownButtonFormField<String?>(
              initialValue: parties.any((p) => p.id == _partyId) ? _partyId : null,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _type == VoucherType.sales || _type == VoucherType.receipt
                    ? 'Customer'
                    : 'Supplier / Party',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('None / Direct Account'),
                ),
                for (final p in parties)
                  DropdownMenuItem<String?>(
                    value: p.id,
                    child: Text('${p.name} (${p.type.name})'),
                  ),
              ],
              onChanged: (v) => setState(() => _partyId = v),
            ),
          if (_type != VoucherType.contra && _partyId == null) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: _categoryAccountId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Classification account',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final a in accounts.where((a) => a.isActive))
                  DropdownMenuItem<String?>(
                    value: a.id,
                    child: Text('${a.code} · ${a.name}'),
                  ),
              ],
              onChanged: (v) => setState(() => _categoryAccountId = v),
            ),
          ],
          const SizedBox(height: 12),
          if (cashBanks.isNotEmpty)
            DropdownButtonFormField<String?>(
              initialValue: cashBanks.any((a) => a.id == _walletAccountId)
                  ? _walletAccountId
                  : null,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: _type == VoucherType.contra
                    ? 'From Cash / Bank Account'
                    : 'Settlement Cash / Bank Account',
                border: const OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final a in cashBanks)
                  DropdownMenuItem<String?>(
                    value: a.id,
                    child: Text('${a.code} · ${a.name}'),
                  ),
              ],
              onChanged: (v) => setState(() => _walletAccountId = v),
            ),
          if (_type == VoucherType.contra && cashBanks.isNotEmpty) ...[
            const SizedBox(height: 12),
            DropdownButtonFormField<String?>(
              initialValue: cashBanks.any((a) => a.id == _toWalletAccountId)
                  ? _toWalletAccountId
                  : null,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'To Cash / Bank Account',
                border: OutlineInputBorder(),
                isDense: true,
              ),
              items: [
                for (final a in cashBanks)
                  DropdownMenuItem<String?>(
                    value: a.id,
                    child: Text('${a.code} · ${a.name}'),
                  ),
              ],
              onChanged: (v) => setState(() => _toWalletAccountId = v),
            ),
          ],
          const SizedBox(height: 12),
          DropdownButtonFormField<PaymentMode>(
            initialValue: _paymentMode,
            decoration: const InputDecoration(
              labelText: 'Payment method',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            items: [
              for (final m in PaymentMode.values)
                DropdownMenuItem(value: m, child: Text(m.displayName)),
            ],
            onChanged: (v) {
              if (v != null) setState(() => _paymentMode = v);
            },
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _amountController,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: const InputDecoration(
              labelText: 'Total Amount',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: (_) => setState(() {}),
          ),
          if (_type == VoucherType.sales || _type == VoucherType.purchase) ...[
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _taxController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Tax (optional)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: TextField(
                    controller: _discountController,
                    keyboardType:
                        const TextInputType.numberWithOptions(decimal: true),
                    decoration: const InputDecoration(
                      labelText: 'Discount (optional)',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          TextField(
            controller: _refController,
            decoration: const InputDecoration(
              labelText: 'Reference # (Cheque / UTR / Invoice Ref)',
              border: OutlineInputBorder(),
              isDense: true,
            ),
            onChanged: _checkDuplicateRef,
          ),
          if (_duplicateRefs.isNotEmpty)
            Container(
              margin: const EdgeInsets.only(top: 8),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade700),
              ),
              child: Text(
                'Duplicate reference warning: already used on ${_duplicateRefs.map((d) => d.voucherNumber).join(', ')}.',
                style: TextStyle(
                  color: Colors.amber.shade900,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          const SizedBox(height: 12),
          TextField(
            controller: _noteController,
            maxLines: 2,
            decoration: const InputDecoration(
              labelText: 'Notes / Narration',
              border: OutlineInputBorder(),
              isDense: true,
            ),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              OutlinedButton.icon(
                onPressed: () => showEntryAttachmentPicker(
                  context: context,
                  currentReceiptUrl: _receiptUrl,
                  onReceiptChanged: (url) => setState(() => _receiptUrl = url),
                ),
                icon: const Icon(Icons.attach_file),
                label: Text(_receiptUrl == null ? 'Attach receipt' : 'Change attachment'),
              ),
              if (_receiptUrl != null) ...[
                const SizedBox(width: 8),
                const Icon(Icons.check_circle, color: Colors.green, size: 18),
              ],
            ],
          ),
          if (openDocs.isNotEmpty) ...[
            const SizedBox(height: 16),
            Row(
              children: [
                Text(
                  _type == VoucherType.receipt
                      ? 'Allocate to open invoices'
                      : 'Allocate to open bills',
                  style: Theme.of(context).textTheme.titleSmall,
                ),
                const Spacer(),
                TextButton(
                  onPressed: () => _autoAllocate(openDocs, summaries),
                  child: const Text('Auto-allocate'),
                ),
              ],
            ),
            for (final doc in openDocs)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${doc.voucherNumber} · ${DateFormatter.formatShortDate(doc.dueDate ?? doc.date)}',
                            style: const TextStyle(fontWeight: FontWeight.w600),
                          ),
                          Text(
                            'Open: ${money(summaries[doc.id]?.outstandingInCents ?? doc.totalAmountInCents)}',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: _allocControllers.putIfAbsent(
                          doc.id,
                          () => TextEditingController(),
                        ),
                        keyboardType: const TextInputType.numberWithOptions(
                          decimal: true,
                        ),
                        decoration: const InputDecoration(
                          labelText: 'Apply',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        onChanged: (_) => setState(() {}),
                      ),
                    ),
                  ],
                ),
              ),
            if (unallocatedAdvance > 0)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'Unallocated advance / overpayment: ${money(unallocatedAdvance)}',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ),
          ],
          if (!isReplacingPosted)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Save as draft'),
              value: _saveAsDraft,
              onChanged: (v) => setState(() => _saveAsDraft = v),
            ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                _error!,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _saving ||
                    (isReplacingPosted && (!canUpdate || !canVoid)) ||
                    (existing != null && !isReplacingPosted && !canUpdate)
                ? null
                : () => _submit(parties, openDocs, summaries),
            child: Text(
              _saving
                  ? 'Saving...'
                  : (isReplacingPosted
                      ? 'Reverse & Post Replacement'
                      : (_saveAsDraft ? 'Save Draft' : 'Post Voucher')),
            ),
          ),
        ],
      ),
    );
  }
}
