import 'report_models.dart';

/// Core accounting statements available to every Ledger workspace.
/// Retired ERP reports are intentionally omitted; their historical data remains
/// in the database for sync and migration compatibility.
class ReportCatalog {
  static const Set<String> coreStatementIds = {
    'rpt_balance_sheet',
    'rpt_pnl',
    'rpt_trial_balance',
    'rpt_cash_flow',
  };

  static const List<ReportMetadata> allReports = [
    ReportMetadata(
      id: 'rpt_balance_sheet',
      title: 'Balance Sheet',
      category: ReportCategory.financial,
      description: 'Assets, liabilities, and equity at a point in time.',
      iconCode: 'account_balance',
    ),
    ReportMetadata(
      id: 'rpt_pnl',
      title: 'Profit & Loss Statement',
      category: ReportCategory.financial,
      description: 'Income, expenses, and net profit for a selected period.',
      iconCode: 'trending_up',
    ),
    ReportMetadata(
      id: 'rpt_trial_balance',
      title: 'Trial Balance',
      category: ReportCategory.financial,
      description: 'Account balances with total debits and credits.',
      iconCode: 'balance',
    ),
    ReportMetadata(
      id: 'rpt_cash_flow',
      title: 'Cash Flow Statement',
      category: ReportCategory.financial,
      description: 'Cash inflows and outflows for a selected period.',
      iconCode: 'payments',
    ),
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
      description: 'Posted cash and bank receipts and payments.',
    ),
    ReportMetadata(
      id: 'rpt_general_ledger',
      title: 'General Ledger',
      category: ReportCategory.financial,
      description: 'Posted journal lines with opening and running balances.',
    ),
    ReportMetadata(
      id: 'rpt_cash_bank_book',
      title: 'Cash & Bank Book',
      category: ReportCategory.financial,
      description: 'Posted cash and bank movements with running balances.',
    ),
    ReportMetadata(
      id: 'rpt_journal_register',
      title: 'Journal Register',
      category: ReportCategory.financial,
      description: 'Posted journals with total debits and credits.',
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
      description:
          'Posted income and expense accounts for the selected period.',
    ),
    ReportMetadata(
      id: 'rpt_account_group_summary',
      title: 'Account Group Summary',
      category: ReportCategory.financial,
      description: 'Account balances grouped by the five account categories.',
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
      description: 'Open invoices and bills with paid and remaining balances.',
    ),
    ReportMetadata(
      id: 'rpt_transaction_audit',
      title: 'Transaction Audit',
      category: ReportCategory.financial,
      description:
          'Voucher changes, voids, replacements, and journal postings.',
    ),
  ];

  static List<ReportMetadata> getByCategory(ReportCategory category) =>
      allReports.where((report) => report.category == category).toList();

  static ReportMetadata? getById(String id) {
    for (final report in allReports) {
      if (report.id == id) return report;
    }
    return null;
  }
}
