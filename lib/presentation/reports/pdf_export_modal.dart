import 'dart:io';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:printing/printing.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../core/widgets/adaptive_sheet.dart';
import '../../core/constants/colors.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/draggable_modal_sheet.dart';
import '../../data/models/company_model.dart';
import '../../data/models/gst_models.dart';
import '../../data/models/party_model.dart';
import '../../data/models/voucher_model.dart';
import 'invoice_pdf_generator.dart';

class PdfExportModal extends StatefulWidget {
  final Uint8List pdfBytes;
  final File file;
  final String fileName;
  final String partyName;
  final String periodLabel;
  final String? partyPhone;
  final VoucherModel? voucher;
  final Company? company;
  final Party? party;

  const PdfExportModal({
    super.key,
    required this.pdfBytes,
    required this.file,
    required this.fileName,
    required this.partyName,
    required this.periodLabel,
    this.partyPhone,
    this.voucher,
    this.company,
    this.party,
  });

  static Future<void> show({
    required BuildContext context,
    required Uint8List pdfBytes,
    required File file,
    required String fileName,
    required String partyName,
    required String periodLabel,
    String? partyPhone,
    VoucherModel? voucher,
    Company? company,
    Party? party,
  }) {
    return showAdaptiveSheet<void>(
      context: context,
      showDragHandle: false,
      elevation: 0,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      barrierColor: Colors.black.withValues(alpha: 0.5),
      builder: (context) => PdfExportModal(
        pdfBytes: pdfBytes,
        file: file,
        fileName: fileName,
        partyName: partyName,
        periodLabel: periodLabel,
        partyPhone: partyPhone,
        voucher: voucher,
        company: company,
        party: party,
      ),
    );
  }

  @override
  State<PdfExportModal> createState() => _PdfExportModalState();
}

class _PdfExportModalState extends State<PdfExportModal> {
  late Uint8List _currentPdfBytes;
  late File _currentFile;
  InvoiceTemplateType _selectedTemplate = InvoiceTemplateType.gstStatutory;
  InvoiceCustomization _customization = const InvoiceCustomization();
  bool _isRegenerating = false;

  @override
  void initState() {
    super.initState();
    _currentPdfBytes = widget.pdfBytes;
    _currentFile = widget.file;
  }

  bool get _isInvoiceMode =>
      widget.voucher != null && widget.company != null && widget.party != null;

  Future<void> _changeTemplate(InvoiceTemplateType template) async {
    if (!_isInvoiceMode || _selectedTemplate == template) return;
    HapticFeedback.lightImpact();
    setState(() {
      _selectedTemplate = template;
      _isRegenerating = true;
    });

    try {
      final newBytes = await InvoicePdfGenerator.generateInvoicePdf(
        voucher: widget.voucher!,
        company: widget.company!,
        party: widget.party!,
        templateType: template,
        customization: _customization,
      );

      final tempDir = await getTemporaryDirectory();
      final updatedFile = File('${tempDir.path}/${widget.fileName}');
      await updatedFile.writeAsBytes(newBytes);

      if (mounted) {
        setState(() {
          _currentPdfBytes = newBytes;
          _currentFile = updatedFile;
          _isRegenerating = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() => _isRegenerating = false);
      }
    }
  }

  Future<void> _sharePdf() async {
    HapticFeedback.lightImpact();
    final xFile = XFile(
      _currentFile.path,
      mimeType: 'application/pdf',
      name: widget.fileName,
    );
    final subject = _isInvoiceMode
        ? 'Invoice #${widget.voucher?.voucherNumber} from ${widget.company?.name}'
        : 'Statement - ${widget.partyName}';
    final shareText = _isInvoiceMode
        ? 'Dear ${widget.partyName}, please find attached your Invoice #${widget.voucher?.voucherNumber} for â‚¹${(widget.voucher!.totalAmountInCents / 100.0).toStringAsFixed(2)}. Thank you for your business!'
        : 'Ledger Statement for ${widget.partyName} (${widget.periodLabel})';

    // ignore: deprecated_member_use
    await Share.shareXFiles([xFile], text: shareText, subject: subject);
  }

  Future<void> _shareViaWhatsApp() async {
    HapticFeedback.lightImpact();
    final cleanPhone = (widget.partyPhone ?? widget.party?.phoneNumber ?? '')
        .replaceAll(RegExp(r'[^0-9]'), '');
    final invoiceNo = widget.voucher?.voucherNumber ?? 'N/A';
    final amountStr = widget.voucher != null
        ? 'â‚¹${(widget.voucher!.totalAmountInCents / 100.0).toStringAsFixed(2)}'
        : '';
    final message = _isInvoiceMode
        ? 'Hello ${widget.partyName},\nYour invoice #$invoiceNo for $amountStr from ${widget.company?.name ?? "Paypr"} has been generated. Please find the attached copy.'
        : 'Hello ${widget.partyName},\nPlease review your ledger statement for ${widget.periodLabel} attached.';

    try {
      final phonePrefix = cleanPhone.length == 10
          ? '91$cleanPhone'
          : cleanPhone;
      final uri = Uri.parse(
        'whatsapp://send?phone=$phonePrefix&text=${Uri.encodeComponent(message)}',
      );
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
      } else {
        // Fallback to web link or native share
        final webUri = Uri.parse(
          'https://wa.me/$phonePrefix?text=${Uri.encodeComponent(message)}',
        );
        if (await canLaunchUrl(webUri)) {
          await launchUrl(webUri, mode: LaunchMode.externalApplication);
        } else {
          await _sharePdf();
        }
      }
    } catch (e) {
      debugPrint(
        'WhatsApp share launch failed, falling back to direct PDF share: $e',
      );
      await _sharePdf();
    }
  }

