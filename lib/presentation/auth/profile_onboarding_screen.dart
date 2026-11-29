import 'package:drift/drift.dart' as drift;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../data/local/database.dart';
import '../../data/local/outbox_helper.dart';
import '../../domain/models/workspace_profile_header.dart';
import '../providers/auth_providers.dart';
import '../providers/database_providers.dart';
import '../providers/ledger_creation_provider.dart';
import '../providers/profile_provider.dart';
import '../providers/profile_session_controller.dart';
import '../providers/workspace_appearance.dart';
import '../widgets/workspace_details_fields.dart';
import 'app_root_gate.dart';
import 'setup_mode_switcher.dart';

class ProfileOnboardingScreen extends ConsumerStatefulWidget {
  final String userId;
  final String? initialName;

  const ProfileOnboardingScreen({
    super.key,
    required this.userId,
    this.initialName,
  });

  @override
  ConsumerState<ProfileOnboardingScreen> createState() =>
      _ProfileOnboardingScreenState();
}

class _ProfileOnboardingScreenState
    extends ConsumerState<ProfileOnboardingScreen> {
  ProfileType _selectedType = ProfileType.expense;
  String _selectedCurrency = 'INR';
  WorkspaceColor _workspaceColor = WorkspaceColor.primary;
  WorkspaceProfileIcon? _profileIcon;

  final TextEditingController _nameController = TextEditingController();
  final _legalNameController = TextEditingController();
  final _details = WorkspaceDetailsControllers();

  bool _isCreating = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    if (widget.initialName != null && widget.initialName!.trim().isNotEmpty) {
      _nameController.text = widget.initialName!.trim();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _legalNameController.dispose();
    _details.dispose();
    super.dispose();
  }

  void _handleLogout() async {
    HapticFeedback.mediumImpact();
    await ref.read(authControllerProvider.notifier).logout();
    if (!mounted) return;
    ref.read(profileSessionProvider.notifier).logout();
    if (mounted) {
      Navigator.of(context).pushAndRemoveUntil(
        createAdaptivePageRoute(
          builder: (_) => const AppRootGate(),
          transitionType: SharedAxisTransitionType.scaled,
        ),
        (route) => false,
      );
    }
  }

  void _handleCreate() async {
    if (_isCreating) return;
    if (_selectedType == ProfileType.ledger &&
        !ref.read(ledgerCreationEnabledProvider)) {
      setState(() => _errorMessage = 'Ledger creation is disabled.');
      return;
    }
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() {
        _errorMessage = _selectedType == ProfileType.expense
            ? 'Please enter your workspace name'
            : 'Please enter your business or firm name';
      });
      return;
    }

    HapticFeedback.mediumImpact();
    setState(() {
      _errorMessage = null;
      _isCreating = true;
    });

    try {
      final repo = ref.read(profileRepositoryProvider);
      String? optional(TextEditingController controller) {
        final value = controller.text.trim();
        return _selectedType == ProfileType.ledger && value.isNotEmpty
            ? value
            : null;
      }

      final created = await repo.createProfile(
        name: name,
        type: _selectedType,
        currencyCode: _selectedCurrency,
        legalName: optional(_legalNameController),
        address: optional(_details.address),
        gstin: optional(_details.gstin)?.toUpperCase(),
        bankName: optional(_details.bankName),
        bankAccountNumber: optional(_details.bankAccountNumber),
        bankIfsc: optional(_details.bankIfsc)?.toUpperCase(),
        upiId: optional(_details.upiId),
        accountId: widget.userId,
      );
      if (!mounted) return;

      // Save preference for newly created profile so it immediately becomes active
      final prefs = ref.read(sharedPreferencesProvider);
      await prefs?.setString(
        activeWorkspacePreferenceKey(widget.userId),
        created.id,
      );
      if (_profileIcon != null || _workspaceColor != WorkspaceColor.primary) {
        await prefs?.setStringList(
          workspaceAppearanceKey(widget.userId, created.id),
          [_workspaceColor.name, _profileIcon?.name ?? ''],
        );
        if (!mounted) return;
        ref.invalidate(
          workspaceAppearanceProvider((widget.userId, created.id)),
        );
      }
      if (!mounted) return;

      await ensureWorkspaceAccountIdentity(
        ref,
        widget.userId,
        name,
        preferredName: widget.initialName,
      );
      // Reload profile session and user profile so state machine transitions to active profile
      await ref
          .read(profileSessionProvider.notifier)
          .loadProfilesForUser(widget.userId);
      await ref.read(userProfileProvider.notifier).reloadFromDatabase();

      if (mounted) {
        Navigator.of(context).pushAndRemoveUntil(
          createAdaptivePageRoute(
            builder: (_) => const AppRootGate(),
            transitionType: SharedAxisTransitionType.scaled,
          ),
          (route) => false,
        );
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _errorMessage = e.toString();
          _isCreating = false;
        });
      }
    }
  }

  static const _currencies = {
    'INR': 'INR - Indian Rupee (₹)',
    'USD': r'USD - US Dollar ($)',
    'EUR': 'EUR - Euro (€)',
    'GBP': 'GBP - British Pound (£)',
    'AED': 'AED - UAE Dirham (د.إ)',
    'SGD': r'SGD - Singapore Dollar (S$)',
    'CAD': r'CAD - Canadian Dollar (C$)',
    'AUD': r'AUD - Australian Dollar (A$)',
  };

  Future<void> _pickProfileIcon() async {
    final icon = await showDialog<WorkspaceProfileIcon>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Change profile icon'),
        content: Wrap(
          spacing: 4,
          runSpacing: 4,
          children: [
            for (final option in WorkspaceProfileIcon.values)
              IconButton(
                tooltip: option.label,
                isSelected: (_profileIcon ?? _defaultIcon) == option,
                icon: Icon(option.icon),
                onPressed: () => Navigator.pop(context, option),
              ),
          ],
        ),
      ),
    );
    if (mounted && icon != null) setState(() => _profileIcon = icon);
  }

  WorkspaceProfileIcon get _defaultIcon => _selectedType == ProfileType.ledger
      ? WorkspaceProfileIcon.business
      : WorkspaceProfileIcon.wallet;

  Widget _personalization(ThemeData theme) {
    final colors = theme.colorScheme;
    final (background, foreground) = _workspaceColor.resolve(colors);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceContainerLow,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            Column(
              children: [
                IconButton.filledTonal(
                  tooltip: 'Change profile icon',
                  style: IconButton.styleFrom(
                    minimumSize: const Size.square(64),
                    backgroundColor: background,
                    foregroundColor: foreground,
                  ),
                  onPressed: _isCreating ? null : _pickProfileIcon,
                  icon: Icon((_profileIcon ?? _defaultIcon).icon, size: 28),
                ),
                const SizedBox(height: 4),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 96),
                  child: Text(
                    'Change profile icon',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelSmall,
                  ),
                ),
              ],
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Workspace color', style: theme.textTheme.labelLarge),
                  Wrap(
                    children: [
                      for (final color in WorkspaceColor.values)
                        Semantics(
                          selected: _workspaceColor == color,
                          child: IconButton(
                            tooltip: '${color.label} workspace color',
                            onPressed: _isCreating
                                ? null
                                : () => setState(() => _workspaceColor = color),
                            icon: Container(
                              width: 28,
                              height: 28,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: color.resolve(colors).$1,
                                border: Border.all(
                                  color: _workspaceColor == color
                                      ? colors.outline
                                      : colors.outlineVariant,
                                ),
                              ),
                              child: _workspaceColor == color
                                  ? Icon(
                                      Icons.check_rounded,
                                      size: 16,
                                      color: color.resolve(colors).$2,
                                    )
                                  : null,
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
    );
  }

  @override
  Widget build(BuildContext context) {
    final ledgerEnabled = ref.watch(ledgerCreationEnabledProvider);
    final isExpense = _selectedType == ProfileType.expense || !ledgerEnabled;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    const outline = OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(12)),
    );

    return Scaffold(
      appBar: AppBar(
        title: const Text('Set Up Your Workspace'),
        centerTitle: true,
        leading: BackButton(onPressed: canPop ? null : _handleLogout),
      ),
      body: SafeArea(
        top: false,
        child: Column(
          children: [
            Expanded(
              child: SingleChildScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SetupModeSwitcher<ProfileType>(
                          selected: isExpense
                              ? ProfileType.expense
                              : ProfileType.ledger,
                          disabled: {if (!ledgerEnabled) ProfileType.ledger},
                          onChanged: _isCreating
                              ? null
                              : (type) {
                                  HapticFeedback.lightImpact();
                                  setState(() {
                                    _selectedType = type;
                                    _errorMessage = null;
                                  });
                                },
                          options: {
                            ProfileType.expense: const Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              spacing: 6,
                              children: [
                                Icon(
                                  Icons.account_balance_wallet_outlined,
                                  size: 18,
                                ),
                                Flexible(
                                  child: Text(
                                    'Personal & Expense',
                                    textAlign: TextAlign.center,
                                  ),
                                ),
                              ],
                            ),
                            ProfileType.ledger: Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 5,
                              children: [
                                Icon(
                                  ledgerEnabled
                                      ? Icons.business_outlined
                                      : Icons.lock_outline_rounded,
                                  size: 18,
                                ),
                                const Text('Ledger'),
                                if (!ledgerEnabled)
                                  Badge(
                                    label: const Text('Soon'),
                                    backgroundColor:
                                        colors.surfaceContainerHighest,
                                    textColor: colors.onSurfaceVariant,
                                  ),
                              ],
                            ),
                          },
                        ),
                        const SizedBox(height: 16),
                        Text(
                          isExpense
                              ? 'Track cash wallets, personal income, categories, and budgets.'
                              : 'Track customer and supplier transactions, balances, and statements.',
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                        const SizedBox(height: 12),
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerLow,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.info_outline_rounded,
                                  size: 16,
                                  color: colors.onSurfaceVariant,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    'Workspace type cannot be changed after creation',
                                    style: theme.textTheme.bodySmall?.copyWith(
                                      color: colors.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _personalization(theme),
                        const SizedBox(height: 16),
                        TextField(
                          controller: _nameController,
                          enabled: !_isCreating,
                          textCapitalization: TextCapitalization.words,
                          textInputAction: isExpense
                              ? TextInputAction.done
                              : TextInputAction.next,
                          onSubmitted: isExpense
                              ? (_) => _handleCreate()
                              : null,
                          decoration: InputDecoration(
                            labelText: isExpense
                                ? 'Workspace Name'
                                : 'Business / Company Name *',
                            hintText: isExpense
                                ? 'e.g. Household Budget'
                                : 'e.g. Apex Traders Ltd.',
                            prefixIcon: Icon(
                              isExpense
                                  ? Icons.person_outline_rounded
                                  : Icons.business_outlined,
                            ),
                            border: outline,
                          ),
                        ),
                        const SizedBox(height: 16),
                        DropdownButtonFormField<String>(
                          initialValue: _selectedCurrency,
                          isExpanded: true,
                          decoration: InputDecoration(
                            labelText: isExpense
                                ? 'Currency'
                                : 'Primary Currency',
                            prefixIcon: const Icon(Icons.language_rounded),
                            border: outline,
                          ),
                          items: [
                            for (final MapEntry(:key, :value)
                                in _currencies.entries)
                              DropdownMenuItem(
                                value: key,
                                child: Text(
                                  value,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                          onChanged: _isCreating
                              ? null
                              : (value) =>
                                    setState(() => _selectedCurrency = value!),
                        ),
                        if (!isExpense) ...[
                          const SizedBox(height: 24),
                          Text(
                            'Business Details & Compliance',
                            style: theme.textTheme.titleSmall,
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: _legalNameController,
                            enabled: !_isCreating,
                            textCapitalization: TextCapitalization.words,
                            decoration: const InputDecoration(
                              labelText: 'Legal / trade name (optional)',
                              hintText: 'Registered business name',
                              prefixIcon: Icon(Icons.business_outlined),
                              border: outline,
                            ),
                          ),
                          const SizedBox(height: 16),
                          WorkspaceDetailsFields(
                            details: _details,
                            enabled: !_isCreating,
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
            ),
            ColoredBox(
              color: colors.surface,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
                child: Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 520),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_errorMessage case final String error)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: Semantics(
                              liveRegion: true,
                              child: Text(
                                error,
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: colors.error,
                                ),
                              ),
                            ),
                          ),
                        FilledButton(
                          style: FilledButton.styleFrom(
                            minimumSize: const Size.fromHeight(56),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 24,
                              vertical: 16,
                            ),
                          ),
                          onPressed: _isCreating ? null : _handleCreate,
                          child: _isCreating
                              ? const SizedBox.square(
                                  dimension: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    semanticsLabel: 'Creating workspace',
                                  ),
                                )
                              : const Text('Complete & Open Workspace'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

Future<void> ensureWorkspaceAccountIdentity(
  WidgetRef ref,
  String userId,
  String fallbackName, {
  String? preferredName,
}) async {
  // Populate user_profiles in local database with details given during signup & onboarding
  final authState = ref.read(authControllerProvider);
  final accountName = preferredName?.trim().isNotEmpty == true
      ? preferredName!.trim()
      : authState.userName?.trim().isNotEmpty == true
      ? authState.userName!
      : fallbackName;
  final accountEmail = authState.email ?? '';
  final accountPhone = authState.phoneNumber ?? '';

  final db = ref.read(appDatabaseProvider);
  await db.transaction(() async {
    final existing = await (db.select(
      db.userProfiles,
    )..where((row) => row.id.equals(userId))).getSingleOrNull();
    if (existing != null) return;

    final now = DateTime.now();

    await db
        .into(db.userProfiles)
        .insert(
          UserProfilesCompanion.insert(
            id: userId,
            name: accountName,
            phoneNumber: accountPhone,
            email: accountEmail,
            role: const drift.Value('admin'),
            updatedAt: drift.Value(now),
            syncStatus: const drift.Value(SyncRecordStatus.pending),
          ),
        );

    await enqueueMutation(
      db: db,
      table: 'user_profiles',
      recordId: userId,
      type: 'UPSERT',
      fullRowMap: {
        'id': userId,
        'name': accountName,
        'phone_number': accountPhone,
        'phoneNumber': accountPhone,
        'email': accountEmail,
        'role': 'admin',
        'is_deleted': false,
        'isDeleted': false,
        'updated_at': now.toIso8601String(),
        'updatedAt': now,
      },
    );
  });
}
