import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/modules/module_catalog.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../data/models/company_model.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_creation_provider.dart';
import '../providers/ledger_providers.dart';

/// Multi-step company creation flow (adaptive Cupertino / Material 3).
/// Used during first-run onboarding (when no companies exist) and from CompanySwitcherSheet.
class CreateCompanyFlow extends ConsumerStatefulWidget {
  final bool isOnboarding;
  final VoidCallback? onCompanyCreated;

  const CreateCompanyFlow({
    super.key,
    this.isOnboarding = false,
    this.onCompanyCreated,
  });

  static Future<Company?> navigate(BuildContext context) {
    return Navigator.of(context).push<Company>(
      createAdaptivePageRoute(builder: (_) => const CreateCompanyFlow()),
    );
  }

  @override
  ConsumerState<CreateCompanyFlow> createState() => _CreateCompanyFlowState();
}

class _CreateCompanyFlowState extends ConsumerState<CreateCompanyFlow> {
  int _currentStep = 0;
  bool _isSubmitting = false;

  // Step (a) controllers: Name and currency
  final TextEditingController _nameCtrl = TextEditingController();
  final TextEditingController _legalNameCtrl = TextEditingController();
  String _currencyCode = 'INR';

  // Step (b): Mode picker
  CompanyMode _selectedMode = CompanyMode.expenseTracker;

  final TextEditingController _cashOpeningCtrl = TextEditingController();
  final TextEditingController _bankOpeningCtrl = TextEditingController();

