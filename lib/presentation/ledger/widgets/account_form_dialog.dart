import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:uuid/uuid.dart';

import '../../../core/widgets/adaptive_sheet.dart';
import '../../../core/theme/adaptive_theme.dart';
import '../../../core/utils/currency_formatter.dart';
import '../../../core/utils/date_formatter.dart';
import '../../../core/widgets/adaptive_confirm_dialog.dart';
import '../../../core/widgets/draggable_modal_sheet.dart';
import '../../../data/models/account_model.dart';

Future<AccountModel?> showAccountFormDialog({
  required BuildContext context,
  required String companyId,
  required String currencyCode,
  required List<AccountModel> accounts,
  AccountModel? existing,
  AccountType? initialType,
  String? initialSubTypeId,
  bool lockType = false,
  required Future<void> Function(
    AccountModel account, {
    int openingBalanceInCents,
    DateTime? openingDate,
    bool? openingIsDebit,
  })
  onSave,
  Future<void> Function(String accountId)? onDelete,
}) {
  final key = GlobalKey<_AccountFormDialogState>();
  return showAdaptiveDraggableModal<AccountModel?>(
    context: context,
    confirmDismiss: () async =>
        await key.currentState?.confirmDismiss() ?? true,
    initialChildSize: 0.78,
    minChildSize: 0.45,
    maxChildSize: 0.95,
    builder: (_, scrollController) => _AccountFormDialog(
      key: key,
      scrollController: scrollController,
      companyId: companyId,
      currencyCode: currencyCode,
      accounts: accounts,
      existing: existing,
      initialType: initialType,
      initialSubTypeId: initialSubTypeId,
      lockType: lockType,
      onSave: onSave,
      onDelete: onDelete,
    ),
  );
}

class _AccountFormDialog extends StatefulWidget {
  const _AccountFormDialog({
    super.key,
    required this.scrollController,
    required this.companyId,
    required this.currencyCode,
    required this.accounts,
    required this.existing,
    required this.initialType,
    required this.initialSubTypeId,
    required this.lockType,
    required this.onSave,
    this.onDelete,
  });

  final ScrollController scrollController;

  final String companyId;
  final String currencyCode;
  final List<AccountModel> accounts;
  final AccountModel? existing;
  final AccountType? initialType;
  final String? initialSubTypeId;
  final bool lockType;
  final Future<void> Function(
    AccountModel account, {
    int openingBalanceInCents,
    DateTime? openingDate,
    bool? openingIsDebit,
  })
  onSave;
  final Future<void> Function(String accountId)? onDelete;

  @override
  State<_AccountFormDialog> createState() => _AccountFormDialogState();
}

class _AccountFormDialogState extends State<_AccountFormDialog> {
  late AccountType _type;
  late AccountSubTypeOption _subType;
  late final TextEditingController _codeCtrl;
  late final TextEditingController _nameCtrl;
  late final TextEditingController _descriptionCtrl;
  late final TextEditingController _openingCtrl;
  late DateTime _openingDate;
  late bool _openingIsDebit;
  late String? _parentId;
  late bool _isActive;
  bool _codeManuallyEdited = false;
  bool _busy = false;
  String? _error;
  late final Record _initialValues;

  Record get _values => (
    _type,
    _subType.id,
    _codeCtrl.text,
    _nameCtrl.text,
    _descriptionCtrl.text,
    _openingCtrl.text,
    _openingDate,
    _openingIsDebit,
    _parentId,
    _isActive,
  );

  Future<bool> confirmDismiss() async {
    if (_busy) return false;
    return _values == _initialValues ||
        await confirmAdaptiveSheetDiscard(context);
  }

  @override
  void initState() {
    super.initState();
    final existing = widget.existing;
    _type = existing?.type ?? widget.initialType ?? AccountType.asset;
    final subTypes = DefaultAccounts.subTypesFor(_type);
    if (existing != null) {
      if (existing.kind == 'wallet') {
        final wt = existing.walletType?.toLowerCase();
        _subType = subTypes.firstWhere(
          (s) => s.id == wt,
          orElse: () => existing.code.trim() == '1000'
              ? subTypes.first
              : (subTypes.length > 1 ? subTypes[1] : subTypes.first),
        );
      } else {
        _subType = subTypes.last;
      }
    } else if (widget.initialSubTypeId != null) {
      _subType = subTypes.firstWhere(
        (s) => s.id == widget.initialSubTypeId,
        orElse: () => subTypes.first,
      );
    } else {
      _subType = subTypes.first;
    }

    final initialCode =
        existing?.code ??
        DefaultAccounts.suggestNextCode(
          _type,
          widget.accounts,
          subType: _subType,
        );
    _codeCtrl = TextEditingController(text: initialCode);
    _nameCtrl = TextEditingController(text: existing?.name ?? '');
    _descriptionCtrl = TextEditingController(text: existing?.description ?? '');
    _openingCtrl = TextEditingController();
    _openingDate = DateTime.now();
    _openingIsDebit = _type.isDebitNormal;
    _parentId = existing?.parentAccountId;
    _isActive = existing?.isActive ?? true;
    _codeManuallyEdited = existing != null;
    _initialValues = _values;
  }

