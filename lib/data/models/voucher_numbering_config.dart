import 'dart:convert';
import 'voucher_model.dart';

/// Configuration for a single voucher/invoice numbering series.
class VoucherNumberingSeries {
  final String prefix;
  final String separator;
  final int paddingLength;
  final int startingNumber;
  final bool includeFiscalYear;
  final bool resetPerFiscalYear;

  const VoucherNumberingSeries({
    required this.prefix,
    this.separator = '-',
    this.paddingLength = 4,
    this.startingNumber = 1,
    this.includeFiscalYear = false,
    this.resetPerFiscalYear = false,
  });

  factory VoucherNumberingSeries.defaultFor(VoucherType type) {
    return VoucherNumberingSeries(
      prefix: type.prefix,
      separator: '-',
      paddingLength: 4,
      startingNumber: 1,
      includeFiscalYear: false,
      resetPerFiscalYear: false,
    );
  }

  VoucherNumberingSeries copyWith({
    String? prefix,
    String? separator,
    int? paddingLength,
    int? startingNumber,
    bool? includeFiscalYear,
    bool? resetPerFiscalYear,
  }) {
    return VoucherNumberingSeries(
      prefix: prefix ?? this.prefix,
      separator: separator ?? this.separator,
      paddingLength: (paddingLength ?? this.paddingLength).clamp(1, 8),
      startingNumber: (startingNumber ?? this.startingNumber) < 1
          ? 1
          : (startingNumber ?? this.startingNumber),
      includeFiscalYear: includeFiscalYear ?? this.includeFiscalYear,
      resetPerFiscalYear: resetPerFiscalYear ?? this.resetPerFiscalYear,
    );
  }

  /// Formats a sequence number using this series configuration.
  String formatNumber(
    int sequenceNumber, {
    DateTime? date,
    int financialYearStartMonth = 4,
  }) {
    final effectiveSeq =
        sequenceNumber < startingNumber ? startingNumber : sequenceNumber;
    final padded = effectiveSeq.toString().padLeft(paddingLength.clamp(1, 8), '0');
    final cleanPrefix = prefix.trim();
    if (includeFiscalYear && date != null) {
      final fyLabel = fiscalYearCode(date, financialYearStartMonth);
      final sep = separator.isEmpty ? '/' : separator;
      return cleanPrefix.isEmpty
          ? '$fyLabel$sep$padded'
          : '$cleanPrefix$sep$fyLabel$sep$padded';
    }
    return cleanPrefix.isEmpty ? padded : '$cleanPrefix$separator$padded';
  }

  /// Returns a compact fiscal year label like `26-27` (or `2026` if Jan-Dec).
  static String fiscalYearCode(DateTime date, int startMonth) {
    final normalizedStart = startMonth.clamp(1, 12);
    if (normalizedStart == 1) {
      return '${date.year}';
    }
    final fyStartYear =
        date.month >= normalizedStart ? date.year : date.year - 1;
    final fyEndYear = (fyStartYear + 1) % 100;
    return '${(fyStartYear % 100).toString().padLeft(2, '0')}-${fyEndYear.toString().padLeft(2, '0')}';
  }

  Map<String, dynamic> toMap() => {
        'prefix': prefix,
        'separator': separator,
        'paddingLength': paddingLength,
        'startingNumber': startingNumber,
        'includeFiscalYear': includeFiscalYear,
        'resetPerFiscalYear': resetPerFiscalYear,
      };

  factory VoucherNumberingSeries.fromMap(
    Map<String, dynamic> map, {
    required String fallbackPrefix,
  }) {
    return VoucherNumberingSeries(
      prefix: (map['prefix'] as String?) ?? fallbackPrefix,
      separator: (map['separator'] as String?) ?? '-',
      paddingLength: ((map['paddingLength'] as num?)?.toInt() ?? 4).clamp(1, 8),
      startingNumber: ((map['startingNumber'] as num?)?.toInt() ?? 1) < 1
          ? 1
          : ((map['startingNumber'] as num?)?.toInt() ?? 1),
      includeFiscalYear: map['includeFiscalYear'] == true,
      resetPerFiscalYear: map['resetPerFiscalYear'] == true,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VoucherNumberingSeries &&
          other.prefix == prefix &&
          other.separator == separator &&
          other.paddingLength == paddingLength &&
          other.startingNumber == startingNumber &&
          other.includeFiscalYear == includeFiscalYear &&
          other.resetPerFiscalYear == resetPerFiscalYear;

  @override
  int get hashCode => Object.hash(
        prefix,
        separator,
        paddingLength,
        startingNumber,
        includeFiscalYear,
        resetPerFiscalYear,
      );
}

/// Workspace-level configurable numbering map keyed by [VoucherType.name].
class VoucherNumberingConfig {
  final Map<String, VoucherNumberingSeries> seriesByType;

  const VoucherNumberingConfig({this.seriesByType = const {}});

  VoucherNumberingSeries seriesFor(VoucherType type) {
    return seriesByType[type.name] ?? VoucherNumberingSeries.defaultFor(type);
  }

  VoucherNumberingConfig withSeries(
    VoucherType type,
    VoucherNumberingSeries series,
  ) {
    final next = Map<String, VoucherNumberingSeries>.from(seriesByType);
    next[type.name] = series;
    return VoucherNumberingConfig(seriesByType: next);
  }

  String toJsonString() {
    final encoded = <String, dynamic>{};
    for (final entry in seriesByType.entries) {
      encoded[entry.key] = entry.value.toMap();
    }
    return jsonEncode(encoded);
  }

  factory VoucherNumberingConfig.fromJsonString(String? raw) {
    if (raw == null || raw.trim().isEmpty) {
      return const VoucherNumberingConfig();
    }
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        return const VoucherNumberingConfig();
      }
      final result = <String, VoucherNumberingSeries>{};
      for (final entry in decoded.entries) {
        final value = entry.value;
        if (value is Map<String, dynamic>) {
          final type = VoucherType.values.cast<VoucherType?>().firstWhere(
                (t) => t?.name == entry.key,
                orElse: () => null,
              );
          result[entry.key] = VoucherNumberingSeries.fromMap(
            value,
            fallbackPrefix: type?.prefix ?? entry.key.toUpperCase(),
          );
        }
      }
      return VoucherNumberingConfig(seriesByType: result);
    } catch (_) {
      return const VoucherNumberingConfig();
    }
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! VoucherNumberingConfig) return false;
    if (other.seriesByType.length != seriesByType.length) return false;
    for (final key in seriesByType.keys) {
      if (other.seriesByType[key] != seriesByType[key]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(
        seriesByType.entries.map((e) => Object.hash(e.key, e.value)),
      );
}

