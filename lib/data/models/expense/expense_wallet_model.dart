import 'package:flutter/foundation.dart';

import '../account_model.dart' show AccountType;

enum ExpenseWalletType {
  cash('Cash', 'cash'),
  debitCard('Debit Card', 'debit_card'),
  creditCard('Credit Card', 'credit_card', AccountType.liability),
  bank('Bank Account', 'bank'),
  liabilityCard('Liability Card', 'liability_card', AccountType.liability),
  digitalWallet('Digital Wallet', 'digital_wallet'),
  savings('Savings', 'savings');

  const ExpenseWalletType(
    this.label,
    this.dbValue, [
    this.accountType = AccountType.asset,
  ]);

  final String label;
  final String dbValue;
  final AccountType accountType;
  bool get isLiability => accountType == AccountType.liability;

  static const selectable = [cash, debitCard, creditCard, bank, liabilityCard];

  static ExpenseWalletType fromString(String val) {
    final normalized = val.toLowerCase().trim().replaceAll('_', '');
    return values.firstWhere(
      (type) => type.name.toLowerCase() == normalized,
      orElse: () => cash,
    );
  }

  String toDbValue() => dbValue;
}

@immutable
class ExpenseWalletModel {
  final String id;
  final String profileId;
  final String name;
  final ExpenseWalletType walletType;
  final String currencyCode;
  final int startingBalanceInCents;
  final int currentBalanceInCents;
  final String? colorHex;
  final String? iconName;
  final bool isArchived;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isDeleted;

  const ExpenseWalletModel({
    required this.id,
    required this.profileId,
    required this.name,
    this.walletType = ExpenseWalletType.cash,
    this.currencyCode = 'INR',
    this.startingBalanceInCents = 0,
    this.currentBalanceInCents = 0,
    this.colorHex,
    this.iconName,
    this.isArchived = false,
    required this.createdAt,
    required this.updatedAt,
    this.isDeleted = false,
  });

  double get currentBalance => currentBalanceInCents / 100.0;
  double get startingBalance => startingBalanceInCents / 100.0;

  ExpenseWalletModel copyWith({
    String? id,
    String? profileId,
    String? name,
    ExpenseWalletType? walletType,
    String? currencyCode,
    int? startingBalanceInCents,
    int? currentBalanceInCents,
    String? colorHex,
    String? iconName,
    bool? isArchived,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isDeleted,
  }) {
    return ExpenseWalletModel(
      id: id ?? this.id,
      profileId: profileId ?? this.profileId,
      name: name ?? this.name,
      walletType: walletType ?? this.walletType,
      currencyCode: currencyCode ?? this.currencyCode,
      startingBalanceInCents:
          startingBalanceInCents ?? this.startingBalanceInCents,
      currentBalanceInCents:
          currentBalanceInCents ?? this.currentBalanceInCents,
      colorHex: colorHex ?? this.colorHex,
      iconName: iconName ?? this.iconName,
      isArchived: isArchived ?? this.isArchived,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }
}
