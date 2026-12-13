import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/widgets/adaptive_sheet.dart';
import '../../../core/constants/colors.dart';
import '../../../core/constants/typography.dart';
import '../../../core/services/expense_receipt_store.dart';
import '../../../core/theme/adaptive_theme.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/widgets/draggable_modal_sheet.dart';
import '../../../data/models/party_model.dart';
import '../../../data/models/transaction_model.dart';

/// Shows transaction details and the actions allowed for that entry.
void showTransactionDetailSheet({
  required BuildContext context,
  required LedgerEntry entry,
  required Party party,
  bool readOnly = false,
  bool editable = true,
  String currencyCode = 'INR',
  required VoidCallback onEditEntry,
  required VoidCallback onVoidEntry,
  required void Function(BuildContext, LedgerEntry) onShowReceipt,
}) {
  HapticFeedback.lightImpact();
  final isIos = AdaptiveThemeHelper.isIos(context);
  final isDark = Theme.of(context).brightness == Brightness.dark;
  showAdaptiveSheet(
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
    builder: (_) => PartyTransactionDetails(
      entry: entry,
      party: party,
      readOnly: readOnly,
      editable: editable,
      currencyCode: currencyCode,
      onEditEntry: onEditEntry,
      onVoidEntry: onVoidEntry,
      onShowReceipt: onShowReceipt,
    ),
  );
}

class PartyTransactionDetails extends StatelessWidget {
  const PartyTransactionDetails({
    super.key,
    required this.entry,
    required this.party,
    required this.readOnly,
    required this.editable,
    required this.currencyCode,
    required this.onEditEntry,
    required this.onVoidEntry,
    required this.onShowReceipt,
    this.inline = false,
  });

  final LedgerEntry entry;
  final Party party;
  final bool readOnly;
  final bool editable;
  final String currencyCode;
  final VoidCallback onEditEntry;
  final VoidCallback onVoidEntry;
  final void Function(BuildContext, LedgerEntry) onShowReceipt;
  final bool inline;

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final method = entry.effectivePaymentMethod;
    final note = LedgerPaymentMethod.strip(entry.note);
    final isGave = entry.type == EntryType.gave;
    final color = isGave
        ? Theme.of(context).colorScheme.adjustment
        : Theme.of(context).colorScheme.transfer;

