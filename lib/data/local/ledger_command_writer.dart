import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../core/network/ledger_sync_serializer.dart';
import '../../core/network/drift_ledger_projection.dart'
    show
        hasReplicatedLedgerJournal,
        readLedgerAccountBindings,
        readReplicatedJournalFacts;
import '../../core/network/sync_codec.dart';
import '../../core/services/expense_receipt_store.dart'
    show readLocalExpenseReceipt;
import '../models/journal_model.dart';
import '../models/transaction_model.dart';
import '../models/voucher_model.dart';
import 'database.dart';
import 'guest_workspace_transfer.dart' show guestReceiptPreferenceKey;
import 'outbox_helper.dart';

/// Stages immutable intents in the same Drift transaction as optimistic edits.
/// SyncEngine moves them to the workspace command outbox before sending.
final class LedgerCommandWriter {
  final AppDatabase db;
  final String company;
  final String workspace;
  final Map<String, String> _accountBindings;

  LedgerCommandWriter._(
    this.db,
    this.company,
    this.workspace,
    this._accountBindings,
  );

  static Future<LedgerCommandWriter?> forCompany(
    AppDatabase db,
    String company,
  ) async {
    if (!LedgerSyncSerializer.isUuid(db.userId)) return null;
    final details = await (db.select(
      db.companies,
    )..where((row) => row.id.equals(company))).getSingleOrNull();
    final workspace = details?.profileId ?? company;
    if (!LedgerSyncSerializer.isUuid(workspace)) return null;
    final profile = await (db.select(
      db.profiles,
    )..where((row) => row.id.equals(workspace))).getSingleOrNull();
    if (profile == null || profile.profileType != 'ledger') return null;
    if (profile.ownerId == null && details?.ownerId == null) return null;
    if (profile.ownerId != db.userId ||
        (details?.ownerId != null && details!.ownerId != db.userId) ||
        (details != null && details.mode != 'ledger')) {
      throw StateError('Ledger workspace belongs to another scope.');
    }
    if (!profile.isActive || profile.isDeleted || details?.isDeleted == true) {
      throw StateError('Ledger workspace is read-only.');
    }
    return LedgerCommandWriter._(
      db,
      company,
      workspace,
      await readLedgerAccountBindings(db, workspace, company),
    );
  }

  String id(String entity, String localId) => entity == 'account'
      ? _accountBindings[localId] ??
            LedgerSyncSerializer.accountId(workspace, company, localId)
      : LedgerSyncSerializer.entityId(workspace, entity, localId);

  Future<void> stage(String kind, Map<String, dynamic> data) => enqueueMutation(
    db: db,
    table: ledgerCommandOutboxTable,
    recordId: const Uuid().v4(),
    type: 'INSERT',
    fullRowMap: {'profile_id': workspace, 'kind': kind, 'data': data},
  );

  Future<void> blocked(String reason, String entityId) =>
      stage('unsupported', {'reason': reason, 'id': entityId});

  Future<String?> receiptObjectKey(String? source) async {
    if (source == null || source.isEmpty) return null;
    if (source.startsWith('paypr-receipt:') ||
        source.startsWith('workspaces/')) {
      return LedgerSyncSerializer.receiptKey(workspace, source);
    }
    final uri = Uri.tryParse(source);
    if (uri == null ||
        (uri.hasScheme &&
            !const {'data', 'file'}.contains(uri.scheme) &&
            !RegExp(r'^[A-Za-z]:[\\/]').hasMatch(source))) {
      throw UnsupportedError(
        'Ledger receipt needs the original file on this device.',
      );
    }
    final digest = sha256.convert(utf8.encode(source)).toString();
    final key = 'workspaces/$workspace/${id('receipt', digest)}';
    await db
        .into(db.userPreferences)
        .insertOnConflictUpdate(
          UserPreferencesCompanion.insert(
            profileId: Value(workspace),
            key: guestReceiptPreferenceKey(key),
            value: source,
          ),
        );
    return key;
  }

  Future<void> writeEntity(
    String entity,
    String localId,
    int revision,
    Map<String, dynamic> fields,
  ) => stage('write_entity', {
    'table': 'ledger_$entity',
    'id': id(switch (entity) {
      'parties' => 'party',
      'accounts' => 'account',
      'inventory_items' => 'inventory_item',
      'vouchers' => 'voucher',
      'voucher_lines' => 'voucher_line',
      _ => throw ArgumentError.value(entity),
    }, localId),
    'expected_revision': revision,
    'fields': fields,
  });

