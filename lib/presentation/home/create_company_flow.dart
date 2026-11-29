import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../core/modules/module_catalog.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../data/models/account_model.dart';
import '../../data/models/company_model.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/ledger_creation_provider.dart';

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

  final List<String> _commonCurrencies = const [
    'INR',
    'USD',
    'EUR',
    'GBP',
    'AED',
    'SGD',
    'CAD',
    'AUD',
  ];

  @override
  void dispose() {
    _nameCtrl.dispose();
    _legalNameCtrl.dispose();
    _cashOpeningCtrl.dispose();
    _bankOpeningCtrl.dispose();
    super.dispose();
  }

  int get _totalSteps => _selectedMode == CompanyMode.expenseTracker ? 3 : 2;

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
      final companyId = const Uuid().v4();
      final currentUid = ref.read(activeUserIdProvider);
      final uuidRegex = RegExp(
        r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
      );
      final resolvedOwnerId = uuidRegex.hasMatch(currentUid)
          ? currentUid
          : null;

      final newCompany = Company(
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

      await ref
          .read(companyControllerProvider.notifier)
          .addCompany(
            newCompany,
            initialWalletBalancesInCents: initialWalletBalancesInCents,
          );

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

  Widget _buildCurrentStep(bool isIos, bool isDark) {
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
          children: _commonCurrencies.map((curr) {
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
              child: Text(isLastStep ? 'Create Company' : 'Continue'),
            ),
          ),
        ],
      ),
    );
  }
}
