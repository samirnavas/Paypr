import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/draggable_modal_sheet.dart';
import '../../data/models/voucher_model.dart';
import '../providers/company_providers.dart';
import '../providers/voucher_providers.dart';
import 'voucher_composer_screen.dart';

class DraftVouchersScreen extends ConsumerWidget {
  const DraftVouchersScreen({super.key});

  String _modeLabel(VoucherType type) => switch (type) {
    VoucherType.sales => 'To Receive',
    VoucherType.purchase => 'To Pay',
    VoucherType.receipt => 'Received',
    VoucherType.payment => 'Paid',
    VoucherType.contra => 'Transfer',
    _ => type.displayName,
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final company = ref.watch(activeCompanyProvider);
    final draftsAsync = ref.watch(draftAndHeldVouchersProvider);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    String money(int cents) =>
        CurrencyFormatter.format(cents, currencyCode: company.currencyCode);

    return AdaptiveScaffold(
      title: 'Drafts',
      body: draftsAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('Could not load drafts: $err'),
                const SizedBox(height: 12),
                FilledButton(
                  onPressed: () => ref.invalidate(draftAndHeldVouchersProvider),
                  child: const Text('Retry'),
                ),
              ],
            ),
          ),
        ),
        data: (allDrafts) {
          final drafts =
              allDrafts.where((v) => v.status == VoucherStatus.draft).toList()
                ..sort((a, b) => b.updatedAt.compareTo(a.updatedAt));
          if (drafts.isEmpty) {
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      Icons.drafts_outlined,
                      size: 48,
                      color: colorScheme.onSurfaceVariant.withValues(
                        alpha: 0.5,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text('No saved drafts yet.', style: textTheme.titleMedium),
                    const SizedBox(height: 4),
                    Text(
                      'Transactions saved as draft will appear here.',
                      style: textTheme.bodySmall?.copyWith(
                        color: colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
          }

          return ListView.separated(
            padding: const EdgeInsets.all(16),
            itemCount: drafts.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final draft = drafts[index];
              final label = _modeLabel(draft.type);
              final title =
                  draft.partyName ?? draft.narration ?? draft.voucherNumber;
              return Material(
                color: colorScheme.surfaceContainerLow,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: colorScheme.outlineVariant.withValues(alpha: 0.5),
                  ),
                ),
                clipBehavior: Clip.antiAlias,
                child: ListTile(
                  leading: CircleAvatar(
                    backgroundColor: colorScheme.secondaryContainer,
                    child: Icon(
                      Icons.edit_note_rounded,
                      color: colorScheme.onSecondaryContainer,
                    ),
                  ),
                  title: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: textTheme.bodyLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  subtitle: Text(
                    '$label · ${draft.voucherNumber} · ${DateFormatter.formatShortDate(draft.date)}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Text(
                    money(draft.totalAmountInCents),
                    style: textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      fontFeatures: const [FontFeature.tabularFigures()],
                    ),
                  ),
                  onTap: () => _showDraftDetailsSheet(
                    context: context,
                    ref: ref,
                    draft: draft,
                    currencyCode: company.currencyCode,
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  void _showDraftDetailsSheet({
    required BuildContext context,
    required WidgetRef ref,
    required VoucherModel draft,
    required String currencyCode,
  }) {
    HapticFeedback.lightImpact();
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final label = _modeLabel(draft.type);
    final amountText = CurrencyFormatter.format(
      draft.totalAmountInCents,
      currencyCode: currencyCode,
    );

    showModalBottomSheet<void>(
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
      builder: (sheetContext) {
        final colorScheme = Theme.of(sheetContext).colorScheme;
        final textTheme = Theme.of(sheetContext).textTheme;
        return SafeArea(
          child: Padding(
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
                      'Draft details',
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
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.secondaryContainer,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              label.toUpperCase(),
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w800,
                                color: colorScheme.onSecondaryContainer,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 4,
                            ),
                            decoration: BoxDecoration(
                              color: colorScheme.surfaceContainerHighest,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(
                              'DRAFT',
                              style: TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w700,
                                color: colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 14),
                      Text(
                        amountText,
                        style: textTheme.headlineMedium?.copyWith(
                          fontWeight: FontWeight.w800,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      const SizedBox(height: 12),
                      _DetailRow(label: 'Number', value: draft.voucherNumber),
                      if (draft.partyName != null)
                        _DetailRow(label: 'Entity', value: draft.partyName!),
                      _DetailRow(
                        label: 'Date',
                        value: DateFormatter.formatFull(draft.date),
                      ),
                      _DetailRow(
                        label: 'Payment',
                        value: draft.paymentMode.displayName,
                      ),
                      if (draft.referenceNumber != null &&
                          draft.referenceNumber!.isNotEmpty)
                        _DetailRow(
                          label: 'Reference',
                          value: draft.referenceNumber!,
                        ),
                      if (draft.narration != null &&
                          draft.narration!.isNotEmpty)
                        _DetailRow(label: 'Notes', value: draft.narration!),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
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
                            title: 'Delete draft?',
                            message:
                                'This removes draft ${draft.voucherNumber}.',
                            confirmLabel: 'Delete',
                            cancelLabel: 'Cancel',
                            isDestructive: true,
                          );
                          if (!confirmed) return;
                          await ref
                              .read(voucherControllerProvider.notifier)
                              .cancelVoucher(draft.id);
                          if (sheetContext.mounted) {
                            Navigator.of(sheetContext).pop();
                          }
                        },
                        icon: const Icon(Icons.delete_outline, size: 18),
                        label: const Text('Delete'),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                          minimumSize: const Size.fromHeight(46),
                          shape: const StadiumBorder(),
                        ),
                        onPressed: () {
                          Navigator.of(sheetContext).pop();
                          Navigator.of(context).pushReplacement(
                            createAdaptivePageRoute(
                              builder: (_) => VoucherComposerScreen(
                                initialType: draft.type,
                                existing: draft,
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
    );
  }
}

class _DetailRow extends StatelessWidget {
  const _DetailRow({required this.label, required this.value});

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
            width: 84,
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
