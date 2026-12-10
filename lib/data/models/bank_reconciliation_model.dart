enum BankStatementStatus {
  draft,
  inProgress,
  reconciled;

  static BankStatementStatus fromName(String? value) {
    switch (value?.toLowerCase().trim()) {
      case 'inprogress':
      case 'in_progress':
        return BankStatementStatus.inProgress;
      case 'reconciled':
        return BankStatementStatus.reconciled;
      case 'draft':
      default:
        return BankStatementStatus.draft;
    }
  }
}

enum BankLineMatchStatus {
  unmatched,
  matched,
  adjusted,
  reconciled;

  static BankLineMatchStatus fromName(String? value) {
    switch (value?.toLowerCase().trim()) {
      case 'matched':
        return BankLineMatchStatus.matched;
      case 'adjusted':
        return BankLineMatchStatus.adjusted;
      case 'reconciled':
        return BankLineMatchStatus.reconciled;
      case 'unmatched':
      default:
        return BankLineMatchStatus.unmatched;
    }
  }
}

class BankStatement {
  final String id;
  final String companyId;
  final String bankAccountId;
  final String statementName;
  final DateTime startDate;
  final DateTime endDate;
  final int openingBalanceInCents;
  final int closingBalanceInCents;
  final BankStatementStatus status;
  final String? reconciledBy;
  final DateTime? reconciledAt;
  final String? createdBy;
  final String? modifiedBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isDeleted;

  const BankStatement({
    required this.id,
    required this.companyId,
    required this.bankAccountId,
    required this.statementName,
    required this.startDate,
    required this.endDate,
    this.openingBalanceInCents = 0,
    this.closingBalanceInCents = 0,
    this.status = BankStatementStatus.draft,
    this.reconciledBy,
    this.reconciledAt,
    this.createdBy,
    this.modifiedBy,
    required this.createdAt,
    required this.updatedAt,
    this.isDeleted = false,
  });

  BankStatement copyWith({
    String? id,
    String? companyId,
    String? bankAccountId,
    String? statementName,
    DateTime? startDate,
    DateTime? endDate,
    int? openingBalanceInCents,
    int? closingBalanceInCents,
    BankStatementStatus? status,
    String? reconciledBy,
    DateTime? reconciledAt,
    String? createdBy,
    String? modifiedBy,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isDeleted,
  }) {
    return BankStatement(
      id: id ?? this.id,
      companyId: companyId ?? this.companyId,
      bankAccountId: bankAccountId ?? this.bankAccountId,
      statementName: statementName ?? this.statementName,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      openingBalanceInCents:
          openingBalanceInCents ?? this.openingBalanceInCents,
      closingBalanceInCents:
          closingBalanceInCents ?? this.closingBalanceInCents,
      status: status ?? this.status,
      reconciledBy: reconciledBy ?? this.reconciledBy,
      reconciledAt: reconciledAt ?? this.reconciledAt,
      createdBy: createdBy ?? this.createdBy,
      modifiedBy: modifiedBy ?? this.modifiedBy,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }
}

class BankStatementLine {
  final String id;
  final String companyId;
  final String statementId;
  final DateTime transactionDate;
  final String description;
  final String? referenceNumber;
  final int debitInCents; // Withdrawal from bank
  final int creditInCents; // Deposit into bank
  final int? balanceInCents;
  final BankLineMatchStatus matchStatus;
  final String? matchedJournalId;
  final String? matchedJournalLineId;
  final String? matchedVoucherId;
  final String? adjustmentJournalId;
  final String? notes;
  final String? createdBy;
  final String? modifiedBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isDeleted;

  const BankStatementLine({
    required this.id,
    required this.companyId,
    required this.statementId,
    required this.transactionDate,
    required this.description,
    this.referenceNumber,
    this.debitInCents = 0,
    this.creditInCents = 0,
    this.balanceInCents,
    this.matchStatus = BankLineMatchStatus.unmatched,
    this.matchedJournalId,
    this.matchedJournalLineId,
    this.matchedVoucherId,
    this.adjustmentJournalId,
    this.notes,
    this.createdBy,
    this.modifiedBy,
    required this.createdAt,
    required this.updatedAt,
    this.isDeleted = false,
  });