    return SafeArea(
      child: SingleChildScrollView(
        // Leave room below detail actions for the workspace FAB.
        padding: EdgeInsets.fromLTRB(20, 10, 20, inline && !isIos ? 96 : 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (!inline && !isAdaptiveSideSheet(context))
              const ModalDragHandle(margin: EdgeInsets.only(bottom: 12.0)),
            const SizedBox(height: 14),
            Row(
              children: [
                Icon(
                  isIos ? CupertinoIcons.doc_text : Icons.receipt_long_rounded,
                  size: 20,
                  color: Theme.of(context).colorScheme.primary,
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
            // Voucher Summary Card
            Container(
              padding: const EdgeInsets.all(18),
              decoration: BoxDecoration(
                color: isIos
                    ? (isDark
                          ? CupertinoColors.systemGrey6
                          : CupertinoColors.white)
                    : Theme.of(context).colorScheme.surfaceContainer,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant
                      .withValues(alpha: isDark ? 0.3 : 0.5),
                ),
              ),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 4,
                        ),
                        decoration: BoxDecoration(
                          color: color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              isGave
                                  ? (isIos
                                        ? CupertinoIcons.arrow_up
                                        : Icons.arrow_upward_rounded)
                                  : (isIos
                                        ? CupertinoIcons.arrow_down
                                        : Icons.arrow_downward_rounded),
                              size: 14,
                              color: color,
                            ),
                            const SizedBox(width: 4),
                            Text(
                              isGave ? 'YOU GAVE' : 'YOU GOT',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: color,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (entry.isVoided)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: Theme.of(
                              context,
                            ).colorScheme.expense.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Theme.of(
                                context,
                              ).colorScheme.expense.withValues(alpha: 0.3),
                              width: 0.8,
                            ),
                          ),
                          child: Text(
                            'VOIDED',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w800,
                              color: Theme.of(context).colorScheme.expense,
                              letterSpacing: 0.5,
                            ),
                          ),
                        )
                      else
                        Text(
                          DateFormatter.formatRelative(entry.date),
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Text(
                    '${isGave ? "-" : "+"} ${CurrencyFormatter.format(entry.amountInCents, currencyCode: currencyCode)}',
                    style: TextStyle(
                      fontSize: 30,
                      fontWeight: FontWeight.w900,
                      color: entry.isVoided
                          ? color.withValues(alpha: 0.45)
                          : color,
                      decoration: entry.isVoided
                          ? TextDecoration.lineThrough
                          : null,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Divider(
                    height: 1,
                    thickness: 0.5,
                    color: Theme.of(
                      context,
                    ).colorScheme.outlineVariant.withValues(alpha: 0.35),
                  ),
                  const SizedBox(height: 14),
                  _buildVoucherRow(
                    context: context,
                    label: 'Party',
                    value: party.phoneNumber.isEmpty
                        ? party.name
                        : '${party.name} (${party.phoneNumber})',
                    icon: isIos
                        ? CupertinoIcons.person
                        : Icons.person_outline_rounded,
                  ),
                  const SizedBox(height: 10),
                  _buildVoucherRow(
                    context: context,
                    label: 'Date & Time',
                    value: DateFormatter.formatFull(entry.date),
                    icon: isIos
                        ? CupertinoIcons.time
                        : Icons.access_time_rounded,
                  ),
                  const SizedBox(height: 10),
                  _buildVoucherRow(
                    context: context,
                    label: 'Note',
                    value: note?.trim().isNotEmpty == true
                        ? note!
                        : 'No note provided',
                    icon: isIos ? CupertinoIcons.doc_text : Icons.notes_rounded,
                  ),
                  if (method != null) ...[
                    const SizedBox(height: 10),
                    _buildVoucherRow(
                      context: context,
                      label: 'Payment method',
                      value: method.label,
                      icon: Icons.payments_outlined,
                    ),
                  ],
                  if (entry.runningBalanceInCents != null) ...[
                    const SizedBox(height: 10),
                    _buildVoucherRow(
                      context: context,
                      label: 'Running Balance',
                      value: CurrencyFormatter.format(
                        entry.runningBalanceInCents!,
                        currencyCode: currencyCode,
                      ),
                      icon: isIos
                          ? CupertinoIcons.money_dollar_circle
                          : Icons.account_balance_wallet_outlined,
                    ),
                  ],
                  if (entry.receiptPhotoUrl != null) ...[
                    const SizedBox(height: 14),
                    InkWell(
                      onTap: () {
                        if (!inline) Navigator.of(context).pop();
                        onShowReceipt(context, entry);
                      },
                      borderRadius: BorderRadius.circular(12),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        decoration: BoxDecoration(
                          color: Theme.of(
                            context,
                          ).colorScheme.primary.withValues(alpha: 0.08),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: Theme.of(
                              context,
                            ).colorScheme.primary.withValues(alpha: 0.25),
                          ),
                        ),
                        child: Row(
                          children: [
                            Icon(
                              isIos
                                  ? CupertinoIcons.doc_text
                                  : Icons.receipt_long_rounded,
                              size: 20,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    'Attached Bill Receipt',
                                    style: TextStyle(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.primary,
                                    ),
                                  ),
                                  Text(
                                    'Tap to view receipt image preview',
                                    style: TextStyle(
                                      fontSize: 11,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.onSurfaceVariant,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            Icon(
                              isIos
                                  ? CupertinoIcons.chevron_right
                                  : Icons.chevron_right_rounded,
                              size: 18,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 20),
            // Action Buttons
            if (!entry.isVoided && !readOnly)
              Row(
                children: [
                  if (editable) ...[
                    Expanded(
                      child: OutlinedButton.icon(
                        onPressed: () {
                          if (!inline) Navigator.of(context).pop();
                          onEditEntry();
                        },
                        icon: Icon(
                          isIos ? CupertinoIcons.pencil : Icons.edit_outlined,
                          size: 18,
                        ),
                        label: const Text(
                          'Edit transaction',
                          style: TextStyle(
                            fontWeight: FontWeight.w700,
                            fontSize: 13,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                  ],
                  // Void transaction button
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () {
                        if (!inline) Navigator.of(context).pop();
                        onVoidEntry();
                      },
                      icon: Icon(
                        isIos
                            ? CupertinoIcons.trash
                            : Icons.delete_outline_rounded,
                        size: 18,
                        color: Theme.of(context).colorScheme.expense,
                      ),
                      label: Text(
                        'Void transaction',
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.expense,
                          fontWeight: FontWeight.w700,
                          fontSize: 13,
                        ),
                      ),
                      style: FilledButton.styleFrom(
                        backgroundColor: Theme.of(context).colorScheme.expense
                            .withValues(alpha: isDark ? 0.2 : 0.12),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                    ),
                  ),
                ],
              )
            else
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(
                    context,
                  ).colorScheme.expense.withValues(alpha: 0.08),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: Theme.of(
                      context,
                    ).colorScheme.expense.withValues(alpha: 0.2),
                  ),
                ),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      isIos
                          ? CupertinoIcons.info_circle
                          : Icons.info_outline_rounded,
                      size: 16,
                      color: Theme.of(context).colorScheme.expense,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      'This transaction is voided and archived.',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.expense,
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

Widget _buildVoucherRow({
  required BuildContext context,
  required String label,
  required String value,
  required IconData icon,
}) {
  return Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(
        icon,
        size: 16,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
      const SizedBox(width: 8),
      Text(
        '$label: ',
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.w600,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ),
      Expanded(
        child: Text(
          value,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w700,
            color: Theme.of(context).colorScheme.onSurface,
          ),
          textAlign: TextAlign.right,
        ),
      ),
    ],
  );
}

/// Displays the receipt photo in a draggable modal dialog.
void showReceiptImageDialog(BuildContext context, LedgerEntry entry) {
  HapticFeedback.lightImpact();

  showAdaptiveDraggableModal(
    context: context,
    initialChildSize: 0.65,
    minChildSize: 0.3,
    maxChildSize: 0.92,
    snapSizes: const [0.65, 0.92],
    builder: (context, scrollController) {
      return SingleChildScrollView(
        controller: scrollController,
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Bill / Receipt',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                letterSpacing: -0.2,
              ),
            ),
            const SizedBox(height: 12),
            ClipRRect(
              borderRadius: BorderRadius.circular(18),
              child: entry.receiptPhotoUrl!.startsWith('http')
                  ? Image.network(
                      entry.receiptPhotoUrl!,
                      height: 280,
                      width: double.infinity,
                      fit: BoxFit.cover,
                      errorBuilder: (context, _, _) => Container(
                        height: 180,
                        color: Theme.of(
                          context,
                        ).colorScheme.surfaceContainerLow,
                        child: const Center(child: Text('Receipt unavailable')),
                      ),
                    )
                  : _LedgerReceiptImage(source: entry.receiptPhotoUrl!),
            ),
            const SizedBox(height: 16),
            if (entry.note != null && entry.note!.trim().isNotEmpty) ...[
              Text(
                'Note: ${entry.note}',
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 15,
                ),
              ),
              const SizedBox(height: 6),
            ],
            Text(
              'Date: ${DateFormatter.formatFull(entry.date)}',
              style: AppTypography.labelSmall,
            ),
          ],
        ),
      );
    },
  );
}

class _LedgerReceiptImage extends StatefulWidget {
  const _LedgerReceiptImage({required this.source});
  final String source;

  @override
  State<_LedgerReceiptImage> createState() => _LedgerReceiptImageState();
}

class _LedgerReceiptImageState extends State<_LedgerReceiptImage> {
  late final Future<Uint8List> receipt = _load();

  Future<Uint8List> _load() async {
    if (!widget.source.startsWith(cloudExpenseReceiptPrefix)) {
      return readLocalExpenseReceipt(widget.source);
    }
    final client = Supabase.instance.client;
    final actor = client.auth.currentUser?.id;
    if (actor == null) throw StateError('Sign in to open this receipt.');
    return readCloudExpenseReceipt(
      client,
      actor,
      widget.source.substring(cloudExpenseReceiptPrefix.length),
    );
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<Uint8List>(
    future: receipt,
    builder: (context, snapshot) {
      if (snapshot.data case final bytes?) {
        return Image.memory(
          bytes,
          width: double.infinity,
          height: 280,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) =>
              const Center(child: Text('Receipt unavailable')),
        );
      }
      return SizedBox(
        height: 180,
        child: Center(
          child: snapshot.hasError
              ? const Text('Receipt unavailable')
              : const CircularProgressIndicator(),
        ),
      );
    },
  );
}
