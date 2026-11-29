import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/constants/colors.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_chip.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_controls.dart';
import '../../core/widgets/adaptive_date_field.dart';
import '../../core/widgets/adaptive_picker.dart';
import '../../core/widgets/draggable_modal_sheet.dart';
import '../../data/models/account_model.dart';
import '../../data/models/company_model.dart';
import '../../data/models/recurring_rule_model.dart';
import '../../data/models/voucher_model.dart';
import '../../data/services/recurring_service.dart';
import '../ledger/widgets/entry_amount_display.dart';
import '../ledger/widgets/entry_attachment_picker_sheet.dart';
import '../ledger/widgets/entry_note_and_details.dart';
import '../providers/company_providers.dart';
import '../providers/expense_providers.dart';
import '../providers/recurring_providers.dart';
import 'widgets/transaction_type_switcher.dart';
import 'accounts_screen.dart';
import 'widgets/category_icons.dart';

/// Modal bottom sheet for rapid transaction entry (Expense, Income, Transfer).
/// Built on [DraggableModalSheet] with device keypad, amount display, presets,
/// and adaptive chips.
class QuickAddTransactionSheet extends ConsumerStatefulWidget {
  final VoucherModel? initialVoucher;
  final VoucherType initialType;
  final String? onboardingWalletId;
  final String? onboardingTransactionId;
  final Widget? onboardingHeader;
  final VoidCallback? onOnboardingComplete;

  const QuickAddTransactionSheet({
    super.key,
    this.initialVoucher,
    this.initialType = VoucherType.expense,
  }) : assert(
         initialType == VoucherType.expense ||
             initialType == VoucherType.income ||
             initialType == VoucherType.transfer,
       ),
       onboardingWalletId = null,
      onboardingTransactionId = null,
      onboardingHeader = null,
      onOnboardingComplete = null;

  const QuickAddTransactionSheet.firstExpense({
    super.key,
    required String walletId,
    required String transactionId,
    required Widget header,
    required VoidCallback onComplete,
  }) : initialVoucher = null,
       initialType = VoucherType.expense,
       onboardingWalletId = walletId,
       onboardingTransactionId = transactionId,
       onboardingHeader = header,
       onOnboardingComplete = onComplete;

  static bool _isSheetOpen = false;
  static bool get isSheetOpen => _isSheetOpen;

  static Future<bool?> show(
    BuildContext context, {
    VoucherModel? initialVoucher,
    VoucherType initialType = VoucherType.expense,
  }) async {
    if (_isSheetOpen) return null;
    final workspace = ProviderScope.containerOf(
      context,
      listen: false,
    ).read(activeCompanyProvider);
    if (!workspace.isExpense ||
        (initialVoucher != null && initialVoucher.companyId != workspace.id)) {
      return null;
    }
    _isSheetOpen = true;
    HapticFeedback.lightImpact();
    try {
      return await showModalBottomSheet<bool>(
        context: context,
        showDragHandle: false,
        enableDrag: false,
        isDismissible: false,
        elevation: 0,
        isScrollControlled: true,
        useSafeArea: true,
        backgroundColor: Colors.transparent,
        barrierColor: Colors.black.withValues(alpha: 0.35),
        builder: (ctx) => QuickAddTransactionSheet(
          initialVoucher: initialVoucher,
          initialType: initialType,
        ),
      );
    } finally {
      _isSheetOpen = false;
    }
  }

  @override
  ConsumerState<QuickAddTransactionSheet> createState() =>
      _QuickAddTransactionSheetState();
}

