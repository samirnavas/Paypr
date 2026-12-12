import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_picker.dart';
import '../../data/models/company_model.dart';
import '../../data/services/gst_validation_service.dart';

String? optionalWorkspaceDetail(
  TextEditingController controller, {
  bool uppercase = false,
}) {
  final value = controller.text.trim();
  return value.isEmpty ? null : (uppercase ? value.toUpperCase() : value);
}

Future<String?> pickWorkspaceCurrency(
  BuildContext context,
  String selectedCurrency,
) => showAdaptivePicker<String>(
  context: context,
  title: 'Select Base Currency',
  selectedValue: selectedCurrency,
  items: [
    for (final code in CurrencyFormatter.workspaceCurrencies.keys)
      AdaptivePickerItem(
        value: code,
        label: CurrencyFormatter.workspaceCurrencyLabel(code),
      ),
  ],
);

class WorkspaceDetailsControllers {
  WorkspaceDetailsControllers([Company? company])
    : address = TextEditingController(text: company?.address),
      gstin = TextEditingController(text: company?.gstin),
      bankName = TextEditingController(text: company?.bankName),
      bankAccountNumber = TextEditingController(
        text: company?.bankAccountNumber,
      ),
      bankIfsc = TextEditingController(text: company?.bankIfsc),
      upiId = TextEditingController(text: company?.upiId);

  final TextEditingController address;
  final TextEditingController gstin;
  final TextEditingController bankName;
  final TextEditingController bankAccountNumber;
  final TextEditingController bankIfsc;
  final TextEditingController upiId;

  String? validate() {
    final gstNumber = optionalWorkspaceDetail(gstin);
    if (gstNumber != null && !GstValidationService().isValidGstin(gstNumber)) {
      return 'Enter a valid GSTIN or leave it blank.';
    }
    return null;
  }

  void dispose() {
    for (final controller in [
      address,
      gstin,
      bankName,
      bankAccountNumber,
      bankIfsc,
      upiId,
    ]) {
      controller.dispose();
    }
  }
}

class WorkspaceDetailsFields extends StatelessWidget {
  const WorkspaceDetailsFields({
    super.key,
    required this.details,
    required this.enabled,
    this.legalName,
  });

  final WorkspaceDetailsControllers details;
  final bool enabled;
  final TextEditingController? legalName;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (legalName != null) ...[
          _field(context, 'Legal or trade name (optional)', legalName!),
          _field(context, 'GSTIN (optional)', details.gstin),
        ],
        _field(
          context,
          'Business address (optional)',
          details.address,
          maxLines: 2,
        ),
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text(
            'Bank details',
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        _field(context, 'Bank name (optional)', details.bankName),
        _field(
          context,
          'Account number (optional)',
          details.bankAccountNumber,
          keyboardType: TextInputType.number,
        ),
        _field(context, 'IFSC code (optional)', details.bankIfsc),
        _field(context, 'UPI ID (optional)', details.upiId),
      ],
    );
  }

  Widget _field(
    BuildContext context,
    String label,
    TextEditingController controller, {
    TextInputType? keyboardType,
    int maxLines = 1,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: legalName != null && AdaptiveThemeHelper.isIos(context)
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 6,
            children: [
              Text(label),
              Semantics(
                label: label,
                child: CupertinoTextField(
                  controller: controller,
                  enabled: enabled,
                  keyboardType: keyboardType,
                  maxLines: maxLines,
                  padding: const EdgeInsets.all(14),
                  textInputAction: maxLines == 1
                      ? TextInputAction.next
                      : TextInputAction.newline,
                ),
              ),
            ],
          )
        : TextFormField(
            controller: controller,
            enabled: enabled,
            keyboardType: keyboardType,
            maxLines: maxLines,
            textInputAction: maxLines == 1
                ? TextInputAction.next
                : TextInputAction.newline,
            decoration: InputDecoration(
              labelText: label,
              border: const OutlineInputBorder(),
            ),
          ),
  );
}