  Future<void> party(
    String localId,
    Map<String, dynamic> fields, {
    bool ensure = false,
    bool allowArchived = false,
  }) async {
    final row =
        await (db.select(db.parties)..where(
              (row) => row.id.equals(localId) & row.companyId.equals(company),
            ))
            .getSingleOrNull();
    if (row == null || (row.isDeleted && !allowArchived)) {
      throw StateError('Party is unavailable in this Ledger workspace.');
    }
    if (ensure && row.revision > 0) return;
    await writeEntity('parties', localId, row.revision, {
      if (row.revision == 0) ...{
        'name': row.name,
        'phone': row.phoneNumber,
        'party_type': row.type.name,
      },
      ...fields,
    });
    await (db.update(db.parties)..where(
          (entry) => entry.id.equals(localId) & entry.companyId.equals(company),
        ))
        .write(PartiesCompanion(revision: Value(row.revision + 1)));
  }

  Future<void> account(
    String localId, {
    Set<String>? visiting,
    bool ensure = true,
  }) async {
    final row =
        await (db.select(db.accounts)..where(
              (row) => row.id.equals(localId) & row.companyId.equals(company),
            ))
            .getSingleOrNull();
    if (row == null || row.isDeleted || (ensure && !row.isActive)) {
      throw StateError('Account is unavailable in this Ledger workspace.');
    }
    if (ensure && row.revision > 0) return;
    final parents = visiting ?? <String>{};
    if (!parents.add(localId)) throw StateError('Ledger account parent cycle.');
    final parent = row.parentAccountId;
    if (parent != null) await account(parent, visiting: parents);
    await writeEntity('accounts', localId, row.revision, {
      'code': row.code,
      'name': row.name,
      'account_type': row.type,
      'system_key': row.isSystem
          ? LedgerSyncSerializer.systemKey(company, localId)
          : null,
      'parent_account_id': parent == null ? null : id('account', parent),
      'description': row.description,
      'archived_at': row.isActive ? null : encodeTime(row.updatedAt),
    });
    await (db.update(db.accounts)..where(
          (entry) => entry.id.equals(localId) & entry.companyId.equals(company),
        ))
        .write(AccountsCompanion(revision: Value(row.revision + 1)));
  }

  Future<void> inventory(String localId, {bool ensure = false}) async {
    final row =
        await (db.select(db.inventoryItems)..where(
              (row) => row.id.equals(localId) & row.companyId.equals(company),
            ))
            .getSingleOrNull();
    if (row == null || row.isDeleted || (ensure && !row.isActive)) {
      throw StateError(
        'Inventory item is unavailable in this Ledger workspace.',
      );
    }
    if (ensure && row.revision > 0) return;
    await writeEntity('inventory_items', localId, row.revision, {
      'sku': row.sku,
      'name': row.name,
      'description': row.description,
      'unit': row.unit,
      'purchase_price_minor': row.purchasePriceInCents,
      'sale_price_minor': row.sellingPriceInCents,
      'minimum_stock_qty': row.minimumStockAlert.toString(),
      'tax_item_code': row.hsnCode,
      'tax_rate_pct': row.taxRatePercent.toString(),
      'archived_at': row.isActive ? null : encodeTime(row.updatedAt),
    });
    await (db.update(db.inventoryItems)..where(
          (entry) => entry.id.equals(localId) & entry.companyId.equals(company),
        ))
        .write(InventoryItemsCompanion(revision: Value(row.revision + 1)));
  }

  Future<void> stock({
    required String movement,
    required String item,
    required String kind,
    required double quantity,
    required DateTime date,
    String? note,
  }) async {
    if (!quantity.isFinite ||
        quantity == 0 ||
        (kind == 'wastage' && quantity > 0)) {
      throw ArgumentError('Invalid Ledger stock movement quantity.');
    }
    await inventory(item, ensure: true);
    await stage('stock_movement', {
      'id': id('stock', movement),
      'inventory_item_id': id('inventory_item', item),
      'movement_kind': kind,
      'quantity_delta': quantity.toString(),
      'effective_on': LedgerSyncSerializer.date(date),
      'note': note,
    });
  }

