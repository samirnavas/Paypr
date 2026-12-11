import 'dart:convert';
import '../../core/network/sync_codec.dart';

enum AccountType {
  asset,
  liability,
  equity,
  income,
  expense;

  String get displayName {
    switch (this) {
      case AccountType.asset:
        return 'Asset';
      case AccountType.liability:
        return 'Liability';
      case AccountType.equity:
        return 'Equity';
      case AccountType.income:
        return 'Income';
      case AccountType.expense:
        return 'Expense';
    }
  }

  /// Normal balance: Assets and Expenses increase with Debit.
  /// Liabilities, Equity, and Income increase with Credit.
  bool get isDebitNormal =>
      this == AccountType.asset || this == AccountType.expense;
}

enum MonetaryAccountGroup { cash, bank, digitalWallet }

class AccountModel {
  final String id;
  final String companyId;
  final String code;
  final String name;
  final AccountType type;
  final String kind;
  final String? walletType;
  final String? parentAccountId;
  final bool isSystem;
  final bool isActive;
  final bool isDeleted;
  final String? description;
  final String? iconName;
  final int currentBalanceInCents;
  final DateTime createdAt;
  final DateTime updatedAt;

  const AccountModel({
    required this.id,
    required this.companyId,
    required this.code,
    required this.name,
    required this.type,
    this.kind = 'system',
    this.walletType,
    this.parentAccountId,
    this.isSystem = false,
    this.isActive = true,
    this.isDeleted = false,
    this.description,
    this.iconName,
    this.currentBalanceInCents = 0,
    required this.createdAt,
    required this.updatedAt,
  });

  bool get isCashOrBank => isMonetaryAsset;

  /// True for liquid monetary asset accounts (Cash, Bank, Digital Wallets),
  /// classified strictly by accounting subtype/code/kind rather than name.
  bool get isMonetaryAsset {
    if (type != AccountType.asset) return false;
    if (id == '${companyId}_${DefaultAccounts.arId}' ||
        id == '${companyId}_${DefaultAccounts.inventoryId}' ||
        DefaultAccounts.isOptionalSystemAccount(companyId, id)) {
      return false;
    }
    if (kind == 'wallet') return true;
    final parsedCode = int.tryParse(code.trim());
    return parsedCode != null && parsedCode >= 1000 && parsedCode <= 1099;
  }

  /// True if this monetary account is marked as restricted funds.
  bool get isRestrictedFunds =>
      walletType?.toLowerCase() == 'restricted';

  /// Classifies a monetary asset account into Cash, Bank, or Digital Wallets
  /// strictly using its accounting subtype (`walletType`, `id`, `code`).
  MonetaryAccountGroup get monetaryGroup {
    final wt = walletType?.toLowerCase();
    if (wt == 'cash' ||
        id == '${companyId}_${DefaultAccounts.cashId}' ||
        (wt == null && code.trim() == '1000')) {
      return MonetaryAccountGroup.cash;
    }
    if (wt == 'digital_wallet' ||
        wt == 'upi' ||
        wt == 'wallet' ||
        wt == 'digitalwallet' ||
        wt == 'mobile_wallet' ||
        wt == 'e_wallet') {
      return MonetaryAccountGroup.digitalWallet;
    }
    return MonetaryAccountGroup.bank;
  }

