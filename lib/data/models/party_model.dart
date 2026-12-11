import '../../core/network/sync_codec.dart';

/// Compatibility value carried by existing rows and used to interpret legacy
/// activity. Current entities can post to either trade control account.
enum PartyType {
  customer,
  supplier;

  String get displayName {
    switch (this) {
      case PartyType.customer:
        return 'Customer';
      case PartyType.supplier:
        return 'Supplier';
    }
  }
}

typedef Party = Entity;

class Entity {
  final String id;
  final String name;
  final String phoneNumber;
  final PartyType type;
  final int
  netBalanceInCents; // Positive = Receivable (You will get), Negative = Payable (You owe)
  final String? gstin;
  final String? stateCode;
  final String? address;
  final String? dealerType; // regular, composition, unregistered, consumer
  final DateTime lastUpdated;

  const Entity({
    required this.id,
    required this.name,
    required this.phoneNumber,
    this.type = PartyType.customer,
    required this.netBalanceInCents,
    this.gstin,
    this.stateCode,
    this.address,
    this.dealerType = 'regular',
    required this.lastUpdated,
  });

  bool get isReceivable => netBalanceInCents > 0;
  bool get isPayable => netBalanceInCents < 0;
  bool get isSettled => netBalanceInCents == 0;

  String get balanceLabel {
    if (netBalanceInCents == 0) return "Settled";
    return switch ((type, netBalanceInCents > 0)) {
      (PartyType.customer, true) => "Receivable",
      (PartyType.customer, false) => "Customer advance",
      (PartyType.supplier, true) => "Supplier advance",
      (PartyType.supplier, false) => "Payable",
    };
  }

  Party copyWith({
    String? id,
    String? name,
    String? phoneNumber,
    PartyType? type,
    int? netBalanceInCents,
    String? gstin,
    String? stateCode,
    String? address,
    String? dealerType,
    DateTime? lastUpdated,
  }) {
    return Party(
      id: id ?? this.id,
      name: name ?? this.name,
      phoneNumber: phoneNumber ?? this.phoneNumber,
      type: type ?? this.type,
      netBalanceInCents: netBalanceInCents ?? this.netBalanceInCents,
      gstin: gstin ?? this.gstin,
      stateCode: stateCode ?? this.stateCode,
      address: address ?? this.address,
      dealerType: dealerType ?? this.dealerType,
      lastUpdated: lastUpdated ?? this.lastUpdated,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'name': name,
      'phoneNumber': phoneNumber,
      'type': type.name,
      'netBalanceInCents': netBalanceInCents,
      'gstin': gstin,
      'stateCode': stateCode,
      'address': address,
      'dealerType': dealerType,
      'lastUpdated': encodeTime(lastUpdated),
    };
  }

  factory Entity.fromMap(Map<String, dynamic> map) {
    return Party(
      id: map['id'] as String,
      name: map['name'] as String,
      phoneNumber: (map['phoneNumber'] ?? map['phone_number'] ?? '') as String,
      type: PartyType.values.byName(map['type'] as String),
      netBalanceInCents:
          (map['netBalanceInCents'] as int?) ??
          (map['net_balance_in_cents'] as int?) ??
          0,
      gstin: map['gstin'] as String?,
      stateCode: (map['stateCode'] ?? map['state_code']) as String?,
      address: map['address'] as String?,
      dealerType:
          (map['dealerType'] ?? map['dealer_type'] as String?) ?? 'regular',
      lastUpdated: decodeTime(map['lastUpdated'] ?? map['last_updated']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is Party &&
        other.id == id &&
        other.name == name &&
        other.phoneNumber == phoneNumber &&
        other.type == type &&
        other.netBalanceInCents == netBalanceInCents &&
        other.gstin == gstin &&
        other.stateCode == stateCode &&
        other.address == address &&
        other.dealerType == dealerType &&
        other.lastUpdated == lastUpdated;
  }

  @override
  int get hashCode => Object.hash(
    id,
    name,
    phoneNumber,
    type,
    netBalanceInCents,
    gstin,
    stateCode,
    address,
    dealerType,
    lastUpdated,
  );
}
