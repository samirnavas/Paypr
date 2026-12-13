import '../../core/widgets/adaptive_layout.dart';
import '../../core/widgets/adaptive_sheet.dart';
import '../../core/widgets/app_pull_to_refresh.dart';
import 'dart:io';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/constants/colors.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/utils/date_formatter.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_search_field.dart';
import '../../core/widgets/adaptive_segmented_control.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../data/accounting/voucher_posting_engine.dart';
import '../../data/models/company_model.dart';
import '../../data/models/gst_models.dart';
import '../../data/models/party_model.dart';
import '../../data/models/voucher_model.dart';
import '../ledger/voucher_composer_screen.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/sync_providers.dart';
import '../providers/voucher_providers.dart';
import 'invoice_pdf_generator.dart';
import 'pdf_export_modal.dart';

enum AgingBucket {
  all,
  current30,
  days31To60,
  days61To90,
  overdue90;

  String get label {
    switch (this) {
      case AgingBucket.all:
        return 'All Invoices';
      case AgingBucket.current30:
        return '0–30 Days';
      case AgingBucket.days31To60:
        return '31–60 Days';
      case AgingBucket.days61To90:
        return '61–90 Days';
      case AgingBucket.overdue90:
        return '90+ Days (Overdue)';
    }
  }
}

class ReceivablesPayablesScreen extends ConsumerStatefulWidget {
  final bool initialIsPayables;

  const ReceivablesPayablesScreen({super.key, this.initialIsPayables = false});

  @override
  ConsumerState<ReceivablesPayablesScreen> createState() =>
      _ReceivablesPayablesScreenState();
}