  AccountModel copyWith({
    String? id,
    String? companyId,
    String? code,
    String? name,
    AccountType? type,
    String? kind,
    String? walletType,
    String? parentAccountId,
    bool? isSystem,
    bool? isActive,
    bool? isDeleted,
    String? description,
    String? iconName,
    int? currentBalanceInCents,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return AccountModel(
      id: id ?? this.id,
      companyId: companyId ?? this.companyId,
      code: code ?? this.code,
      name: name ?? this.name,
      type: type ?? this.type,
      kind: kind ?? this.kind,
      walletType: walletType ?? this.walletType,
      parentAccountId: parentAccountId ?? this.parentAccountId,
      isSystem: isSystem ?? this.isSystem,
      isActive: isActive ?? this.isActive,
      isDeleted: isDeleted ?? this.isDeleted,
      description: description ?? this.description,
      iconName: iconName ?? this.iconName,
      currentBalanceInCents:
          currentBalanceInCents ?? this.currentBalanceInCents,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'companyId': companyId,
      'code': code,
      'name': name,
      'type': type.name,
      'kind': kind,
      if (walletType != null) 'walletType': walletType,
      'parentAccountId': parentAccountId,
      'isSystem': isSystem,
      'isActive': isActive,
      'isDeleted': isDeleted,
      'description': description,
      if (iconName != null) 'iconName': iconName,
      'currentBalanceInCents': currentBalanceInCents,
      'createdAt': encodeTime(createdAt),
      'updatedAt': encodeTime(updatedAt),
    };
  }

  factory AccountModel.fromMap(Map<String, dynamic> map) {
    return AccountModel(
      id: map['id'] as String,
      companyId: map['companyId'] as String? ?? 'cmp_default',
      code: map['code'] as String,
      name: map['name'] as String,
      type: AccountType.values.firstWhere(
        (e) => e.name.toLowerCase() == (map['type'] as String).toLowerCase(),
        orElse: () => AccountType.asset,
      ),
      kind: map['kind'] as String? ?? 'system',
      walletType: map['walletType'] as String?,
      parentAccountId: map['parentAccountId'] as String?,
      isSystem: (map['isSystem'] as bool?) ?? false,
      isActive: (map['isActive'] as bool?) ?? true,
      isDeleted:
          (map['isDeleted'] as bool?) ?? (map['is_deleted'] as bool?) ?? false,
      description: map['description'] as String?,
      iconName: map['iconName'] as String?,
      currentBalanceInCents: (map['currentBalanceInCents'] as int?) ?? 0,
      createdAt: decodeTime(map['createdAt'] ?? map['created_at']),
      updatedAt: decodeTime(map['updatedAt'] ?? map['updated_at']),
    );
  }

  String toJson() => jsonEncode(toMap());
  factory AccountModel.fromJson(String source) =>
      AccountModel.fromMap(jsonDecode(source) as Map<String, dynamic>);
}

/// System-defined core chart of accounts constants and factory
class DefaultAccounts {
  // Account IDs
  static const String cashId = 'acc_cash';
  static const String bankId = 'acc_bank';
  static const String arId = 'acc_ar';
  static const String inventoryId = 'acc_inventory';
  static const String inputGstId = 'acc_input_gst';
  static const String inputCgstId = 'acc_input_cgst';
  static const String inputSgstId = 'acc_input_sgst';
  static const String inputIgstId = 'acc_input_igst';

  static const String apId = 'acc_ap';
  static const String outputGstId = 'acc_output_gst';
  static const String outputCgstId = 'acc_output_cgst';
  static const String outputSgstId = 'acc_output_sgst';
  static const String outputIgstId = 'acc_output_igst';

  static const String capitalId = 'acc_capital';
  static const String openingBalanceEquityId = 'acc_opening_balance_equity';
  static const String retainedEarningsId = 'acc_retained_earnings';

  static const String salesId = 'acc_sales';
  static const String otherIncomeId = 'acc_other_income';

  static const String purchasesCogsId = 'acc_purchases_cogs';
  static const String directExpensesId = 'acc_direct_expenses';
  static const String indirectExpensesId = 'acc_indirect_expenses';

  static List<AccountModel> getEssentialAccounts(String companyId) => [
    for (final account in getDefaultAccounts(companyId))
      if (!isOptionalSystemAccount(companyId, account.id)) account,
  ];

  static bool isOptionalSystemAccount(String companyId, String accountId) => [
    inventoryId,
    inputGstId,
    inputCgstId,
    inputSgstId,
    inputIgstId,
    outputGstId,
    outputCgstId,
    outputSgstId,
    outputIgstId,
    otherIncomeId,
    directExpensesId,
    indirectExpensesId,
  ].any((id) => accountId == "${companyId}_$id");

  /// Canonical numeric code range for each [AccountType].
  static ({int min, int max}) codeRangeFor(AccountType type) => switch (type) {
    AccountType.asset => (min: 1000, max: 1999),
    AccountType.liability => (min: 2000, max: 2999),
    AccountType.equity => (min: 3000, max: 3999),
    AccountType.income => (min: 4000, max: 4999),
    AccountType.expense => (min: 5000, max: 5999),
  };

  /// Returns true when [code] is a valid integer within [type]'s code range.
  static bool isValidCodeForType(String code, AccountType type) {
    final parsed = int.tryParse(code.trim());
    if (parsed == null) return false;
    final range = codeRangeFor(type);
    return parsed >= range.min && parsed <= range.max;
  }