  Future<JournalModel> localJournal(String journalId) async {
    final header =
        await (db.select(db.journals)..where(
              (row) => row.id.equals(journalId) & row.companyId.equals(company),
            ))
            .getSingle();
    final rows =
        await (db.select(db.journalLines)..where(
              (row) =>
                  row.journalId.equals(journalId) &
                  row.companyId.equals(company) &
                  row.isDeleted.equals(false),
            ))
            .get();
    return JournalModel(
      id: journalId,
      companyId: company,
      journalNumber: header.journalNumber,
      voucherId: header.voucherId,
      date: header.date,
      narration: header.narration,
      createdAt: header.createdAt,
      updatedAt: header.updatedAt,
      lines: [
        for (final row in rows)
          JournalLineModel(
            id: row.id,
            companyId: company,
            journalId: journalId,
            accountId: row.accountId,
            partyId: row.partyId,
            debitInCents: row.debitInCents,
            creditInCents: row.creditInCents,
            narration: row.narration,
            createdAt: row.createdAt,
            updatedAt: row.updatedAt,
          ),
      ],
    );
  }

  Future<Map<String, dynamic>> posting(
    JournalModel journal, {
    required String source,
    int? voucherRevision,
    String? activityKind,
    String? paymentMethod,
    String? receipt,
  }) async {
    if (journal.companyId != company) {
      throw StateError('Foreign Ledger journal.');
    }
    final payload = LedgerSyncSerializer.journal(
      workspace,
      journal,
      source: source,
      voucherRevision: voucherRevision,
      activityKind: activityKind,
      paymentMethod: paymentMethod,
      receipt: await receiptObjectKey(receipt),
      accountBindings: _accountBindings,
    );
    for (final line in journal.lines) {
      await account(line.accountId);
      if (!LedgerSyncSerializer.isControl(company, line.accountId)) continue;
      final row =
          await (db.select(db.parties)..where(
                (row) =>
                    row.id.equals(line.partyId!) &
                    row.companyId.equals(company),
              ))
              .getSingleOrNull();
      final key = LedgerSyncSerializer.systemKey(company, line.accountId);
      if (row == null ||
          (key == 'accounts_receivable'
              ? row.type.name != 'customer'
              : row.type.name != 'supplier')) {
        throw StateError('Party type must match the Ledger control account.');
      }
      await party(row.id, const {}, ensure: true);
    }
    return payload;
  }

  Future<void> post(JournalModel journal, {required String source}) async =>
      stage('post_journal', await posting(journal, source: source));

  /// Rebuilds an old receipt-blocked intent only when its exact local posting
  /// and original attachment still identify the activity.
  Future<bool> recoverReceiptPosting(String entryId) async {
    if (entryId.startsWith('entry_init_') || entryId.startsWith('corrected_')) {
      return false;
    }
    final entry =
        await (db.select(db.ledgerEntries)..where(
              (row) =>
                  row.companyId.equals(company) &
                  row.id.equals(entryId) &
                  row.isDeleted.equals(false) &
                  row.isVoided.equals(false),
            ))
            .getSingleOrNull();
    final journalId = 'jnl_entry_$entryId';
    if (entry?.receiptPhotoUrl == null || await hasLocalPosting(journalId)) {
      return false;
    }
    final header =
        await (db.select(db.journals)..where(
              (row) =>
                  row.companyId.equals(company) &
                  row.id.equals(journalId) &
                  row.isDeleted.equals(false) &
                  row.status.equals('posted'),
            ))
            .getSingleOrNull();
    if (header == null) return false;
    final party =
        await (db.select(db.parties)..where(
              (row) =>
                  row.companyId.equals(company) &
                  row.id.equals(entry!.partyId) &
                  row.isDeleted.equals(false),
            ))
            .getSingleOrNull();
    if (party == null) return false;
    final source = entry!.receiptPhotoUrl!;
    // Never replace an unresolved queue item with an upload that cannot run.
    try {
      await readLocalExpenseReceipt(source);
    } catch (_) {
      return false;
    }
    await stage(
      'post_journal',
      await posting(
        await localJournal(journalId),
        source: 'party_activity',
        activityKind:
            (entry.entryKind == null
                ? isLedgerPayment(party.type, entry.type)
                : entry.entryKind == LedgerEntryKind.payment)
            ? 'payment'
            : 'credit',
        paymentMethod:
            entry.paymentMethod ?? LedgerPaymentMethod.read(entry.note)?.name,
        receipt: source,
      ),
    );
    return true;
  }