class _QuickAddTransactionSheetState
    extends ConsumerState<QuickAddTransactionSheet> {
  late VoucherType _selectedType;
  late final Company _workspace;
  bool _pickedWallet = false;
  late final DateTime _initialDate;
  String _amountString = '0';
  late final TextEditingController _amountController;
  late final FocusNode _amountFocusNode;
  late final TextEditingController _noteController;
  late final TextEditingController _refController;

  String? _selectedCategoryId;
  String? _selectedWalletId;
  String? _selectedToWalletId;
  late DateTime _selectedDate;
  DateTime? _endDate;
  String? _receiptPhotoUrl;
  bool _isSubmitting = false;
  bool _savedWithoutRepeat = false;
  String? _errorMessage;
  bool _isRepeating = false;
  RecurringIntervalType _recurringInterval = RecurringIntervalType.monthly;
  bool get _isFirstExpense => widget.onboardingWalletId != null;
  bool? _lastCleanState;

  bool get _isClean {
    if (widget.initialVoucher != null) {
      final v = widget.initialVoucher!;
      final amt = (v.totalAmountInCents % 100 == 0)
          ? (v.totalAmountInCents ~/ 100).toString()
          : (v.totalAmountInCents / 100.0).toStringAsFixed(2);
      final note = v.narration ?? '';
      final refNum = v.referenceNumber ?? '';
      return _amountString == amt &&
          _noteController.text.trim() == note.trim() &&
          _refController.text.trim() == refNum.trim() &&
          _selectedType == v.type &&
          _selectedCategoryId == v.categoryAccountId &&
          _selectedWalletId == v.walletAccountId &&
          _selectedToWalletId == v.toWalletAccountId &&
          _selectedDate == v.date &&
          _receiptPhotoUrl == v.receiptPhotoUrl;
    }
    return (_amountString == '0' || _amountString.isEmpty) &&
        _noteController.text.trim().isEmpty &&
        _refController.text.trim().isEmpty &&
        _selectedType == widget.initialType &&
        _selectedCategoryId == null &&
        _selectedToWalletId == null &&
        !_pickedWallet &&
        _selectedDate == _initialDate &&
        _receiptPhotoUrl == null &&
        !_isRepeating;
  }

  @override
  void initState() {
    super.initState();
    _workspace = ref.read(activeCompanyProvider);
    final v = widget.initialVoucher;
    if (v != null) {
      _selectedType = v.type;
      final double amt = v.totalAmountInCents / 100.0;
      _amountString = amt % 1 == 0
          ? amt.toInt().toString()
          : amt.toStringAsFixed(2);
      _amountController = TextEditingController(text: _amountString);
      _noteController = TextEditingController(text: v.narration ?? '');
      _refController = TextEditingController(text: v.referenceNumber ?? '');
      _selectedCategoryId = v.categoryAccountId;
      _selectedWalletId = v.walletAccountId;
      _selectedToWalletId = v.toWalletAccountId;
      _selectedDate = v.date;
      _receiptPhotoUrl = v.receiptPhotoUrl;
    } else {
      _selectedType = widget.initialType;
      _selectedWalletId = widget.onboardingWalletId;
      _amountString = '0';
      _amountController = TextEditingController(text: '0');
      _noteController = TextEditingController();
      _refController = TextEditingController();
      _selectedDate = DateTime.now();
    }
    _initialDate = _selectedDate;
    _amountFocusNode = FocusNode();
    if (!_isFirstExpense) {
      _amountController.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _amountController.text.length,
      );
    }

    _amountController.addListener(_onAmountControllerChanged);
    _noteController.addListener(_onFieldChanged);
    _refController.addListener(_onFieldChanged);
  }

  void _onAmountControllerChanged() {
    final value = _amountController.value;
    if (value.composing.isValid && !value.composing.isCollapsed) return;
    final raw = value.text;
    if (raw.length > 1 && raw.startsWith('0') && !raw.startsWith('0.')) {
      final cleaned = raw.replaceFirst(RegExp(r'^0+'), '');
      final newText = cleaned.isEmpty ? '0' : cleaned;
      _amountController.value = TextEditingValue(
        text: newText,
        selection: TextSelection.collapsed(offset: newText.length),
      );
      return;
    }
    final amount = raw.isEmpty ? '0' : raw;
    if (mounted && amount != _amountString) {
      setState(() {
        _amountString = amount;
        _errorMessage = null;
      });
    }
  }

  void _onFieldChanged() {
    if (mounted && !_isFirstExpense && _lastCleanState != _isClean) {
      setState(() {});
    }
  }

  @override
  void dispose() {
    _amountController.removeListener(_onAmountControllerChanged);
    _noteController.removeListener(_onFieldChanged);
    _refController.removeListener(_onFieldChanged);
    _amountController.dispose();
    _amountFocusNode.dispose();
    _noteController.dispose();
    _refController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    HapticFeedback.lightImpact();
    final isIos = AdaptiveThemeHelper.isIos(context);
    final now = DateTime.now();
    final localDate = _selectedDate.toLocal();

    if (isIos) {
      DateTime tempDate = localDate;
      await showCupertinoModalPopup<void>(
        context: context,
        builder: (ctx) => Container(
          height: 280,
          color: CupertinoTheme.of(ctx).scaffoldBackgroundColor,
          child: Column(
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  CupertinoButton(
                    child: const Text('Cancel'),
                    onPressed: () => Navigator.of(ctx).pop(),
                  ),
                  const Text(
                    'Select Date & Time',
                    style: TextStyle(fontWeight: FontWeight.w600, fontSize: 16),
                  ),
                  CupertinoButton(
                    child: const Text(
                      'Done',
                      style: TextStyle(fontWeight: FontWeight.bold),
                    ),
                    onPressed: () {
                      setState(() => _selectedDate = tempDate);
                      Navigator.of(ctx).pop();
                    },
                  ),
                ],
              ),
              Expanded(
                child: CupertinoDatePicker(
                  mode: CupertinoDatePickerMode.dateAndTime,
                  initialDateTime: localDate,
                  maximumDate: now.add(const Duration(days: 365)),
                  minimumYear: 2020,
                  onDateTimeChanged: (val) => tempDate = val.toLocal(),
                ),
              ),
            ],
          ),
        ),
      );
    } else {
      final picked = await showDatePicker(
        context: context,
        initialDate: localDate,
        firstDate: DateTime(2020),
        lastDate: now.add(const Duration(days: 365)),
      );
      if (picked != null) {
        final defaultHour = localDate.hour;
        final defaultMinute = localDate.minute;
        final defaultSecond = localDate.second;

        TimeOfDay? pickedTime;
        if (mounted) {
          pickedTime = await showTimePicker(
            context: context,
            initialTime: TimeOfDay(hour: defaultHour, minute: defaultMinute),
          );
        }

        final finalDateTime = DateTime(
          picked.year,
          picked.month,
          picked.day,
          pickedTime?.hour ?? defaultHour,
          pickedTime?.minute ?? defaultMinute,
          pickedTime != null ? 0 : defaultSecond,
        );
        setState(() => _selectedDate = finalDateTime);
      }
    }
  }

  void _openAttachmentPicker() {
    showEntryAttachmentPicker(
      context: context,
      currentReceiptUrl: _receiptPhotoUrl,
      onReceiptChanged: (newUrl) {
        setState(() => _receiptPhotoUrl = newUrl);
      },
    );
  }

  Future<void> _saveTransaction(Company company) async {
    if (_isSubmitting || _savedWithoutRepeat) return;
    if (!company.isExpense ||
        ref.read(activeCompanyProvider).id != _workspace.id ||
        company.id != _workspace.id ||
        (widget.initialVoucher?.companyId ?? _workspace.id) != _workspace.id) {
      setState(
        () => _errorMessage =
            'Return to ${_workspace.name} to save this transaction.',
      );
      return;
    }
    final amountCents = CurrencyFormatter.parseToCents(_amountString);

    if (amountCents <= 0) {
      setState(() => _errorMessage = 'Please enter an amount greater than 0.');
      return;
    }

    if (_selectedWalletId == null) {
      setState(() => _errorMessage = 'Please select a payment wallet.');
      return;
    }

    if (_selectedType == VoucherType.transfer) {
      if (_selectedToWalletId == null) {
        setState(() => _errorMessage = 'Please select a destination wallet.');
        return;
      }
      if (_selectedWalletId == _selectedToWalletId) {
        setState(
          () => _errorMessage =
              'Destination wallet must differ from source wallet.',
        );
        return;
      }
    } else {
      if (_selectedCategoryId == null) {
        setState(() => _errorMessage = 'Please choose a category.');
        return;
      }
    }

    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });

    var savedLocally = false;
    try {
      final repo = ref.read(expenseRepositoryProvider);
      final recurringService =
          _isRepeating && company.isModuleEnabled(AppModule.recurring)
          ? ref.read(recurringServiceProvider)
          : null;
      final note = _noteController.text.trim().isEmpty
          ? null
          : _noteController.text.trim();
      final refNum = _refController.text.trim().isEmpty
          ? null
          : _refController.text.trim();

      if (widget.initialVoucher != null) {
        // Edit existing transaction
        final updated = widget.initialVoucher!.copyWith(
          type: _selectedType,
          totalAmountInCents: amountCents,
          categoryAccountId: _selectedType == VoucherType.transfer
              ? null
              : _selectedCategoryId,
          walletAccountId: _selectedWalletId,
          toWalletAccountId: _selectedType == VoucherType.transfer
              ? _selectedToWalletId
              : null,
          date: _selectedDate,
          narration: note,
          referenceNumber: refNum,
          receiptPhotoUrl: _receiptPhotoUrl,
          updatedAt: DateTime.now(),
        );
        await repo.updateTransaction(updated);
      } else {
        // Create new transaction
        if (_selectedType == VoucherType.expense) {
          await repo.addExpense(
            categoryAccountId: _selectedCategoryId!,
            walletAccountId: _selectedWalletId!,
            amountInCents: amountCents,
            date: _selectedDate,
            narration: note,
            referenceNumber: refNum,
            receiptPhotoUrl: _receiptPhotoUrl,
            customId: widget.onboardingTransactionId,
          );
        } else if (_selectedType == VoucherType.income) {
          await repo.addIncome(
            categoryAccountId: _selectedCategoryId!,
            walletAccountId: _selectedWalletId!,
            amountInCents: amountCents,
            date: _selectedDate,
            narration: note,
            referenceNumber: refNum,
            receiptPhotoUrl: _receiptPhotoUrl,
          );
        } else {
          await repo.addTransfer(
            walletAccountId: _selectedWalletId!,
            toWalletAccountId: _selectedToWalletId!,
            amountInCents: amountCents,
            date: _selectedDate,
            narration: note,
            referenceNumber: refNum,
          );
        }

        savedLocally = true;
        // If repeat option is enabled, register a recurring rule starting on the next interval date
        if (recurringService != null) {
          final nextDate = RecurringService.advanceDate(
            _selectedDate,
            _recurringInterval,
          );
          final template = RecurringTemplate(
            type: _selectedType,
            amountInCents: amountCents,
            walletAccountId: _selectedWalletId!,
            categoryAccountId: _selectedType == VoucherType.transfer
                ? null
                : _selectedCategoryId,
            toWalletAccountId: _selectedType == VoucherType.transfer
                ? _selectedToWalletId
                : null,
            notes: note,
          );
          await recurringService.createRule(
            template: template,
            interval: _recurringInterval,
            nextRunDate: nextDate,
            endDate: _endDate,
          );
        }
      }

      if (mounted) {
        HapticFeedback.mediumImpact();
        final finish = widget.onOnboardingComplete;
        if (finish == null) {
          Navigator.of(context).pop(true);
        } else {
          finish();
        }
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _isSubmitting = false;
          _savedWithoutRepeat = savedLocally;
          _errorMessage = savedLocally
              ? null
              : 'Could not save the transaction. Check your details and try again.';
        });
      }
    }
  }

  Color _getTypeColor(BuildContext context, VoucherType type) {
    return Theme.of(context).colorScheme.primary;
  }

  Future<void> _openCategoryPicker(
    BuildContext context,
    List<AccountModel> categories,
  ) async {
    HapticFeedback.lightImpact();
    final picked = await showAdaptivePicker<String>(
      context: context,
      title: 'Select Category',
      selectedValue: _selectedCategoryId,
      items: [
        const AdaptivePickerItem<String>(
          value: '__add_category__',
          label: 'Add category',
          icon: Icon(Icons.add_rounded, size: 18),
          isPrimaryAction: true,
        ),
        ...categories.map((cat) {
          return AdaptivePickerItem<String>(
            value: cat.id,
            label: cat.name,
            subtitle: cat.description ?? cat.type.name,
            icon: Icon(categoryIcon(cat), size: 18),
          );
        }),
      ],
    );
    if (!mounted ||
        !context.mounted ||
        ref.read(activeCompanyProvider).id != _workspace.id) {
      return;
    }
    if (picked == '__add_category__') {
      final created = await ExpenseAccountsScreen.showAddCategorySheet(
        context,
        ref,
        categoryType: _selectedType == VoucherType.expense
            ? AccountType.expense
            : AccountType.income,
      );
      if (!mounted || created == null) return;
      ref.invalidate(categoriesProvider);
      await ref.read(categoriesProvider.future);
      if (!mounted) return;
      setState(() {
        _selectedCategoryId = created.id;
        _errorMessage = null;
      });
      return;
    }
    if (picked != null) {
      setState(() {
        _selectedCategoryId = picked;
        _errorMessage = null;
      });
    }
  }

  Widget _buildCategorySelector(
    BuildContext context,
    List<AccountModel> allCategories,
    Color themeColor,
  ) {
    final targetType = _selectedType == VoucherType.expense
        ? AccountType.expense
        : AccountType.income;
    final filtered = allCategories.where((c) => c.type == targetType).toList();

    const maxDirectChips = 4;
    final List<AccountModel> displayed = [];
    final selectedCat = filtered
        .where((c) => c.id == _selectedCategoryId)
        .firstOrNull;

    for (int i = 0; i < filtered.length; i++) {
      if (i < maxDirectChips) {
        displayed.add(filtered[i]);
      }
    }

    if (selectedCat != null && !displayed.contains(selectedCat)) {
      if (displayed.isNotEmpty) {
        displayed.removeLast();
      }
      displayed.add(selectedCat);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Category',
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: [
              ...displayed.map((cat) {
                final isSelected = _selectedCategoryId == cat.id;
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: AdaptiveChip(
                    key: Key('cat_chip_${cat.id}'),
                    label: cat.name,
                    isSelected: isSelected,
                    selectedColor: themeColor,
                    icon: Icon(categoryIcon(cat), size: 16),
                    onSelected: (selected) {
                      if (selected) {
                        HapticFeedback.selectionClick();
                        setState(() {
                          _selectedCategoryId = cat.id;
                          _errorMessage = null;
                        });
                      }
                    },
                  ),
                );
              }),
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: AdaptiveChip(
                  key: const Key('cat_chip_more'),
                  label: filtered.isEmpty ? 'Select category' : 'More',
                  isSelected: false,
                  icon: const Icon(Icons.more_horiz, size: 16),
                  onSelected: (_) => _openCategoryPicker(context, filtered),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _openWalletPicker({
    required BuildContext context,
    required String title,
    required List<AccountModel> wallets,
    required String? selectedId,
    required ValueChanged<String> onSelected,
    required String currencyCode,
  }) async {
    HapticFeedback.lightImpact();
    final picked = await showAdaptivePicker<String>(
      context: context,
      title: title,
      selectedValue: selectedId,
      items: wallets.map((w) {
        final isLiability = w.type == AccountType.liability;
        final icon = isLiability
            ? Icons.credit_card_rounded
            : (w.name.toLowerCase().contains('bank')
                  ? Icons.account_balance_rounded
                  : Icons.account_balance_wallet_rounded);
        final balanceFormatted = CurrencyFormatter.format(
          w.currentBalanceInCents,
          currencyCode: currencyCode,
        );
        return AdaptivePickerItem<String>(
          value: w.id,
          label: w.name,
          subtitle: 'Balance: $balanceFormatted',
          icon: Icon(icon, size: 20),
        );
      }).toList(),
    );
    if (picked != null) {
      onSelected(picked);
    }
  }

  Widget _buildWalletSelector({
    required BuildContext context,
    required String title,
    required List<AccountModel> wallets,
    required String? selectedId,
    required ValueChanged<String> onSelected,
    required Color themeColor,
    required String currencyCode,
    String keyPrefix = 'wallet_chip_',
  }) {
    if (wallets.isEmpty) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Text('No wallets configured.'),
      );
    }

    const maxDirectChips = 3;
    final List<AccountModel> displayed = [];
    final selectedWallet = wallets.where((w) => w.id == selectedId).firstOrNull;

    for (int i = 0; i < wallets.length; i++) {
      if (i < maxDirectChips) {
        displayed.add(wallets[i]);
      }
    }

    if (selectedWallet != null && !displayed.contains(selectedWallet)) {
      if (displayed.isNotEmpty) {
        displayed.removeLast();
      }
      displayed.add(selectedWallet);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 6),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          physics: const BouncingScrollPhysics(),
          child: Row(
            children: [
              ...displayed.map((wallet) {
                final isSelected = selectedId == wallet.id;
                final isLiability = wallet.type == AccountType.liability;
                final icon = isLiability
                    ? Icons.credit_card_rounded
                    : (wallet.name.toLowerCase().contains('bank')
                          ? Icons.account_balance_rounded
                          : Icons.account_balance_wallet_rounded);

                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: AdaptiveChip(
                    key: Key('$keyPrefix${wallet.id}'),
                    label: wallet.name,
                    isSelected: isSelected,
                    selectedColor: themeColor,
                    icon: Icon(icon, size: 16),
                    onSelected: (selected) {
                      if (selected) {
                        HapticFeedback.selectionClick();
                        onSelected(wallet.id);
                      }
                    },
                  ),
                );
              }),
              if (wallets.length > maxDirectChips)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: AdaptiveChip(
                    key: Key('${keyPrefix}more'),
                    label: 'More',
                    isSelected: false,
                    icon: const Icon(Icons.more_horiz, size: 16),
                    onSelected: (_) => _openWalletPicker(
                      context: context,
                      title: title,
                      wallets: wallets,
                      selectedId: selectedId,
                      onSelected: onSelected,
                      currencyCode: currencyCode,
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark =
        Theme.of(context).brightness == Brightness.dark ||
        CupertinoTheme.of(context).brightness == Brightness.dark;
    final company = ref.watch(activeCompanyProvider);
    final walletsAsync = ref.watch(walletsProvider);
    final defaultWallet = ref.watch(defaultWalletIdProvider);
    final categoriesAsync = ref.watch(categoriesProvider);
    final workspaceMatches =
        company.isExpense &&
        company.id == _workspace.id &&
        (widget.initialVoucher?.companyId ?? _workspace.id) == _workspace.id;

    final themeColor = _getTypeColor(context, _selectedType);

    final containerColor = isIos
        ? (isDark
              ? CupertinoColors.systemGroupedBackground.darkColor
              : CupertinoColors.systemGroupedBackground)
        : (isDark
              ? AppColors.surfaceCardDark
              : Theme.of(context).colorScheme.surfaceContainerHighest);

    final wallets = walletsAsync.asData?.value;
    if (workspaceMatches &&
        _selectedWalletId == null &&
        wallets != null &&
        wallets.isNotEmpty &&
        !defaultWallet.isLoading) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            _selectedWalletId == null &&
            ref.read(activeCompanyProvider).id == _workspace.id) {
          final preferred = ref.read(defaultWalletIdProvider).asData?.value;
          setState(() {
            _selectedWalletId =
                wallets
                    .where((wallet) => wallet.id == preferred)
                    .firstOrNull
                    ?.id ??
                wallets.first.id;
          });
        }
      });
    }

    Widget buildForm(
      BuildContext sheetContext,
      ScrollController? scrollController,
    ) {
      if (!workspaceMatches) {
        return ListView(
          controller: scrollController,
          children: [
            ListTile(
              title: Text(
                'Return to ${_workspace.name} to continue this draft.',
              ),
              trailing: IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close_rounded),
                onPressed: () => Navigator.of(context).maybePop(),
              ),
            ),
          ],
        );
      }
      final header = <Widget>[
        if (!_isFirstExpense) ...[
          // Header: Title & Close Button
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 4,
                ),
                decoration: BoxDecoration(
                  color: themeColor.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      widget.initialVoucher != null
                          ? (isIos
                                ? CupertinoIcons.pencil
                                : Icons.edit_outlined)
                          : (_selectedType == VoucherType.expense
                                ? (isIos
                                      ? CupertinoIcons.arrow_up
                                      : Icons.arrow_upward_rounded)
                                : (_selectedType == VoucherType.income
                                      ? (isIos
                                            ? CupertinoIcons.arrow_down
                                            : Icons.arrow_downward_rounded)
                                      : (isIos
                                            ? CupertinoIcons
                                                  .arrow_right_arrow_left
                                            : Icons.swap_horiz_rounded))),
                      size: 15,
                      color: themeColor,
                    ),
                    const SizedBox(width: 4),
                    Text(
                      widget.initialVoucher != null
                          ? 'EDIT TRANSACTION'
                          : (_selectedType == VoucherType.expense
                                ? 'NEW EXPENSE'
                                : (_selectedType == VoucherType.income
                                      ? 'NEW INCOME'
                                      : 'NEW TRANSFER')),
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w800,
                        color: themeColor,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                icon: const Icon(Icons.close_rounded),
                onPressed: () {
                  Navigator.of(context).maybePop();
                },
              ),
            ],
          ),
          Text(
            'Workspace: ${_workspace.name}',
            style: Theme.of(context).textTheme.titleSmall,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: 8),
        ],
      ];
      final formFields = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ?widget.onboardingHeader,
          if (!_isFirstExpense)
            // Type Switcher (Expense, Income, Transfer)
            TransactionTypeSwitcher(
              selectedType: _selectedType,
              onTypeChanged: (type) {
                setState(() {
                  _selectedType = type;
                  _selectedCategoryId = null;
                  _errorMessage = null;
                });
              },
            ),
          const SizedBox(height: 12),

          // Amount Display with Device Keyboard (Numberpad)
          EntryAmountDisplay(
            amountString: _amountString,
            themeColor: themeColor,
            errorMessage: _savedWithoutRepeat ? null : _errorMessage,
            currencyCode: company.currencyCode,
            controller: _amountController,
            focusNode: _amountFocusNode,
            autofocus: !_isFirstExpense,
            showKeypadIcon: false,
            textFieldKey: const Key('quick_add_amount_field'),
            onTap: () => _amountFocusNode.requestFocus(),
          ),
          const SizedBox(height: 12),

          // Category Selector (Expense & Income)
          if (_selectedType != VoucherType.transfer) ...[
            categoriesAsync.when(
              data: (cats) => _buildCategorySelector(
                sheetContext,
                cats,
                themeColor,
              ),
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(8.0),
                  child: CupertinoActivityIndicator(),
                ),
              ),
              error: (e, _) => Text(
                'Could not load categories. Reopen this form to retry.',
              ),
            ),
            const SizedBox(height: 12),
          ],

          if (_isFirstExpense)
            Text(
              'Wallet: ${wallets?.where((wallet) => wallet.id == _selectedWalletId).firstOrNull?.name ?? ''}',
            ),
          // Wallet Selector (Source Wallet)
          if (!_isFirstExpense)
            walletsAsync.when(
              data: (wallets) => _buildWalletSelector(
                context: sheetContext,
                title: _selectedType == VoucherType.transfer
                    ? 'From Wallet'
                    : 'Paid With / To',
                wallets: wallets,
                selectedId: _selectedWalletId,
                onSelected: (id) {
                  setState(() {
                    _selectedWalletId = id;
                    _pickedWallet = true;
                    _errorMessage = null;
                  });
                },
                themeColor: themeColor,
                currencyCode: company.currencyCode,
                keyPrefix: 'wallet_chip_',
              ),
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(8.0),
                  child: CupertinoActivityIndicator(),
                ),
              ),
              error: (e, _) => Text(
                'Could not load wallets. Reopen this form to retry.',
              ),
            ),
          const SizedBox(height: 12),

          // Destination Wallet (Transfer only)
          if (_selectedType == VoucherType.transfer) ...[
            if (!_isFirstExpense)
              walletsAsync.when(
                data: (wallets) {
                  final availableToWallets = wallets
                      .where((w) => w.id != _selectedWalletId)
                      .toList();
                  return _buildWalletSelector(
                    context: sheetContext,
                    title: 'To Wallet',
                    wallets: availableToWallets,
                    selectedId: _selectedToWalletId,
                    onSelected: (id) {
                      setState(() {
                        _selectedToWalletId = id;
                        _errorMessage = null;
                      });
                    },
                    themeColor: themeColor,
                    currencyCode: company.currencyCode,
                    keyPrefix: 'to_wallet_chip_',
                  );
                },
                loading: () => const Center(
                  child: Padding(
                    padding: EdgeInsets.all(8.0),
                    child: CupertinoActivityIndicator(),
                  ),
                ),
                error: (e, _) => Text(
                  'Could not load wallets. Reopen this form to retry.',
                ),
              ),
            const SizedBox(height: 12),
          ],

          // Note, Date and Receipt
          if (_isFirstExpense)
            if (isIos)
              CupertinoTextField(
                key: const Key('quick_add_note_field'),
                controller: _noteController,
                placeholder: 'Note (optional)',
                padding: const EdgeInsets.all(12),
              )
            else
              TextField(
                key: const Key('quick_add_note_field'),
                controller: _noteController,
                decoration: const InputDecoration(
                  labelText: 'Note (optional)',
                ),
              )
          else ...[
            EntryNoteAndDetails(
              noteController: _noteController,
              selectedDate: _selectedDate,
              receiptUrl: _receiptPhotoUrl,
              themeColor: themeColor,
              onPickDate: _pickDate,
              onOpenAttachmentPicker: _openAttachmentPicker,
              labelText: 'Note (Optional)',
              hintText: 'e.g. Dinner with team, Bill, Shopping...',
              noteFieldKey: const Key('quick_add_note_field'),
            ),
            const SizedBox(height: 8),

            // Reference Number Input
            TextFormField(
              controller: _refController,
              textCapitalization: TextCapitalization.characters,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Theme.of(sheetContext).colorScheme.onSurface,
              ),
              decoration: InputDecoration(
                labelText: 'Reference # (Optional)',
                labelStyle: TextStyle(
                  fontSize: 12,
                  color: Theme.of(
                    sheetContext,
                  ).colorScheme.onSurfaceVariant,
                ),
                hintText: 'e.g. INV-1002, TXN-5481',
                prefixIcon: Icon(
                  Icons.numbers_rounded,
                  size: 18,
                  color: themeColor,
                ),
                filled: true,
                fillColor: isDark
                    ? AppColors.surfaceCardDark
                    : Theme.of(sheetContext)
                          .colorScheme
                          .surfaceContainerHighest
                          .withValues(alpha: 0.4),
                contentPadding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide(
                    color: isDark
                        ? AppColors.borderDark
                        : Theme.of(
                            sheetContext,
                          ).colorScheme.outlineVariant,
                  ),
                ),
                isDense: true,
              ),
            ),
            const SizedBox(height: 12),
          ],
          // Repeat Option
          if (!_isFirstExpense &&
              company.isModuleEnabled(AppModule.recurring) &&
              widget.initialVoucher == null) ...[
            AdaptiveSwitch(
              key: const Key('quick_add_repeat_switch'),
              value: _isRepeating,
              label: 'Repeat Transaction',
              subtitle: 'Automatically generate recurring vouchers',
              onChanged: (val) {
                setState(() => _isRepeating = val);
              },
            ),
            if (_isRepeating) ...[
              const SizedBox(height: 8),
              AdaptiveDropdownField<RecurringIntervalType>(
                key: const Key('quick_add_repeat_interval'),
                label: 'Repeat Frequency',
                value: _recurringInterval,
                items: const [
                  AdaptivePickerItem(
                    value: RecurringIntervalType.daily,
                    label: 'Daily',
                  ),
                  AdaptivePickerItem(
                    value: RecurringIntervalType.weekly,
                    label: 'Weekly',
                  ),
                  AdaptivePickerItem(
                    value: RecurringIntervalType.monthly,
                    label: 'Monthly',
                  ),
                  AdaptivePickerItem(
                    value: RecurringIntervalType.yearly,
                    label: 'Yearly',
                  ),
                ],
                onChanged: (val) {
                  if (val != null) {
                    setState(() => _recurringInterval = val);
                  }
                },
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: AdaptiveDateField(
                      label: 'Start Date',
                      selectedDate: _selectedDate,
                      onDateSelected: (d) =>
                          setState(() => _selectedDate = d),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: AdaptiveDateField(
                      label: 'End Date (Optional)',
                      selectedDate:
                          _endDate ??
                          _selectedDate.add(
                            const Duration(days: 365),
                          ),
                      onDateSelected: (d) =>
                          setState(() => _endDate = d),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
            const SizedBox(height: 8),
          ],
        ],
      );

      final footer = <Widget>[
        if (_savedWithoutRepeat)
          Semantics(
            liveRegion: true,
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: Text(
                'Saved on this device. The repeat schedule could not be created. Set it up in Recurring.',
              ),
            ),
          ),

        // Submit Button
        SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.only(top: 8),
            child: AdaptiveButton(
              key: const Key('quick_add_submit_button'),
              isFullWidth: true,
              height: 52,
              isLoading: _isSubmitting,
              type: AdaptiveButtonType.primary,
              onPressed: _isSubmitting
                  ? null
                  : _savedWithoutRepeat
                  ? () {
                      final finish = widget.onOnboardingComplete;
                      if (finish == null) {
                        Navigator.of(context).pop(true);
                      } else {
                        finish();
                      }
                    }
                  : () => _saveTransaction(company),
              child: _savedWithoutRepeat
                  ? const Text('Done')
                  : _isFirstExpense
                  ? const Text('Save Expense')
                  : Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          widget.initialVoucher != null
                              ? (isIos
                                    ? CupertinoIcons.check_mark
                                    : Icons.check_rounded)
                              : (_selectedType == VoucherType.expense
                                    ? (isIos
                                          ? CupertinoIcons.arrow_up
                                          : Icons.arrow_upward_rounded)
                                    : (_selectedType == VoucherType.income
                                          ? (isIos
                                                ? CupertinoIcons.arrow_down
                                                : Icons
                                                      .arrow_downward_rounded)
                                          : (isIos
                                                ? CupertinoIcons
                                                      .arrow_right_arrow_left
                                                : Icons
                                                      .swap_horiz_rounded))),
                          size: 20,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 8),
                        Text(
                          widget.initialVoucher != null
                              ? 'Update Transaction'
                              : (_selectedType == VoucherType.expense
                                    ? 'Save Expense'
                                    : (_selectedType == VoucherType.income
                                          ? 'Save Income'
                                          : 'Save Transfer')),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                            color: Colors.white,
                          ),
                        ),
                      ],
                    ),
            ),
          ),
        ),
        if (_isFirstExpense)
          SafeArea(
            top: false,
            child: AdaptiveButton(
              type: AdaptiveButtonType.text,
              onPressed: _isSubmitting ? null : widget.onOnboardingComplete,
              child: const Text('Skip for now'),
            ),
          ),
      ];

      return LayoutBuilder(
        builder: (context, constraints) {
          final scrollAll = constraints.maxHeight < 240 ||
              MediaQuery.textScalerOf(context).scale(16) > 24;
          return Padding(
            padding: EdgeInsets.symmetric(
              horizontal: _isFirstExpense ? 24 : 16,
              vertical: 8,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!scrollAll) ...header,
                Expanded(
                  key: const ValueKey('quick_add_scroll_body'),
                  child: SingleChildScrollView(
                    controller: scrollController,
                    physics: const ClampingScrollPhysics(),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (scrollAll) ...header,
                        KeyedSubtree(
                          key: const ValueKey('quick_add_fields'),
                          child: formFields,
                        ),
                        if (scrollAll) ...footer,
                      ],
                    ),
                  ),
                ),
                if (!scrollAll) ...footer,
              ],
            ),
          );
        },
      );
    }

    if (_isFirstExpense) return buildForm(context, null);

    final isClean = _isClean;
    _lastCleanState = isClean;
    return PopScope(
      canPop: (isClean || _savedWithoutRepeat) && !_isSubmitting,
      onPopInvokedWithResult: (didPop, result) async {
        if (didPop || _isSubmitting) return;
        final shouldDiscard = await showAdaptiveConfirmDialog(
          context: context,
          title: 'Discard unsaved changes?',
          message: 'If you leave now, your changes will be lost.',
          confirmLabel: 'Discard',
          cancelLabel: 'Keep editing',
          isDestructive: true,
        );
        if (shouldDiscard && context.mounted) {
          Navigator.of(context).pop();
        }
      },
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: DraggableModalSheet(
          initialChildSize: 0.95,
          minChildSize: 0.35,
          maxChildSize: 0.98,
          snapSizes: const [0.95, 0.98],
          shouldCloseOnMinExtent:
              (isClean || _savedWithoutRepeat) && !_isSubmitting,
          backgroundColor: containerColor,
          builder: buildForm,
        ),
      ),
    );
  }
}