  /// Category-specific sub-type presets for guided account creation.
  static List<AccountSubTypeOption> subTypesFor(AccountType type) {
    return switch (type) {
      AccountType.asset => const [
        AccountSubTypeOption(
          id: 'cash',
          label: 'Cash',
          kind: 'wallet',
          codeStart: 1000,
          codeEnd: 1099,
        ),
        AccountSubTypeOption(
          id: 'bank',
          label: 'Bank Account',
          kind: 'wallet',
          codeStart: 1010,
          codeEnd: 1099,
        ),
        AccountSubTypeOption(
          id: 'digital_wallet',
          label: 'Digital Wallet / UPI',
          kind: 'wallet',
          codeStart: 1050,
          codeEnd: 1099,
        ),
        AccountSubTypeOption(
          id: 'current_asset',
          label: 'Current Asset',
          kind: 'standard',
          codeStart: 1400,
          codeEnd: 1699,
        ),
        AccountSubTypeOption(
          id: 'fixed_asset',
          label: 'Fixed Asset',
          kind: 'standard',
          codeStart: 1700,
          codeEnd: 1999,
        ),
      ],
      AccountType.liability => const [
        AccountSubTypeOption(
          id: 'current_liability',
          label: 'Current Liability',
          kind: 'standard',
          codeStart: 2200,
          codeEnd: 2499,
        ),
        AccountSubTypeOption(
          id: 'loan',
          label: 'Loan / Long-Term Liability',
          kind: 'standard',
          codeStart: 2500,
          codeEnd: 2799,
        ),
        AccountSubTypeOption(
          id: 'tax_payable',
          label: 'Tax / Statutory Payable',
          kind: 'standard',
          codeStart: 2800,
          codeEnd: 2999,
        ),
      ],
      AccountType.equity => const [
        AccountSubTypeOption(
          id: 'capital',
          label: "Owner's Capital / Drawings",
          kind: 'standard',
          codeStart: 3300,
          codeEnd: 3599,
        ),
        AccountSubTypeOption(
          id: 'reserves',
          label: 'Reserves & Surplus',
          kind: 'standard',
          codeStart: 3600,
          codeEnd: 3999,
        ),
      ],
      AccountType.income => const [
        AccountSubTypeOption(
          id: 'operating_income',
          label: 'Operating Revenue',
          kind: 'standard',
          codeStart: 4010,
          codeEnd: 4099,
        ),
        AccountSubTypeOption(
          id: 'other_income',
          label: 'Other Income',
          kind: 'standard',
          codeStart: 4100,
          codeEnd: 4999,
        ),
      ],
      AccountType.expense => const [
        AccountSubTypeOption(
          id: 'direct_expense',
          label: 'Direct Expense / COGS',
          kind: 'standard',
          codeStart: 5100,
          codeEnd: 5199,
        ),
        AccountSubTypeOption(
          id: 'operating_expense',
          label: 'Operating / Indirect Expense',
          kind: 'standard',
          codeStart: 5200,
          codeEnd: 5999,
        ),
      ],
    };
  }

  /// Suggests the next unused numeric account code for [type] and optional [subType].
  static String suggestNextCode(
    AccountType type,
    List<AccountModel> existing, {
    AccountSubTypeOption? subType,
  }) {
    final option = subType ?? subTypesFor(type).first;
    final used = existing
        .map((a) => int.tryParse(a.code.trim()))
        .whereType<int>()
        .toSet();
    var candidate = option.codeStart;
    while (used.contains(candidate) && candidate <= option.codeEnd) {
      candidate += 10;
    }
    if (!used.contains(candidate)) return candidate.toString();
    candidate = option.codeStart;
    while (used.contains(candidate)) {
      candidate += 1;
    }
    return candidate.toString();
  }

