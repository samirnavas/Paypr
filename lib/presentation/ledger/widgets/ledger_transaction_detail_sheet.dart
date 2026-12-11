import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/adaptive_theme.dart';
import '../../../core/utils/adaptive_page_route.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/widgets/adaptive_confirm_dialog.dart';
import '../../../core/widgets/draggable_modal_sheet.dart';
import '../../../data/models/rbac_model.dart';
import '../../../data/models/voucher_model.dart';
import '../../providers/company_providers.dart';
import '../../providers/ledger_providers.dart';
import '../../providers/rbac_providers.dart';
import '../../providers/voucher_providers.dart';
import '../voucher_composer_screen.dart';
import 'ledger_transaction_tile.dart';

/// Adaptive detail sheet for Ledger vouchers and standalone journals.
Future<void> showLedgerTransactionDetailSheet({
  required BuildContext context,
  required WidgetRef ref,
  VoucherModel? voucher,
  JournalModel? journal,
}) async {
  assert(voucher != null || journal != null);
  HapticFeedback.lightImpact();

  final isIos = AdaptiveThemeHelper.isIos(context);
  final isDark = Theme.of(context).brightness == Brightness.dark;
  final currency = ref.read(activeCompanyProvider).currencyCode;
  final canVoid = ref.read(rbacPermissionProvider(UserAction.voidEntry));

  String money(int cents) =>
      CurrencyFormatter.format(cents, currencyCode: currency);

  final v = voucher;
  final j = journal;
  final isObligation =
      v != null &&
      (v.type == VoucherType.sales || v.type == VoucherType.purchase) &&
      v.paymentMode == PaymentMode.credit;
  final label = v != null ? ledgerActionLabel(v.type) : 'Journal';
  final reference = v?.voucherNumber ?? j!.journalNumber;
  final amountCents = v?.totalAmountInCents ?? j!.totalDebit;
  final date = v?.date ?? j!.date;
  final narration = v?.narration ?? j?.narration;
  final isVoided =
      v?.status == VoucherStatus.voided || j?.status == 'voided';
  final isDraft = v?.status == VoucherStatus.draft;
  final editable =
      v != null &&
      v.items.isEmpty &&
      (v.status == VoucherStatus.draft || v.status == VoucherStatus.posted) &&
      [
        VoucherType.receipt,
        VoucherType.payment,
        VoucherType.sales,
        VoucherType.purchase,
        VoucherType.contra,
      ].contains(v.type);

  await showModalBottomSheet<void>(
    context: context,
    showDragHandle: false,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: isIos
        ? (isDark
              ? CupertinoColors.systemBackground.darkColor
              : CupertinoColors.systemGroupedBackground)
        : Theme.of(context).colorScheme.surfaceContainerLow,
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    barrierColor: Colors.black.withValues(alpha: 0.35),
    builder: (sheetContext) => Consumer(
      builder: (sheetContext, sheetRef, _) {
        final summaries =
            sheetRef.watch(voucherSettlementSummariesProvider).asData?.value ??
            const {};
        final journals =
            sheetRef.watch(journalEntriesProvider).asData?.value ??
            const <JournalModel>[];
        final accounts =
            sheetRef.watch(chartOfAccountsProvider).asData?.value ??
            const <AccountModel>[];
        final journalForDetails = j ??
            (v == null
                ? null
                : journals
                    .where((candidate) => candidate.voucherId == v.id)
                    .firstOrNull);
        final allVouchers =
            sheetRef.watch(vouchersListProvider(null)).asData?.value ??
            const <VoucherModel>[];
        final summary = v != null ? summaries[v.id] : null;
        final originalCents = summary?.totalInCents ?? amountCents;
        final settledCents = summary?.allocatedInCents ?? 0;
        final remainingCents = summary?.outstandingInCents ?? originalCents;

        final linkedPayments = v == null || !isObligation
            ? const <({VoucherModel payment, int amountInCents})>[]
            : [
                for (final other in allVouchers)
                  if (other.status == VoucherStatus.posted)
                    for (final alloc in other.allocations)
                      if (alloc.targetVoucherId == v.id &&
                          alloc.amountInCents > 0)
                        (payment: other, amountInCents: alloc.amountInCents),
              ];

        final canSettle =
            v != null &&
            isObligation &&
            v.status == VoucherStatus.posted &&
            remainingCents > 0;
        final colorScheme = Theme.of(sheetContext).colorScheme;
        final textTheme = Theme.of(sheetContext).textTheme;

      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day);
      final isOverdue =
          isObligation &&
          !isVoided &&
          remainingCents > 0 &&
          v.dueDate != null &&
          v.dueDate!.isBefore(today);
      final settlementStatus = !isObligation
          ? null
          : (isVoided
                ? 'Voided'
                : (remainingCents <= 0
                      ? 'Settled'
                      : (isOverdue
                            ? 'Overdue'
                            : (settledCents > 0 ? 'Partial' : 'Open'))));

      return SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const ModalDragHandle(margin: EdgeInsets.only(bottom: 12)),
              Row(
                children: [
                  Icon(
                    isIos
                        ? CupertinoIcons.doc_text
                        : Icons.receipt_long_rounded,
                    size: 20,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 8),
                  const Text(
                    'Transaction details',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Container(
                padding: const EdgeInsets.all(18),
                decoration: BoxDecoration(
                  color: isIos
                      ? (isDark
                            ? CupertinoColors.systemGrey6
                            : CupertinoColors.white)
                      : colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: colorScheme.outlineVariant.withValues(
                      alpha: isDark ? 0.3 : 0.5,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      children: [
                        _BadgePill(
                          text: label.toUpperCase(),
                          bg: colorScheme.secondaryContainer,
                          fg: colorScheme.onSecondaryContainer,
                        ),
                        _BadgePill(
                          text: isObligation
                              ? 'OBLIGATION'
                              : 'MONEY MOVEMENT',
                          bg: colorScheme.surfaceContainerHighest,
                          fg: colorScheme.onSurfaceVariant,
                        ),
                        if (isDraft)
                          _BadgePill(
                            text: 'DRAFT',
                            bg: colorScheme.tertiaryContainer,
                            fg: colorScheme.onTertiaryContainer,
                          ),
                        if (isVoided)
                          _BadgePill(
                            text: 'VOIDED',
                            bg: colorScheme.errorContainer,
                            fg: colorScheme.onErrorContainer,
                          ),
                      ],
                    ),
                    const SizedBox(height: 14),
                    Text(
                      money(amountCents),
                      style: textTheme.headlineMedium?.copyWith(
                        fontWeight: FontWeight.w800,
                        decoration:
                            isVoided ? TextDecoration.lineThrough : null,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 12),
                    _InfoRow(label: 'Number', value: reference),
                    if (v?.partyName != null)
                      _InfoRow(label: 'Entity', value: v!.partyName!),
                    _InfoRow(
                      label: 'Date',
                      value: DateFormatter.formatFull(date),
                    ),
                    if (v?.dueDate != null)
                      _InfoRow(
                        label: 'Due date',
                        value: DateFormatter.formatFull(v!.dueDate!),
                      ),
                    if (v != null && v.paymentMode != PaymentMode.credit)
                      _InfoRow(
                        label: 'Payment',
                        value: v.paymentMode.displayName,
                      ),
                    if (v?.referenceNumber != null &&
                        v!.referenceNumber!.isNotEmpty)
                      _InfoRow(
                        label: 'Reference',
                        value: v.referenceNumber!,
                      ),
                    if (narration != null && narration.isNotEmpty)
                      _InfoRow(label: 'Notes', value: narration),
                    if (v?.receiptPhotoUrl != null &&
                        v!.receiptPhotoUrl!.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Icon(
                            Icons.attach_file,
                            size: 16,
                            color: colorScheme.primary,
                          ),
                          const SizedBox(width: 6),
                          Text(
                            'Receipt attached',
                            style: textTheme.bodySmall?.copyWith(
                              color: colorScheme.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
              if (journalForDetails case final postedJournal?
                  when postedJournal.lines.isNotEmpty) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: isIos
                        ? (isDark
                              ? CupertinoColors.systemGrey6
                              : CupertinoColors.white)
                        : colorScheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(
                        alpha: isDark ? 0.3 : 0.5,
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        'Journal lines',
                        style: textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final line in postedJournal.lines)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 5),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  accounts
                                          .where((account) =>
                                              account.id == line.accountId)
                                          .firstOrNull
                                          ?.name ??
                                      line.accountName ??
                                      line.accountId,
                                  style: textTheme.bodyMedium,
                                ),
                              ),
                              SizedBox(
                                width: 108,
                                child: Text(
                                  line.debitInCents > 0
                                      ? '${money(line.debitInCents)} Dr'
                                      : '${money(line.creditInCents)} Cr',
                                  textAlign: TextAlign.end,
                                  style: textTheme.bodyMedium?.copyWith(
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      const Divider(height: 16),
                      _InfoRow(
                        label: 'Total debits',
                        value: money(postedJournal.totalDebit),
                      ),
                      _InfoRow(
                        label: 'Total credits',
                        value: money(postedJournal.totalCredit),
                      ),
                    ],
                  ),
                ),
              ],
              if (isObligation) ...[
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: isIos
                        ? (isDark
                              ? CupertinoColors.systemGrey6
                              : CupertinoColors.white)
                        : colorScheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: colorScheme.outlineVariant.withValues(
                        alpha: isDark ? 0.3 : 0.5,
                      ),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              'Settlement status',
                              style: textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (settlementStatus != null)
                            _BadgePill(
                              text: settlementStatus,
                              bg: remainingCents <= 0
                                  ? colorScheme.primaryContainer
                                  : (isOverdue
                                        ? colorScheme.errorContainer
                                        : colorScheme.secondaryContainer),
                              fg: remainingCents <= 0
                                  ? colorScheme.onPrimaryContainer
                                  : (isOverdue
                                        ? colorScheme.onErrorContainer
                                        : colorScheme.onSecondaryContainer),
                            ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      _InfoRow(
                        label: 'Original',
                        value: money(originalCents),
                      ),
                      _InfoRow(label: 'Settled', value: money(settledCents)),
                      _InfoRow(
                        label: 'Remaining',
                        value: money(remainingCents),
                      ),
                      if (linkedPayments.isNotEmpty) ...[
                        const Divider(height: 16),
                        Text(
                          'Linked payments',
                          style: textTheme.labelMedium?.copyWith(
                            color: colorScheme.onSurfaceVariant,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const SizedBox(height: 4),
                        for (final lp in linkedPayments)
                          Padding(
                            padding: const EdgeInsets.only(top: 4),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    '${lp.payment.voucherNumber} · ${DateFormatter.formatShortDate(lp.payment.date)}',
                                    style: textTheme.bodySmall,
                                  ),
                                ),
                                Text(
                                  money(lp.amountInCents),
                                  style: textTheme.bodySmall?.copyWith(
                                    fontWeight: FontWeight.w700,
                                    fontFeatures: const [
                                      FontFeature.tabularFigures(),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ],
              const SizedBox(height: 16),
              if (canSettle) ...[
                FilledButton.icon(
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(46),
                    shape: const StadiumBorder(),
                  ),
                  onPressed: () {
                    Navigator.of(sheetContext).pop();
                    Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => VoucherComposerScreen(
                          initialType: v.type == VoucherType.sales
                              ? VoucherType.receipt
                              : VoucherType.payment,
                          initialPartyId: v.partyId,
                          initialAllocateVoucherId: v.id,
                        ),
                      ),
                    );
                  },
                  icon: Icon(
                    v.type == VoucherType.sales
                        ? Icons.south_west_rounded
                        : Icons.north_east_rounded,
                    size: 18,
                  ),
                  label: Text(
                    v.type == VoucherType.sales
                        ? 'Receive Payment (${money(remainingCents)})'
                        : 'Make Payment (${money(remainingCents)})',
                  ),
                ),
                const SizedBox(height: 10),
              ],
              if (editable || (v != null && v.status == VoucherStatus.posted && canVoid))
                Row(
                  children: [
                    if (v.status == VoucherStatus.posted && canVoid) ...[
                      Expanded(
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            foregroundColor: colorScheme.error,
                            side: BorderSide(color: colorScheme.error),
                            minimumSize: const Size.fromHeight(46),
                            shape: const StadiumBorder(),
                          ),
                          onPressed: () async {
                            final confirmed = await showAdaptiveConfirmDialog(
                              context: sheetContext,
                              title: 'Void transaction?',
                              message:
                                  'This reverses the posting and preserves audit history.',
                              confirmLabel: 'Void',
                              cancelLabel: 'Cancel',
                              isDestructive: true,
                            );
                            if (!confirmed) return;
                            await ref
                                .read(voucherControllerProvider.notifier)
                                .voidVoucher(v.id);
                            if (sheetContext.mounted) {
                              Navigator.of(sheetContext).pop();
                            }
                          },
                          icon: const Icon(Icons.block_outlined, size: 18),
                          label: const Text('Void'),
                        ),
                      ),
                      if (editable) const SizedBox(width: 12),
                    ],
                    if (editable)
                      Expanded(
                        child: FilledButton.tonalIcon(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(46),
                            shape: const StadiumBorder(),
                          ),
                          onPressed: () {
                            Navigator.of(sheetContext).pop();
                            Navigator.of(context).push(
                              createAdaptivePageRoute(
                                builder: (_) => VoucherComposerScreen(
                                  initialType: v.type,
                                  existing: v,
                                ),
                              ),
                            );
                          },
                          icon: const Icon(Icons.edit_outlined, size: 18),
                          label: const Text('Edit'),
                        ),
                      ),
                  ],
                ),
            ],
          ),
        ),
      );
      },
    ),
  );
}

class _BadgePill extends StatelessWidget {
  const _BadgePill({required this.text, required this.bg, required this.fg});

  final String text;
  final Color bg;
  final Color fg;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        text,
        style: TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.w800,
          color: fg,
        ),
      ),
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 88,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                color: colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }
}