  // Ledger setup state
  final TextEditingController _ledgerCashNameCtrl = TextEditingController(
    text: 'Cash in Hand',
  );
  final TextEditingController _ledgerCashOpeningCtrl = TextEditingController();
  final TextEditingController _ledgerBankNameCtrl = TextEditingController(
    text: 'Bank Account',
  );
  final TextEditingController _ledgerBankOpeningCtrl = TextEditingController();
  final List<({TextEditingController name, TextEditingController opening})>
  _extraLedgerWallets = [];
  final Set<String> _selectedSuggestedKeys = {};
  String? _createdLedgerCompanyId;
  Company? _createdLedgerCompany;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _legalNameCtrl.dispose();
    _cashOpeningCtrl.dispose();
    _bankOpeningCtrl.dispose();
    _ledgerCashNameCtrl.dispose();
    _ledgerCashOpeningCtrl.dispose();
    _ledgerBankNameCtrl.dispose();
    _ledgerBankOpeningCtrl.dispose();
    for (final w in _extraLedgerWallets) {
      w.name.dispose();
      w.opening.dispose();
    }
    super.dispose();
  }

  int get _totalSteps => _selectedMode == CompanyMode.expenseTracker ? 3 : 5;

  void _onModeChanged(CompanyMode newMode) {
    HapticFeedback.selectionClick();
    setState(() => _selectedMode = newMode);
  }

  bool _validateCurrentStep() {
    if (_currentStep == 0) {
      if (_nameCtrl.text.trim().isEmpty) {
        _showToast('Company name is required');
        return false;
      }
    }
    return true;
  }

  void _nextStep() {
    HapticFeedback.lightImpact();
    FocusManager.instance.primaryFocus?.unfocus();
    if (!_validateCurrentStep()) return;

    if (_currentStep < _totalSteps - 1) {
      setState(() => _currentStep++);
    } else {
      _submitCompany();
    }
  }

  void _previousStep() {
    HapticFeedback.lightImpact();
    FocusManager.instance.primaryFocus?.unfocus();
    if (_currentStep > 0) {
      setState(() => _currentStep--);
    }
  }

  Future<void> _submitCompany() async {
    if (_selectedMode == CompanyMode.ledger &&
        !ref.read(ledgerCreationEnabledProvider)) {
      _showToast('Ledger creation is disabled.');
      return;
    }
    setState(() => _isSubmitting = true);
    HapticFeedback.mediumImpact();

    try {
      final existingId = _createdLedgerCompanyId;
      final companyId = existingId ?? const Uuid().v4();
      final currentUid = ref.read(activeUserIdProvider);
      final uuidRegex = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      );
      final resolvedOwnerId = uuidRegex.hasMatch(currentUid)
          ? currentUid
          : null;

      final newCompany =
          _createdLedgerCompany ??
          Company(
            id: companyId,
            name: _nameCtrl.text.trim(),
            legalName:
                _selectedMode == CompanyMode.expenseTracker &&
                    _legalNameCtrl.text.trim().isNotEmpty
                ? _legalNameCtrl.text.trim()
                : _nameCtrl.text.trim(),
            currencyCode: _currencyCode,
            mode: _selectedMode,
            enabledModules: ModuleCatalog.defaultsFor(_selectedMode),
            dealerType: _selectedMode == CompanyMode.ledger ? 'regular' : '',
            ownerId: resolvedOwnerId,
            createdAt: DateTime.now(),
            updatedAt: DateTime.now(),
          );

      // Handle wallet opening balances for Expense Tracker mode
      Map<String, int>? initialWalletBalancesInCents;
      if (_selectedMode == CompanyMode.expenseTracker) {
        final cashParsed = double.tryParse(_cashOpeningCtrl.text.trim()) ?? 0.0;
        final bankParsed = double.tryParse(_bankOpeningCtrl.text.trim()) ?? 0.0;
        final cashCents = (cashParsed * 100).round();
        final bankCents = (bankParsed * 100).round();

        if (cashCents != 0 || bankCents != 0) {
          initialWalletBalancesInCents = {
            ExpenseTrackerDefaults.walletCashId: cashCents,
            ExpenseTrackerDefaults.walletBankId: bankCents,
          };
        }
      }

      if (existingId == null) {
        await ref
            .read(companyControllerProvider.notifier)
            .addCompany(
              newCompany,
              initialWalletBalancesInCents: initialWalletBalancesInCents,
            );
        if (_selectedMode == CompanyMode.ledger) {
          _createdLedgerCompanyId = companyId;
          _createdLedgerCompany = newCompany;
        }
      }

      if (_selectedMode == CompanyMode.ledger) {
        await _applyLedgerSetup(companyId);
      }

      widget.onCompanyCreated?.call();

      if (mounted) {
        if (!widget.isOnboarding && Navigator.canPop(context)) {
          Navigator.of(context).pop(newCompany);
        }
      }
    } catch (e) {
      if (mounted) {
        _showToast('Failed to create company: $e');
      }
    } finally {
      if (mounted) {
        setState(() => _isSubmitting = false);
      }
    }
  }

  int _parseCents(String raw) {
    final val = double.tryParse(raw.trim().replaceAll(',', '')) ?? 0.0;
    if (val <= 0) return 0;
    return (val * 100).round();
  }

  Future<void> _applyLedgerSetup(String companyId) async {
    final ledger = ref.read(driftLedgerRepositoryProvider);
    final accounts = await ledger.getAccounts();
    final now = DateTime.now();
    final openingDate = DateTime(now.year, now.month, now.day);

    // 1. Update primary Cash & Bank names if customized, and post opening balances
    final cashId = '${companyId}_${DefaultAccounts.cashId}';
    final cashName = _ledgerCashNameCtrl.text.trim();
    final cashAccount = accounts.where((a) => a.id == cashId).firstOrNull;
    if (cashAccount != null && cashName.isNotEmpty && cashName != cashAccount.name) {
      await ledger.updateAccount(
        cashAccount.copyWith(name: cashName, updatedAt: now),
      );
    }
    final cashCents = _parseCents(_ledgerCashOpeningCtrl.text);
    if (cashCents > 0 && cashAccount != null) {
      await ledger.postAccountOpeningBalance(
        accountId: cashId,
        amountInCents: cashCents,
        date: openingDate,
        idempotencyKey: 'initial_setup',
      );
    }

    final bankId = '${companyId}_${DefaultAccounts.bankId}';
    final bankName = _ledgerBankNameCtrl.text.trim();
    final bankAccount = accounts.where((a) => a.id == bankId).firstOrNull;
    if (bankAccount != null && bankName.isNotEmpty && bankName != bankAccount.name) {
      await ledger.updateAccount(
        bankAccount.copyWith(name: bankName, updatedAt: now),
      );
    }
    final bankCents = _parseCents(_ledgerBankOpeningCtrl.text);
    if (bankCents > 0 && bankAccount != null) {
      await ledger.postAccountOpeningBalance(
        accountId: bankId,
        amountInCents: bankCents,
        date: openingDate,
        idempotencyKey: 'initial_setup',
      );
    }

    // 2. Add any extra Cash / Bank accounts (idempotent on retry)
    var currentAccounts = await ledger.getAccounts();
    for (var i = 0; i < _extraLedgerWallets.length; i++) {
      final extra = _extraLedgerWallets[i];
      final name = extra.name.text.trim();
      if (name.isEmpty) continue;
      final newId = const Uuid().v5(
        Namespace.url.value,
        'ledgerpulse:$companyId:setup_wallet:$i:${name.toLowerCase()}',
      );
      if (!currentAccounts.any((a) => a.id == newId)) {
        final code = DefaultAccounts.suggestNextCode(
          AccountType.asset,
          currentAccounts,
          subType: DefaultAccounts.subTypesFor(AccountType.asset)[1],
        );
        final model = AccountModel(
          id: newId,
          companyId: companyId,
          code: code,
          name: name,
          type: AccountType.asset,
          kind: 'wallet',
          isSystem: false,
          isActive: true,
          createdAt: now,
          updatedAt: now,
        );
        await ledger.addAccount(model);
        currentAccounts = [...currentAccounts, model];
      }
      final cents = _parseCents(extra.opening.text);
      if (cents > 0) {
        await ledger.postAccountOpeningBalance(
          accountId: newId,
          amountInCents: cents,
          date: openingDate,
          idempotencyKey: 'initial_setup',
        );
      }
    }

    // 3. Add selected optional suggested Income / Expense accounts (idempotent)
    for (final item in DefaultAccounts.suggestedSetupAccounts) {
      if (!_selectedSuggestedKeys.contains(item.key)) continue;
      final newId = const Uuid().v5(
        Namespace.url.value,
        'ledgerpulse:$companyId:setup_suggested:${item.key}',
      );
      if (currentAccounts.any((a) => a.id == newId)) continue;
      final codeTaken = currentAccounts.any(
        (a) => a.code.toLowerCase() == item.code.toLowerCase(),
      );
      final code = codeTaken
          ? DefaultAccounts.suggestNextCode(item.type, currentAccounts)
          : item.code;
      final model = AccountModel(
        id: newId,
        companyId: companyId,
        code: code,
        name: item.name,
        type: item.type,
        kind: 'standard',
        description: item.description,
        isSystem: false,
        isActive: true,
        createdAt: now,
        updatedAt: now,
      );
      await ledger.addAccount(model);
      currentAccounts = [...currentAccounts, model];
    }
  }

  void _showToast(String message) {
    if (!mounted) return;
    final isIos = AdaptiveThemeHelper.isIos(context);
    if (isIos) {
      showAdaptiveInfoDialog(
        context: context,
        title: 'Paypr',
        message: message,
      );
    } else {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          backgroundColor: Theme.of(context).colorScheme.error,
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark =
        Theme.of(context).brightness == Brightness.dark ||
        CupertinoTheme.of(context).brightness == Brightness.dark;

    return AdaptiveScaffold(
      title: widget.isOnboarding ? 'Create your first company' : 'New Company',
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 650),
            child: Column(
              children: [
                _buildProgressHeader(isIos, isDark),
                Expanded(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 16,
                    ),
                    child: _buildCurrentStep(isIos, isDark),
                  ),
                ),
                _buildBottomActionBar(isIos, isDark),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProgressHeader(bool isIos, bool isDark) {
    final stepPercentage = (_currentStep + 1) / _totalSteps;
    final primaryColor = isIos
        ? CupertinoTheme.of(context).primaryColor
        : Theme.of(context).colorScheme.primary;

    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 16, 20, 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                'STEP ${_currentStep + 1} OF $_totalSteps',
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  letterSpacing: 1.1,
                  color: primaryColor,
                ),
              ),
              Text(
                _stepTitle,
                style: TextStyle(
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                  color: isIos
                      ? CupertinoColors.secondaryLabel
                      : Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: stepPercentage,
              minHeight: 6,
              backgroundColor: isDark ? Colors.white10 : Colors.black12,
              valueColor: AlwaysStoppedAnimation<Color>(primaryColor),
            ),
          ),
        ],
      ),
    );
  }

  String get _stepTitle {
    if (_selectedMode == CompanyMode.expenseTracker) {
      switch (_currentStep) {
        case 0:
          return 'Workspace Details';
        case 1:
          return 'Business Type';
        case 2:
          return 'Wallet Balances';
        default:
          return '';
      }
    }
    switch (_currentStep) {
      case 0:
        return 'Business Details';
      case 1:
        return 'Workspace Mode';
      case 2:
        return 'Cash & Bank';
      case 3:
        return 'Suggested Accounts';
      case 4:
        return 'Review & Create';
      default:
        return '';
    }
  }

  Widget _buildCurrentStep(bool isIos, bool isDark) {
    if (_selectedMode == CompanyMode.expenseTracker) {
      switch (_currentStep) {
        case 0:
          return _buildStepCompanyProfile(isIos, isDark);
        case 1:
          return _buildStepCompanyMode(isIos, isDark);
        case 2:
          return _buildStepExpenseTrackerWallets(isIos, isDark);
        default:
          return const SizedBox.shrink();
      }
    }
    switch (_currentStep) {
      case 0:
        return _buildStepCompanyProfile(isIos, isDark);
      case 1:
        return _buildStepCompanyMode(isIos, isDark);
      case 2:
        return _buildStepLedgerCashBank(isIos, isDark);
      case 3:
        return _buildStepLedgerSuggestedAccounts(isIos, isDark);
      case 4:
        return _buildStepLedgerReview(isIos, isDark);
      default:
        return const SizedBox.shrink();
    }
  }

  // STEP (a): Name, Legal Name, Currency
  Widget _buildStepCompanyProfile(bool isIos, bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Let\'s set up your entity',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(
          'Enter the basic identifying information for this entity.',
          style: TextStyle(
            fontSize: 14,
            color: isIos
                ? CupertinoColors.secondaryLabel
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),

        // Company Name Field
        if (isIos) ...[
          const Text(
            'Company Name *',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(height: 6),
          CupertinoTextField(
            controller: _nameCtrl,
            placeholder: 'e.g. Skyline Logistics Pvt Ltd',
            padding: const EdgeInsets.all(12),
          ),
        ] else ...[
          TextField(
            controller: _nameCtrl,
            decoration: const InputDecoration(
              labelText: 'Company Name *',
              hintText: 'e.g. Skyline Logistics Pvt Ltd',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.business_rounded),
            ),
          ),
        ],

        const SizedBox(height: 24),
        const Text(
          'Operating Currency',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: CurrencyFormatter.workspaceCurrencies.keys.map((curr) {
            final isSelected = _currencyCode == curr;
            return ChoiceChip(
              label: Text(
                curr,
                style: TextStyle(
                  fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
                ),
              ),
              selected: isSelected,
              onSelected: (val) {
                if (val) {
                  HapticFeedback.selectionClick();
                  setState(() => _currencyCode = curr);
                }
              },
            );
          }).toList(),
        ),
      ],
    );
  }

  // STEP (b): Mode Type Picker (Business Ledger vs Expense Tracker)
  Widget _buildStepCompanyMode(bool isIos, bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Choose your organization mode',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(
          'Select the operating system that fits how you handle money.',
          style: TextStyle(
            fontSize: 14,
            color: isIos
                ? CupertinoColors.secondaryLabel
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),

        // Card 1: Business Ledger
        _buildModeCard(
          isIos: isIos,
          isDark: isDark,
          mode: CompanyMode.ledger,
          title: 'Business Ledger',
          badge: ref.watch(ledgerCreationEnabledProvider)
              ? null
              : 'Unavailable',
          subtitle:
              'Customer and supplier transactions, balances, and statements.',
          icon: isIos
              ? CupertinoIcons.chart_bar_alt_fill
              : Icons.account_balance_rounded,
        ),

        const SizedBox(height: 16),

        // Card 2: Expense Tracker
        _buildModeCard(
          isIos: isIos,
          isDark: isDark,
          mode: CompanyMode.expenseTracker,
          title: 'Expense Tracker',
          subtitle:
              'Personal cashflow & small business wallets, budget tracking, recurring bills, and streamlined categorization.',
          badge: 'Lightweight',
          icon: isIos ? CupertinoIcons.creditcard_fill : Icons.wallet_rounded,
        ),
      ],
    );
  }

  Widget _buildModeCard({
    required bool isIos,
    required bool isDark,
    required CompanyMode mode,
    required String title,
    required String subtitle,
    String? badge,
    required IconData icon,
  }) {
    final isSelected = _selectedMode == mode;
    final primaryColor = isIos
        ? CupertinoTheme.of(context).primaryColor
        : Theme.of(context).colorScheme.primary;

    return GestureDetector(
      onTap:
          mode == CompanyMode.ledger &&
              !ref.watch(ledgerCreationEnabledProvider)
          ? null
          : () => _onModeChanged(mode),
      child: LiquidGlassCard(
        borderRadius: 16,
        borderColor: isSelected
            ? primaryColor
            : (isDark ? Colors.white12 : Colors.black12),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(16),
            border: isSelected
                ? Border.all(color: primaryColor, width: 2)
                : null,
          ),
          padding: const EdgeInsets.all(18),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: isSelected
                      ? primaryColor.withValues(alpha: 0.15)
                      : (isDark ? Colors.white10 : Colors.black12),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  color: isSelected
                      ? primaryColor
                      : (isDark ? Colors.white70 : Colors.black54),
                  size: 28,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Text(
                          title,
                          style: TextStyle(
                            fontSize: 17,
                            fontWeight: FontWeight.bold,
                            color: isSelected ? primaryColor : null,
                          ),
                        ),
                        if (badge != null) ...[
                          const SizedBox(width: 8),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: isSelected
                                  ? primaryColor
                                  : (isDark ? Colors.white24 : Colors.black12),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              badge,
                              style: TextStyle(
                                fontSize: 10,
                                fontWeight: FontWeight.bold,
                                color: isSelected
                                    ? Colors.white
                                    : (isDark
                                          ? Colors.white70
                                          : Colors.black87),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 6),
                    Text(
                      subtitle,
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.35,
                        color: isIos
                            ? CupertinoColors.secondaryLabel
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Icon(
                isSelected
                    ? Icons.check_circle_rounded
                    : Icons.radio_button_off_rounded,
                color: isSelected
                    ? primaryColor
                    : (isDark ? Colors.white24 : Colors.black26),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // STEP (c) for Ledger: Presets & Expandable Module Checklist
  Widget _buildStepExpenseTrackerWallets(bool isIos, bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Wallet Setup & Opening Balances',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(
          'Expense Tracker includes Cash and Bank wallets with default budget categories. Optionally set initial opening balances.',
          style: TextStyle(
            fontSize: 14,
            color: isIos
                ? CupertinoColors.secondaryLabel
                : Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),

        // Cash Wallet Opening Balance
        if (isIos) ...[
          const Text(
            'Cash in Wallet Opening Balance',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(height: 6),
          CupertinoTextField(
            controller: _cashOpeningCtrl,
            placeholder: '0.00',
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            prefix: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Text(
                _currencyCode,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            padding: const EdgeInsets.all(12),
          ),
          const SizedBox(height: 16),
          const Text(
            'Bank Account Opening Balance',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(height: 6),
          CupertinoTextField(
            controller: _bankOpeningCtrl,
            placeholder: '0.00',
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            prefix: Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Text(
                _currencyCode,
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
            ),
            padding: const EdgeInsets.all(12),
          ),
        ] else ...[
          TextField(
            controller: _cashOpeningCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Cash in Wallet Opening Balance',
              hintText: '0.00',
              prefixText: '$_currencyCode ',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.payments_outlined),
            ),
          ),
          const SizedBox(height: 16),
          TextField(
            controller: _bankOpeningCtrl,
            keyboardType: const TextInputType.numberWithOptions(decimal: true),
            decoration: InputDecoration(
              labelText: 'Bank Account Opening Balance',
              hintText: '0.00',
              prefixText: '$_currencyCode ',
              border: const OutlineInputBorder(),
              prefixIcon: const Icon(Icons.account_balance_outlined),
            ),
          ),
        ],

        const SizedBox(height: 24),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color:
                (isIos
                        ? CupertinoTheme.of(context).primaryColor
                        : Theme.of(context).colorScheme.primary)
                    .withValues(alpha: 0.1),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            children: [
              const Icon(Icons.info_outline_rounded, size: 20),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  '11 expense categories (Food, Groceries, Transport, etc.) and 2 income categories (Salary, Other) will be initialized automatically.',
                  style: TextStyle(
                    fontSize: 12,
                    color: isIos
                        ? CupertinoColors.label
                        : Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ],
          ),
        ),
        if (isIos) ...[
          const SizedBox(height: 16),
          const Text(
            'Legal / Trade Name',
            style: TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
          const SizedBox(height: 6),
          CupertinoTextField(
            controller: _legalNameCtrl,
            placeholder: 'Optional registered legal name',
            padding: const EdgeInsets.all(12),
          ),
        ] else ...[
          const SizedBox(height: 16),
          TextField(
            controller: _legalNameCtrl,
            decoration: const InputDecoration(
              labelText: 'Legal / Trade Name (Optional)',
              hintText: 'Registered business name',
              border: OutlineInputBorder(),
              prefixIcon: Icon(Icons.badge_outlined),
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildStepLedgerCashBank(bool isIos, bool isDark) {
    final secondaryColor = isIos
        ? CupertinoColors.secondaryLabel
        : Theme.of(context).colorScheme.onSurfaceVariant;

    Widget walletPair({
      required String title,
      required TextEditingController nameCtrl,
      required TextEditingController openingCtrl,
      VoidCallback? onRemove,
    }) {
      return Container(
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isIos
              ? CupertinoColors.secondarySystemGroupedBackground.resolveFrom(
                  context,
                )
              : Theme.of(context).colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isIos
                ? CupertinoColors.separator.resolveFrom(context)
                : Theme.of(
                    context,
                  ).colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      fontSize: 14,
                    ),
                  ),
                ),
                if (onRemove != null)
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    onPressed: onRemove,
                    visualDensity: VisualDensity.compact,
                  ),
              ],
            ),
            const SizedBox(height: 10),
            if (isIos) ...[
              CupertinoTextField(
                controller: nameCtrl,
                placeholder: 'Account name',
                padding: const EdgeInsets.all(10),
              ),
              const SizedBox(height: 8),
              CupertinoTextField(
                controller: openingCtrl,
                placeholder: 'Opening balance (0.00)',
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                prefix: Padding(
                  padding: const EdgeInsets.only(left: 10),
                  child: Text(
                    CurrencyFormatter.getSymbol(_currencyCode),
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                ),
                padding: const EdgeInsets.all(10),
              ),
            ] else ...[
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Account Name',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: openingCtrl,
                keyboardType: const TextInputType.numberWithOptions(
                  decimal: true,
                ),
                decoration: InputDecoration(
                  labelText: 'Opening Balance (optional)',
                  hintText: '0.00',
                  prefixText: '${CurrencyFormatter.getSymbol(_currencyCode)} ',
                  border: const OutlineInputBorder(),
                  isDense: true,
                ),
              ),
            ],
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Cash & Bank Accounts',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(
          'Configure your starting cash and bank accounts with optional opening balances.',
          style: TextStyle(fontSize: 14, color: secondaryColor),
        ),
        const SizedBox(height: 20),
        walletPair(
          title: 'Primary Cash Account',
          nameCtrl: _ledgerCashNameCtrl,
          openingCtrl: _ledgerCashOpeningCtrl,
        ),
        walletPair(
          title: 'Primary Bank Account',
          nameCtrl: _ledgerBankNameCtrl,
          openingCtrl: _ledgerBankOpeningCtrl,
        ),
        for (var i = 0; i < _extraLedgerWallets.length; i++)
          walletPair(
            title: 'Additional Bank / Wallet ${i + 1}',
            nameCtrl: _extraLedgerWallets[i].name,
            openingCtrl: _extraLedgerWallets[i].opening,
            onRemove: () {
              setState(() {
                final removed = _extraLedgerWallets.removeAt(i);
                removed.name.dispose();
                removed.opening.dispose();
              });
            },
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: isIos
              ? CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: () => setState(() {
                    _extraLedgerWallets.add((
                      name: TextEditingController(),
                      opening: TextEditingController(),
                    ));
                  }),
                  child: const Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(CupertinoIcons.add_circled, size: 18),
                      SizedBox(width: 6),
                      Text('Add another Cash or Bank account'),
                    ],
                  ),
                )
              : OutlinedButton.icon(
                  onPressed: () => setState(() {
                    _extraLedgerWallets.add((
                      name: TextEditingController(),
                      opening: TextEditingController(),
                    ));
                  }),
                  icon: const Icon(Icons.add, size: 18),
                  label: const Text('Add another Cash or Bank account'),
                ),
        ),
      ],
    );
  }

  Widget _buildStepLedgerSuggestedAccounts(bool isIos, bool isDark) {
    final secondaryColor = isIos
        ? CupertinoColors.secondaryLabel
        : Theme.of(context).colorScheme.onSurfaceVariant;
    final incomeSuggestions = DefaultAccounts.suggestedSetupAccounts
        .where((s) => s.type == AccountType.income)
        .toList();
    final expenseSuggestions = DefaultAccounts.suggestedSetupAccounts
        .where((s) => s.type == AccountType.expense)
        .toList();

    Widget buildGroup(String title, List<SuggestedLedgerAccount> items) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 15),
          ),
          const SizedBox(height: 8),
          for (final item in items) ...[
            CheckboxListTile.adaptive(
              contentPadding: EdgeInsets.zero,
              value: _selectedSuggestedKeys.contains(item.key),
              title: Text(item.name),
              subtitle: Text(item.description),
              onChanged: (checked) {
                HapticFeedback.selectionClick();
                setState(() {
                  if (checked == true) {
                    _selectedSuggestedKeys.add(item.key);
                  } else {
                    _selectedSuggestedKeys.remove(item.key);
                  }
                });
              },
            ),
          ],
        ],
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Optional Income & Expense Accounts',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(
          'Only essential control accounts are created automatically. Pick any extra accounts you want ready on day one—you can always add more later.',
          style: TextStyle(fontSize: 14, color: secondaryColor),
        ),
        const SizedBox(height: 20),
        buildGroup('Suggested Income Accounts', incomeSuggestions),
        const SizedBox(height: 16),
        buildGroup('Suggested Expense Accounts', expenseSuggestions),
      ],
    );
  }

  Widget _buildStepLedgerReview(bool isIos, bool isDark) {
    final colorScheme = Theme.of(context).colorScheme;
    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: _currencyCode);
    final selectedSuggested = DefaultAccounts.suggestedSetupAccounts
        .where((s) => _selectedSuggestedKeys.contains(s.key))
        .toList();

    final cashCents = _parseCents(_ledgerCashOpeningCtrl.text);
    final bankCents = _parseCents(_ledgerBankOpeningCtrl.text);
    final extraTotal = _extraLedgerWallets.fold<int>(
      0,
      (sum, w) => sum + _parseCents(w.opening.text),
    );
    final totalOpening = cashCents + bankCents + extraTotal;

    Widget sectionCard(String title, List<Widget> children) {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: isIos
              ? CupertinoColors.secondarySystemGroupedBackground.resolveFrom(
                  context,
                )
              : colorScheme.surfaceContainerLow,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: isIos
                ? CupertinoColors.separator.resolveFrom(context)
                : colorScheme.outlineVariant.withValues(alpha: 0.5),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              title,
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            const SizedBox(height: 8),
            ...children,
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          'Review Ledger Setup',
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 6),
        Text(
          'Confirm your business details, accounts, and opening balances before creating the workspace.',
          style: TextStyle(
            fontSize: 14,
            color: isIos
                ? CupertinoColors.secondaryLabel
                : colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 20),
        sectionCard('Business Details', [
          Text('Name: ${_nameCtrl.text.trim()}'),
          Text('Currency: $_currencyCode'),
        ]),
        sectionCard('Cash & Bank Accounts', [
          Text(
            '${_ledgerCashNameCtrl.text.trim().isEmpty ? "Cash in Hand" : _ledgerCashNameCtrl.text.trim()} — ${money(cashCents)}',
          ),
          Text(
            '${_ledgerBankNameCtrl.text.trim().isEmpty ? "Bank Account" : _ledgerBankNameCtrl.text.trim()} — ${money(bankCents)}',
          ),
          for (final extra in _extraLedgerWallets)
            if (extra.name.text.trim().isNotEmpty)
              Text(
                '${extra.name.text.trim()} — ${money(_parseCents(extra.opening.text))}',
              ),
          if (totalOpening > 0) ...[
            const SizedBox(height: 6),
            Text(
              'Opening Balance Equity offset: ${money(totalOpening)}',
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.w600,
                color: isIos ? CupertinoTheme.of(context).primaryColor : colorScheme.primary,
              ),
            ),
          ],
        ]),
        sectionCard('Essential Control Accounts (System-Managed)', const [
          Text(
            'Accounts Receivable, Accounts Payable, Owner\'s Capital, Opening Balance Equity, Retained Earnings, Sales, Purchases / COGS',
            style: TextStyle(fontSize: 13),
          ),
        ]),
        sectionCard('Optional Accounts Selected', [
          if (selectedSuggested.isEmpty)
            const Text('None selected — you can add accounts anytime.')
          else
            for (final s in selectedSuggested)
              Text('${s.name} (${s.type.displayName})'),
        ]),
      ],
    );
  }

  Widget _buildBottomActionBar(bool isIos, bool isDark) {
    final isLastStep = _currentStep == _totalSteps - 1;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
      decoration: BoxDecoration(
        color: isDark ? Colors.black26 : Colors.white,
        border: Border(
          top: BorderSide(color: isDark ? Colors.white12 : Colors.black12),
        ),
      ),
      child: Row(
        children: [
          if (_currentStep > 0)
            Expanded(
              flex: 1,
              child: AdaptiveButton(
                type: AdaptiveButtonType.secondary,
                onPressed: _isSubmitting ? null : _previousStep,
                child: const Text('Back'),
              ),
            )
          else if (!widget.isOnboarding && Navigator.canPop(context))
            Expanded(
              flex: 1,
              child: AdaptiveButton(
                type: AdaptiveButtonType.secondary,
                onPressed: _isSubmitting
                    ? null
                    : () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
            ),
          if (_currentStep > 0 ||
              (!widget.isOnboarding && Navigator.canPop(context)))
            const SizedBox(width: 12),
          Expanded(
            flex: 2,
            child: AdaptiveButton(
              type: AdaptiveButtonType.primary,
              isLoading: _isSubmitting,
              onPressed: _isSubmitting ? null : _nextStep,
              child: Text(
                isLastStep
                    ? (_selectedMode == CompanyMode.ledger
                          ? 'Create Ledger'
                          : 'Create Company')
                    : 'Continue',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