  /// Optional suggested income and expense accounts offered during Ledger setup.
  static const List<SuggestedLedgerAccount> suggestedSetupAccounts = [
    SuggestedLedgerAccount(
      key: 'service_income',
      code: '4110',
      name: 'Service & Consulting Income',
      type: AccountType.income,
      description: 'Revenue from services or consulting',
    ),
    SuggestedLedgerAccount(
      key: 'other_income',
      code: '4100',
      name: 'Other Income',
      type: AccountType.income,
      description: 'Interest, miscellaneous, or non-operating income',
    ),
    SuggestedLedgerAccount(
      key: 'direct_expenses',
      code: '5100',
      name: 'Direct Expenses',
      type: AccountType.expense,
      description: 'Freight, packaging, or direct job costs',
    ),
    SuggestedLedgerAccount(
      key: 'indirect_expenses',
      code: '5200',
      name: 'Operating Expenses',
      type: AccountType.expense,
      description: 'General administrative and overhead expenses',
    ),
    SuggestedLedgerAccount(
      key: 'rent_utilities',
      code: '5210',
      name: 'Rent & Utilities',
      type: AccountType.expense,
      description: 'Office rent, electricity, internet, and water',
    ),
    SuggestedLedgerAccount(
      key: 'office_supplies',
      code: '5220',
      name: 'Office & Software',
      type: AccountType.expense,
      description: 'Stationery, SaaS subscriptions, and supplies',
    ),
  ];

  static List<AccountModel> getDefaultAccounts(
    String companyId, [
    DateTime? now,
  ]) {
    final timestamp = now ?? DateTime.now();
    return [
      // --- ASSETS (1000-1999) ---
      AccountModel(
        id: '${companyId}_$cashId',
        companyId: companyId,
        code: '1000',
        name: 'Cash in Hand',
        type: AccountType.asset,
        isSystem: true,
        description: 'Physical cash on hand',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$bankId',
        companyId: companyId,
        code: '1010',
        name: 'Bank Account',
        type: AccountType.asset,
        isSystem: true,
        description: 'Primary operating bank account',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$arId',
        companyId: companyId,
        code: '1100',
        name: 'Accounts Receivable (Sundry Debtors)',
        type: AccountType.asset,
        isSystem: true,
        description: 'Customer balances owed from credit sales',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$inventoryId',
        companyId: companyId,
        code: '1200',
        name: 'Inventory Asset (Stock-in-Hand)',
        type: AccountType.asset,
        isSystem: true,
        description: 'Total value of merchandise inventory on hand',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$inputGstId',
        companyId: companyId,
        code: '1300',
        name: 'Input GST (Input Tax Credit)',
        type: AccountType.asset,
        isSystem: true,
        description: 'GST paid on purchases eligible for input tax credit',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$inputCgstId',
        companyId: companyId,
        code: '1310',
        name: 'Input CGST',
        type: AccountType.asset,
        parentAccountId: '${companyId}_$inputGstId',
        isSystem: true,
        description: 'Central GST tax credit paid on purchases',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$inputSgstId',
        companyId: companyId,
        code: '1320',
        name: 'Input SGST',
        type: AccountType.asset,
        parentAccountId: '${companyId}_$inputGstId',
        isSystem: true,
        description: 'State GST tax credit paid on purchases',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$inputIgstId',
        companyId: companyId,
        code: '1330',
        name: 'Input IGST',
        type: AccountType.asset,
        parentAccountId: '${companyId}_$inputGstId',
        isSystem: true,
        description: 'Integrated GST tax credit paid on interstate purchases',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),

      // --- LIABILITIES (2000-2999) ---
      AccountModel(
        id: '${companyId}_$apId',
        companyId: companyId,
        code: '2000',
        name: 'Accounts Payable (Sundry Creditors)',
        type: AccountType.liability,
        isSystem: true,
        description: 'Amounts owed to suppliers for credit purchases',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$outputGstId',
        companyId: companyId,
        code: '2100',
        name: 'Output GST (Tax Payable)',
        type: AccountType.liability,
        isSystem: true,
        description: 'GST collected on sales payable to tax authority',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$outputCgstId',
        companyId: companyId,
        code: '2110',
        name: 'Output CGST',
        type: AccountType.liability,
        parentAccountId: '${companyId}_$outputGstId',
        isSystem: true,
        description: 'Central GST collected on sales',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$outputSgstId',
        companyId: companyId,
        code: '2120',
        name: 'Output SGST',
        type: AccountType.liability,
        parentAccountId: '${companyId}_$outputGstId',
        isSystem: true,
        description: 'State GST collected on sales',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$outputIgstId',
        companyId: companyId,
        code: '2130',
        name: 'Output IGST',
        type: AccountType.liability,
        parentAccountId: '${companyId}_$outputGstId',
        isSystem: true,
        description: 'Integrated GST collected on interstate sales',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),

      // --- EQUITY (3000-3999) ---
      AccountModel(
        id: '${companyId}_$capitalId',
        companyId: companyId,
        code: '3000',
        name: "Owner's Capital Account",
        type: AccountType.equity,
        isSystem: true,
        description: 'Owner equity investment and contributed capital',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$openingBalanceEquityId',
        companyId: companyId,
        code: '3100',
        name: 'Opening Balance Equity',
        type: AccountType.equity,
        isSystem: true,
        description: 'Balancing account for historical opening balances',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$retainedEarningsId',
        companyId: companyId,
        code: '3200',
        name: 'Retained Earnings',
        type: AccountType.equity,
        isSystem: true,
        description: 'Accumulated profits and earnings from operations',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),

      // --- INCOME / REVENUE (4000-4999) ---
      AccountModel(
        id: '${companyId}_$salesId',
        companyId: companyId,
        code: '4000',
        name: 'Sales Revenue',
        type: AccountType.income,
        isSystem: true,
        description: 'Gross operating revenue from goods and services sold',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$otherIncomeId',
        companyId: companyId,
        code: '4100',
        name: 'Other Income',
        type: AccountType.income,
        isSystem: true,
        description: 'Non-operating income, discounts received, interest',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),

      // --- EXPENSES (5000-5999) ---
      AccountModel(
        id: '${companyId}_$purchasesCogsId',
        companyId: companyId,
        code: '5000',
        name: 'Purchases / Cost of Goods Sold (COGS)',
        type: AccountType.expense,
        isSystem: true,
        description: 'Direct cost of goods purchased or manufactured for sale',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$directExpensesId',
        companyId: companyId,
        code: '5100',
        name: 'Direct Expenses (Freight, Packaging, Wages)',
        type: AccountType.expense,
        isSystem: true,
        description: 'Direct production and inbound shipping costs',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$indirectExpensesId',
        companyId: companyId,
        code: '5200',
        name: 'Operating & Administrative Expenses',
        type: AccountType.expense,
        isSystem: true,
        description:
            'General overhead, rent, electricity, office and admin costs',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
    ];
  }
}

/// Expense tracker default chart of accounts (wallets, expense categories, income categories, equity).
class ExpenseTrackerDefaults {
  // Wallet IDs (Asset)
  static const String walletCashId = 'acc_cash';
  static const String walletBankId = 'acc_bank';