class _ReceivablesPayablesScreenState
    extends ConsumerState<ReceivablesPayablesScreen> {
  late bool _isPayables;
  AgingBucket _selectedBucket = AgingBucket.all;
  String _searchQuery = '';

  @override
  void initState() {
    super.initState();
    _isPayables = widget.initialIsPayables;
  }

  int _calculateDaysPastDue(VoucherModel v) {
    final now = DateTime.now();
    final referenceDate = v.dueDate ?? v.date;
    return now.difference(referenceDate).inDays;
  }

  bool _matchesBucket(VoucherModel v, AgingBucket bucket) {
    final days = _calculateDaysPastDue(v);
    switch (bucket) {
      case AgingBucket.all:
        return true;
      case AgingBucket.current30:
        return days <= 30;
      case AgingBucket.days31To60:
        return days > 30 && days <= 60;
      case AgingBucket.days61To90:
        return days > 60 && days <= 90;
      case AgingBucket.overdue90:
        return days > 90;
    }
  }

  String? _selectedVoucherId;

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final company = ref.watch(activeCompanyProvider);
    final vouchersAsync = _isPayables
        ? ref.watch(payablesVouchersProvider)
        : ref.watch(receivablesVouchersProvider);
    final summaries =
        ref.watch(voucherSettlementSummariesProvider).asData?.value ??
        const <String, VoucherSettlementSummary>{};
    final partiesList = ref.watch(partyListProvider).asData?.value ?? [];

    return AdaptiveScaffold(
      title: _isPayables ? 'Accounts Payable' : 'Accounts Receivable',
      actions: [
        IconButton(
          tooltip: 'Refresh',
          icon: Icon(isIos ? CupertinoIcons.refresh : Icons.refresh_rounded),
          onPressed: () {
            ref.invalidate(receivablesVouchersProvider);
            ref.invalidate(payablesVouchersProvider);
          },
        ),
      ],
      body: Column(
        children: [
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1132),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AdaptiveSearchField(
                    hint: _isPayables ? 'Search bills' : 'Search invoices',
                    onChanged: (value) => setState(
                      () => _searchQuery = value.trim().toLowerCase(),
                    ),
                  ),
                  const SizedBox(height: 10),
                  AdaptiveSegmentedControl<bool>(
                    groupValue: _isPayables,
                    children: const {
                      false: Text('Receivables (Customers)'),
                      true: Text('Payables (Vendors)'),
                    },
                    onValueChanged: (value) => setState(() {
                      _isPayables = value;
                      _selectedVoucherId = null;
                    }),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: vouchersAsync.when(
              data: (vouchers) {
                // Filter by bucket, open status, and search
                final openVouchers = vouchers.where((v) {
                  final outstanding =
                      summaries[v.id]?.outstandingInCents ??
                      v.totalAmountInCents;
                  return outstanding > 0;
                }).toList();
                final filtered = openVouchers.where((v) {
                  if (!_matchesBucket(v, _selectedBucket)) return false;
                  if (_searchQuery.isNotEmpty) {
                    final party = (v.partyName ?? '').toLowerCase();
                    final num = v.voucherNumber.toLowerCase();
                    if (!party.contains(_searchQuery) &&
                        !num.contains(_searchQuery)) {
                      return false;
                    }
                  }
                  return true;
                }).toList();

                // Compute metrics using remaining outstanding amounts
                int totalOutstandingCents = 0;
                int overdueCents = 0;
                for (final v in openVouchers) {
                  final outstanding =
                      summaries[v.id]?.outstandingInCents ??
                      v.totalAmountInCents;
                  totalOutstandingCents += outstanding;
                  if (_calculateDaysPastDue(v) > 0) {
                    overdueCents += outstanding;
                  }
                }

                final selected = filtered
                    .where((voucher) => voucher.id == _selectedVoucherId)
                    .firstOrNull;
                Party? partyFor(VoucherModel voucher) => partiesList
                    .where((party) => party.id == voucher.partyId)
                    .firstOrNull;
                return AdaptiveListDetail(
                  detail: selected == null
                      ? Center(
                          child: Text(
                            _isPayables ? 'Select a bill' : 'Select an invoice',
                          ),
                        )
                      : ListView(
                          key: PageStorageKey((company.id, selected.id)),
                          primary: false,
                          padding: const EdgeInsets.all(16),
                          children: [
                            _buildInvoiceItemCard(
                              context,
                              voucher: selected,
                              summary: summaries[selected.id],
                              party: partyFor(selected),
                              company: company,
                              isIos: isIos,
                            ),
                            if (selected.dueDate != null)
                              ListTile(
                                title: const Text('Due date'),
                                subtitle: Text(
                                  DateFormatter.formatFull(selected.dueDate!),
                                ),
                              ),
                            if (selected.narration?.trim().isNotEmpty ?? false)
                              ListTile(
                                title: const Text('Note'),
                                subtitle: Text(selected.narration!),
                              ),
                          ],
                        ),
                  list: AppPullToRefresh(
                    onRefresh: () async {
                      ref.invalidate(receivablesVouchersProvider);
                      ref.invalidate(payablesVouchersProvider);
                      ref.invalidate(partyListProvider);
                      ref.invalidate(businessSummaryProvider);
                      await ref
                          .read(syncControllerProvider.notifier)
                          .triggerSync();
                    },
                    child: SingleChildScrollView(
                      key: PageStorageKey((
                        company.id,
                        _isPayables,
                        'aging-list',
                      )),
                      physics: const AlwaysScrollableScrollPhysics(),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 20,
                      ),
                      child: Center(
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 1100),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              _buildKpiSummary(
                                context,
                                isIos: isIos,
                                totalOutstanding: totalOutstandingCents,
                                overdueAmount: overdueCents,
                                totalInvoices: vouchers.length,
                                isPayables: _isPayables,
                              ),
                              const SizedBox(height: 20),

                              Builder(builder: _buildAgingFilters),
                              const SizedBox(height: 16),

                              if (filtered.isEmpty)
                                _buildEmptyState(context, isIos: isIos)
                              else
                                ListView.separated(
                                  shrinkWrap: true,
                                  physics: const NeverScrollableScrollPhysics(),
                                  itemCount: filtered.length,
                                  separatorBuilder: (_, _) =>
                                      const SizedBox(height: 12),
                                  itemBuilder: (context, index) {
                                    final voucher = filtered[index];
                                    final split = AdaptiveListDetail.isSplit(
                                      context,
                                    );
                                    return _buildInvoiceItemCard(
                                      context,
                                      voucher: voucher,
                                      summary: summaries[voucher.id],
                                      party: partyFor(voucher),
                                      onSelect: split
                                          ? () => setState(
                                              () => _selectedVoucherId =
                                                  voucher.id,
                                            )
                                          : null,
                                      company: company,
                                      isIos: isIos,
                                    );
                                  },
                                ),
                              const SizedBox(height: 40),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(40),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (err, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Could not load records. Pull down to retry.'),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildKpiSummary(
    BuildContext context, {
    required bool isIos,
    required int totalOutstanding,
    required int overdueAmount,
    required int totalInvoices,
    required bool isPayables,
  }) {
    final colors = Theme.of(context).colorScheme;

    final content = Padding(
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                isPayables
                    ? (isIos
                          ? CupertinoIcons.arrow_up_circle_fill
                          : Icons.upload_rounded)
                    : (isIos
                          ? CupertinoIcons.arrow_down_circle_fill
                          : Icons.download_rounded),
                color: isPayables ? colors.secondary : colors.primary,
                size: 22,
              ),
              const SizedBox(width: 8),
              Text(
                isPayables
                    ? 'TOTAL VENDOR PAYABLES'
                    : 'TOTAL CUSTOMER RECEIVABLES',
                style: TextStyle(
                  fontSize: 12,
                  letterSpacing: 0.8,
                  fontWeight: FontWeight.bold,
                  color: colors.onSurfaceVariant,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      CurrencyFormatter.format(totalOutstanding),
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.w800,
                        color: isPayables ? colors.secondary : colors.primary,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      '$totalInvoices total ${isPayables ? "unpaid bills" : "outstanding invoices"}',
                      style: TextStyle(
                        fontSize: 12,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: overdueAmount > 0
                      ? colors.warning.withValues(alpha: 0.12)
                      : colors.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Text(
                      'OVERDUE',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: overdueAmount > 0
                            ? colors.warning
                            : colors.onSurfaceVariant,
                      ),
                    ),
                    Text(
                      CurrencyFormatter.format(overdueAmount),
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w800,
                        color: overdueAmount > 0
                            ? colors.warning
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (isIos) {
      return LiquidGlassCard(
        borderRadius: 24,
        padding: EdgeInsets.zero,
        color: colors.surfaceContainer.withValues(alpha: 0.8),
        borderColor: colors.outlineVariant.withValues(alpha: 0.65),
        child: content,
      );
    }

    return Card(
      elevation: 0,
      color: colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: content,
    );
  }

  Widget _buildAgingFilters(BuildContext context) {
    final chips = <Widget>[
      for (final bucket in AgingBucket.values)
        Padding(
          padding: const EdgeInsets.only(right: 8),
          child: FilterChip(
            label: Text(
              bucket == AgingBucket.all && _isPayables
                  ? 'All Bills'
                  : bucket.label,
            ),
            selected: _selectedBucket == bucket,
            onSelected: (_) => setState(() => _selectedBucket = bucket),
            shape: const StadiumBorder(),
          ),
        ),
    ];
    if (AdaptiveListDetail.isSplit(context)) {
      return Wrap(runSpacing: 4, children: chips);
    }
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(children: chips),
    );
  }

  Widget _buildInvoiceItemCard(
    BuildContext context, {
    required VoucherModel voucher,
    VoucherSettlementSummary? summary,
    required Party? party,
    required Company company,
    required bool isIos,
    VoidCallback? onSelect,
  }) {
    final colors = Theme.of(context).colorScheme;
    final daysPastDue = _calculateDaysPastDue(voucher);
    final isOverdue = daysPastDue > 0;
    final outstandingCents =
        summary?.outstandingInCents ?? voucher.totalAmountInCents;
    final paidCents = summary?.allocatedInCents ?? 0;

    final cardContent = Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Row(
                  children: [
                    CircleAvatar(
                      radius: 18,
                      backgroundColor: _isPayables
                          ? colors.secondaryContainer
                          : colors.primaryContainer,
                      child: Text(
                        (voucher.partyName?.isNotEmpty ?? false)
                            ? voucher.partyName![0].toUpperCase()
                            : 'P',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: _isPayables
                              ? colors.onSecondaryContainer
                              : colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            voucher.partyName ?? 'Party',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 15,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            '#${voucher.voucherNumber} • ${DateFormatter.formatShortDate(voucher.date)}',
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  Text(
                    CurrencyFormatter.format(outstandingCents),
                    style: TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      color: _isPayables ? colors.secondary : colors.primary,
                    ),
                  ),
                  if (paidCents > 0)
                    Text(
                      'Paid ${CurrencyFormatter.format(paidCents)} of ${CurrencyFormatter.format(voucher.totalAmountInCents)}',
                      style: TextStyle(
                        fontSize: 11,
                        color: colors.onSurfaceVariant,
                      ),
                    ),
                  const SizedBox(height: 2),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 2,
                    ),
                    decoration: BoxDecoration(
                      color: isOverdue
                          ? colors.warning.withValues(alpha: 0.12)
                          : colors.surfaceContainerHighest,
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      isOverdue
                          ? '$daysPastDue days overdue'
                          : 'Due in ${daysPastDue.abs()} days',
                      style: TextStyle(
                        fontSize: 10,
                        fontWeight: FontWeight.bold,
                        color: isOverdue
                            ? colors.warning
                            : colors.onSurfaceVariant,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          if (onSelect == null) ...[
            const SizedBox(height: 14),
            const Divider(height: 1),
            const SizedBox(height: 10),

            // One-Click Action Buttons: Settle / Remind / Remittance Advice / View PDF
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              children: [
                TextButton.icon(
                  onPressed: () => openAdaptiveContextualPage<void>(
                    context,
                    builder: (_) => VoucherComposerScreen(
                      initialType: _isPayables
                          ? VoucherType.payment
                          : VoucherType.receipt,
                      initialPartyId: voucher.partyId,
                      initialAllocateVoucherId: voucher.id,
                    ),
                  ),
                  icon: const Icon(Icons.payments_outlined, size: 16),
                  label: const Text(
                    'Settle',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
                // 1. One-click Payment Reminder (WhatsApp/SMS/Share)
                TextButton.icon(
                  onPressed: () => _sendPaymentReminder(
                    context,
                    voucher,
                    party,
                    company,
                    outstandingCents: outstandingCents,
                  ),
                  icon: Icon(
                    isIos
                        ? CupertinoIcons.bell_fill
                        : Icons.notifications_active_rounded,
                    size: 16,
                    color: colors.primary,
                  ),
                  label: Text(
                    _isPayables ? 'Remittance Notice' : 'Send Reminder',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),

                // 2. One-click Remittance Advice / Receipt Export
                TextButton.icon(
                  onPressed: () => _generateRemittanceAdvice(
                    context,
                    voucher,
                    party,
                    company,
                  ),
                  icon: Icon(
                    isIos
                        ? CupertinoIcons.doc_plaintext
                        : Icons.receipt_long_rounded,
                    size: 16,
                    color: colors.secondary,
                  ),
                  label: const Text(
                    'Advice / Receipt',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                ),
                const SizedBox(width: 8),

                // 3. View Full Invoice PDF
                IconButton(
                  tooltip: 'Preview Invoice PDF',
                  icon: Icon(
                    isIos
                        ? CupertinoIcons.doc_text_viewfinder
                        : Icons.picture_as_pdf_outlined,
                    size: 20,
                  ),
                  onPressed: () =>
                      _previewInvoicePdf(context, voucher, party, company),
                ),
              ],
            ),
          ],
        ],
      ),
    );

    final selectableContent = onSelect == null
        ? cardContent
        : InkWell(
            onTap: onSelect,
            borderRadius: BorderRadius.circular(20),
            child: cardContent,
          );
    if (isIos) {
      return LiquidGlassCard(
        borderRadius: 20,
        padding: EdgeInsets.zero,
        color: colors.surfaceContainer.withValues(alpha: 0.8),
        borderColor: colors.outlineVariant.withValues(alpha: 0.65),
        child: selectableContent,
      );
    }

    return Card(
      elevation: 0,
      color: colors.surfaceContainer,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: colors.outlineVariant),
      ),
      child: selectableContent,
    );
  }

  Widget _buildEmptyState(BuildContext context, {required bool isIos}) {
    final colors = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 40),
        child: Column(
          children: [
            Icon(
              isIos
                  ? CupertinoIcons.checkmark_seal_fill
                  : Icons.check_circle_outline_rounded,
              size: 52,
              color: colors.primary,
            ),
            const SizedBox(height: 12),
            Text(
              _isPayables
                  ? 'No Outstanding Payables'
                  : 'No Overdue Receivables',
              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
            ),
            const SizedBox(height: 4),
            Text(
              'All invoices in the selected bucket have been settled.',
              style: TextStyle(color: colors.onSurfaceVariant, fontSize: 13),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _sendPaymentReminder(
    BuildContext context,
    VoucherModel voucher,
    Party? party,
    Company company, {
    int? outstandingCents,
  }) async {
    HapticFeedback.mediumImpact();
    final partyName = voucher.partyName ?? party?.name ?? 'Valued Customer';
    final amountFormatted = CurrencyFormatter.format(
      outstandingCents ?? voucher.totalAmountInCents,
    );
    final dueDateFormatted = voucher.dueDate != null
        ? DateFormatter.formatShortDate(voucher.dueDate!)
        : DateFormatter.formatShortDate(voucher.date);

    final buffer = StringBuffer();
    if (_isPayables) {
      buffer.writeln('Remittance Notice from ${company.name}:');
      buffer.writeln(
        'Bill #${voucher.voucherNumber} for $amountFormatted is scheduled for payment.',
      );
      buffer.writeln('Vendor: $partyName');
    } else {
      buffer.writeln('Gentle Payment Reminder from ${company.name}:');
      buffer.writeln('Dear $partyName,');
      buffer.writeln(
        'This is a friendly reminder that payment for Invoice #${voucher.voucherNumber} of $amountFormatted was due on $dueDateFormatted.',
      );
      if (company.upiId != null && company.upiId!.isNotEmpty) {
        buffer.writeln('\nPay instantly via UPI: ${company.upiId}');
      }
      if (company.bankAccountNumber != null &&
          company.bankAccountNumber!.isNotEmpty) {
        buffer.writeln(
          'Bank: ${company.bankName ?? "Bank"} | A/C: ${company.bankAccountNumber} | IFSC: ${company.bankIfsc ?? ""}',
        );
      }
      buffer.writeln(
        '\nPlease notify us once payment has been remitted. Thank you for your business!',
      );
    }

    final message = buffer.toString();
    final phone = party?.phoneNumber.replaceAll(RegExp(r'[^0-9+]'), '') ?? '';

    if (phone.isNotEmpty) {
      final encoded = Uri.encodeComponent(message);
      final waUri = Uri.parse('whatsapp://send?phone=$phone&text=$encoded');
      final waWeb = Uri.parse('https://wa.me/$phone?text=$encoded');

      try {
        if (await canLaunchUrl(waUri)) {
          await launchUrl(waUri, mode: LaunchMode.externalApplication);
          return;
        } else if (await canLaunchUrl(waWeb)) {
          await launchUrl(waWeb, mode: LaunchMode.externalApplication);
          return;
        }
      } catch (e) {
        debugPrint(
          'WhatsApp launch failed, falling back to system share sheet: $e',
        );
      }
    }

    // Fallback to system share sheet
    // ignore: deprecated_member_use
    await Share.share(
      message,
      subject: 'Payment Reminder #${voucher.voucherNumber}',
    );
  }

  Future<void> _generateRemittanceAdvice(
    BuildContext context,
    VoucherModel voucher,
    Party? party,
    Company company,
  ) async {
    HapticFeedback.lightImpact();
    final effectiveParty =
        party ??
        Party(
          id: voucher.partyId ?? 'pty_temp',
          name: voucher.partyName ?? 'Party',
          phoneNumber: '',
          type: _isPayables ? PartyType.supplier : PartyType.customer,
          netBalanceInCents: voucher.totalAmountInCents,
          lastUpdated: DateTime.now(),
        );

    final pdfBytes = await InvoicePdfGenerator.generateInvoicePdf(
      voucher: voucher,
      company: company,
      party: effectiveParty,
      templateType: InvoiceTemplateType.classicCorporate,
    );

    final fileName =
        '${_isPayables ? "RemittanceAdvice" : "PaymentReceipt"}_${voucher.voucherNumber}.pdf';

    if (kIsWeb) {
      if (context.mounted) {
        final dummyFile = File(fileName);
        PdfExportModal.show(
          context: context,
          pdfBytes: pdfBytes,
          file: dummyFile,
          fileName: fileName,
          partyName: effectiveParty.name,
          periodLabel: DateFormatter.formatShortDate(voucher.date),
          voucher: voucher,
          company: company,
          party: effectiveParty,
        );
      }
      return;
    }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$fileName');
    await file.writeAsBytes(pdfBytes);

    if (context.mounted) {
      PdfExportModal.show(
        context: context,
        pdfBytes: pdfBytes,
        file: file,
        fileName: fileName,
        partyName: effectiveParty.name,
        periodLabel: DateFormatter.formatShortDate(voucher.date),
        partyPhone: effectiveParty.phoneNumber,
        voucher: voucher,
        company: company,
        party: effectiveParty,
      );
    }
  }

  Future<void> _previewInvoicePdf(
    BuildContext context,
    VoucherModel voucher,
    Party? party,
    Company company,
  ) async {
    HapticFeedback.lightImpact();
    final effectiveParty =
        party ??
        Party(
          id: voucher.partyId ?? 'pty_temp',
          name: voucher.partyName ?? 'Party',
          phoneNumber: '',
          type: _isPayables ? PartyType.supplier : PartyType.customer,
          netBalanceInCents: voucher.totalAmountInCents,
          lastUpdated: DateTime.now(),
        );

    final pdfBytes = await InvoicePdfGenerator.generateInvoicePdf(
      voucher: voucher,
      company: company,
      party: effectiveParty,
      templateType: InvoiceTemplateType.gstStatutory,
    );

    final fileName = 'Invoice_${voucher.voucherNumber}.pdf';

    if (kIsWeb) {
      if (context.mounted) {
        final dummyFile = File(fileName);
        PdfExportModal.show(
          context: context,
          pdfBytes: pdfBytes,
          file: dummyFile,
          fileName: fileName,
          partyName: effectiveParty.name,
          periodLabel: DateFormatter.formatShortDate(voucher.date),
          voucher: voucher,
          company: company,
          party: effectiveParty,
        );
      }
      return;
    }

    final tempDir = await getTemporaryDirectory();
    final file = File('${tempDir.path}/$fileName');
    await file.writeAsBytes(pdfBytes);

    if (context.mounted) {
      PdfExportModal.show(
        context: context,
        pdfBytes: pdfBytes,
        file: file,
        fileName: fileName,
        partyName: effectiveParty.name,
        periodLabel: DateFormatter.formatShortDate(voucher.date),
        partyPhone: effectiveParty.phoneNumber,
        voucher: voucher,
        company: company,
        party: effectiveParty,
      );
    }
  }
}
