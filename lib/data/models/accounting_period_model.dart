enum AccountingPeriodStatus {
  open,
  closed,
  locked;

  static AccountingPeriodStatus fromName(String? value) {
    switch (value?.toLowerCase().trim()) {
      case 'closed':
        return AccountingPeriodStatus.closed;
      case 'locked':
        return AccountingPeriodStatus.locked;
      case 'open':
      default:
        return AccountingPeriodStatus.open;
    }
  }

  bool get blocksPosting => this != AccountingPeriodStatus.open;
}

class AccountingPeriod {
  final String id;
  final String companyId;
  final String name;
  final DateTime startDate;
  final DateTime endDate;
  final AccountingPeriodStatus status;
  final String? closedBy;
  final DateTime? closedAt;
  final String? createdBy;
  final String? modifiedBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final bool isDeleted;

  const AccountingPeriod({
    required this.id,
    required this.companyId,
    required this.name,
    required this.startDate,
    required this.endDate,
    this.status = AccountingPeriodStatus.open,
    this.closedBy,
    this.closedAt,
    this.createdBy,
    this.modifiedBy,
    required this.createdAt,
    required this.updatedAt,
    this.isDeleted = false,
  });

  bool containsDate(DateTime date) {
    final target = DateTime(date.year, date.month, date.day);
    final start = DateTime(startDate.year, startDate.month, startDate.day);
    final end = DateTime(endDate.year, endDate.month, endDate.day);
    return !target.isBefore(start) && !target.isAfter(end);
  }

  AccountingPeriod copyWith({
    String? id,
    String? companyId,
    String? name,
    DateTime? startDate,
    DateTime? endDate,
    AccountingPeriodStatus? status,
    String? closedBy,
    DateTime? closedAt,
    String? createdBy,
    String? modifiedBy,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? isDeleted,
  }) {
    return AccountingPeriod(
      id: id ?? this.id,
      companyId: companyId ?? this.companyId,
      name: name ?? this.name,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      status: status ?? this.status,
      closedBy: closedBy ?? this.closedBy,
      closedAt: closedAt ?? this.closedAt,
      createdBy: createdBy ?? this.createdBy,
      modifiedBy: modifiedBy ?? this.modifiedBy,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      isDeleted: isDeleted ?? this.isDeleted,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'companyId': companyId,
        'name': name,
        'startDate': startDate.toIso8601String(),
        'endDate': endDate.toIso8601String(),
        'status': status.name,
        'closedBy': closedBy,
        'closedAt': closedAt?.toIso8601String(),
        'createdBy': createdBy,
        'modifiedBy': modifiedBy,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'isDeleted': isDeleted,
      };
}

class ClosedPeriodException implements Exception {
  final String message;
  final DateTime? transactionDate;
  final String? periodName;

  const ClosedPeriodException(
    this.message, {
    this.transactionDate,
    this.periodName,
  });

  @override
  String toString() => 'ClosedPeriodException: $message';
}