  @override
  void dispose() {
    _codeCtrl.dispose();
    _nameCtrl.dispose();
    _descriptionCtrl.dispose();
    _openingCtrl.dispose();
    super.dispose();
  }

  void _onTypeChanged(AccountType newType) {
    final subTypes = DefaultAccounts.subTypesFor(newType);
    setState(() {
      _type = newType;
      _subType = subTypes.first;
      _openingIsDebit = newType.isDebitNormal;
      _parentId = null;
      if (!_codeManuallyEdited) {
        _codeCtrl.text = DefaultAccounts.suggestNextCode(
          _type,
          widget.accounts,
          subType: _subType,
        );
      }
    });
  }

  void _onSubTypeChanged(AccountSubTypeOption option) {
    setState(() {
      _subType = option;
      if (!_codeManuallyEdited) {
        _codeCtrl.text = DefaultAccounts.suggestNextCode(
          _type,
          widget.accounts,
          subType: _subType,
        );
      }
    });
  }

  int _parseCents(String raw) {
    final cleaned = raw.trim().replaceAll(',', '');
    if (cleaned.isEmpty) return 0;
    final val = double.tryParse(cleaned);
    if (val == null || val < 0) return 0;
    return (val * 100).round();
  }

  Future<void> _pickOpeningDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _openingDate,
      firstDate: DateTime(1990),
      lastDate: DateTime(DateTime.now().year + 5),
    );
    if (picked != null && mounted) {
      setState(() => _openingDate = picked);
    }
  }

  Future<void> _submit() async {
    final code = _codeCtrl.text.trim();
    final name = _nameCtrl.text.trim();
    if (code.isEmpty || name.isEmpty) {
      setState(() => _error = 'Account code and name are required.');
      return;
    }
    if (widget.existing?.isSystem != true &&
        !DefaultAccounts.isValidCodeForType(code, _type)) {
      final range = DefaultAccounts.codeRangeFor(_type);
      setState(
        () => _error =
            'Code must be ${range.min}–${range.max} for ${_type.displayName}.',
      );
      return;
    }

    final openingCents = widget.existing == null
        ? _parseCents(_openingCtrl.text)
        : 0;

    setState(() {
      _busy = true;
      _error = null;
    });

    try {
      final now = DateTime.now();
      final model = AccountModel(
        id: widget.existing?.id ?? const Uuid().v4(),
        companyId: widget.companyId,
        code: code,
        name: name,
        type: _type,
        kind: widget.existing?.kind ?? _subType.kind,
        walletType: _type == AccountType.asset && _subType.kind == 'wallet'
            ? (widget.existing?.walletType == 'restricted'
                  ? 'restricted'
                  : _subType.id)
            : widget.existing?.walletType,
        parentAccountId: _parentId,
        isSystem: widget.existing?.isSystem ?? false,
        isActive: _isActive,
        description: _descriptionCtrl.text.trim().isEmpty
            ? null
            : _descriptionCtrl.text.trim(),
        currentBalanceInCents: widget.existing?.currentBalanceInCents ?? 0,
        createdAt: widget.existing?.createdAt ?? now,
        updatedAt: now,
      );
      await widget.onSave(
        model,
        openingBalanceInCents: openingCents,
        openingDate: openingCents > 0 ? _openingDate : null,
        openingIsDebit: openingCents > 0 ? _openingIsDebit : null,
      );
      if (mounted) Navigator.of(context).pop(model);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _busy = false;
        });
      }
    }
  }

  Future<void> _handleDelete() async {
    final existing = widget.existing;
    if (existing == null || widget.onDelete == null) return;
    final confirmed = await showAdaptiveConfirmDialog(
      context: context,
      title: 'Delete ${existing.name}?',
      message:
          'Only unused, non-system accounts can be deleted. Accounts with history can be archived instead.',
      confirmLabel: 'Delete',
      cancelLabel: 'Cancel',
      isDestructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.onDelete!(existing.id);
      if (mounted) Navigator.of(context).pop(null);
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final existing = widget.existing;
    final isSystem = existing?.isSystem == true;
    final isIos = AdaptiveThemeHelper.isIos(context);
    final colorScheme = Theme.of(context).colorScheme;
    final textTheme = Theme.of(context).textTheme;
    final subTypes = DefaultAccounts.subTypesFor(_type);
    final isEquityOffsetSelf =
        existing?.id ==
        '${widget.companyId}_${DefaultAccounts.openingBalanceEquityId}';

    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    existing == null ? 'New account' : 'Edit account',
                    style: textTheme.titleLarge?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (isSystem)
                  Padding(
                    padding: const EdgeInsets.only(right: 4),
                    child: Chip(
                      avatar: Icon(
                        isIos ? CupertinoIcons.lock : Icons.lock_outline,
                        size: 14,
                      ),
                      label: const Text('System'),
                      visualDensity: VisualDensity.compact,
                    ),
                  ),
                if (!isAdaptiveSideSheet(context))
                  IconButton(
                    tooltip: 'Close',
                    onPressed: _busy
                        ? null
                        : () => Navigator.of(context).maybePop(),
                    icon: const Icon(Icons.close),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              controller: widget.scrollController,
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
              children: [
                DropdownButtonFormField<AccountType>(
                  initialValue: _type,
                  decoration: const InputDecoration(
                    labelText: 'Account group',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: [
                    for (final t in AccountType.values)
                      DropdownMenuItem(value: t, child: Text(t.displayName)),
                  ],
                  onChanged: (_busy || isSystem || widget.lockType)
                      ? null
                      : (v) {
                          if (v != null) _onTypeChanged(v);
                        },
                ),
                if (existing == null) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<AccountSubTypeOption>(
                    key: ValueKey(_type),
                    initialValue: _subType,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Account type',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: [
                      for (final s in subTypes)
                        DropdownMenuItem(value: s, child: Text(s.label)),
                    ],
                    onChanged: _busy
                        ? null
                        : (v) {
                            if (v != null) _onSubTypeChanged(v);
                          },
                  ),
                ],
                const SizedBox(height: 12),
                TextField(
                  controller: _nameCtrl,
                  enabled: !_busy,
                  autofocus: existing == null,
                  decoration: const InputDecoration(
                    labelText: 'Account name *',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _descriptionCtrl,
                  enabled: !_busy,
                  maxLines: 2,
                  decoration: const InputDecoration(
                    labelText: 'Description (optional)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey((_type, _parentId)),
                  initialValue: _parentId ?? '',
                  decoration: const InputDecoration(
                    labelText: 'Parent account (optional)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  isExpanded: true,
                  items: [
                    const DropdownMenuItem(value: '', child: Text('None')),
                    for (final account in widget.accounts.where(
                      (account) =>
                          account.type == _type &&
                          account.id != existing?.id &&
                          (account.isActive || account.id == _parentId),
                    ))
                      DropdownMenuItem(
                        value: account.id,
                        child: Text(
                          account.name,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: (_busy || isSystem)
                      ? null
                      : (v) => setState(() => _parentId = v == '' ? null : v),
                ),
                if (existing == null && !isEquityOffsetSelf) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _openingCtrl,
                          enabled: !_busy,
                          keyboardType: const TextInputType.numberWithOptions(
                            decimal: true,
                          ),
                          decoration: InputDecoration(
                            labelText: 'Opening balance (optional)',
                            hintText: '0.00',
                            prefixText:
                                '${CurrencyFormatter.getSymbol(widget.currencyCode)} ',
                            border: const OutlineInputBorder(),
                            isDense: true,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _pickOpeningDate,
                        icon: const Icon(
                          Icons.calendar_today_outlined,
                          size: 16,
                        ),
                        label: Text(
                          DateFormatter.formatShortDate(_openingDate),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      SegmentedButton<bool>(
                        segments: const [
                          ButtonSegment(value: true, label: Text('Debit')),
                          ButtonSegment(value: false, label: Text('Credit')),
                        ],
                        selected: {_openingIsDebit},
                        onSelectionChanged: _busy
                            ? null
                            : (s) => setState(() => _openingIsDebit = s.first),
                      ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'If > 0, posts a balanced entry against Opening Balance Equity.',
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
                if (existing != null && !isSystem) ...[
                  const SizedBox(height: 8),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Active'),
                    subtitle: Text(
                      _isActive
                          ? 'Available for new transactions'
                          : 'Archived — hidden from new entries, history preserved',
                    ),
                    value: _isActive,
                    onChanged: _busy
                        ? null
                        : (v) => setState(() => _isActive = v),
                  ),
                ],
                const SizedBox(height: 8),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(top: 8, bottom: 4),
                  initiallyExpanded: existing != null,
                  title: const Text('Advanced'),
                  subtitle: Text(
                    'Account code: ${_codeCtrl.text}',
                    style: textTheme.bodySmall?.copyWith(
                      color: colorScheme.onSurfaceVariant,
                    ),
                  ),
                  children: [
                    TextField(
                      controller: _codeCtrl,
                      enabled: !_busy,
                      decoration: const InputDecoration(
                        labelText: 'Account code',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                      onChanged: (_) =>
                          setState(() => _codeManuallyEdited = true),
                    ),
                  ],
                ),
                if (_error != null) ...[
                  const SizedBox(height: 8),
                  Text(_error!, style: TextStyle(color: colorScheme.error)),
                ],
              ],
            ),
          ),
          const Divider(height: 1),
          SafeArea(
            top: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
              child: Row(
                children: [
                  if (existing != null && !isSystem && widget.onDelete != null)
                    TextButton(
                      onPressed: _busy ? null : _handleDelete,
                      style: TextButton.styleFrom(
                        foregroundColor: colorScheme.error,
                      ),
                      child: const Text('Delete'),
                    ),
                  const Spacer(),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => Navigator.of(context).maybePop(),
                    child: const Text('Cancel'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: _busy ? null : _submit,
                    child: Text(_busy ? 'Saving...' : 'Save account'),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