  /// Retires only addressed legacy journal mutations already represented by
  /// the same immutable hosted posting. The local records stay as history.
  Future<bool> confirmsLegacyJournalMutation(
    SyncOutboxTableData queued,
    Map<String, dynamic> fields,
  ) async {
    if (queued.mutationType == 'DELETE' ||
        fields['is_deleted'] == true ||
        !const {'journals', 'journal_lines'}.contains(queued.targetTable)) {
      return false;
    }
    final isHeader = queued.targetTable == 'journals';
    final localId = isHeader
        ? queued.recordId
        : fields['journal_id'] as String?;
    if (localId == null) return false;
    final facts = await readReplicatedJournalFacts(
      db,
      workspace,
      id('journal', localId),
    );
    if (facts.length < 3) return false;
    final header = facts.first;
    final hostedLines = {for (final fact in facts.skip(1)) fact['id']: fact};
    final local =
        await (db.select(db.journals)..where(
              (row) =>
                  row.companyId.equals(company) &
                  row.id.equals(localId) &
                  row.isDeleted.equals(false) &
                  row.status.equals('posted'),
            ))
            .getSingleOrNull();
    if (local == null ||
        header['effective_on'] != LedgerSyncSerializer.date(local.date) ||
        header['narration'] != local.narration ||
        header['voucher_id'] !=
            (local.voucherId == null
                ? null
                : id('voucher', local.voucherId!))) {
      return false;
    }
    final lines =
        await (db.select(db.journalLines)..where(
              (row) =>
                  row.companyId.equals(company) &
                  row.journalId.equals(localId) &
                  row.isDeleted.equals(false),
            ))
            .get();
    if (lines.length != hostedLines.length) return false;
    for (final line in lines) {
      final hosted = hostedLines[id('journal_line', line.id)];
      if (hosted == null ||
          hosted['account_id'] != id('account', line.accountId) ||
          hosted['party_id'] !=
              (line.partyId == null ? null : id('party', line.partyId!)) ||
          hosted['debit_minor'].toString() != line.debitInCents.toString() ||
          hosted['credit_minor'].toString() != line.creditInCents.toString() ||
          hosted['narration'] != line.narration) {
        return false;
      }
    }
    if (isHeader) {
      final queuedDate = DateTime.tryParse(fields['date']?.toString() ?? '');
      return queuedDate != null &&
          LedgerSyncSerializer.date(queuedDate.toLocal()) ==
              header['effective_on'] &&
          fields['status'] == 'posted' &&
          fields['narration'] == local.narration &&
          fields['voucher_id'] == local.voucherId &&
          fields['total_amount_in_cents'].toString() ==
              local.totalAmountInCents.toString();
    }
    final line = lines.where((item) => item.id == queued.recordId).firstOrNull;
    return line != null &&
        fields['account_id'] == line.accountId &&
        fields['party_id'] == line.partyId &&
        fields['debit_in_cents'].toString() == line.debitInCents.toString() &&
        fields['credit_in_cents'].toString() == line.creditInCents.toString() &&
        fields['narration'] == line.narration;
  }

  Map<String, dynamic> reversal(String original, DateTime date) =>
      LedgerSyncSerializer.reversal(workspace, original, date);

  /// Legacy row uploads do not establish a posting in the normalized ledger.
  Future<bool> hasLocalPosting(String journal) async {
    final journalId = id('journal', journal);
    if (await hasReplicatedLedgerJournal(db, workspace, journalId)) return true;
    final staged = await db
        .customSelect(
          r'''SELECT 1 FROM sync_outbox
          WHERE table_name = ? AND json_extract(payload, '$.profile_id') = ?
            AND (json_extract(payload, '$.kind') = 'post_journal'
                AND json_extract(payload, '$.data.id') = ?
              OR json_extract(payload, '$.kind') = 'replace_journal'
                AND json_extract(payload, '$.data.replacement.id') = ?)
          LIMIT 1''',
          variables: [
            Variable(ledgerCommandOutboxTable),
            Variable(workspace),
            Variable(journalId),
            Variable(journalId),
          ],
        )
        .getSingleOrNull();
    if (staged != null) return true;
    final storage = await db
        .customSelect(
          "SELECT 1 FROM sqlite_master WHERE type = 'table' "
          "AND name = 'workspace_command_outbox'",
        )
        .getSingleOrNull();
    if (storage == null) return false;
    return await db
            .customSelect(
              r'''SELECT 1 FROM workspace_command_outbox
          WHERE workspace_id = ? AND discarded = 0
            AND (kind = 'post_journal' AND json_extract(payload, '$.id') = ?
              OR kind = 'replace_journal' AND json_extract(payload, '$.replacement.id') = ?)
          LIMIT 1''',
              variables: [
                Variable(workspace),
                Variable(journalId),
                Variable(journalId),
              ],
            )
            .getSingleOrNull() !=
        null;
  }