  Future<void> _shareViaSms() async {
    HapticFeedback.lightImpact();
    final cleanPhone = (widget.partyPhone ?? widget.party?.phoneNumber ?? '')
        .replaceAll(RegExp(r'[^0-9]'), '');
    final invoiceNo = widget.voucher?.voucherNumber ?? 'N/A';
    final amountStr = widget.voucher != null
        ? 'â‚¹${(widget.voucher!.totalAmountInCents / 100.0).toStringAsFixed(2)}'
        : '';
    final message = _isInvoiceMode
        ? 'Invoice #$invoiceNo for $amountStr has been generated for ${widget.partyName} by ${widget.company?.name ?? "Paypr"}.'
        : 'Statement for ${widget.partyName} (${widget.periodLabel}) is generated by ${widget.company?.name ?? "Paypr"}.';

    final uri = Uri.parse(
      'sms:$cleanPhone?body=${Uri.encodeComponent(message)}',
    );
    try {
      if (await canLaunchUrl(uri)) {
        await launchUrl(uri);
      } else {
        await _sharePdf();
      }
    } catch (e) {
      debugPrint(
        'SMS share launch failed, falling back to direct PDF share: $e',
      );
      await _sharePdf();
    }
  }

  Future<void> _downloadPdf(BuildContext context) async {
    HapticFeedback.mediumImpact();
    try {
      if (kIsWeb) {
        await Printing.sharePdf(
          bytes: _currentPdfBytes,
          filename: widget.fileName,
        );
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  Icon(
                    AdaptiveThemeHelper.isIos(context)
                        ? CupertinoIcons.checkmark_circle_fill
                        : Icons.check_circle_rounded,
                    color: Colors.white,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Prepared download: ${widget.fileName}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              backgroundColor: Theme.of(context).colorScheme.income,
              behavior: SnackBarBehavior.floating,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          );
        }
        return;
      }

      Directory? targetDir;

      if (!kIsWeb && Platform.isAndroid) {
        targetDir = Directory('/storage/emulated/0/Download');
        if (!await targetDir.exists()) {
          targetDir = await getExternalStorageDirectory();
        }
      } else if (!kIsWeb && Platform.isIOS) {
        targetDir = await getApplicationDocumentsDirectory();
      } else {
        targetDir =
            await getDownloadsDirectory() ??
            await getApplicationDocumentsDirectory();
      }

      final savePath =
          '${targetDir?.path ?? (await getTemporaryDirectory()).path}/${widget.fileName}';
      final savedFile = File(savePath);
      await savedFile.writeAsBytes(_currentPdfBytes);

      if (context.mounted) {
        final isDownloads =
            targetDir?.path.toLowerCase().contains('download') ?? false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                Icon(
                  AdaptiveThemeHelper.isIos(context)
                      ? CupertinoIcons.checkmark_circle_fill
                      : Icons.check_circle_rounded,
                  color: Colors.white,
                  size: 20,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Saved to ${isDownloads ? 'Downloads' : 'Documents'}: ${widget.fileName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            backgroundColor: Theme.of(context).colorScheme.income,
            behavior: SnackBarBehavior.floating,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Failed to save file: $e'),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
    }
  }

  void _showBrandingConfigModal() {
    final nameController = TextEditingController(
      text: _customization.authorizedSignatoryName,
    );
    final titleController = TextEditingController(
      text: _customization.authorizedSignatoryDesignation,
    );
    final bankController = TextEditingController(text: _customization.bankName);
    final acctController = TextEditingController(
      text: _customization.bankAccountNumber,
    );
    final ifscController = TextEditingController(text: _customization.bankIfsc);

    showAdaptiveSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) => DraggableScrollableSheet(
        initialChildSize: 0.7,
        maxChildSize: 0.9,
        minChildSize: 0.4,
        builder: (ctx, scroll) => Container(
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          ),
          padding: const EdgeInsets.all(20),
          child: ListView(
            controller: scroll,
            children: [
              const ModalDragHandle(margin: EdgeInsets.only(bottom: 12)),
              Text(
                'Customize Logo & Authorized Signature',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 16),
              TextField(
                controller: nameController,
                decoration: const InputDecoration(
                  labelText: 'Signatory Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: titleController,
                decoration: const InputDecoration(
                  labelText: 'Signatory Designation',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: bankController,
                decoration: const InputDecoration(
                  labelText: 'Bank Name',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: acctController,
                decoration: const InputDecoration(
                  labelText: 'Bank Account Number',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: ifscController,
                decoration: const InputDecoration(
                  labelText: 'Bank IFSC',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 20),
              AdaptiveButton(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  setState(() {
                    _customization = _customization.copyWith(
                      authorizedSignatoryName: nameController.text.trim(),
                      authorizedSignatoryDesignation: titleController.text
                          .trim(),
                      bankName: bankController.text.trim(),
                      bankAccountNumber: acctController.text.trim(),
                      bankIfsc: ifscController.text.trim(),
                    );
                  });
                  _changeTemplate(_selectedTemplate);
                },
                child: const Text('Save & Apply to PDF'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return DraggableScrollableSheet(
      initialChildSize: 0.85,
      minChildSize: 0.35,
      maxChildSize: 0.95,
      snap: true,
      snapSizes: const [0.5, 0.85, 0.95],
      snapAnimationDuration: const Duration(milliseconds: 250),
      shouldCloseOnMinExtent: true,
      expand: false,
      builder: (context, scrollController) {
        return Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: Container(
              decoration: BoxDecoration(
                color: isIos
                    ? (isDark
                          ? const Color(0xFF1C1C1E)
                          : CupertinoColors.systemBackground)
                    : Theme.of(context).colorScheme.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(28),
                ),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.35 : 0.25),
                    blurRadius: 20,
                    offset: const Offset(0, -4),
                  ),
                ],
              ),
              child: Column(
                children: [
                  const ModalDragHandle(
                    margin: EdgeInsets.only(top: 10, bottom: 4),
                  ),

                  // Header Bar
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 10, 12, 10),
                    child: Row(
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: Theme.of(context)
                                .colorScheme
                                .primaryContainer
                                .withValues(alpha: 0.7),
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Icon(
                            isIos
                                ? CupertinoIcons.doc_text_fill
                                : Icons.picture_as_pdf_rounded,
                            color: Theme.of(context).colorScheme.primary,
                            size: 22,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _isInvoiceMode
                                    ? 'Tax Invoice Document'
                                    : 'Account Statement PDF',
                                style: TextStyle(
                                  fontSize: 17,
                                  fontWeight: FontWeight.bold,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurface,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${widget.partyName} â€¢ ${widget.periodLabel}',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(
                                    context,
                                  ).colorScheme.onSurfaceVariant,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ],
                          ),
                        ),
                        if (_isInvoiceMode)
                          IconButton(
                            tooltip: 'Customize Logo & Signature',
                            icon: Icon(
                              isIos
                                  ? CupertinoIcons.paintbrush
                                  : Icons.tune_rounded,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                            onPressed: _showBrandingConfigModal,
                          ),
                      ],
                    ),
                  ),

                  // Template Selector Bar (for invoices)
                  if (_isInvoiceMode)
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 8,
                      ),
                      color: isDark
                          ? const Color(0xFF262626)
                          : const Color(0xFFF3F4F6),
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: InvoiceTemplateType.values.map((template) {
                            final isSelected = _selectedTemplate == template;
                            return Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: isIos
                                  ? GestureDetector(
                                      onTap: () => _changeTemplate(template),
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 6,
                                        ),
                                        decoration: BoxDecoration(
                                          color: isSelected
                                              ? CupertinoTheme.of(
                                                  context,
                                                ).primaryColor
                                              : Colors.transparent,
                                          borderRadius: BorderRadius.circular(
                                            16,
                                          ),
                                          border: Border.all(
                                            color: isSelected
                                                ? CupertinoTheme.of(
                                                    context,
                                                  ).primaryColor
                                                : CupertinoColors.systemGrey3,
                                          ),
                                        ),
                                        child: Text(
                                          template.displayName,
                                          style: TextStyle(
                                            fontSize: 12,
                                            fontWeight: isSelected
                                                ? FontWeight.bold
                                                : FontWeight.normal,
                                            color: isSelected
                                                ? Colors.white
                                                : CupertinoColors.label,
                                          ),
                                        ),
                                      ),
                                    )
                                  : ChoiceChip(
                                      label: Text(template.displayName),
                                      selected: isSelected,
                                      onSelected: (_) =>
                                          _changeTemplate(template),
                                    ),
                            );
                          }).toList(),
                        ),
                      ),
                    ),

                  const Divider(height: 1, thickness: 1),

                  // PDF Preview Area
                  Expanded(
                    child: _isRegenerating
                        ? const Center(
                            child: CupertinoActivityIndicator(radius: 16),
                          )
                        : ClipRRect(
                            child: Container(
                              color: isDark
                                  ? const Color(0xFF121212)
                                  : const Color(0xFFF3F4F6),
                              child: PdfPreview(
                                build: (format) async => _currentPdfBytes,
                                allowPrinting: false,
                                allowSharing: false,
                                canChangePageFormat: false,
                                canChangeOrientation: false,
                                canDebug: false,
                                maxPageWidth: 580,
                                loadingWidget: const Center(
                                  child: CupertinoActivityIndicator(radius: 14),
                                ),
                              ),
                            ),
                          ),
                  ),

                  const Divider(height: 1, thickness: 1),

                  // Action Buttons: WhatsApp, SMS, Share, Download
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 18),
                    child: Column(
                      children: [
                        Row(
                          children: [
                            // WhatsApp
                            Expanded(
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF25D366),
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                ),
                                onPressed: _shareViaWhatsApp,
                                icon: Icon(
                                  isIos
                                      ? CupertinoIcons.chat_bubble_fill
                                      : Icons.chat_bubble_rounded,
                                  size: 18,
                                ),
                                label: const Text(
                                  'WhatsApp',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                            const SizedBox(width: 8),

                            // SMS
                            Expanded(
                              child: ElevatedButton.icon(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: const Color(0xFF0284C7),
                                  foregroundColor: Colors.white,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 12,
                                  ),
                                ),
                                onPressed: _shareViaSms,
                                icon: Icon(
                                  isIos
                                      ? CupertinoIcons.text_bubble_fill
                                      : Icons.sms_rounded,
                                  size: 18,
                                ),
                                label: const Text(
                                  'SMS',
                                  style: TextStyle(fontWeight: FontWeight.bold),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            // Native Share Sheet
                            Expanded(
                              child: AdaptiveButton(
                                onPressed: _sharePdf,
                                type: AdaptiveButtonType.secondary,
                                height: 46,
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      isIos
                                          ? CupertinoIcons.share
                                          : Icons.share_rounded,
                                      size: 18,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.primary,
                                    ),
                                    const SizedBox(width: 6),
                                    Flexible(
                                      child: Text(
                                        'Native Share',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                          color: Theme.of(
                                            context,
                                          ).colorScheme.primary,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),

                            // Download / Save File
                            Expanded(
                              child: AdaptiveButton(
                                onPressed: () => _downloadPdf(context),
                                type: AdaptiveButtonType.primary,
                                height: 46,
                                child: Row(
                                  mainAxisAlignment: MainAxisAlignment.center,
                                  children: [
                                    Icon(
                                      isIos
                                          ? CupertinoIcons.arrow_down_to_line
                                          : Icons.download_rounded,
                                      size: 18,
                                      color: Colors.white,
                                    ),
                                    const SizedBox(width: 6),
                                    const Flexible(
                                      child: Text(
                                        'Save File',
                                        style: TextStyle(
                                          fontSize: 14,
                                          fontWeight: FontWeight.bold,
                                          color: Colors.white,
                                        ),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