  // Equity IDs
  static const String openingBalanceEquityId = 'acc_opening_balance_equity';
  static const String retainedEarningsId = 'acc_retained_earnings';

  // Income category IDs
  static const String salaryId = 'acc_income_salary';
  static const String otherIncomeId = 'acc_income_other';

  // Expense category IDs
  static const String foodDiningId = 'acc_exp_food_dining';
  static const String groceriesId = 'acc_exp_groceries';
  static const String transportId = 'acc_exp_transport';
  static const String housingRentId = 'acc_exp_housing_rent';
  static const String utilitiesId = 'acc_exp_utilities';
  static const String shoppingId = 'acc_exp_shopping';
  static const String healthId = 'acc_exp_health';
  static const String entertainmentId = 'acc_exp_entertainment';
  static const String educationId = 'acc_exp_education';
  static const String travelId = 'acc_exp_travel';
  static const String otherExpensesId = 'acc_exp_other';

  static List<AccountModel> getDefaultAccounts(
    String companyId, {
    Map<String, int>? initialWalletBalancesInCents,
    DateTime? now,
  }) {
    final timestamp = now ?? DateTime.now();

    final cashBalance =
        initialWalletBalancesInCents?[walletCashId] ??
        initialWalletBalancesInCents?['${companyId}_$walletCashId'] ??
        initialWalletBalancesInCents?['cash'] ??
        0;

    final bankBalance =
        initialWalletBalancesInCents?[walletBankId] ??
        initialWalletBalancesInCents?['${companyId}_$walletBankId'] ??
        initialWalletBalancesInCents?['bank'] ??
        0;

    final totalOpeningEquity = cashBalance + bankBalance;

    return [
      // --- WALLETS (ASSET: 1000-1099) ---
      AccountModel(
        id: '${companyId}_$walletCashId',
        companyId: companyId,
        code: '1000',
        name: 'Cash',
        type: AccountType.asset,
        kind: 'wallet',
        isSystem: true,
        currentBalanceInCents: cashBalance,
        description: 'Cash in wallet',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$walletBankId',
        companyId: companyId,
        code: '1010',
        name: 'Bank Account',
        type: AccountType.asset,
        kind: 'wallet',
        isSystem: true,
        currentBalanceInCents: bankBalance,
        description: 'Primary operating bank account wallet',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),

      // --- EQUITY (3000-3299) ---
      AccountModel(
        id: '${companyId}_$openingBalanceEquityId',
        companyId: companyId,
        code: '3100',
        name: 'Opening Balance Equity',
        type: AccountType.equity,
        isSystem: true,
        currentBalanceInCents: totalOpeningEquity,
        description: 'Balancing account for historical opening wallet balances',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$retainedEarningsId',
        companyId: companyId,
        code: '3200',
        name: 'Retained Earnings',
        type: AccountType.equity,
        isSystem: true,
        description: 'Accumulated surplus or deficit from expenses and income',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),

      // --- INCOME CATEGORIES (4000-4999) ---
      AccountModel(
        id: '${companyId}_$salaryId',
        companyId: companyId,
        code: '4000',
        name: 'Salary',
        type: AccountType.income,
        isSystem: true,
        description: 'Primary salary and wage income',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$otherIncomeId',
        companyId: companyId,
        code: '4100',
        name: 'Other Income',
        type: AccountType.income,
        isSystem: true,
        description: 'Secondary income, gifts, returns, dividends',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),

      // --- EXPENSE CATEGORIES (5000-5999) ---
      AccountModel(
        id: '${companyId}_$foodDiningId',
        companyId: companyId,
        code: '5000',
        name: 'Food & Dining',
        type: AccountType.expense,
        isSystem: true,
        description: 'Restaurants, cafes, take-out, coffee',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$groceriesId',
        companyId: companyId,
        code: '5010',
        name: 'Groceries',
        type: AccountType.expense,
        isSystem: true,
        description: 'Supermarket, vegetables, daily household supplies',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$transportId',
        companyId: companyId,
        code: '5020',
        name: 'Transport',
        type: AccountType.expense,
        isSystem: true,
        description: 'Fuel, cabs, public transit, parking, toll',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$housingRentId',
        companyId: companyId,
        code: '5030',
        name: 'Housing/Rent',
        type: AccountType.expense,
        isSystem: true,
        description: 'House rent, maintenance, home repairs',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$utilitiesId',
        companyId: companyId,
        code: '5040',
        name: 'Utilities',
        type: AccountType.expense,
        isSystem: true,
        description: 'Electricity, water, gas, broadband, phone recharge',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$shoppingId',
        companyId: companyId,
        code: '5050',
        name: 'Shopping',
        type: AccountType.expense,
        isSystem: true,
        description: 'Clothing, gadgets, personal care items',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$healthId',
        companyId: companyId,
        code: '5060',
        name: 'Health',
        type: AccountType.expense,
        isSystem: true,
        description: 'Doctor consultation, medicines, fitness, hospital bills',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$entertainmentId',
        companyId: companyId,
        code: '5070',
        name: 'Entertainment',
        type: AccountType.expense,
        isSystem: true,
        description: 'Movies, streaming services, concerts, gaming',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$educationId',
        companyId: companyId,
        code: '5080',
        name: 'Education',
        type: AccountType.expense,
        isSystem: true,
        description: 'Tuition fees, books, online courses, subscriptions',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$travelId',
        companyId: companyId,
        code: '5090',
        name: 'Travel',
        type: AccountType.expense,
        isSystem: true,
        description: 'Vacations, flight/train tickets, hotels',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
      AccountModel(
        id: '${companyId}_$otherExpensesId',
        companyId: companyId,
        code: '5100',
        name: 'Other Expenses',
        type: AccountType.expense,
        isSystem: true,
        description: 'Miscellaneous uncategorized expenses',
        createdAt: timestamp,
        updatedAt: timestamp,
      ),
    ];
  }
}

class AccountSubTypeOption {
  final String id;
  final String label;
  final String kind;
  final int codeStart;
  final int codeEnd;

  const AccountSubTypeOption({
    required this.id,
    required this.label,
    required this.kind,
    required this.codeStart,
    required this.codeEnd,
  });
}

class SuggestedLedgerAccount {
  final String key;
  final String code;
  final String name;
  final AccountType type;
  final String description;

  const SuggestedLedgerAccount({
    required this.key,
    required this.code,
    required this.name,
    required this.type,
    required this.description,
  });
}
