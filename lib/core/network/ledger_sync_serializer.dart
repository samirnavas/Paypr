import 'dart:convert';

import 'package:uuid/uuid.dart';

import '../../data/models/account_model.dart';
import '../../data/models/journal_model.dart';
import '../../data/models/party_model.dart';
import '../../data/models/voucher_model.dart';
import 'sync_codec.dart';
import 'sync_contract.dart';

class LedgerSyncSerializer {
  static final _uuidPattern = RegExp(
    r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
    caseSensitive: false,
  );

  static bool isUuid(String value) => _uuidPattern.hasMatch(value);

  static String entityId(String workspace, String entity, String localId) {
    if (localId.isEmpty) throw ArgumentError('Ledger entity ID is empty.');
    if (isUuid(localId)) return localId.toLowerCase();
    return const Uuid().v5(
      workspace,
      jsonEncode(['paypr-ledger', entity, localId]),
    );
  }

  static String? systemKey(String company, String account) {
    final prefix = '${company}_';
    if (!account.startsWith(prefix)) return null;
    final key = account.substring(prefix.length);
    return switch (key) {
      DefaultAccounts.arId => 'accounts_receivable',
      DefaultAccounts.apId => 'accounts_payable',
      DefaultAccounts.cashId ||
      DefaultAccounts.bankId ||
      DefaultAccounts.inventoryId ||
      DefaultAccounts.inputGstId ||
      DefaultAccounts.inputCgstId ||
      DefaultAccounts.inputSgstId ||
      DefaultAccounts.inputIgstId ||
      DefaultAccounts.outputGstId ||
      DefaultAccounts.outputCgstId ||
      DefaultAccounts.outputSgstId ||
      DefaultAccounts.outputIgstId ||
      DefaultAccounts.capitalId ||
      DefaultAccounts.openingBalanceEquityId ||
      DefaultAccounts.retainedEarningsId ||
      DefaultAccounts.salesId ||
      DefaultAccounts.otherIncomeId ||
      DefaultAccounts.purchasesCogsId ||
      DefaultAccounts.directExpensesId ||
      DefaultAccounts.indirectExpensesId => key.substring(4),
      _ => null,
    };
  }

  static String accountId(String workspace, String company, String localId) {
    final key = systemKey(company, localId);
    return entityId(
      workspace,
      'account',
      key == null ? localId : 'system:$key',
    );
  }

  static String? localSystemAccountId(String company, String? key) {
    if (key == null) return null;
    final suffix = switch (key) {
      'accounts_receivable' => DefaultAccounts.arId,
      'accounts_payable' => DefaultAccounts.apId,
      _ => 'acc_$key',
    };
    final id = '${company}_$suffix';
    return systemKey(company, id) == key ? id : null;
  }

  static bool isControl(String company, String account) =>
      account == '${company}_${DefaultAccounts.arId}' ||
      account == '${company}_${DefaultAccounts.apId}';

  static String date(DateTime value) =>
      '${value.year.toString().padLeft(4, '0')}-'
      '${value.month.toString().padLeft(2, '0')}-'
      '${value.day.toString().padLeft(2, '0')}';

  static String? receiptKey(String workspace, String? value) {
    if (value == null) return null;
    const prefix = 'paypr-receipt:';
    final key = value.startsWith(prefix)
        ? value.substring(prefix.length)
        : value;
    final parts = key.split('/');
    if (parts.length != 3 ||
        parts[0] != 'workspaces' ||
        parts[1] != workspace ||
        !isUuid(parts[2]) ||
        key != key.toLowerCase()) {
      throw UnsupportedError(
        'Ledger receipt needs a private workspace object key.',
      );
    }
    return key;
  }