  /// Net effect on bank balance: deposits increase (+), withdrawals decrease (-).
  int get netAmountInCents => creditInCents - debitInCents;

  BankStatementLine copyWith({
    String? id,
    String? companyId,
    String? statementId,
    DateTime? transactionDate,
    String? description,
    String? referenceNumber,
    int? debitInCents,
    int? creditInCents,
    int? balanceInCents,
    BankLineMatchStatus? matchStatus,
    String? matchedJournalId,
    String? matchedJournalLineId,
    String? matchedVoucherId,
    String? adjustmentJournalId,
    String? notes,
    String? createdBy,
    String? modifiedBy,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isDeleted,
    bool clearMatch = false,
  }) {
    return BankStatementLine(
      id: id ?? this.id,
      companyId: companyId ?? this.companyId,
      statementId: statementId ?? this.statementId,
      transactionDate: transactionDate ?? this.transactionDate,
      description: description ?? this.description,
      referenceNumber: referenceNumber ?? this.referenceNumber,
      debitInCents: debitInCents ?? this.debitInCents,
      creditInCents: creditInCents ?? this.creditInCents,
      balanceInCents: balanceInCents ?? this.balanceInCents,
      matchStatus: matchStatus ?? this.matchStatus,
      matchedJournalId:
          clearMatch ? null : (matchedJournalId ?? this.matchedJournalId),
      matchedJournalLineId: clearMatch
          ? null
          : (matchedJournalLineId ?? this.matchedJournalLineId),
      matchedVoucherId:
          clearMatch ? null : (matchedVoucherId ?? this.matchedVoucherId),
      adjustmentJournalId:
          clearMatch ? null : (adjustmentJournalId ?? this.adjustmentJournalId),
      notes: notes ?? this.notes,
      createdBy: createdBy ?? this.createdBy,
      modifiedBy: modifiedBy ?? this.modifiedBy,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }
}

class BookBankEntry {
  final String journalLineId;
  final String journalId;
  final String? voucherId;
  final String journalNumber;
  final DateTime date;
  final String narration;
  final int debitInCents; // Book debit = bank deposit
  final int creditInCents; // Book credit = bank withdrawal
  final bool isMatched;

  const BookBankEntry({
    required this.journalLineId,
    required this.journalId,
    this.voucherId,
    required this.journalNumber,
    required this.date,
    required this.narration,
    required this.debitInCents,
    required this.creditInCents,
    this.isMatched = false,
  });

  int get netAmountInCents => debitInCents - creditInCents;
}

class BankReconciliationSummary {
  final String statementId;
  final int bookBalanceInCents;
  final int statementClosingBalanceInCents;
  final int matchedStatementCount;
  final int unmatchedStatementCount;
  final int adjustedStatementCount;
  final int unmatchedBookDepositsInCents; // Deposits in transit (book debit not on bank)
  final int unmatchedBookWithdrawalsInCents; // Unpresented cheques (book credit not on bank)
  final int unmatchedBankCreditsInCents; // Bank credits not in books
  final int unmatchedBankDebitsInCents; // Bank debits (charges) not in books
  final int reconciledBalanceInCents;
  final int differenceInCents;

  const BankReconciliationSummary({
    required this.statementId,
    required this.bookBalanceInCents,
    required this.statementClosingBalanceInCents,
    required this.matchedStatementCount,
    required this.unmatchedStatementCount,
    required this.adjustedStatementCount,
    required this.unmatchedBookDepositsInCents,
    required this.unmatchedBookWithdrawalsInCents,
    required this.unmatchedBankCreditsInCents,
    required this.unmatchedBankDebitsInCents,
    required this.reconciledBalanceInCents,
    required this.differenceInCents,
  });

  bool get isBalanced =>
      differenceInCents == 0 && unmatchedStatementCount == 0;
}

