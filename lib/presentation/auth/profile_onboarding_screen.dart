import 'package:drift/drift.dart' as drift;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/illustration_color_mapper.dart';
import '../../data/local/database.dart';
import '../../data/local/outbox_helper.dart';
import '../../domain/models/workspace_profile_header.dart';
import '../providers/auth_providers.dart';
import '../providers/database_providers.dart';
import '../providers/ledger_creation_provider.dart';
import '../providers/profile_provider.dart';
import '../providers/profile_session_controller.dart';
import '../providers/workspace_appearance.dart';
import '../widgets/workspace_appearance_picker.dart';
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
  WorkspaceAppearance _appearance = (
    color: WorkspaceColor.primary,
    profileIcon: null,
  );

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
      if (_appearance.profileIcon != null ||
          _appearance.color != WorkspaceColor.primary) {
        await prefs?.setStringList(
          workspaceAppearanceKey(widget.userId, created.id),
          [_appearance.color.name, _appearance.profileIcon?.name ?? ''],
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

  Future<void> _selectCurrency() async {
    FocusManager.instance.primaryFocus?.unfocus();
    HapticFeedback.lightImpact();
    final picked = await pickWorkspaceCurrency(context, _selectedCurrency);
    if (mounted && picked != null && !_isCreating) {
      setState(() => _selectedCurrency = picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    final ledgerEnabled = ref.watch(ledgerCreationEnabledProvider);
    final isExpense = _selectedType == ProfileType.expense || !ledgerEnabled;
    final selectedType = isExpense ? ProfileType.expense : ProfileType.ledger;
    final isIos = AdaptiveThemeHelper.isIos(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final canPop = ModalRoute.of(context)?.canPop ?? false;
    final disabledTypes = {
      if (!ledgerEnabled || _isCreating) ProfileType.ledger,
      if (_isCreating) ProfileType.expense,
    };

    void selectType(ProfileType type) {
      if (disabledTypes.contains(type) || selectedType == type) return;
      HapticFeedback.lightImpact();
      setState(() {
        _selectedType = type;
        _errorMessage = null;
      });
    }

    final modeOptions = {
      ProfileType.expense: Row(
        mainAxisSize: MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        spacing: 6,
        children: [
          Icon(
            isIos
                ? CupertinoIcons.creditcard
                : Icons.account_balance_wallet_outlined,
            size: 18,
          ),
          const Flexible(
            child: Text('Personal & Expense', textAlign: TextAlign.center),
          ),
        ],
      ),
      ProfileType.ledger: Wrap(
        alignment: WrapAlignment.center,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 5,
        children: [
          Icon(
            isIos
                ? (ledgerEnabled
                      ? CupertinoIcons.building_2_fill
                      : CupertinoIcons.lock)
                : (ledgerEnabled
                      ? Icons.business_outlined
                      : Icons.lock_outline_rounded),
            size: 18,
          ),
          Text(
            ledgerEnabled ? 'Ledger' : 'Ledger coming soon',
            textAlign: TextAlign.center,
          ),
        ],
      ),
    };

    OutlineInputBorder fieldBorder(Color color, {double width = 1}) =>
        OutlineInputBorder(
          borderRadius: BorderRadius.circular(isIos ? 12 : 16),
          borderSide: BorderSide(color: color, width: width),
        );

    InputDecoration fieldDecoration(
      String label,
      IconData icon, {
      String? hint,
      IconData? suffixIcon,
    }) => InputDecoration(
      labelText: label,
      hintText: hint,
      enabled: !_isCreating,
      prefixIcon: Icon(icon),
      suffixIcon: suffixIcon == null ? null : Icon(suffixIcon),
      filled: true,
      fillColor: colors.surfaceContainerLowest,
      border: fieldBorder(colors.outlineVariant),
      enabledBorder: fieldBorder(colors.outlineVariant),
      focusedBorder: fieldBorder(colors.primary, width: 2),
    );

    return AdaptiveScaffold(
      title: 'Set Up Your Workspace',
      backgroundColor: colors.surface,
      leading: isIos
          ? CupertinoNavigationBarBackButton(
              onPressed: canPop
                  ? () => Navigator.of(context).maybePop()
                  : _handleLogout,
            )
          : BackButton(onPressed: canPop ? null : _handleLogout),
      body: Material(
        type: MaterialType.transparency,
        child: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 560),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          if (isIos)
                            CupertinoSlidingSegmentedControl<ProfileType>(
                              groupValue: selectedType,
                              disabledChildren: disabledTypes,
                              backgroundColor: colors.surfaceContainerHigh,
                              thumbColor: colors.surfaceContainerLowest,
                              children: modeOptions.map(
                                (type, content) => MapEntry(
                                  type,
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 8,
                                      horizontal: 4,
                                    ),
                                    child: content,
                                  ),
                                ),
                              ),
                              onValueChanged: (type) {
                                if (type != null) selectType(type);
                              },
                            )
                          else
                            SetupModeSwitcher<ProfileType>(
                              selected: selectedType,
                              disabled: disabledTypes,
                              options: modeOptions,
                              onChanged: selectType,
                            ),
                          const SizedBox(height: 8),
                          LayoutBuilder(
                            builder: (context, constraints) => Center(
                              child: SvgPicture.asset(
                                isExpense
                                    ? 'assets/icons/workspace_personal.svg'
                                    : 'assets/icons/workspace_ledger.svg',
                                width: (constraints.maxWidth * 0.44).clamp(
                                  140.0,
                                  180.0,
                                ),
                                fit: BoxFit.contain,
                                excludeFromSemantics: true,
                                colorMapper: IllustrationColorMapper(colors),
                              ),
                            ),
                          ),
                          Text(
                            isExpense
                                ? 'See where your money goes'
                                : "Keep track of what you're owed",
                            textAlign: TextAlign.center,
                            style: theme.textTheme.titleLarge?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            isExpense
                                ? 'Track spending and income, organize wallets, and set budgets in one place.'
                                : 'Track customer and supplier balances, transactions, and statements in one place.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 8),
                          Text(
                            'Workspace type is fixed after creation.',
                            textAlign: TextAlign.center,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                          const SizedBox(height: 20),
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
                            decoration: fieldDecoration(
                              isExpense ? 'Workspace name' : 'Business name',
                              isExpense
                                  ? (isIos
                                        ? CupertinoIcons.person
                                        : Icons.person_outline_rounded)
                                  : (isIos
                                        ? CupertinoIcons.building_2_fill
                                        : Icons.business_outlined),
                              hint: isExpense
                                  ? 'e.g. Household Budget'
                                  : 'e.g. Apex Traders Ltd.',
                            ),
                          ),
                          const SizedBox(height: 12),
                          InkWell(
                            key: const Key('workspace_currency_picker'),
                            borderRadius: BorderRadius.circular(
                              isIos ? 12 : 16,
                            ),
                            onTap: _isCreating ? null : _selectCurrency,
                            child: InputDecorator(
                              decoration: fieldDecoration(
                                isExpense ? 'Currency' : 'Primary currency',
                                isIos
                                    ? CupertinoIcons.globe
                                    : Icons.language_rounded,
                                suffixIcon: isIos
                                    ? CupertinoIcons.chevron_down
                                    : Icons.expand_more_rounded,
                              ),
                              child: Text(
                                CurrencyFormatter.workspaceCurrencyLabel(
                                  _selectedCurrency,
                                ),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          ),
                          const SizedBox(height: 16),
                          WorkspaceAppearancePicker(
                            value: _appearance,
                            defaultIcon: isExpense
                                ? WorkspaceProfileIcon.wallet
                                : WorkspaceProfileIcon.business,
                            onChanged: _isCreating
                                ? null
                                : (value) =>
                                      setState(() => _appearance = value),
                          ),
                          if (!isExpense) ...[
                            const SizedBox(height: 24),
                            Text(
                              'Business details',
                              style: theme.textTheme.titleSmall,
                            ),
                            const SizedBox(height: 12),
                            TextField(
                              controller: _legalNameController,
                              enabled: !_isCreating,
                              textCapitalization: TextCapitalization.words,
                              decoration: fieldDecoration(
                                'Legal or trade name (optional)',
                                isIos
                                    ? CupertinoIcons.building_2_fill
                                    : Icons.business_outlined,
                                hint: 'Registered business name',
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
                  ColoredBox(
                    color: colors.surface,
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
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
                          ConstrainedBox(
                            constraints: const BoxConstraints(minHeight: 54),
                            child: AdaptiveButton(
                              height: null,
                              isFullWidth: true,
                              isLoading: _isCreating,
                              onPressed: _handleCreate,
                              child: const Text('Create workspace'),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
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
