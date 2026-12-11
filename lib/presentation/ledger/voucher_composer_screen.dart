import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show HitTestResult, RenderEditable;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_date_field.dart';
import '../../core/widgets/adaptive_search_field.dart';
import '../../core/widgets/draggable_modal_sheet.dart';
import '../../data/accounting/voucher_posting_engine.dart';
import '../../data/models/party_model.dart';
import '../../data/models/rbac_model.dart';
import '../../data/models/voucher_model.dart';
import '../home/add_party_dialog.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/rbac_providers.dart';
import '../providers/voucher_providers.dart';
import 'draft_vouchers_screen.dart';
import 'manual_journal_screen.dart';
import 'transaction_type_sheet.dart';
import 'widgets/account_form_dialog.dart';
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
  final _amountFocusNode = FocusNode();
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
    _dueDate =
        existing?.dueDate ??
        ((_type == VoucherType.sales || _type == VoucherType.purchase)
            ? _date.add(const Duration(days: 30))
            : null);
    _paymentMode =
        existing?.paymentMode ??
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
      _amountController.text = (existing.totalAmountInCents / 100)
          .toStringAsFixed(2);
      if (existing.taxInCents > 0) {
        _taxController.text = (existing.taxInCents / 100).toStringAsFixed(2);
      }
      if (existing.discountInCents > 0) {
        _discountController.text = (existing.discountInCents / 100)
            .toStringAsFixed(2);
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
    _amountFocusNode.dispose();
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

  Future<void> _changeType(VoucherType type) async {
    if (_type == type) return;
    final hasTypeData =
        _partyId != null ||
        _walletAccountId != null ||
        _toWalletAccountId != null ||
        _categoryAccountId != null ||
        _allocControllers.values.any((c) => c.text.trim().isNotEmpty);
    if (hasTypeData) {
      final confirmed = await showAdaptiveConfirmDialog(
        context: context,
        title: 'Change transaction type?',
        message:
            'Some entered party, account, or allocation details may not apply. Clear incompatible details and continue?',
        confirmLabel: 'Change type',
        cancelLabel: 'Keep editing',
      );
      if (!confirmed || !mounted) return;
    }
    if (type == VoucherType.journal) {
      await Navigator.of(context).pushReplacement(
        createAdaptivePageRoute(builder: (_) => const ManualJournalScreen()),
      );
      return;
    }
    setState(() {
      _type = type;
      _partyId = null;
      _walletAccountId = null;
      _toWalletAccountId = null;
      _categoryAccountId = null;
      _dueDate = (type == VoucherType.sales || type == VoucherType.purchase)
          ? _date.add(const Duration(days: 30))
          : null;
      _paymentMode = (type == VoucherType.sales || type == VoucherType.purchase)
          ? PaymentMode.credit
          : PaymentMode.cash;
      for (final c in _allocControllers.values) {
        c.dispose();
      }
      _allocControllers.clear();
    });
    _loadNextNumber();
  }

  Future<void> _pickTransactionType() async {
    final type = await showTransactionTypeSheet(context);
    if (type != null && mounted) await _changeType(type);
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

  List<AccountModel> _cashBankAccounts(List<AccountModel> all) =>
      all.where((account) => account.isActive && account.isCashOrBank).toList();

  PartyType? get _newEntityType => switch (_type) {
    VoucherType.sales || VoucherType.receipt => PartyType.customer,
    VoucherType.purchase || VoucherType.payment => PartyType.supplier,
    _ => null,
  };

  Future<void> _showEntityPickerSheet(List<Party> parties) async {
    final allowNoEntity =
        _type == VoucherType.receipt || _type == VoucherType.payment;
    final noEntityLabel = _type == VoucherType.receipt
        ? 'No entity (direct income)'
        : 'No entity (direct expense)';
    var query = '';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final colorScheme = Theme.of(sheetContext).colorScheme;
            final textTheme = Theme.of(sheetContext).textTheme;
            final filtered = query.isEmpty
                ? parties
                : parties
                      .where(
                        (p) =>
                            p.name.toLowerCase().contains(query.toLowerCase()),
                      )
                      .toList();

            return DraggableModalSheet(
              initialChildSize: 0.6,
              minChildSize: 0.35,
              maxChildSize: 0.92,
              snapSizes: const [0.6, 0.92],
              builder: (context, scrollController) {
                return ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Select entity',
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Add Entity'),
                          onPressed: () async {
                            final id = await showModalBottomSheet<String>(
                              context: sheetContext,
                              isScrollControlled: true,
                              useSafeArea: true,
                              backgroundColor: Colors.transparent,
                              builder: (_) =>
                                  AddPartyDialog(initialType: _newEntityType),
                            );
                            if (id != null && mounted) {
                              setState(() => _partyId = id);
                              if (sheetContext.mounted) {
                                Navigator.of(sheetContext).pop();
                              }
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    AdaptiveSearchField(
                      hint: 'Search entities',
                      onChanged: (v) => setSheetState(() => query = v.trim()),
                    ),
                    const SizedBox(height: 8),
                    if (allowNoEntity && query.isEmpty)
                      ListTile(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                        selected: _partyId == null,
                        selectedTileColor: colorScheme.secondaryContainer
                            .withValues(alpha: 0.5),
                        leading: const Icon(Icons.person_off_outlined),
                        title: Text(noEntityLabel),
                        trailing: _partyId == null
                            ? Icon(
                                Icons.check_rounded,
                                color: colorScheme.primary,
                              )
                            : null,
                        onTap: () {
                          setState(() => _partyId = null);
                          Navigator.of(sheetContext).pop();
                        },
                      ),
                    if (filtered.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            'No matching entities.',
                            style: textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                    else
                      for (final p in filtered)
                        ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          selected: p.id == _partyId,
                          selectedTileColor: colorScheme.secondaryContainer
                              .withValues(alpha: 0.5),
                          leading: CircleAvatar(
                            radius: 16,
                            child: Text(
                              p.name.isEmpty
                                  ? '?'
                                  : p.name.characters.first.toUpperCase(),
                              style: const TextStyle(fontSize: 13),
                            ),
                          ),
                          title: Text(
                            p.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          trailing: p.id == _partyId
                              ? Icon(
                                  Icons.check_rounded,
                                  color: colorScheme.primary,
                                )
                              : null,
                          onTap: () {
                            setState(() => _partyId = p.id);
                            Navigator.of(sheetContext).pop();
                          },
                        ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Future<AccountModel?> _createAccountInline({
    required List<AccountModel> accounts,
    required AccountType initialType,
    String? initialSubTypeId,
    bool lockType = false,
  }) async {
    final company = ref.read(activeCompanyProvider);
    final ledger = ref.read(driftLedgerRepositoryProvider);
    final created = await showAccountFormDialog(
      context: context,
      companyId: company.id,
      currencyCode: company.currencyCode,
      accounts: accounts,
      initialType: initialType,
      initialSubTypeId: initialSubTypeId,
      lockType: lockType,
      onSave:
          (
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
    }
    return created;
  }

  Future<void> _showAccountPickerSheet({
    required String title,
    required List<AccountModel> items,
    required List<AccountModel> allAccounts,
    required String? selectedId,
    required AccountType createInitialType,
    String? createInitialSubTypeId,
    bool lockCreateType = false,
    required ValueChanged<String> onSelected,
  }) async {
    var query = '';

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        return StatefulBuilder(
          builder: (sheetContext, setSheetState) {
            final colorScheme = Theme.of(sheetContext).colorScheme;
            final textTheme = Theme.of(sheetContext).textTheme;
            final lowerQuery = query.toLowerCase();
            final filtered = query.isEmpty
                ? items
                : items
                      .where(
                        (a) =>
                            a.name.toLowerCase().contains(lowerQuery) ||
                            a.code.toLowerCase().contains(lowerQuery),
                      )
                      .toList();

            return DraggableModalSheet(
              initialChildSize: 0.6,
              minChildSize: 0.35,
              maxChildSize: 0.92,
              snapSizes: const [0.6, 0.92],
              builder: (context, scrollController) {
                return ListView(
                  controller: scrollController,
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            title,
                            style: textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                        TextButton.icon(
                          icon: const Icon(Icons.add, size: 18),
                          label: const Text('Add Account'),
                          onPressed: () async {
                            final created = await _createAccountInline(
                              accounts: allAccounts,
                              initialType: createInitialType,
                              initialSubTypeId: createInitialSubTypeId,
                              lockType: lockCreateType,
                            );
                            if (created != null && mounted) {
                              onSelected(created.id);
                              if (sheetContext.mounted) {
                                Navigator.of(sheetContext).pop();
                              }
                            }
                          },
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    AdaptiveSearchField(
                      hint: 'Search accounts',
                      onChanged: (v) => setSheetState(() => query = v.trim()),
                    ),
                    const SizedBox(height: 8),
                    if (filtered.isEmpty)
                      Padding(
                        padding: const EdgeInsets.symmetric(vertical: 24),
                        child: Center(
                          child: Text(
                            'No matching accounts.',
                            style: textTheme.bodyMedium?.copyWith(
                              color: colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ),
                      )
                    else
                      for (final account in filtered)
                        ListTile(
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                          selected: account.id == selectedId,
                          selectedTileColor: colorScheme.secondaryContainer
                              .withValues(alpha: 0.5),
                          title: Text(
                            account.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(
                            '${account.code} · ${account.type.displayName}',
                          ),
                          trailing: account.id == selectedId
                              ? Icon(
                                  Icons.check_rounded,
                                  color: colorScheme.primary,
                                )
                              : null,
                          onTap: () {
                            onSelected(account.id);
                            Navigator.of(sheetContext).pop();
                          },
                        ),
                  ],
                );
              },
            );
          },
        );
      },
    );
  }

  Widget _accountSelectorField({
    required BuildContext context,
    required String label,
    required String? selectedId,
    required List<AccountModel> items,
    required List<AccountModel> allAccounts,
    required String sheetTitle,
    required AccountType createInitialType,
    String? createInitialSubTypeId,
    bool lockCreateType = false,
    required ValueChanged<String> onSelected,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final selected = items.where((a) => a.id == selectedId).firstOrNull;
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _showAccountPickerSheet(
        title: sheetTitle,
        items: items,
        allAccounts: allAccounts,
        selectedId: selected?.id,
        createInitialType: createInitialType,
        createInitialSubTypeId: createInitialSubTypeId,
        lockCreateType: lockCreateType,
        onSelected: onSelected,
      ),
      child: InputDecorator(
        decoration: _fieldDecoration(
          context,
          labelText: label,
        ).copyWith(suffixIcon: const Icon(Icons.arrow_drop_down)),
        child: Text(
          selected?.name ?? 'Select account',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: selected == null
              ? textTheme.bodyLarge?.copyWith(
                  color: colorScheme.onSurfaceVariant,
                )
              : textTheme.bodyLarge,
        ),
      ),
    );
  }

  void _autoAllocate(
    List<VoucherModel> openDocs,
    Map<String, VoucherSettlementSummary> summaries,
  ) {
    var remaining = _parseCents(_amountController.text);
    for (final doc in openDocs) {
      final open =
          summaries[doc.id]?.outstandingInCents ?? doc.totalAmountInCents;
      final alloc = remaining <= 0 ? 0 : (remaining < open ? remaining : open);
      final ctrl = _allocControllers.putIfAbsent(
        doc.id,
        () => TextEditingController(),
      );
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
      setState(() => _error = 'Select an entity.');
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

    if ((_type == VoucherType.receipt || _type == VoucherType.payment) &&
        _partyId == null &&
        _categoryAccountId == null) {
      final accounts =
          ref.read(accountsListProvider).asData?.value ??
          const <AccountModel>[];
      final fallbackId = _type == VoucherType.receipt
          ? '${company.id}_${DefaultAccounts.otherIncomeId}'
          : '${company.id}_${DefaultAccounts.indirectExpensesId}';
      if (!accounts.any((a) => a.id == fallbackId)) {
        final fallbackLabel = _type == VoucherType.receipt
            ? 'Other Income (4100)'
            : 'Operating & Administrative Expenses (5200)';
        final confirmed = await showAdaptiveConfirmDialog(
          context: context,
          title: 'Create optional account?',
          message:
              'No ${_type == VoucherType.receipt ? "income" : "expense"} account was selected. Create and use $fallbackLabel for this transaction?',
          confirmLabel: 'Create & Save',
          cancelLabel: 'Choose Account',
        );
        if (!confirmed || !mounted) return;
      }
    }

    final partyName = parties.where((party) => party.id == _partyId).firstOrNull?.name;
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
    final subtotalCents = (totalCents - taxCents + discountCents).clamp(
      0,
      totalCents + discountCents,
    );

    final isOutstandingType =
        _type == VoucherType.sales || _type == VoucherType.purchase;
    final movesFunds =
        !isOutstandingType ||
        (existing != null && existing.paymentMode != PaymentMode.credit);
    final effectivePaymentMode = movesFunds
        ? (_paymentMode == PaymentMode.credit ? PaymentMode.cash : _paymentMode)
        : PaymentMode.credit;
    final effectiveWalletId = movesFunds ? _walletAccountId : null;

    final model = VoucherModel(
      id: voucherId,
      companyId: company.id,
      voucherNumber: _numberController.text.trim().isEmpty
          ? '${_type.prefix}-${now.millisecondsSinceEpoch % 10000}'
          : _numberController.text.trim(),
      type: _type,
      date: _date,
      dueDate: isOutstandingType ? _dueDate : null,
      partyId: _type == VoucherType.contra ? null : _partyId,
      partyName: _type == VoucherType.contra ? null : partyName,
      status: _saveAsDraft ? VoucherStatus.draft : VoucherStatus.posted,
      paymentMode: effectivePaymentMode,
      subtotalInCents: subtotalCents,
      taxInCents: taxCents,
      cgstInCents: existing?.cgstInCents ?? 0,
      sgstInCents: existing?.sgstInCents ?? 0,
      igstInCents: existing?.igstInCents ?? 0,
      placeOfSupplyStateCode: existing?.placeOfSupplyStateCode,
      shipToAddress: existing?.shipToAddress,
      shipToGstin: existing?.shipToGstin,
      isBillToShipToDifferent: existing?.isBillToShipToDifferent ?? false,
      items: existing?.items ?? const [],
      discountInCents: discountCents,
      totalAmountInCents: totalCents,
      narration: _noteController.text.trim().isEmpty
          ? null
          : _noteController.text.trim(),
      referenceNumber: _refController.text.trim().isEmpty
          ? null
          : _refController.text.trim(),
      sourceVoucherId:
          existing?.sourceVoucherId ??
          (allocations.length == 1 ? allocations.first.targetVoucherId : null),
      receiptPhotoUrl: _receiptUrl,
      categoryAccountId: _categoryAccountId,
      walletAccountId: effectiveWalletId,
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

  void _dismissKeyboardIfNotTextInput(PointerDownEvent event) {
    final primaryFocus = FocusManager.instance.primaryFocus;
    if (primaryFocus == null) return;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, event.position, event.viewId);
    final tappedEditable = result.path.any(
      (entry) => entry.target is RenderEditable,
    );
    if (!tappedEditable) {
      primaryFocus.unfocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final parties =
        ref.watch(entitiesProvider).asData?.value ?? const <Party>[];
    final accounts =
        ref.watch(accountsListProvider).asData?.value ?? const <AccountModel>[];
    final cashBanks = _cashBankAccounts(accounts);
    final allVouchers =
        ref.watch(vouchersListProvider(null)).asData?.value ??
        const <VoucherModel>[];
    final summaries =
        ref.watch(voucherSettlementSummariesProvider).asData?.value ??
        const <String, VoucherSettlementSummary>{};

    final canUpdate = ref.watch(rbacPermissionProvider(UserAction.updateEntry));
    final canVoid = ref.watch(rbacPermissionProvider(UserAction.voidEntry));
    final existing = widget.existing;
    final isReplacingPosted =
        existing != null && existing.status == VoucherStatus.posted;

    final isOutstandingType =
        _type == VoucherType.sales || _type == VoucherType.purchase;
    final movesFunds =
        !isOutstandingType ||
        (existing != null && existing.paymentMode != PaymentMode.credit);

    // Default cash/bank account selection only for transactions that move funds
    if (movesFunds && _walletAccountId == null && cashBanks.isNotEmpty) {
      _walletAccountId = cashBanks.first.id;
    }
    if (_type == VoucherType.contra &&
        _toWalletAccountId == null &&
        cashBanks.length > 1) {
      _toWalletAccountId = cashBanks
          .firstWhere(
            (a) => a.id != _walletAccountId,
            orElse: () => cashBanks.last,
          )
          .id;
    }

    // Open invoices/bills for allocation
    final targetType = _type == VoucherType.receipt
        ? VoucherType.sales
        : VoucherType.purchase;
    final openDocs =
        (_type == VoucherType.receipt || _type == VoucherType.payment) &&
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
            summaries[target.id]?.outstandingInCents ??
            target.totalAmountInCents;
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
    final unallocatedAdvance = (totalEntered - totalAllocated).clamp(
      0,
      totalEntered,
    );

    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);

    final action = switch (_type) {
      VoucherType.sales => "To Receive",
      VoucherType.purchase => "To Pay",
      VoucherType.receipt => "Received",
      VoucherType.payment => "Paid",
      VoucherType.contra => "Transfer",
      _ => _type.displayName,
    };
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final canSave =
        !_saving &&
        !(isReplacingPosted && (!canUpdate || !canVoid)) &&
        !(existing != null && !isReplacingPosted && !canUpdate);

    return AdaptiveScaffold(
      title: isReplacingPosted
          ? 'Replace $action'
          : (existing != null ? 'Edit $action' : action),
      actions: [
        if (isReplacingPosted && canVoid)
          IconButton(
            tooltip: "Void transaction",
            icon: const Icon(Icons.block_outlined),
            onPressed: _saving
                ? null
                : () async {
                    final confirmed = await showAdaptiveConfirmDialog(
                      context: context,
                      title: "Void transaction?",
                      message:
                          "This reverses the posting and keeps its audit history.",
                      confirmLabel: "Void transaction",
                      cancelLabel: "Cancel",
                      isDestructive: true,
                    );
                    if (!confirmed || !mounted) return;
                    try {
                      await ref
                          .read(voucherControllerProvider.notifier)
                          .voidVoucher(existing.id);
                      if (mounted) Navigator.of(this.context).pop();
                    } catch (error) {
                      if (mounted) setState(() => _error = error.toString());
                    }
                  },
          ),
      ],
      bottomNavigationBar: SafeArea(
        top: false,
        child: Container(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          decoration: BoxDecoration(
            color: colorScheme.surface,
            border: Border(
              top: BorderSide(
                color: colorScheme.outlineVariant.withValues(alpha: 0.5),
              ),
            ),
          ),
          child: SizedBox(
            width: double.infinity,
            height: 48,
            child: FilledButton(
              style: FilledButton.styleFrom(shape: const StadiumBorder()),
              onPressed: canSave
                  ? () => _submit(parties, openDocs, summaries)
                  : null,
              child: Text(
                _saving
                    ? 'Saving...'
                    : (isReplacingPosted
                          ? 'Reverse & Post Replacement'
                          : (_saveAsDraft ? 'Save Draft' : 'Save Transaction')),
              ),
            ),
          ),
        ),
      ),
      body: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerDown: _dismissKeyboardIfNotTextInput,
        child: Material(
          type: MaterialType.transparency,
          child: ListView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
            children: [
              // Hero Amount Input
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 14,
                ),
                decoration: BoxDecoration(
                  color: colorScheme.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Total Amount',
                      style: textTheme.labelMedium?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 4),
                    TextField(
                      controller: _amountController,
                      focusNode: _amountFocusNode,
                      autofocus: existing == null,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) =>
                          FocusManager.instance.primaryFocus?.unfocus(),
                      keyboardType: const TextInputType.numberWithOptions(
                        decimal: true,
                      ),
                      style: textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                      decoration: InputDecoration(
                        prefixText:
                            '${CurrencyFormatter.getSymbol(company.currencyCode)} ',
                        prefixStyle: textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        hintText: '0.00',
                        hintStyle: textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: colorScheme.onSurfaceVariant.withValues(
                            alpha: 0.4,
                          ),
                        ),
                        border: InputBorder.none,
                        filled: false,
                        isDense: true,
                        contentPadding: const EdgeInsets.symmetric(vertical: 4),
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ],
                ),
              ),
              if (existing == null) ...[
                const SizedBox(height: 12),
                InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: _pickTransactionType,
                  child: InputDecorator(
                    decoration:
                        _fieldDecoration(
                          context,
                          labelText: 'Transaction type',
                        ).copyWith(
                          suffixIcon: const Icon(Icons.expand_more_rounded),
                        ),
                    child: Text(switch (_type) {
                      VoucherType.receipt => 'Received',
                      VoucherType.payment => 'Paid',
                      VoucherType.sales => 'To Receive',
                      VoucherType.purchase => 'To Pay',
                      VoucherType.contra => 'Transfer',
                      _ => 'Journal',
                    }),
                  ),
                ),
              ],
              if (existing != null &&
                  (existing.taxInCents != 0 || existing.discountInCents != 0))
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    "Recorded tax: ${money(existing.taxInCents)} \u00b7 Discount: ${money(existing.discountInCents)}",
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
              if (isReplacingPosted)
                Container(
                  margin: const EdgeInsets.only(top: 12),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: colorScheme.secondaryContainer,
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: const Text(
                    'Posted vouchers are immutable. Saving will void the original voucher and post an audited replacement.',
                  ),
                ),
              const SizedBox(height: 12),
              AdaptiveDateField(
                label: "Transaction date",
                selectedDate: _date,
                firstDate: DateTime(1900),
                lastDate: DateTime(DateTime.now().year + 10),
                margin: EdgeInsets.zero,
                onDateSelected: (date) {
                  if (!mounted) return;
                  setState(() {
                    _date = date;
                    if (_dueDate?.isBefore(date) == true) _dueDate = date;
                  });
                },
              ),
              if (_type == VoucherType.sales ||
                  _type == VoucherType.purchase) ...[
                const SizedBox(height: 12),
                AdaptiveDateField(
                  label: "Due date",
                  selectedDate: _dueDate ?? _date.add(const Duration(days: 30)),
                  firstDate: _date,
                  lastDate: DateTime(DateTime.now().year + 11),
                  margin: EdgeInsets.zero,
                  onDateSelected: (date) {
                    if (mounted) setState(() => _dueDate = date);
                  },
                ),
              ],
              if (existing != null) ...[
                const SizedBox(height: 12),
                Text(
                  "Reference ${existing.voucherNumber}",
                  style: textTheme.labelMedium?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
              if (_type != VoucherType.contra) ...[
                const SizedBox(height: 12),
                Builder(
                  builder: (context) {
                    final selectedParty = parties
                        .where((p) => p.id == _partyId)
                        .firstOrNull;
                    final displayLabel = selectedParty != null
                        ? selectedParty.name
                        : ((_type == VoucherType.receipt ||
                                  _type == VoucherType.payment)
                              ? (_type == VoucherType.receipt
                                    ? 'No entity (direct income)'
                                    : 'No entity (direct expense)')
                              : 'Select entity');
                    return InkWell(
                      borderRadius: BorderRadius.circular(12),
                      onTap: () => _showEntityPickerSheet(parties),
                      child: InputDecorator(
                        decoration:
                            _fieldDecoration(
                              context,
                              labelText: 'Entity',
                            ).copyWith(
                              suffixIcon: const Icon(Icons.arrow_drop_down),
                            ),
                        child: Text(
                          displayLabel,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style:
                              selectedParty == null &&
                                  (_type == VoucherType.sales ||
                                      _type == VoucherType.purchase)
                              ? textTheme.bodyLarge?.copyWith(
                                  color: colorScheme.onSurfaceVariant,
                                )
                              : textTheme.bodyLarge,
                        ),
                      ),
                    );
                  },
                ),
              ],
              if (_type != VoucherType.contra && _partyId == null) ...[
                const SizedBox(height: 12),
                _accountSelectorField(
                  context: context,
                  label: _type == VoucherType.receipt
                      ? 'Income Account'
                      : (_type == VoucherType.payment
                            ? 'Expense Account'
                            : 'Account'),
                  sheetTitle: _type == VoucherType.receipt
                      ? 'Select income account'
                      : (_type == VoucherType.payment
                            ? 'Select expense account'
                            : 'Select account'),
                  selectedId: _categoryAccountId,
                  items: accounts
                      .where(
                        (a) =>
                            a.isActive &&
                            (a.id == _categoryAccountId ||
                                !DefaultAccounts.isOptionalSystemAccount(
                                  company.id,
                                  a.id,
                                )),
                      )
                      .toList(),
                  allAccounts: accounts,
                  createInitialType: _type == VoucherType.receipt
                      ? AccountType.income
                      : AccountType.expense,
                  lockCreateType: true,
                  onSelected: (id) => setState(() => _categoryAccountId = id),
                ),
              ],
              if (_type == VoucherType.contra && cashBanks.isNotEmpty) ...[
                const SizedBox(height: 12),
                _accountSelectorField(
                  context: context,
                  label: 'From Cash / Bank Account',
                  sheetTitle: 'Select source account',
                  selectedId: _walletAccountId,
                  items: cashBanks,
                  allAccounts: accounts,
                  createInitialType: AccountType.asset,
                  createInitialSubTypeId: 'bank',
                  lockCreateType: true,
                  onSelected: (id) => setState(() => _walletAccountId = id),
                ),
                const SizedBox(height: 12),
                _accountSelectorField(
                  context: context,
                  label: 'To Cash / Bank Account',
                  sheetTitle: 'Select destination account',
                  selectedId: _toWalletAccountId,
                  items: cashBanks,
                  allAccounts: accounts,
                  createInitialType: AccountType.asset,
                  createInitialSubTypeId: 'bank',
                  lockCreateType: true,
                  onSelected: (id) => setState(() => _toWalletAccountId = id),
                ),
              ] else if (movesFunds && _type != VoucherType.contra) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    if (cashBanks.isNotEmpty) ...[
                      Expanded(
                        child: _accountSelectorField(
                          context: context,
                          label: 'Cash / Bank Account',
                          sheetTitle: 'Select Cash / Bank account',
                          selectedId: _walletAccountId,
                          items: cashBanks,
                          allAccounts: accounts,
                          createInitialType: AccountType.asset,
                          createInitialSubTypeId: 'bank',
                          lockCreateType: true,
                          onSelected: (id) =>
                              setState(() => _walletAccountId = id),
                        ),
                      ),
                      const SizedBox(width: 8),
                    ],
                    Expanded(
                      child: DropdownButtonFormField<PaymentMode>(
                        initialValue: _paymentMode == PaymentMode.credit
                            ? PaymentMode.cash
                            : _paymentMode,
                        isExpanded: true,
                        decoration: _fieldDecoration(
                          context,
                          labelText: 'Payment method',
                        ),
                        items: [
                          for (final m in PaymentMode.values.where(
                            (m) => m != PaymentMode.credit,
                          ))
                            DropdownMenuItem(
                              value: m,
                              child: Text(
                                m.displayName,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                        ],
                        onChanged: (v) {
                          if (v != null) setState(() => _paymentMode = v);
                        },
                      ),
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 8),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                childrenPadding: const EdgeInsets.only(bottom: 8),
                title: const Text('Optional details'),
                initiallyExpanded:
                    _refController.text.isNotEmpty ||
                    _noteController.text.isNotEmpty ||
                    _receiptUrl != null,
                children: [
                  TextField(
                    controller: _refController,
                    decoration: _fieldDecoration(
                      context,
                      labelText: 'Reference (optional)',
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
                    decoration: _fieldDecoration(context, labelText: 'Notes'),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    height: 44,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      onPressed: () => showEntryAttachmentPicker(
                        context: context,
                        currentReceiptUrl: _receiptUrl,
                        onReceiptChanged: (url) =>
                            setState(() => _receiptUrl = url),
                      ),
                      icon: Icon(
                        _receiptUrl == null
                            ? Icons.attach_file
                            : Icons.check_circle_outline,
                        color: _receiptUrl == null ? null : colorScheme.primary,
                      ),
                      label: Text(
                        _receiptUrl == null
                            ? 'Attach receipt'
                            : 'Change attachment',
                      ),
                    ),
                  ),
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
                      style: textTheme.titleSmall,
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
                                style: const TextStyle(
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                              Text(
                                'Open: ${money(summaries[doc.id]?.outstandingInCents ?? doc.totalAmountInCents)}',
                                style: textTheme.bodySmall,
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
                            decoration: _fieldDecoration(
                              context,
                              labelText: 'Apply',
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
                      style: textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
              if (!isReplacingPosted) ...[
                SwitchListTile.adaptive(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Save as draft'),
                  value: _saveAsDraft,
                  onChanged: (v) => setState(() => _saveAsDraft = v),
                ),
                SizedBox(
                  width: double.infinity,
                  height: 44,
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    onPressed: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const DraftVouchersScreen(),
                      ),
                    ),
                    icon: const Icon(Icons.drafts_outlined, size: 18),
                    label: const Text('Select From Draft'),
                  ),
                ),
              ],
              if (_error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _error!,
                    style: TextStyle(color: colorScheme.error),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

InputDecoration _fieldDecoration(
  BuildContext context, {
  required String labelText,
}) {
  final colorScheme = Theme.of(context).colorScheme;
  return InputDecoration(
    labelText: labelText,
    filled: true,
    fillColor: colorScheme.surface,
    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    enabledBorder: OutlineInputBorder(
      borderRadius: BorderRadius.circular(12),
      borderSide: BorderSide(color: colorScheme.outlineVariant),
    ),
    isDense: true,
  );
}
