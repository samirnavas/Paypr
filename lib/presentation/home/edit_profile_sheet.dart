import 'package:flutter/material.dart';
import '../../core/widgets/adaptive_sheet.dart';
import '../../core/widgets/app_feedback.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/company_model.dart';
import '../providers/company_providers.dart';
import '../providers/workspace_appearance.dart';
import '../widgets/workspace_appearance_picker.dart';
import '../widgets/workspace_details_fields.dart';

Future<void> showEditProfileSheet(BuildContext context, Company profile) async {
  final key = GlobalKey<_EditProfileFormState>();
  Widget panel(BuildContext sheetContext) => LayoutBuilder(
    builder: (context, constraints) {
      final side = isAdaptiveSideSheet(context);
      final keyboard = MediaQuery.viewInsetsOf(context).bottom;
      final height = ((constraints.maxHeight - keyboard) * 0.92).clamp(
        0.0,
        700.0,
      );
      return Align(
        alignment: Alignment.bottomCenter,
        heightFactor: 1,
        child: Padding(
          padding: EdgeInsets.only(bottom: keyboard),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: SizedBox(
              height: side ? constraints.maxHeight : height,
              child: Material(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: const BorderRadius.vertical(
                  top: Radius.circular(24),
                ),
                clipBehavior: Clip.antiAlias,
                child: SafeArea(
                  top: false,
                  child: Column(
                    children: [
                      Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Row(
                          children: [
                            if (!side)
                              IconButton(
                                tooltip: 'Cancel',
                                onPressed: () =>
                                    Navigator.of(sheetContext).maybePop(),
                                icon: const Icon(Icons.close),
                              ),
                            Expanded(
                              child: Text(
                                profile.isExpense
                                    ? 'Edit Workspace'
                                    : 'Edit business details',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.titleLarge,
                              ),
                            ),
                            TextButton(
                              key: const Key('save_profile_button'),
                              onPressed: () => key.currentState?.save(),
                              child: const Text('Save'),
                            ),
                          ],
                        ),
                      ),
                      Expanded(
                        child: _EditProfileForm(key: key, profile: profile),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
  await showAdaptiveSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    resizable: true,
    confirmDismiss: () async =>
        await key.currentState?.confirmDismiss() ?? true,
    backgroundColor: Colors.transparent,
    builder: panel,
  );
}

class _EditProfileForm extends ConsumerStatefulWidget {
  const _EditProfileForm({super.key, required this.profile});
  final Company profile;

  @override
  ConsumerState<_EditProfileForm> createState() => _EditProfileFormState();
}

class _EditProfileFormState extends ConsumerState<_EditProfileForm> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _name;
  late final TextEditingController _legal;
  late final WorkspaceDetailsControllers _details;
  late final TextEditingController _phone;
  late final TextEditingController _email;
  late final String _appearanceUserId;
  late final WorkspaceAppearance _initialAppearance;
  late WorkspaceAppearance _appearance;
  late Company _savedProfile;
  bool _saving = false;
  String? _error;
  late final Record _initialValues;
  Record get _values => (
    _name.text,
    _legal.text,
    _phone.text,
    _email.text,
    _details.address.text,
    _details.gstin.text,
    _details.bankName.text,
    _details.bankAccountNumber.text,
    _details.bankIfsc.text,
    _details.upiId.text,
    _appearance,
  );

  Future<bool> confirmDismiss() async {
    if (_saving) return false;
    return _values == _initialValues ||
        await confirmAdaptiveSheetDiscard(context);
  }

  @override
  void initState() {
    super.initState();
    final p = widget.profile;
    _savedProfile = p;
    _appearanceUserId = ref.read(workspaceAppearanceUserIdProvider);
    _initialAppearance =
        ref.read(workspaceAppearanceProvider((_appearanceUserId, p.id))) ??
        (color: WorkspaceColor.primary, profileIcon: null);
    _appearance = _initialAppearance;
    _name = TextEditingController(text: p.name);
    _legal = TextEditingController(text: p.legalName);
    _details = WorkspaceDetailsControllers(p);
    _phone = TextEditingController(text: p.phoneNumber);
    _email = TextEditingController(text: p.email);
    _initialValues = _values;
  }

  @override
  void dispose() {
    for (final controller in [_name, _legal, _phone, _email]) {
      controller.dispose();
    }
    _details.dispose();
    super.dispose();
  }

  Future<void> save() async {
    if (_saving || !_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final p = _savedProfile;
    String? optional(TextEditingController controller, String? previous) {
      final value = controller.text.trim();
      return value.isEmpty && previous == null ? null : value;
    }

    final updated = p.copyWith(
      name: _name.text.trim(),
      legalName: p.isExpense || _legal.text.trim().isEmpty
          ? _name.text.trim()
          : _legal.text.trim(),
      address: p.isExpense ? p.address : optional(_details.address, p.address),
      gstin: p.isExpense
          ? p.gstin
          : optional(_details.gstin, p.gstin)?.toUpperCase(),
      bankName: p.isExpense
          ? p.bankName
          : optional(_details.bankName, p.bankName),
      bankAccountNumber: p.isExpense
          ? p.bankAccountNumber
          : optional(_details.bankAccountNumber, p.bankAccountNumber),
      bankIfsc: p.isExpense
          ? p.bankIfsc
          : optional(_details.bankIfsc, p.bankIfsc)?.toUpperCase(),
      upiId: p.isExpense ? p.upiId : optional(_details.upiId, p.upiId),
      phoneNumber: p.isExpense
          ? p.phoneNumber
          : optional(_phone, p.phoneNumber),
      email: p.isExpense ? p.email : optional(_email, p.email),
    );
    try {
      final appearanceController = ref.read(
        workspaceAppearanceControllerProvider.notifier,
      );
      if (updated != p) {
        final changedProfile = updated.copyWith(updatedAt: DateTime.now());
        await ref
            .read(companyControllerProvider.notifier)
            .updateCompany(changedProfile);
        _savedProfile = changedProfile;
      }
      if (_appearance != _initialAppearance) {
        await appearanceController.save(_appearanceUserId, p.id, _appearance);
      }
      if (mounted) Navigator.of(context).pop();
    } catch (_) {
      if (mounted) {
        setState(() {
          _saving = false;
          _error =
              'Could not save the workspace. Check the details and try again.';
        });
      }
    }
  }

  Widget _field(
    String id,
    String label,
    TextEditingController controller, {
    TextInputType? keyboardType,
    int maxLines = 1,
    bool required = false,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 16),
    child: TextFormField(
      key: Key(id),
      controller: controller,
      enabled: !_saving,
      keyboardType: keyboardType,
      maxLines: maxLines,
      textInputAction: maxLines == 1
          ? TextInputAction.next
          : TextInputAction.newline,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      validator: (value) => required && (value?.trim().isEmpty ?? true)
          ? 'Enter a workspace name'
          : null,
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = widget.profile;
    return Material(
      type: MaterialType.transparency,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: Form(
              key: _formKey,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    p.isExpense ? 'Expense Tracker' : 'Business Ledger',
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: 4),
                  const Text('Workspace type cannot be changed.'),
                  const SizedBox(height: 20),
                  WorkspaceAppearancePicker(
                    value: _appearance,
                    defaultIcon: p.isExpense
                        ? WorkspaceProfileIcon.wallet
                        : WorkspaceProfileIcon.business,
                    onChanged: _saving
                        ? null
                        : (value) => setState(() => _appearance = value),
                  ),
                  const SizedBox(height: 16),
                  _field(
                    'profile_name_field',
                    p.isExpense ? 'Workspace name' : 'Business name',
                    _name,
                    required: true,
                  ),
                  if (!p.isExpense) ...[
                    _field(
                      'profile_legal_name_field',
                      'Legal / trade name',
                      _legal,
                    ),
                    _field(
                      'profile_phone_field',
                      'Phone (optional)',
                      _phone,
                      keyboardType: TextInputType.phone,
                    ),
                    _field(
                      'profile_email_field',
                      'Email (optional)',
                      _email,
                      keyboardType: TextInputType.emailAddress,
                    ),
                    WorkspaceDetailsFields(
                      details: _details,
                      enabled: !_saving,
                    ),
                  ],
                  if (_error != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  if (_saving) const LinearProgressIndicator(),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> showWorkspaceCurrencyPicker(
  BuildContext context,
  WidgetRef ref,
  Company company,
) async {
  final picked = await pickWorkspaceCurrency(context, company.currencyCode);
  if (picked != null && picked != company.currencyCode && context.mounted) {
    final current = ref.read(activeCompanyProvider);
    if (current.id != company.id ||
        current.currencyCode != company.currencyCode) {
      return;
    }
    try {
      await ref
          .read(companyControllerProvider.notifier)
          .updateCompany(current.copyWith(currencyCode: picked));
      if (context.mounted) {
        showAppFeedback(context, 'Base currency updated to $picked');
      }
    } on StateError catch (error) {
      if (context.mounted) showAppFeedback(context, error.message);
    } catch (_) {
      if (context.mounted) {
        showAppFeedback(context, 'Could not update base currency.');
      }
    }
  }
}
