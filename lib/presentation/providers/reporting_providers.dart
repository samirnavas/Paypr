import 'package:flutter/material.dart' show DateTimeRange;
import '../../data/local/ledger_entry_balance.dart';
import 'package:drift/drift.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/utils/currency_formatter.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../data/models/transaction_model.dart';
import '../../data/models/party_model.dart';
import '../../data/models/voucher_model.dart';
import '../../data/reporting/financial_statement_engine.dart';
import '../../data/reporting/inventory_report_engine.dart';
import '../../data/reporting/report_catalog.dart';
import '../../data/reporting/report_models.dart';
import 'company_providers.dart';
import 'inventory_providers.dart';
import 'ledger_providers.dart';
import 'voucher_providers.dart';

const ledgerReports = [
  ReportMetadata(
    id: 'rpt_party_balances',
    title: 'Outstanding balances',
    category: ReportCategory.financial,
    description: 'Amounts to receive or pay, by party.',
  ),
  ReportMetadata(
    id: 'rpt_day_book',
    title: 'Transaction register',
    category: ReportCategory.financial,
    description: 'Ledger transaction history by date, including voids.',
  ),
  ReportMetadata(
    id: 'rpt_payments',
    title: 'Payment summary',
    category: ReportCategory.financial,
    description: 'Payments received and paid, based on posted cash or bank movements.',
  ),
  ReportMetadata(
    id: 'rpt_general_ledger',
    title: 'General Ledger',
    category: ReportCategory.financial,
    description: 'Posted journal lines by account with opening, running, and closing balances.',
  ),
  ReportMetadata(
    id: 'rpt_cash_bank_book',
    title: 'Cash & Bank Book',
    category: ReportCategory.financial,
    description: 'Posted cash and bank inflows, outflows, and running balances.',
  ),
  ReportMetadata(
    id: 'rpt_journal_register',
    title: 'Journal Register',
    category: ReportCategory.financial,
    description: 'Chronological register of posted journals and total debits/credits.',
  ),
  ReportMetadata(
    id: 'rpt_receipt_register',
    title: 'Receipt Register',
    category: ReportCategory.salesReceivables,
    description: 'Posted customer and account receipt vouchers.',
  ),
  ReportMetadata(
    id: 'rpt_payment_register',
    title: 'Payment Register',
    category: ReportCategory.purchasesPayables,
    description: 'Posted supplier and account payment vouchers.',
  ),
  ReportMetadata(
    id: 'rpt_income_expense',
    title: 'Income & Expense Report',
    category: ReportCategory.financial,
    description: 'Posted income and expense accounts for the selected period.',
  ),
  ReportMetadata(
    id: 'rpt_account_group_summary',
    title: 'Account Group Summary',
    category: ReportCategory.financial,
    description: 'Account balances grouped by Asset, Liability, Equity, Income, and Expense.',
  ),
  ReportMetadata(
    id: 'rpt_receivables_aging',
    title: 'Receivables Ageing',
    category: ReportCategory.salesReceivables,
    description: 'Open customer invoices grouped by overdue ageing buckets.',
  ),
  ReportMetadata(
    id: 'rpt_payables_aging',
    title: 'Payables Ageing',
    category: ReportCategory.purchasesPayables,
    description: 'Open supplier bills grouped by overdue ageing buckets.',
  ),
  ReportMetadata(
    id: 'rpt_outstanding_bills',
    title: 'Outstanding Bills',
    category: ReportCategory.purchasesPayables,
    description: 'Open sales invoices and purchase bills with paid and remaining balances.',
  ),
  ReportMetadata(
    id: 'rpt_transaction_audit',
    title: 'Transaction Audit',
    category: ReportCategory.financial,
    description: 'Audit trail of voucher creations, voids, replacements, and journal postings.',
  ),
];

const ledgerStatementIds = {
  'rpt_balance_sheet',
  'rpt_pnl',
  'rpt_trial_balance',
  'rpt_cash_flow',
};

class ReportDateRangeNotifier extends Notifier<DateTimeRange?> {
  @override
  DateTimeRange? build() => null;

  void setRange(DateTimeRange? range) => state = range;
}

final reportDateRangeProvider =
    NotifierProvider<ReportDateRangeNotifier, DateTimeRange?>(
  ReportDateRangeNotifier.new,
);

class ReportAccountIdNotifier extends Notifier<String?> {
  @override
  String? build() => null;

  void setAccount(String? accountId) => state = accountId;
}

final reportAccountIdProvider =
    NotifierProvider<ReportAccountIdNotifier, String?>(
  ReportAccountIdNotifier.new,
);

