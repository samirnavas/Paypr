import 'dart:math' show max;

import 'package:drift/drift.dart';

import '../models/account_model.dart';
import '../models/journal_model.dart';
import '../models/transaction_model.dart';
import 'database.dart';

/// Voids are audit records. Older releases also wrote an opposite entry with
/// a generated note. Match the original before treating that row as an offset.
final class LedgerEntryBalance {
  LedgerEntryBalance(Iterable<LedgerEntryTableData> rows)
    : _byId = {for (final row in rows) row.id: row};

  final Map<String, LedgerEntryTableData> _byId;
  static final _offsetNote = RegExp(
    r'^(?:Reversal: Voided entry #([^ ]+)|Offset: Voided entry #([^ ]+)(?: \([\s\S]*\))?)$',
  );

  bool isLegacyOffset(LedgerEntryTableData row) {
    final match = _offsetNote.firstMatch(row.note ?? '');
    if (match == null) return false;
    final original = _byId[match[1] ?? match[2]];
    return original != null &&
        original.companyId == row.companyId &&
        original.partyId == row.partyId &&
        (original.isVoided || original.isDeleted) &&
        original.type != row.type &&
        original.amountInCents == row.amountInCents;
  }

  int delta(LedgerEntryTableData row) {
    if (row.isDeleted || row.isVoided || isLegacyOffset(row)) return 0;
    return row.type == EntryType.gave ? row.amountInCents : -row.amountInCents;
  }
}

int calculatePartyBalanceFromRows(List<LedgerEntryTableData> rows) {
  final balance = LedgerEntryBalance(rows);
  return rows.fold(0, (total, row) => total + balance.delta(row));
}

Future<Map<String, int>> readLedgerPartyBalances(
  AppDatabase db,
  String companyId,
) async {
  if (await hasLedgerWorkspace(db, companyId)) {
    final rows = await readLedgerPartyPostings(db, companyId);
    final totals = <String, int>{};
    for (final row in rows) {
      totals[row.party] = (totals[row.party] ?? 0) + row.delta;
    }
    return totals;
  }
  final rows = await (db.select(
    db.ledgerEntries,
  )..where((row) => row.companyId.equals(companyId))).get();
  final balance = LedgerEntryBalance(rows);
  final totals = <String, int>{};
  for (final row in rows) {
    totals[row.partyId] = (totals[row.partyId] ?? 0) + balance.delta(row);
  }
  return totals;
}

Future<bool> hasLedgerWorkspace(AppDatabase db, String companyId) async =>
    await db
        .customSelect(
          '''
      SELECT 1 FROM profiles p JOIN companies c ON p.id = COALESCE(c.profile_id, c.id)
      WHERE c.id = ? AND c.mode = 'ledger' AND p.profile_type = 'ledger'
        AND p.owner_id = ? AND (c.owner_id IS NULL OR c.owner_id = p.owner_id)
    ''',
          variables: [Variable(companyId), Variable(db.userId)],
        )
        .getSingleOrNull() !=
    null;

/// Reads the two trade controls independently, including from older postings.
/// The optional date is exclusive and supports period-end entity statements.
Future<Map<String?, TradeBalances>> readLedgerTradePositions(
  AppDatabase db,
  String companyId, {
  String? entityId,
  DateTime? before,
}) async {
  final ar = '${companyId}_${DefaultAccounts.arId}';
  final ap = '${companyId}_${DefaultAccounts.apId}';
  final rows = await db
      .customSelect(
        '''
    SELECT l.party_id,
      SUM(CASE WHEN l.account_id = ? THEN l.debit_in_cents - l.credit_in_cents ELSE 0 END) AS ar,
      SUM(CASE WHEN l.account_id = ? THEN l.credit_in_cents - l.debit_in_cents ELSE 0 END) AS ap
    FROM journal_lines l
    JOIN journals j ON j.id = l.journal_id AND j.company_id = l.company_id
    WHERE l.company_id = ? AND NOT l.is_deleted AND NOT j.is_deleted
      AND j.status = 'posted' AND l.account_id IN (?, ?)
      ${entityId == null ? '' : 'AND l.party_id = ?'}
      ${before == null ? '' : 'AND j.date < ?'}
    GROUP BY l.party_id
    ''',
        variables: [
          Variable(ar),
          Variable(ap),
          Variable(companyId),
          Variable(ar),
          Variable(ap),
          if (entityId != null) Variable(entityId),
          if (before != null) Variable(before),
        ],
        readsFrom: {db.journals, db.journalLines},
      )
      .get();
  return {
    for (final row in rows)
      row.readNullable<String>('party_id'): (
        receivables: max(0, row.read<int>('ar')),
        payables: max(0, row.read<int>('ap')),
        customerAdvances: max(0, -row.read<int>('ar')),
        supplierAdvances: max(0, -row.read<int>('ap')),
      ),
  };
}