  Future<void> voucher(
    VoucherModel voucher,
    VoucherTableData? existing,
    JournalModel? journal,
  ) async {
    final documentType = switch (voucher.type) {
      VoucherType.salesOrder => 'sales_order',
      VoucherType.purchaseOrder => 'purchase_order',
      VoucherType.expense || VoucherType.income || VoucherType.transfer => null,
      _ => voucher.type.name,
    };
    final draft = voucher.status == VoucherStatus.draft;
    final issue =
        voucher.type.isOrderOrEstimate &&
        (voucher.status == VoucherStatus.confirmed ||
            voucher.status == VoucherStatus.sent ||
            voucher.status == VoucherStatus.posted);
    if (documentType == null ||
        (!draft && !issue && journal == null) ||
        (existing != null && existing.status != 'draft') ||
        (issue && voucher.sourceVoucherId != null)) {
      await blocked('Unsupported Ledger voucher transition.', voucher.id);
      return;
    }
    if (voucher.irn != null ||
        voucher.signedQrCode != null ||
        voucher.eWayBillNumber != null) {
      await blocked(
        'Hosted vouchers cannot write tax issuance metadata.',
        voucher.id,
      );
      return;
    }
    final String? receipt;
    try {
      receipt = await receiptObjectKey(voucher.receiptPhotoUrl);
    } on UnsupportedError catch (error) {
      await blocked(
        error.message ?? 'Ledger voucher receipt is unavailable.',
        voucher.id,
      );
      return;
    }
    final source = voucher.sourceVoucherId;
    VoucherTableData? sourceVoucher;
    if (source != null) {
      sourceVoucher =
          await (db.select(db.vouchers)..where(
                (row) => row.id.equals(source) & row.companyId.equals(company),
              ))
              .getSingleOrNull();
      if (sourceVoucher == null ||
          sourceVoucher.isDeleted ||
          sourceVoucher.revision == 0 ||
          !const {
            'confirmed',
            'sent',
            'posted',
          }.contains(sourceVoucher.status)) {
        await blocked(
          'Voucher conversion needs an issued Ledger source.',
          voucher.id,
        );
        return;
      }
    }
    if (voucher.subtotalInCents < 0 ||
        voucher.taxInCents < 0 ||
        voucher.discountInCents < 0 ||
        voucher.discountInCents > voucher.subtotalInCents ||
        voucher.totalAmountInCents !=
            voucher.subtotalInCents -
                voucher.discountInCents +
                voucher.taxInCents) {
      throw ArgumentError('Ledger voucher totals do not reconcile.');
    }
    if (journal != null) {
      final lineTotal = voucher.items.fold<int>(
        0,
        (sum, item) => sum + item.totalInCents,
      );
      final lineTax = voucher.items.fold<int>(
        0,
        (sum, item) =>
            sum + item.cgstInCents + item.sgstInCents + item.igstInCents,
      );
      if (lineTax != voucher.taxInCents ||
          (voucher.items.isNotEmpty &&
              lineTotal != voucher.totalAmountInCents)) {
        throw ArgumentError(
          'Ledger voucher lines do not reconcile with the document.',
        );
      }
    }
    final partyId = voucher.partyId;
    if (partyId != null) await party(partyId, const {}, ensure: true);
    for (final accountId in [
      voucher.walletAccountId,
      voucher.toWalletAccountId,
      voucher.categoryAccountId,
    ].nonNulls) {
      await account(accountId);
    }
    var revision = existing?.revision ?? 0;
    final oldItems = jsonDecode(existing?.itemsJson ?? '[]') as List;
    final oldCount = oldItems.length;
    for (var i = 0; i < voucher.items.length; i++) {
      final item = voucher.items[i];
      if (_hasInventoryReference(voucher, item)) {
        await inventory(item.itemId, ensure: true);
      }
    }
    await writeEntity('vouchers', voucher.id, revision++, {
      'document_type': documentType,
      'document_on': LedgerSyncSerializer.date(voucher.date),
      'due_on': voucher.dueDate == null
          ? null
          : LedgerSyncSerializer.date(voucher.dueDate!),
      'party_id': partyId == null ? null : id('party', partyId),
      'source_voucher_id': source == null ? null : id('voucher', source),
      'settlement_account_id': _optionalId('account', voucher.walletAccountId),
      'destination_account_id': _optionalId(
        'account',
        voucher.toWalletAccountId,
      ),
      'classification_account_id': _optionalId(
        'account',
        voucher.categoryAccountId,
      ),
      'payment_method': voucher.paymentMode.name,
      'subtotal_minor': voucher.subtotalInCents,
      'discount_minor': voucher.discountInCents,
      'tax_minor': voucher.taxInCents,
      'total_minor': voucher.totalAmountInCents,
      'reference_number': voucher.referenceNumber,
      'note': voucher.narration,
      'place_of_supply_code': voucher.placeOfSupplyStateCode,
      'ship_to_address': voucher.shipToAddress,
      'ship_to_tax_registration_no': voucher.shipToGstin,
      'separate_ship_to': voucher.isBillToShipToDifferent,
      'receipt_object_key': receipt,
    });
    // Replacement lines get fresh IDs. The revision-derived generation lets a
    // later draft edit remove exactly the previous set without a local line table.
    final oldGeneration = (existing?.revision ?? 0) - oldCount;
    if (oldGeneration > 0) {
      for (var i = 0; i < oldCount; i++) {
        await stage('remove_draft_line', {
          'line_id':
              (oldItems[i] as Map)['ledgerLineId'] ??
              id('voucher_line', _voucherLine(voucher.id, oldGeneration, i)),
          'expected_revision': revision++,
        });
      }
    }
    final generation = revision;
    for (var i = 0; i < voucher.items.length; i++) {
      final item = voucher.items[i];
      await writeEntity(
        'voucher_lines',
        _voucherLine(voucher.id, generation, i),
        0,
        {
          'voucher_id': id('voucher', voucher.id),
          'line_no': i + 1,
          'inventory_item_id': _hasInventoryReference(voucher, item)
              ? id('inventory_item', item.itemId)
              : null,
          'description_snapshot': item.itemName,
          'sku_snapshot': item.sku,
          'tax_item_code_snapshot': item.hsnCode,
          'unit_snapshot': item.unit,
          'quantity': item.quantity.toString(),
          'unit_price_minor': item.unitPriceInCents,
          'discount_minor': item.discountInCents,
          'tax_rate_pct': item.taxRatePercent.toString(),
          'central_tax_minor': item.cgstInCents,
          'state_tax_minor': item.sgstInCents,
          'integrated_tax_minor': item.igstInCents,
          'line_total_minor': item.totalInCents,
        },
      );
      revision++;
    }
    if (journal != null) {
      await stage(
        'post_journal',
        await posting(journal, source: 'voucher', voucherRevision: revision++),
      );
      final converted = sourceVoucher;
      if (converted != null) {
        await (db.update(db.vouchers)..where(
              (row) =>
                  row.id.equals(converted.id) & row.companyId.equals(company),
            ))
            .write(VouchersCompanion(revision: Value(converted.revision + 1)));
      }
    } else if (issue) {
      await stage('issue_document', {
        'id': id('voucher', voucher.id),
        'expected_revision': revision++,
      });
    }
    await (db.update(db.vouchers)..where(
          (row) => row.id.equals(voucher.id) & row.companyId.equals(company),
        ))
        .write(VouchersCompanion(revision: Value(revision)));
  }

  String? _optionalId(String entity, String? value) =>
      value == null ? null : id(entity, value);

  String _voucherLine(String voucher, int generation, int index) =>
      jsonEncode([voucher, generation, index]);

  bool _hasInventoryReference(VoucherModel voucher, VoucherItemModel item) =>
      (voucher.type.isSalesDocument || voucher.type.isPurchaseDocument) &&
      item.itemId.isNotEmpty;
}