final reportCatalogProvider = Provider<List<ReportMetadata>>((ref) {
  return ref.watch(activeCompanyProvider).isLedger
      ? [...ledgerReports, ...ReportCatalog.allReports.where((report) => ledgerStatementIds.contains(report.id))]
      : ReportCatalog.allReports;
});

class SelectedReportCategoryNotifier extends Notifier<ReportCategory?> {
  @override
  ReportCategory? build() => null;

  void selectCategory(ReportCategory? category) {
    state = category;
  }
}

final selectedReportCategoryProvider =
    NotifierProvider<SelectedReportCategoryNotifier, ReportCategory?>(
  SelectedReportCategoryNotifier.new,
);

/// Generates ReportData for a selected report ID
final dynamicReportDataProvider = FutureProvider.family<ReportData, String>((ref, reportId) async {
  final company = ref.watch(activeCompanyProvider);
  if (company.isLedger) {
    final dateRange = ref.watch(reportDateRangeProvider);
    final selectedAccountId = ref.watch(reportAccountIdProvider);
    final start = dateRange?.start;
    final endInclusive = dateRange == null
        ? null
        : DateTime(
            dateRange.end.year,
            dateRange.end.month,
            dateRange.end.day,
            23,
            59,
            59,
            999,
          );
    final dateLabel = dateRange == null
        ? 'All dates'
        : '${DateFormatter.formatShortDate(dateRange.start)} – ${DateFormatter.formatShortDate(dateRange.end)}';

    if (ledgerStatementIds.contains(reportId)) {
      final ledger = ref.watch(driftLedgerRepositoryProvider);
      ref.watch(ledgerFinancialUpdatesProvider);
      final accounts = await ledger.getAccounts();
      final postedJournals = [
        for (final journal in await ledger.getJournals())
          if (journal.status == 'posted') journal,
      ];
      final asOfLines = [
        for (final j in postedJournals)
          if (endInclusive == null || !j.date.isAfter(endInclusive)) ...j.lines,
      ];
      final periodLines = [
        for (final j in postedJournals)
          if ((start == null || !j.date.isBefore(start)) &&
              (endInclusive == null || !j.date.isAfter(endInclusive)))
            ...j.lines,
      ];
      return switch (reportId) {
        'rpt_trial_balance' => FinancialStatementEngine.generateTrialBalance(
          companyId: company.id,
          accounts: accounts,
          journalLines: asOfLines,
        ).copyWithDateRange(dateLabel),
        'rpt_pnl' => FinancialStatementEngine.generateProfitAndLoss(
          company: company,
          accounts: accounts,
          journalLines: periodLines,
        ).copyWithDateRange(dateLabel),
        "rpt_cash_flow" => FinancialStatementEngine.generateCashFlowStatement(
          vouchers: const [],
          accounts: accounts,
          postedJournals: postedJournals.where((j) => (start == null || !j.date.isBefore(start)) &&
              (endInclusive == null || !j.date.isAfter(endInclusive))).toList(),
          currencyCode: company.currencyCode,
        ).copyWithDateRange(dateLabel),
        _ => FinancialStatementEngine.generateBalanceSheet(
          company: company,
          accounts: accounts,
          journalLines: asOfLines,
        ).copyWithDateRange(dateLabel),
      };
    }
    final metadata = ledgerReports.where((report) => report.id == reportId).firstOrNull;
    if (metadata == null) throw ArgumentError.value(reportId, 'reportId');

    ref.watch(ledgerUpdatesStreamProvider);
    final db = ref.watch(appDatabaseProvider);
    final ledger = ref.watch(driftLedgerRepositoryProvider);
    final voucherRepo = ref.watch(voucherRepositoryProvider);

    if (reportId == 'rpt_general_ledger' || reportId == 'rpt_cash_bank_book') {
      final allAccounts = await ledger.getAccounts();
      final targetAccounts = allAccounts.where((a) {
        if (selectedAccountId != null) return a.id == selectedAccountId;
        if (reportId == 'rpt_cash_bank_book') return a.isCashOrBank;
        return true;
      }).toList();

      String fmt(int cents) =>
          CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
      final rows = <ReportRow>[];
      var totalDebit = 0;
      var totalCredit = 0;
      var totalClosing = 0;

      for (final account in targetAccounts) {
        final report = await voucherRepo.getAccountLedger(
          accountId: account.id,
          start: start,
          end: dateRange?.end,
        );
        if (report.entries.isEmpty && report.openingBalanceInCents == 0) {
          continue;
        }
        totalClosing += report.closingBalanceInCents;
        rows.add(
          ReportRow({
            'date': start == null ? '-' : DateFormatter.formatShortDate(start),
            'account': '${account.code} ${account.name}',
            'ref': 'Opening',
            'narration': 'Opening balance',
            'debit': '',
            'credit': '',
            'balance': fmt(report.openingBalanceInCents),
          }),
        );
        for (final entry in report.entries) {
          totalDebit += entry.debitInCents;
          totalCredit += entry.creditInCents;
          rows.add(
            ReportRow({
              'date': DateFormatter.formatShortDate(entry.date),
              'account': '${account.code} ${account.name}',
              'ref': entry.voucherNumber ?? entry.journalNumber,
              'narration': entry.narration ?? entry.partyName ?? '',
              'debit': entry.debitInCents > 0 ? fmt(entry.debitInCents) : '',
              'credit': entry.creditInCents > 0 ? fmt(entry.creditInCents) : '',
              'balance': fmt(entry.runningBalanceInCents),
            }),
          );
        }
      }
      return ReportData(
        metadata: metadata,
        columns: const [
          ReportColumn(key: 'date', label: 'Date'),
          ReportColumn(key: 'account', label: 'Account'),
          ReportColumn(key: 'ref', label: 'Ref #'),
          ReportColumn(key: 'narration', label: 'Narration'),
          ReportColumn(key: 'debit', label: 'Debit', isCurrency: true),
          ReportColumn(key: 'credit', label: 'Credit', isCurrency: true),
          ReportColumn(key: 'balance', label: 'Running Bal', isCurrency: true),
        ],
        rows: rows,
        summary: {
          'Total Debit': fmt(totalDebit),
          'Total Credit': fmt(totalCredit),
          'Net Closing': fmt(totalClosing),
        },
        dateRangeLabel: dateLabel,
        generatedAt: DateTime.now(),
      );
    }

    if (reportId == 'rpt_journal_register') {
      final journals = (await ledger.getJournals())
          .where((j) =>
              j.status == 'posted' &&
              (start == null || !j.date.isBefore(start)) &&
              (endInclusive == null || !j.date.isAfter(endInclusive)))
          .toList();
      String fmt(int cents) =>
          CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
      final total = journals.fold<int>(0, (s, j) => s + j.totalDebit);
      return ReportData(
        metadata: metadata,
        columns: const [
          ReportColumn(key: 'date', label: 'Date'),
          ReportColumn(key: 'number', label: 'Journal #'),
          ReportColumn(key: 'narration', label: 'Narration'),
          ReportColumn(key: 'debit', label: 'Debit', isCurrency: true),
          ReportColumn(key: 'credit', label: 'Credit', isCurrency: true),
        ],
        rows: [
          for (final j in journals)
            ReportRow({
              'date': DateFormatter.formatShortDate(j.date),
              'number': j.journalNumber,
              'narration': j.narration ?? '',
              'debit': fmt(j.totalDebit),
              'credit': fmt(j.totalCredit),
            }),
        ],
        summary: {'Journals': '${journals.length}', 'Total': fmt(total)},
        dateRangeLabel: dateLabel,
        generatedAt: DateTime.now(),
      );
    }

    if (reportId == 'rpt_receipt_register' || reportId == 'rpt_payment_register') {
      final targetType = reportId == 'rpt_receipt_register'
          ? VoucherType.receipt
          : VoucherType.payment;
      final vouchers = (await voucherRepo.getVouchers(
        type: targetType,
        status: VoucherStatus.posted,
      ))
          .where((v) =>
              (start == null || !v.date.isBefore(start)) &&
              (endInclusive == null || !v.date.isAfter(endInclusive)))
          .toList();
      final accountsById = {
        for (final a in await ledger.getAccounts()) a.id: a.name,
      };
      String fmt(int cents) =>
          CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
      final total = vouchers.fold<int>(0, (s, v) => s + v.totalAmountInCents);
      return ReportData(
        metadata: metadata,
        columns: const [
          ReportColumn(key: 'date', label: 'Date'),
          ReportColumn(key: 'voucher', label: 'Voucher #'),
          ReportColumn(key: 'party', label: 'Party'),
          ReportColumn(key: 'account', label: 'Cash/Bank'),
          ReportColumn(key: 'method', label: 'Method'),
          ReportColumn(key: 'ref', label: 'Reference'),
          ReportColumn(key: 'amount', label: 'Amount', isCurrency: true),
        ],
        rows: [
          for (final v in vouchers)
            ReportRow({
              'date': DateFormatter.formatShortDate(v.date),
              'voucher': v.voucherNumber,
              'party': v.partyName ?? 'Direct Account',
              'account': accountsById[v.walletAccountId] ?? 'Cash/Bank',
              'method': v.paymentMode.displayName,
              'ref': v.referenceNumber ?? '',
              'amount': fmt(v.totalAmountInCents),
            }),
        ],
        summary: {'Count': '${vouchers.length}', 'Total': fmt(total)},
        dateRangeLabel: dateLabel,
        generatedAt: DateTime.now(),
      );
    }

    if (reportId == 'rpt_income_expense' ||
        reportId == 'rpt_account_group_summary') {
      final accounts = await ledger.getAccounts();
      final postedJournals = (await ledger.getJournals())
          .where((j) => j.status == 'posted')
          .toList();
      final lineDeltas = <String, int>{};
      for (final j in postedJournals) {
        if (reportId == 'rpt_income_expense') {
          if (start != null && j.date.isBefore(start)) continue;
          if (endInclusive != null && j.date.isAfter(endInclusive)) continue;
        } else {
          if (endInclusive != null && j.date.isAfter(endInclusive)) continue;
        }
        for (final l in j.lines) {
          lineDeltas[l.accountId] =
              (lineDeltas[l.accountId] ?? 0) + (l.debitInCents - l.creditInCents);
        }
      }
      String fmt(int cents) =>
          CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
      if (reportId == 'rpt_income_expense') {
        var totalIncome = 0;
        var totalExpense = 0;
        final rows = <ReportRow>[];
        for (final a in accounts.where(
            (a) => a.type == AccountType.income || a.type == AccountType.expense)) {
          final raw = lineDeltas[a.id] ?? 0;
          final bal = a.type == AccountType.income ? -raw : raw;
          if (bal == 0) continue;
          if (a.type == AccountType.income) {
            totalIncome += bal;
          } else {
            totalExpense += bal;
          }
          rows.add(
            ReportRow({
              'code': a.code,
              'account': a.name,
              'type': a.type.displayName,
              'amount': fmt(bal),
            }),
          );
        }
        return ReportData(
          metadata: metadata,
          columns: const [
            ReportColumn(key: 'code', label: 'Code'),
            ReportColumn(key: 'account', label: 'Account'),
            ReportColumn(key: 'type', label: 'Category'),
            ReportColumn(key: 'amount', label: 'Amount', isCurrency: true),
          ],
          rows: rows,
          summary: {
            'Income': fmt(totalIncome),
            'Expenses': fmt(totalExpense),
            'Net': fmt(totalIncome - totalExpense),
          },
          dateRangeLabel: dateLabel,
          generatedAt: DateTime.now(),
        );
      } else {
        final groupTotals = {for (final t in AccountType.values) t: 0};
        for (final a in accounts) {
          final raw = lineDeltas[a.id] ?? 0;
          final normalBal =
              (a.type == AccountType.asset || a.type == AccountType.expense)
                  ? raw
                  : -raw;
          groupTotals[a.type] = (groupTotals[a.type] ?? 0) + normalBal;
        }
        return ReportData(
          metadata: metadata,
          columns: const [
            ReportColumn(key: 'group', label: 'Account Group'),
            ReportColumn(key: 'balance', label: 'Balance', isCurrency: true),
          ],
          rows: [
            for (final t in AccountType.values)
              ReportRow({
                'group': t.displayName,
                'balance': fmt(groupTotals[t] ?? 0),
              }),
          ],
          dateRangeLabel: dateLabel,
          generatedAt: DateTime.now(),
        );
      }
    }

    if (reportId == 'rpt_receivables_aging' ||
        reportId == 'rpt_payables_aging' ||
        reportId == 'rpt_outstanding_bills') {
      final summaries = await voucherRepo.getVoucherSettlementSummaries();
      final allPosted = [
        ...await voucherRepo.getVouchers(
          type: VoucherType.sales,
          status: VoucherStatus.posted,
        ),
        ...await voucherRepo.getVouchers(
          type: VoucherType.purchase,
          status: VoucherStatus.posted,
        ),
      ];
      final now = DateTime.now();
      String fmt(int cents) =>
          CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
      final filteredDocs = allPosted.where((v) {
        if (reportId == 'rpt_receivables_aging' && v.type != VoucherType.sales) {
          return false;
        }
        if (reportId == 'rpt_payables_aging' && v.type != VoucherType.purchase) {
          return false;
        }
        final outstanding =
            summaries[v.id]?.outstandingInCents ?? v.totalAmountInCents;
        return outstanding > 0;
      }).toList();

      var totalOpen = 0;
      final rows = <ReportRow>[];
      for (final v in filteredDocs) {
        final s = summaries[v.id];
        final paid = s?.allocatedInCents ?? 0;
        final open = s?.outstandingInCents ?? v.totalAmountInCents;
        totalOpen += open;
        final daysPast = now.difference(v.dueDate ?? v.date).inDays;
        final bucket = daysPast <= 0
            ? 'Current'
            : (daysPast <= 30
                ? '1-30d'
                : (daysPast <= 60
                    ? '31-60d'
                    : (daysPast <= 90 ? '61-90d' : '90+d')));
        rows.add(
          ReportRow({
            'voucher': v.voucherNumber,
            'type': v.type == VoucherType.sales ? 'Invoice' : 'Bill',
            'party': v.partyName ?? 'Party',
            'due': DateFormatter.formatShortDate(v.dueDate ?? v.date),
            'bucket': bucket,
            'paid': fmt(paid),
            'open': fmt(open),
          }),
        );
      }
      final postedTrade = classifyTradeBalances(company.id,
        (await ledger.getJournals()).where((journal) => journal.status == "posted").expand((journal) => journal.lines),
      );
      final payableReport = reportId == "rpt_payables_aging";
      final tradeBalance = payableReport ? postedTrade.payables : postedTrade.receivables;
      final advanceBalance = payableReport ? postedTrade.supplierAdvances : postedTrade.customerAdvances;
      final controlBalance = tradeBalance - advanceBalance;
      return ReportData(
        metadata: metadata,
        columns: const [
          ReportColumn(key: "voucher", label: "Doc #"),
          ReportColumn(key: 'type', label: 'Type'),
          ReportColumn(key: 'party', label: 'Party'),
          ReportColumn(key: 'due', label: 'Due Date'),
          ReportColumn(key: 'bucket', label: 'Ageing'),
          ReportColumn(key: 'paid', label: 'Paid', isCurrency: true),
          ReportColumn(key: 'open', label: 'Outstanding', isCurrency: true),
        ],
        rows: rows,
        summary: {
          'Open Documents': '${filteredDocs.length}',
          "Total Outstanding": fmt(totalOpen),
          if (reportId != "rpt_outstanding_bills") ...{
            "Open documents to ledger adjustment": fmt(controlBalance - totalOpen),
            "Net control account balance": fmt(controlBalance),
            (payableReport ? "Supplier advances" : "Customer advances"): fmt(advanceBalance),
            (payableReport ? "Trade payables" : "Trade receivables"): fmt(tradeBalance),
          },
        },
        generatedAt: DateTime.now(),
      );
    }

    if (reportId == 'rpt_transaction_audit') {
      final logs = await (db.select(db.auditLogs)
            ..where((t) => t.companyId.equals(company.id))
            ..orderBy([(t) => OrderingTerm.desc(t.timestamp)])
            ..limit(200))
          .get();
      final filteredLogs = logs.where((l) =>
          (start == null || !l.timestamp.isBefore(start)) &&
          (endInclusive == null || !l.timestamp.isAfter(endInclusive)));
      return ReportData(
        metadata: metadata,
        columns: const [
          ReportColumn(key: 'time', label: 'Timestamp'),
          ReportColumn(key: 'entity', label: 'Entity'),
          ReportColumn(key: 'action', label: 'Action'),
          ReportColumn(key: 'entityId', label: 'Record ID'),
          ReportColumn(key: 'user', label: 'User'),
        ],
        rows: [
          for (final l in filteredLogs)
            ReportRow({
              'time': DateFormatter.formatShortDate(l.timestamp),
              'entity': l.entityType,
              'action': l.action,
              'entityId': l.entityId,
              'user': l.userId,
            }),
        ],
        dateRangeLabel: dateLabel,
        generatedAt: DateTime.now(),
      );
    }
    final parties = await (db.select(db.parties)
          ..where((t) => t.companyId.equals(company.id))
          ..orderBy([(t) => OrderingTerm.asc(t.name), (t) => OrderingTerm.asc(t.id)]))
        .get();

    if (reportId == 'rpt_party_balances') {
      final balances = await readLedgerPartyBalances(db, company.id);
      final canonical = await hasLedgerWorkspace(db, company.id);
      final breakdown = canonical ? classifyTradeBalancesByParty(company.id,
          (await ledger.getJournals()).where((journal) => journal.status == "posted").expand((journal) => journal.lines),
      ) : const <String, TradeBalances>{};
      String amount(int cents) => cents == 0 ? "" : CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
      final outstanding = {
        for (final party in parties) party.id: balances[party.id] ?? (canonical ? 0 : party.netBalanceInCents),
      };
      return ReportData(
        metadata: metadata,
        columns: const [
          ReportColumn(key: 'party', label: 'Party'),
          ReportColumn(key: "receive", label: "Receivable", isCurrency: true),
          ReportColumn(key: "pay", label: "Payable", isCurrency: true),
          ReportColumn(key: "customerAdvance", label: "Customer advance", isCurrency: true),
          ReportColumn(key: "supplierAdvance", label: "Supplier advance", isCurrency: true),
        ],
        rows: [
          for (final party in parties)
            if (breakdown[party.id] case final trade? when trade.receivables != 0 || trade.payables != 0 || trade.customerAdvances != 0 || trade.supplierAdvances != 0)
              ReportRow({
                "party": party.name,
                "receive": amount(trade.receivables), "pay": amount(trade.payables),
                "customerAdvance": amount(trade.customerAdvances), "supplierAdvance": amount(trade.supplierAdvances),
              })
            else if (!canonical && !party.isDeleted && outstanding[party.id] != 0)
              ReportRow({
                "party": party.name,
                "receive": amount(party.type == PartyType.customer && outstanding[party.id]! > 0 ? outstanding[party.id]! : 0),
                "pay": amount(party.type == PartyType.supplier && outstanding[party.id]! < 0 ? -outstanding[party.id]! : 0),
                "customerAdvance": amount(party.type == PartyType.customer && outstanding[party.id]! < 0 ? -outstanding[party.id]! : 0),
                "supplierAdvance": amount(party.type == PartyType.supplier && outstanding[party.id]! > 0 ? outstanding[party.id]! : 0),
              }),
        ],
        generatedAt: DateTime.now(),
      );
    }

    final names = {for (final party in parties) party.id: party.name};
    final entries = await (db.select(db.ledgerEntries)
          ..where((t) => t.companyId.equals(company.id))
          ..orderBy([(t) => OrderingTerm.desc(t.date), (t) => OrderingTerm.desc(t.createdAt), (t) => OrderingTerm.asc(t.id)]))
        .get();
    final balance = LedgerEntryBalance(entries);
    if (reportId == 'rpt_payments') {
      final journals = db.journals;
      final lines = db.journalLines;
      final vouchers = db.vouchers;
      final posted = journals.companyId.equals(company.id) &
          journals.status.equals('posted') & journals.isDeleted.equals(false);
      final movements = await (db.select(lines).join([
        innerJoin(journals, journals.id.equalsExp(lines.journalId)),
        leftOuterJoin(vouchers, vouchers.id.equalsExp(journals.voucherId) &
            vouchers.companyId.equals(company.id) & vouchers.isDeleted.equals(false) &
            vouchers.status.equals('posted') & vouchers.type.isIn(['receipt', 'payment'])),
      ])..where(posted & lines.companyId.equals(company.id) &
          lines.isDeleted.equals(false) & lines.accountId.isIn([
        '${company.id}_${DefaultAccounts.cashId}',
        '${company.id}_${DefaultAccounts.bankId}',
      ]))).get();
      final amounts = <String, int>{};
      final voucherMethods = <String, String>{};
      for (final movement in movements) {
        final journal = movement.readTable(journals);
        final voucher = movement.readTableOrNull(vouchers);
        final id = voucher != null
            ? 'vch_entry_${voucher.id}'
            : journal.id.startsWith('jnl_entry_')
                ? journal.id.substring('jnl_entry_'.length)
                : null;
        if (id == null) continue;
        final line = movement.readTable(lines);
        amounts.update(id, (value) => value + line.debitInCents - line.creditInCents,
            ifAbsent: () => line.debitInCents - line.creditInCents);
        if (voucher != null) {
          voucherMethods[id] = PaymentMode.values
              .where((mode) => mode.name == voucher.paymentMode).firstOrNull?.displayName ?? '';
        }
      }
      final payments = entries.where((entry) => (amounts[entry.id] ?? 0) != 0 &&
          !entry.isVoided && !entry.isDeleted && !balance.isLegacyOffset(entry)).toList();
      int received = 0;
      int paid = 0;
      for (final payment in payments) {
        final movement = amounts[payment.id]!;
        if (movement > 0) {
          received += movement;
        } else {
          paid -= movement;
        }
      }
      String amount(int cents) => CurrencyFormatter.format(cents, currencyCode: company.currencyCode);
      return ReportData(
        metadata: metadata,
        columns: const [
          ReportColumn(key: 'date', label: 'Date'),
          ReportColumn(key: 'party', label: 'Party'),
          ReportColumn(key: 'type', label: 'Movement'),
          ReportColumn(key: 'method', label: 'Method'),
          ReportColumn(key: 'amount', label: 'Amount', isCurrency: true),
        ],
        rows: [
          for (final payment in payments)
            ReportRow({
              'date': DateFormatter.formatShortDate(payment.date),
              'party': names[payment.partyId] ?? 'Archived party',
              'type': amounts[payment.id]! > 0 ? 'Payment received' : 'Payment paid',
              'method': (LedgerPaymentMethod.fromName(payment.paymentMethod) ??
                  LedgerPaymentMethod.read(payment.note))?.label ?? voucherMethods[payment.id] ?? '',
              'amount': amount(amounts[payment.id]!.abs()),
            }),
        ],
        summary: {'Received': amount(received), 'Paid': amount(paid)},
        generatedAt: DateTime.now(),
      );
    }
    return ReportData(
      metadata: metadata,
      columns: const [
        ReportColumn(key: 'date', label: 'Date'),
        ReportColumn(key: 'party', label: 'Party'),
        ReportColumn(key: 'direction', label: 'Transaction'),
        ReportColumn(key: 'amount', label: 'Amount', isCurrency: true),
        ReportColumn(key: 'note', label: 'Note'),
        ReportColumn(key: 'status', label: 'Status'),
      ],
      rows: [
        for (final entry in entries.where((entry) => !entry.isDeleted && !balance.isLegacyOffset(entry) && names.containsKey(entry.partyId)))
          ReportRow({
            'date': DateFormatter.formatShortDate(entry.date),
            'party': names[entry.partyId],
            'direction': entry.type == EntryType.gave ? 'You gave' : 'You got',
            'amount': CurrencyFormatter.format(entry.amountInCents, currencyCode: company.currencyCode),
            'note': LedgerPaymentMethod.strip(entry.note) ?? '',
            'status': entry.isVoided ? 'Voided' : 'Recorded',
          }),
      ],
      generatedAt: DateTime.now(),
    );
  }

  final parties = await ref.watch(partyListProvider.future);
  final vouchers = await ref.watch(vouchersListProvider(null).future);
  final items = await ref.watch(inventoryItemsListProvider.future);
  final db = ref.watch(appDatabaseProvider);

  // Fetch accounts and journal lines for the active company
  final accountRows = await (db.select(db.accounts)
        ..where((t) => t.companyId.equals(company.id) & t.isDeleted.equals(false)))
      .get();
  final convertedAccounts = accountRows
      .map((r) => AccountModel(
            id: r.id,
            companyId: r.companyId,
            code: r.code,
            name: r.name,
            type: AccountType.values.firstWhere(
              (e) => e.name.toLowerCase() == r.type.toLowerCase(),
              orElse: () => AccountType.asset,
            ),
            parentAccountId: r.parentAccountId,
            isSystem: r.isSystem,
            isActive: r.isActive,
            description: r.description,
            currentBalanceInCents: r.currentBalanceInCents,
            createdAt: r.createdAt,
            updatedAt: r.updatedAt,
          ))
      .toList();

  final journalLineRows = await (db.select(db.journalLines)
        ..where((t) => t.companyId.equals(company.id) & t.isDeleted.equals(false)))
      .get();
  final convertedJournalLines = journalLineRows
      .map((r) => JournalLineModel(
            id: r.id,
            companyId: r.companyId,
            journalId: r.journalId,
            accountId: r.accountId,
            partyId: r.partyId,
            debitInCents: r.debitInCents,
            creditInCents: r.creditInCents,
            narration: r.narration,
            createdAt: r.createdAt,
            updatedAt: r.updatedAt,
          ))
      .toList();

  final entries = await (db.select(db.ledgerEntries)
        ..where((t) => t.companyId.equals(company.id) & t.isDeleted.equals(false)))
      .get();

  final convertedEntries = entries
      .map((row) => LedgerEntry(
            id: row.id,
            partyId: row.partyId,
            amountInCents: row.amountInCents,
            type: row.type,
            date: row.date,
            note: row.note,
            receiptPhotoUrl: row.receiptPhotoUrl,
            isVoided: row.isVoided,
          ))
      .toList();

  switch (reportId) {
    case 'rpt_balance_sheet':
      return FinancialStatementEngine.generateBalanceSheet(
        company: company,
        parties: parties,
        items: items,
        entries: convertedEntries,
        vouchers: vouchers,
        accounts: convertedAccounts,
        journalLines: convertedJournalLines,
      );

    case 'rpt_pnl':
      return FinancialStatementEngine.generateProfitAndLoss(
        company: company,
        vouchers: vouchers,
        items: items,
        entries: convertedEntries,
        accounts: convertedAccounts,
        journalLines: convertedJournalLines,
      );

    case 'rpt_trial_balance':
      return FinancialStatementEngine.generateTrialBalance(
        parties: parties,
        vouchers: vouchers,
        items: items,
        accounts: convertedAccounts,
        journalLines: convertedJournalLines,
        companyId: company.id,
      );

    case 'rpt_day_book':
      return FinancialStatementEngine.generateDayBook(
        vouchers: vouchers,
        entries: convertedEntries,
      );

    case 'rpt_cash_flow':
      return FinancialStatementEngine.generateCashFlowStatement(
        vouchers: vouchers,
        entries: convertedEntries,
      );

    case 'rpt_stock_summary':
      return InventoryReportEngine.generateStockSummary(items: items);

    case 'rpt_low_stock':
      return InventoryReportEngine.generateLowStockRegister(items: items);

    default:
      return FinancialStatementEngine.generateBalanceSheet(
        company: company,
        parties: parties,
        items: items,
        entries: convertedEntries,
        vouchers: vouchers,
        accounts: convertedAccounts,
        journalLines: convertedJournalLines,
      );
  }
});