typedef LedgerPartyPosting = ({
  String party,
  String journal,
  String? voucher,
  DateTime date,
  DateTime createdAt,
  int delta,
});

Future<List<LedgerPartyPosting>> readLedgerPartyPostings(
  AppDatabase db,
  String companyId, {
  String? partyId,
}) => db
    .customSelect(
      '''
  SELECT l.party_id, j.id, j.voucher_id, j.date, j.created_at,
    SUM(l.debit_in_cents - l.credit_in_cents) AS delta
  FROM journal_lines l
  JOIN journals j ON j.id = l.journal_id AND j.company_id = l.company_id
  JOIN accounts a ON a.id = l.account_id AND a.company_id = l.company_id
  JOIN parties p ON p.id = l.party_id AND p.company_id = l.company_id
  WHERE l.company_id = ? AND NOT l.is_deleted AND NOT j.is_deleted
    AND j.status = 'posted' AND a.id IN (?, ?)
    ${partyId == null ? '' : 'AND l.party_id = ?'}
  GROUP BY l.party_id, j.id
  ORDER BY j.date, j.created_at, j.id
''',
      variables: [
        Variable(companyId),
        Variable('${companyId}_${DefaultAccounts.arId}'),
        Variable('${companyId}_${DefaultAccounts.apId}'),
        if (partyId != null) Variable(partyId),
      ],
      readsFrom: {db.journalLines, db.journals, db.accounts, db.parties},
    )
    .map(
      (r) => (
        party: r.read<String>('party_id'),
        journal: r.read<String>('id'),
        voucher: r.readNullable<String>('voucher_id'),
        date: r.read<DateTime>('date'),
        createdAt: r.read<DateTime>('created_at'),
        delta: r.read<int>('delta'),
      ),
    )
    .get();

const _postedAccountBalance = '''
  (CASE WHEN lower(accounts.type) IN ('asset', 'expense') THEN 1 ELSE -1 END)
    * COALESCE((
      SELECT SUM(l.debit_in_cents - l.credit_in_cents)
      FROM journal_lines l JOIN journals j
        ON j.id = l.journal_id AND j.company_id = l.company_id
      WHERE l.account_id = accounts.id AND l.company_id = accounts.company_id
        AND NOT l.is_deleted AND NOT j.is_deleted AND j.status = 'posted'
    ), 0)
''';

Future<Map<String, int>> readLedgerAccountBalances(
  AppDatabase db,
  String companyId, {
  String? accountId,
}) => db
    .customSelect(
      '''
    SELECT id, $_postedAccountBalance AS balance FROM accounts WHERE company_id = ?
      ${accountId == null ? '' : 'AND id = ?'}
  ''',
      variables: [
        Variable(companyId),
        if (accountId != null) Variable(accountId),
      ],
      readsFrom: {db.accounts, db.journalLines, db.journals},
    )
    .get()
    .then(
      (rows) => {
        for (final row in rows)
          row.read<String>('id'): row.read<int>('balance'),
      },
    );

/// Account caches are projections of scoped posted lines. Balance refreshes
/// never enqueue a master-data change.
Future<void> refreshLedgerAccountBalances(
  AppDatabase db,
  String companyId, {
  String? accountId,
  bool preserveUnlinked = false,
}) => db.customUpdate(
  '''
  UPDATE accounts SET current_balance_in_cents = $_postedAccountBalance
  WHERE company_id = ?
    ${accountId == null ? '' : 'AND id = ?'}
    ${preserveUnlinked ? '''AND EXISTS (
      SELECT 1 FROM journal_lines l WHERE l.company_id = accounts.company_id
        AND l.account_id = accounts.id
    )''' : ''}
''',
  variables: [Variable(companyId), if (accountId != null) Variable(accountId)],
  updates: {db.accounts},
);

/// Maps existing transaction IDs to their posting without duplicating facts.
Map<(String, String), LedgerPartyPosting> ledgerEntryPostings(
  List<LedgerPartyPosting> postings,
) {
  final index = <(String, String), LedgerPartyPosting>{};
  for (final posting in postings) {
    final id = posting.journal;
    final party = posting.party;
    for (final entry in [
      id,
      if (id.startsWith('jnl_entry_')) id.substring(10),
      if (posting.voucher != null) 'vch_entry_${posting.voucher}',
      'open_ar_${party}_$id',
      'open_ap_${party}_$id',
      'journal_entry_${id}_$party',
    ]) {
      index[(party, entry)] = posting;
    }
  }
  return index;
}

Map<(String, String), int> ledgerRunningBalances(
  List<LedgerPartyPosting> postings,
) {
  final totals = <String, int>{};
  return {
    for (final row in postings)
      (row.party, row.journal): totals.update(
        row.party,
        (value) => value + row.delta,
        ifAbsent: () => row.delta,
      ),
  };
}