  static Map<String, dynamic> journal(
    String workspace,
    JournalModel journal, {
    required String source,
    int? voucherRevision,
    String? activityKind,
    String? paymentMethod,
    String? receipt,
    Map<String, String> accountBindings = const {},
  }) {
    if (!const {
          'manual',
          'opening',
          'party_activity',
          'voucher',
        }.contains(source) ||
        (source == 'voucher') != (journal.voucherId != null) ||
        (source == 'voucher' && (voucherRevision ?? 0) < 1) ||
        (source == 'party_activity' &&
            !const {'credit', 'payment'}.contains(activityKind))) {
      throw ArgumentError('Invalid Ledger journal source.');
    }
    if (source != 'party_activity' && receipt != null) {
      throw UnsupportedError('This Ledger journal cannot carry a receipt.');
    }
    if (!journal.isBalanced ||
        journal.lines.length < 2 ||
        journal.lines.length > 500) {
      throw ArgumentError('Ledger journal must have 2–500 balanced lines.');
    }
    final lines = <Map<String, dynamic>>[];
    final ids = <String>{};
    var controls = 0;
    for (final line in journal.lines) {
      if (line.companyId != journal.companyId ||
          line.journalId != journal.id ||
          !((line.debitInCents > 0 && line.creditInCents == 0) ||
              (line.creditInCents > 0 && line.debitInCents == 0)) ||
          !ids.add(entityId(workspace, 'journal_line', line.id))) {
        throw ArgumentError('Invalid Ledger journal line.');
      }
      final control = isControl(journal.companyId, line.accountId);
      if (control && line.partyId == null) {
        throw ArgumentError('Control accounts require a party.');
      }
      if (control) controls++;
      lines.add({
        'id': entityId(workspace, 'journal_line', line.id),
        'account_id': accountBindings[line.accountId] ??
            accountId(workspace, journal.companyId, line.accountId),
        if (control) 'party_id': entityId(workspace, 'party', line.partyId!),
        'debit_minor': line.debitInCents,
        'credit_minor': line.creditInCents,
        'narration': line.narration,
      });
    }
    if (source == 'party_activity' && controls != 1) {
      throw ArgumentError('Party activity requires one control line.');
    }
    return {
      'id': entityId(workspace, 'journal', journal.id),
      'source_kind': source,
      'effective_on': date(journal.date),
      'narration': journal.narration,
      if (source == 'voucher') ...{
        'voucher_id': entityId(workspace, 'voucher', journal.voucherId!),
        'expected_revision': voucherRevision!,
      },
      if (source == 'party_activity') ...{
        'party_activity_kind': activityKind,
        'payment_method': paymentMethod,
        'receipt_object_key': receiptKey(workspace, receipt),
      },
      'lines': lines,
    };
  }

  static Map<String, dynamic> reversal(
    String workspace,
    String original,
    DateTime dateOfReversal,
  ) => {
    'id': entityId(workspace, 'journal', 'reversal:$original'),
    'journal_id': entityId(workspace, 'journal', original),
    'effective_on': date(dateOfReversal),
  };

  static Map<String, dynamic> serializeParty(Party party, String profileId) {
    return {
      'id': party.id,
      'company_id': profileId,
      'name': party.name,
      'phone_number': party.phoneNumber,
      'type': party.type.name,
      'net_balance_in_cents': party.netBalanceInCents,
      'last_updated': encodeTime(party.lastUpdated),
    };
  }

  static Map<String, dynamic> serializeVoucher(
    VoucherModel voucher, {
    bool isDeleted = false,
    int revision = 0,
  }) {
    return {
      'id': voucher.id,
      'company_id': voucher.companyId,
      'voucher_number': voucher.voucherNumber,
      'type': voucher.type.name,
      'party_id': voucher.partyId,
      'party_name': voucher.partyName,
      'date': encodeTime(voucher.date),
      'status': voucher.status.name,
      'payment_mode': voucher.paymentMode.name,
      'subtotal_in_cents': voucher.subtotalInCents,
      'tax_in_cents': voucher.taxInCents,
      'discount_in_cents': voucher.discountInCents,
      'total_amount_in_cents': voucher.totalAmountInCents,
      'narration': voucher.narration,
      'reference_number': voucher.referenceNumber,
      'source_voucher_id': voucher.sourceVoucherId,
      'receipt_photo_url': voucher.receiptPhotoUrl,
      'category_account_id': voucher.categoryAccountId,
      'wallet_account_id': voucher.walletAccountId,
      'to_wallet_account_id': voucher.toWalletAccountId,
      'created_at': encodeTime(voucher.createdAt),
      'updated_at': encodeTime(voucher.updatedAt),
      'is_deleted': isDeleted,
      'revision': revision,
    };
  }

  static SyncMutationEnvelope wrapVoucher({
    required VoucherModel voucher,
    required SyncOperation operation,
    int revision = 0,
    bool isDeleted = false,
  }) {
    return SyncMutationEnvelope(
      id: 'mut_vch_${voucher.id}_$revision',
      profileId: voucher.companyId,
      domain: SyncDomain.ledger,
      entityType: SyncEntityType.voucher,
      entityId: voucher.id,
      operation: operation,
      payload: serializeVoucher(
        voucher,
        isDeleted: isDeleted,
        revision: revision,
      ),
      revision: revision,
      idempotencyKey: 'idem_vch_${voucher.id}_$revision',
      createdAt: DateTime.now(),
    );
  }
}