class DashboardBiMetrics {
  final int totalIncomeInCents;
  final int totalExpenseInCents;
  final int netProfitInCents;
  final int totalReceivableInCents;
  final int totalPayableInCents;
  final double salesVelocityPerDayInCents;
  final List<MonthlyTrendPoint> monthlyTrends;
  final List<CategoryShare> topExpenseCategories;

  const DashboardBiMetrics({
    required this.totalIncomeInCents,
    required this.totalExpenseInCents,
    required this.netProfitInCents,
    required this.totalReceivableInCents,
    required this.totalPayableInCents,
    required this.salesVelocityPerDayInCents,
    required this.monthlyTrends,
    required this.topExpenseCategories,
  });
}

class MonthlyTrendPoint {
  final String monthLabel;
  final int incomeInCents;
  final int expenseInCents;

  const MonthlyTrendPoint({
    required this.monthLabel,
    required this.incomeInCents,
    required this.expenseInCents,
  });
}

class CategoryShare {
  final String categoryName;
  final int amountInCents;
  final double percentage;

  const CategoryShare({
    required this.categoryName,
    required this.amountInCents,
    required this.percentage,
  });
}

final dashboardBiMetricsProvider = FutureProvider<DashboardBiMetrics>((ref) async {
  final (totalReceivable, totalPayable) = await ref.watch(businessSummaryProvider.future);
  final vouchers = await ref.watch(vouchersListProvider(null).future);

  int totalIncome = 0;
  int totalExpense = 0;

  final Map<String, int> monthlyIncome = {};
  final Map<String, int> monthlyExpense = {};
  final Map<String, int> expenseCategories = {};

  final now = DateTime.now();
  final monthNames = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  // Seed last 4 months
  for (int i = 3; i >= 0; i--) {
    final d = DateTime(now.year, now.month - i, 1);
    final key = '${monthNames[d.month - 1]} ${d.year.toString().substring(2)}';
    monthlyIncome[key] = 0;
    monthlyExpense[key] = 0;
  }

  for (final v in vouchers) {
    final isIncome = v.type == VoucherType.sales || v.type == VoucherType.receipt || v.type == VoucherType.income;
    final isExpense = v.type == VoucherType.purchase || v.type == VoucherType.payment || v.type == VoucherType.expense;

    if (isIncome) {
      totalIncome += v.totalAmountInCents;
      final mKey = '${monthNames[v.date.month - 1]} ${v.date.year.toString().substring(2)}';
      if (monthlyIncome.containsKey(mKey)) {
        monthlyIncome[mKey] = (monthlyIncome[mKey] ?? 0) + v.totalAmountInCents;
      }
    } else if (isExpense) {
      totalExpense += v.totalAmountInCents;
      final mKey = '${monthNames[v.date.month - 1]} ${v.date.year.toString().substring(2)}';
      if (monthlyExpense.containsKey(mKey)) {
        monthlyExpense[mKey] = (monthlyExpense[mKey] ?? 0) + v.totalAmountInCents;
      }
      final cat = (v.narration != null && v.narration!.trim().isNotEmpty)
          ? v.narration!.trim()
          : (v.type == VoucherType.purchase ? 'Stock Purchases' : (v.type == VoucherType.expense ? 'Expenses' : 'Vendor Payments'));
      expenseCategories[cat] = (expenseCategories[cat] ?? 0) + v.totalAmountInCents;
    }
  }

  final trends = monthlyIncome.keys.map((k) {
    return MonthlyTrendPoint(
      monthLabel: k,
      incomeInCents: monthlyIncome[k] ?? 0,
      expenseInCents: monthlyExpense[k] ?? 0,
    );
  }).toList();

  final sortedCategories = expenseCategories.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final top5 = sortedCategories.take(5).map((e) {
    final pct = totalExpense > 0 ? (e.value / totalExpense) * 100 : 0.0;
    return CategoryShare(categoryName: e.key, amountInCents: e.value, percentage: pct);
  }).toList();

  final salesVelocity = totalIncome > 0 ? (totalIncome / 30.0) : 0.0;

  return DashboardBiMetrics(
    totalIncomeInCents: totalIncome,
    totalExpenseInCents: totalExpense,
    netProfitInCents: totalIncome - totalExpense,
    totalReceivableInCents: totalReceivable,
    totalPayableInCents: totalPayable,
    salesVelocityPerDayInCents: salesVelocity,
    monthlyTrends: trends,
    topExpenseCategories: top5,
  );
});

