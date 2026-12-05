import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../settings/delete_account_tile.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:uuid/uuid.dart';

import '../../core/services/widget_setup_service.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/illustration_color_mapper.dart';
import '../../data/models/account_model.dart';
import '../../data/models/expense/expense_wallet_model.dart';
import '../../domain/models/workspace_profile_header.dart';
import '../expense/quick_add_transaction_sheet.dart';
import '../providers/auth_providers.dart';
import '../providers/company_providers.dart';
import '../providers/database_providers.dart';
import '../providers/expense_providers.dart';
import '../providers/profile_provider.dart';
import '../providers/profile_session_controller.dart';
import '../providers/widget_onboarding_provider.dart';
import '../widgets/workspace_details_fields.dart';
import 'phone_input_screen.dart';
import 'profile_onboarding_screen.dart';
import 'welcome_feature_carousel.dart';
import '../../core/widgets/paypr_logo.dart';

final pendingFirstUseWorkspaceProvider = Provider.family<String?, String>((
  ref,
  userId,
) {
  return ref
      .watch(sharedPreferencesProvider)
      ?.getString(firstUseWorkspacePreferenceKey(userId));
});

String _setupRecordId(String workspaceId, String record) => const Uuid().v5(
  Namespace.url.value,
  'ledgerpulse:$workspaceId:first-use:$record',
);

final _firstExpenseSavedProvider = StreamProvider.autoDispose
    .family<bool, String>((ref, workspaceId) {
      final db = ref.watch(appDatabaseProvider);
      final id = _setupRecordId(workspaceId, 'expense');
      final query = db.select(db.expenseTransactions)
        ..where((row) => row.id.equals(id));
      return query.watchSingleOrNull().map(
        (row) => row?.profileId == workspaceId,
      );
    });

String suggestedSetupCurrency(Locale locale) => switch (locale.countryCode) {
  'US' => 'USD',
  'GB' => 'GBP',
  'JP' => 'JPY',
  'AE' => 'AED',
  'CA' => 'CAD',
  'AU' => 'AUD',
  'SG' => 'SGD',
  'AT' ||
  'BE' ||
  'CY' ||
  'DE' ||
  'EE' ||
  'ES' ||
  'FI' ||
  'FR' ||
  'GR' ||
  'HR' ||
  'IE' ||
  'IT' ||
  'LT' ||
  'LU' ||
  'LV' ||
  'MT' ||
  'NL' ||
  'PT' ||
  'SI' ||
  'SK' ||
  'BG' => 'EUR',
  _ => 'INR',
};

final _walletTypes = {
  for (final type in ExpenseWalletType.selectable) type: type.label,
};

class PayprWelcomeScreen extends StatelessWidget {
  const PayprWelcomeScreen({super.key});

  @override
  Widget build(BuildContext context) {
    void startAuthentication() => Navigator.of(context).push(
      createAdaptivePageRoute<void>(
        builder: (_) => const PhoneInputScreen(initialMode: AuthMode.signUp),
      ),
    );
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: theme.colorScheme.surface,
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: LayoutBuilder(
              builder: (context, viewport) => SingleChildScrollView(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: viewport.maxHeight),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(24, 24, 24, 16),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      spacing: 20,
                      children: [
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.center,
                              children: [
                                const PayprLogo(size: 32),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    'Paypr',
                                    style: theme.textTheme.headlineSmall
                                        ?.copyWith(fontWeight: FontWeight.w700),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 24),
                            Align(
                              alignment: AlignmentDirectional.centerStart,
                              child: ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 304,
                                ),
                                child: Semantics(
                                  header: true,
                                  child: Text(
                                    'Make sense of your money.',
                                    style: theme.textTheme.displaySmall
                                        ?.copyWith(
                                          fontWeight: FontWeight.w800,
                                          height: 1.1,
                                        ),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(height: 8),
                            Text(
                              'Track expenses, see what’s in your wallets, and understand where your money goes.',
                              style: theme.textTheme.bodyLarge?.copyWith(
                                color: theme.colorScheme.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                        const Center(child: WelcomeFeatureCarousel()),
                        ConstrainedBox(
                          constraints: const BoxConstraints(minHeight: 50),
                          child: AdaptiveButton(
                            onPressed: startAuthentication,
                            child: const Text('Get started'),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class FirstUseSetupScreen extends ConsumerStatefulWidget {
  const FirstUseSetupScreen({super.key, required this.userId, this.workspace});

  final String userId;
  final WorkspaceProfileHeader? workspace;

  @override
  ConsumerState<FirstUseSetupScreen> createState() =>
      _FirstUseSetupScreenState();
}

class _FirstUseSetupScreenState extends ConsumerState<FirstUseSetupScreen> {
  final _workspaceName = TextEditingController(text: 'Personal Expenses');
  final _walletName = TextEditingController(text: 'Cash');
  final _openingBalance = TextEditingController();
  late String _currency = suggestedSetupCurrency(
    WidgetsBinding.instance.platformDispatcher.locale,
  );
  ExpenseWalletType _walletType = ExpenseWalletType.cash;
  late final bool _startedAtStepOne;
  int? _reviewStep;
  bool _busy = false;
  bool _finishing = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _startedAtStepOne = widget.workspace == null;
  }

  @override
  void dispose() {
    _workspaceName.dispose();
    _walletName.dispose();
    _openingBalance.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String failure) async {
    if (_busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
    } catch (_) {
      if (mounted) setState(() => _error = failure);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _createWorkspace() {
    final name = _workspaceName.text.trim();
    if (name.isEmpty) {
      setState(() => _error = 'Enter a workspace name.');
      return;
    }
    _run(() async {
      final userId = widget.userId;
      final prefs = ref.read(sharedPreferencesProvider)!;
      final repo = ref.read(profileRepositoryProvider);
      final session = ref.read(profileSessionProvider.notifier);
      final userProfile = ref.read(userProfileProvider.notifier);
      final existing = await repo.getAccessibleProfiles(userId);
      if (!mounted || ref.read(activeUserIdProvider) != userId) return;
      if (existing.isEmpty) {
        final workspaceId =
            prefs.getString(firstUseWorkspacePreferenceKey(userId)) ??
            const Uuid().v4();
        if (!await prefs.setString(
          firstUseWorkspacePreferenceKey(userId),
          workspaceId,
        )) {
          throw StateError('Setup could not be saved');
        }
        if (!mounted || ref.read(activeUserIdProvider) != userId) return;
        ref.invalidate(pendingFirstUseWorkspaceProvider(userId));
        await ensureWorkspaceAccountIdentity(ref, userId, name);
        if (!mounted || ref.read(activeUserIdProvider) != userId) return;
        await repo.createProfile(
          accountId: userId,
          name: name,
          currencyCode: _currency,
          type: ProfileType.expense,
          seedDefaultWallet: false,
          customId: workspaceId,
        );
        await prefs.setString(
          activeWorkspacePreferenceKey(userId),
          workspaceId,
        );
        await prefs.setBool(
          dashboardSetupPreferenceKey(userId, workspaceId),
          false,
        );
      }
      if (!mounted || ref.read(activeUserIdProvider) != userId) return;
      await userProfile.reloadFromDatabase();
      if (mounted) await session.loadProfilesForUser(userId);
    }, 'Could not open your workspace. Try again.');
  }

  void _saveWorkspace(
    WorkspaceProfileHeader workspace, {
    required bool currencyLocked,
  }) {
    final name = _workspaceName.text.trim();
    final currency = currencyLocked ? workspace.currencyCode : _currency;
    if (name.isEmpty) {
      setState(() => _error = 'Enter a workspace name.');
      return;
    }
    _run(() async {
      if (name != workspace.name || currency != workspace.currencyCode) {
        final company = ref.read(activeCompanyProvider);
        if (company.id != workspace.id) throw StateError('Workspace changed');
        await ref
            .read(companyControllerProvider.notifier)
            .updateCompany(
              company.copyWith(name: name, currencyCode: currency),
            );
      }
      if (mounted) setState(() => _reviewStep = 2);
    }, 'Could not save your workspace. Try again.');
  }

  void _createWallet(WorkspaceProfileHeader workspace, {AccountModel? wallet}) {
    final name = _walletName.text.trim();
    final opening = _openingBalance.text.trim();
    if (name.isEmpty ||
        (opening.isNotEmpty &&
            !RegExp(
              r'^(\d{1,9}([.,]\d{0,2})?|[.,]\d{1,2})$',
            ).hasMatch(opening))) {
      setState(
        () => _error = name.isEmpty
            ? 'Enter a wallet name.'
            : 'Enter a balance of zero or more with up to two decimal places.',
      );
      return;
    }
    _run(() async {
      final repo = ref.read(expenseRepositoryProvider);
      if (repo.currentCompanyId != workspace.id) return;
      final balance = CurrencyFormatter.parseToCents(
        opening.replaceAll(',', '.'),
      );
      if (wallet == null) {
        await repo.createWallet(
          name: name,
          type: _walletType.isLiability
              ? AccountType.liability
              : AccountType.asset,
          walletType: _walletType.toDbValue(),
          openingBalanceInCents: balance,
          customId: _setupRecordId(workspace.id, 'wallet'),
        );
      } else if (wallet.name != name ||
          wallet.walletType != _walletType.dbValue ||
          await repo.getWalletOpeningBalance(wallet.id) != balance) {
        await repo.updateWallet(
          id: wallet.id,
          name: name,
          walletType: _walletType,
          openingBalanceInCents: balance,
        );
      }
      if (mounted) {
        setState(() => _reviewStep = null);
        ref.invalidate(walletsProvider);
      }
    }, 'Could not save your wallet. Try again.');
  }

  void _finish() {
    if (_busy) return;
    _finishing = true;
    _run(() async {
      final userId = widget.userId;
      final prefs = ref.read(sharedPreferencesProvider)!;
      final setupKey = firstUseWorkspacePreferenceKey(userId);
      final workspaceId = prefs.getString(setupKey);
      if (workspaceId != null && WidgetSetupService.isAvailable) {
        await trackWidgetOnboardingWorkspace(prefs, userId, workspaceId);
      }
      if (!await prefs.remove(setupKey)) {
        throw StateError('Setup could not be closed');
      }
      if (mounted) ref.invalidate(pendingFirstUseWorkspaceProvider(userId));
    }, 'Could not finish setup. Try again.');
  }

  void _goBack(
    int step,
    WorkspaceProfileHeader workspace,
    AccountModel? wallet,
  ) {
    if (_busy) return;
    _finishing = false;
    FocusScope.of(context).unfocus();
    if (step == 2) {
      _workspaceName.text = workspace.name;
      _currency = workspace.currencyCode;
      setState(() {
        _reviewStep = 1;
        _error = null;
      });
    } else if (wallet != null) {
      _run(() async {
        final balance = await ref
            .read(expenseRepositoryProvider)
            .getWalletOpeningBalance(wallet.id);
        if (!mounted) return;
        _walletType = ExpenseWalletType.fromString(wallet.walletType ?? '');
        _walletName.text = wallet.name;
        _openingBalance.text = (balance / 100).toStringAsFixed(2);
        setState(() => _reviewStep = 2);
      }, 'Could not load your wallet. Try again.');
    }
  }

  Widget _workspaceForm({
    WorkspaceProfileHeader? workspace,
    bool currencyLocked = false,
  }) => _SetupFields(
    actions: [
      AdaptiveButton(
        isFullWidth: true,
        isLoading: _busy,
        onPressed: workspace == null
            ? _createWorkspace
            : () => _saveWorkspace(workspace, currencyLocked: currencyLocked),
        child: Text(workspace == null ? 'Create workspace' : 'Continue'),
      ),
      if (workspace == null && !_busy) const DeleteAccountTile(),
    ],
    children: [
      _workspaceHeading,
      _SetupTextField(
        label: 'Workspace name',
        controller: _workspaceName,
        enabled: !_busy,
      ),
      Material(
        type: MaterialType.transparency,
        child: InkWell(
          key: const Key('first_use_currency_picker'),
          onTap: _busy || currencyLocked
              ? null
              : () async {
                  FocusScope.of(context).unfocus();
                  final picked = await pickWorkspaceCurrency(context, _currency);
                  if (mounted && !_busy && picked != null) {
                    setState(() => _currency = picked);
                  }
                },
          child: InputDecorator(
            decoration: InputDecoration(
              labelText: 'Currency',
              enabled: !_busy && !currencyLocked,
              border: const OutlineInputBorder(),
              suffixIcon: Icon(
                currencyLocked
                    ? Icons.lock_outline
                    : AdaptiveThemeHelper.isIos(context)
                    ? CupertinoIcons.chevron_down
                    : Icons.expand_more_rounded,
              ),
            ),
            child: Text(
              CurrencyFormatter.workspaceCurrencyLabel(_currency),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        ),
      ),
      if (currencyLocked)
        Text(
          'Currency is fixed after you create a wallet.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      _inlineError(),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final workspace = widget.workspace;
    if (workspace == null) {
      return _setupSteps(1, {1: _workspaceForm()});
    }
    if (ref.watch(activeCompanyProvider.select((company) => company.id)) !=
        workspace.id) {
      return _loadingSetup();
    }
    final wallets = ref.watch(walletsProvider);
    final expenseSaved = ref.watch(_firstExpenseSavedProvider(workspace.id));
    return wallets.when(
      skipLoadingOnReload: true,
      loading: _loadingSetup,
      error: (_, _) => _SetupScaffold(
        title: 'Set up Paypr',
        body: _loadError(() => ref.invalidate(walletsProvider)),
      ),
      data: (items) => _workspaceSteps(workspace, items, expenseSaved),
    );
  }

  Widget _loadingSetup() => _startedAtStepOne && _busy
      ? _setupSteps(1, {1: _workspaceForm()})
      : const _SetupScaffold(
          title: 'Set up Paypr',
          body: Center(child: CircularProgressIndicator.adaptive()),
        );

  Widget _workspaceSteps(
    WorkspaceProfileHeader workspace,
    List<AccountModel> wallets,
    AsyncValue<bool> expenseSaved,
  ) {
    final wallet = wallets.isEmpty ? null : _firstWallet(workspace, wallets);
    final step = _reviewStep ?? (wallet == null ? 2 : 3);
    return _setupSteps(
      step,
      {
        1: _workspaceForm(workspace: workspace, currencyLocked: wallet != null),
        2: _walletForm(workspace, wallet),
        if (wallet != null) 3: _expenseForm(workspace, wallet, expenseSaved),
      },
      onBack: step > 1 ? () => _goBack(step, workspace, wallet) : null,
    );
  }

  Widget _setupSteps(int step, Map<int, Widget> pages, {VoidCallback? onBack}) =>
      PopScope<Object?>(
        canPop: onBack == null,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) onBack?.call();
        },
        child: _SetupScaffold(
          title: 'Set up Paypr',
          leading: onBack == null ? null : BackButton(onPressed: onBack),
          body: _SetupStepTransition(step: step, pages: pages),
        ),
      );

  static const _workspaceHeading = _SetupHeading(
    step: 1,
    title: 'Make it yours.',
    description: 'Create a workspace for your personal finances.',
    illustration: 'assets/icons/onboarding_workspace.svg',
  );

  static const _walletHeading = _SetupHeading(
    step: 2,
    title: 'Your first wallet.',
    description: 'Where do you usually keep your money?',
    illustration: 'assets/icons/onboarding_wallet.svg',
  );

  Widget _walletForm(
    WorkspaceProfileHeader workspace,
    AccountModel? wallet,
  ) => _SetupFields(
    actions: [
      AdaptiveButton(
        isFullWidth: true,
        isLoading: _busy,
        onPressed: () => _createWallet(workspace, wallet: wallet),
        child: Text(wallet == null ? 'Create wallet' : 'Continue'),
      ),
      if (wallet == null)
        AdaptiveButton(
          type: AdaptiveButtonType.text,
          onPressed: _busy ? null : _finish,
          child: const Text('Skip for now'),
        ),
    ],
    children: [
      _walletHeading,
      _SetupChoice<ExpenseWalletType>(
        label: 'Wallet type',
        value: _walletType,
        choices: {
          ..._walletTypes,
          if (!_walletTypes.containsKey(_walletType))
            _walletType: _walletType.label,
        },
        onChanged: _busy
            ? null
            : (value) => setState(() {
                if (_walletName.text.trim().isEmpty ||
                    _walletName.text ==
                        (_walletTypes[_walletType] ?? _walletType.label)) {
                  _walletName.text = _walletTypes[value] ?? value.label;
                }
                _walletType = value;
              }),
      ),
      _SetupTextField(
        label: 'Wallet name',
        controller: _walletName,
        enabled: !_busy,
      ),
      _SetupTextField(
        label: 'Opening balance (${workspace.currencyCode})',
        controller: _openingBalance,
        enabled: !_busy,
        decimal: true,
        hint: '0',
      ),
      Text(
        'Use money you already have. Opening balances are separate from income.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      Text(
        ref.watch(isGuestSessionProvider)
            ? 'Your workspace is saved on this device and ready to use offline.'
            : 'Your workspace is saved on this device. Any pending changes sync when you’re online.',
        style: Theme.of(context).textTheme.bodySmall,
      ),
      _inlineError(),
    ],
  );

  AccountModel _firstWallet(
    WorkspaceProfileHeader workspace,
    List<AccountModel> wallets,
  ) {
    final walletId = _setupRecordId(workspace.id, 'wallet');
    return wallets.where((wallet) => wallet.id == walletId).firstOrNull ??
        wallets.first;
  }

  Widget _expenseForm(
    WorkspaceProfileHeader workspace,
    AccountModel wallet,
    AsyncValue<bool> saved,
  ) {
    return saved.when(
      loading: () => const Center(child: CircularProgressIndicator.adaptive()),
      error: (_, _) => _loadError(
        () => ref.invalidate(_firstExpenseSavedProvider(workspace.id)),
      ),
      data: (alreadySaved) {
        if (alreadySaved) {
          if (!_busy && _error == null) {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _finish();
            });
          }
          return _error == null
              ? const Center(child: CircularProgressIndicator.adaptive())
              : _loadError(_finish);
        }
        if (_finishing && _error != null) return _loadError(_finish);
        return QuickAddTransactionSheet.firstExpense(
          key: ValueKey(wallet.id),
          walletId: wallet.id,
          transactionId: _setupRecordId(workspace.id, 'expense'),
          header: const _SetupHeading(
            step: 3,
            title: 'Start tracking.',
            description: 'Add an expense you’ve recently made.',
            illustration: 'assets/icons/onboarding_expense.svg',
          ),
          onComplete: _finish,
        );
      },
    );
  }

  Widget _inlineError() => _error == null
      ? const SizedBox.shrink()
      : Semantics(
          liveRegion: true,
          child: Text(
            _error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        );

  Widget _loadError(VoidCallback retry) => _SetupFields(
    children: [
      Text(
        _error ?? 'Could not load setup data.',
        semanticsLabel: _error ?? 'Could not load setup data.',
      ),
      AdaptiveButton(onPressed: retry, child: const Text('Try again')),
    ],
  );
}

class _SetupScaffold extends StatelessWidget {
  const _SetupScaffold({
    required this.title,
    required this.body,
    this.leading,
  });
  final String title;
  final Widget body;
  final Widget? leading;

  @override
  Widget build(BuildContext context) => AdaptiveScaffold(
    title: title,
    leading: leading,
    backgroundColor: Theme.of(context).colorScheme.surface,
    body: Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 568),
        child: SizedBox.expand(child: body),
      ),
    ),
  );
}

// Keep the step widgets mounted so moving back preserves form and scroll state.
class _SetupStepTransition extends StatefulWidget {
  const _SetupStepTransition({required this.step, required this.pages});

  final int step;
  final Map<int, Widget> pages;

  @override
  State<_SetupStepTransition> createState() => _SetupStepTransitionState();
}

class _SetupStepTransitionState extends State<_SetupStepTransition>
    with SingleTickerProviderStateMixin {
  late final _controller = AnimationController(vsync: this, value: 1);
  int? _previousStep;
  Widget? _previousPage;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final duration = AppMotion.duration(context, AppMotion.layout);
    _controller.duration = duration;
    if (duration == Duration.zero) {
      _controller.value = 1;
    }
  }

  @override
  void didUpdateWidget(covariant _SetupStepTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.step != widget.step &&
        _controller.duration != Duration.zero) {
      _previousStep = oldWidget.step;
      _previousPage = oldWidget.pages[oldWidget.step];
      _controller.forward(from: 0);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return ClipRect(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final progress = _controller.value;
          final moving = progress < 1 && _previousStep != null;
          final pages = {
            ...widget.pages,
            if (moving && _previousPage != null) _previousStep!: _previousPage!,
          };
          final motion = Curves.easeInOutCubicEmphasized.transform(progress);
          final distance = moving && widget.step < _previousStep!
              ? -0.035 * direction
              : 0.035 * direction;
          return Stack(
            fit: StackFit.expand,
            children: [
              for (final page in pages.entries)
                _stepLayer(
                  key: ValueKey(page.key),
                  active: page.key == widget.step,
                  outgoing: moving && page.key == _previousStep,
                  progress: progress,
                  motion: motion,
                  distance: distance,
                  child: page.value,
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _stepLayer({
    required Key key,
    required bool active,
    required bool outgoing,
    required double progress,
    required double motion,
    required double distance,
    required Widget child,
  }) {
    final opacity = outgoing
        ? 1 - const Interval(0, 0.55, curve: Curves.easeOut).transform(progress)
        : const Interval(0.25, 1, curve: Curves.easeOut).transform(progress);
    final offset = outgoing ? -distance * motion : distance * (1 - motion);
    return Offstage(
      key: key,
      offstage: !active && !outgoing,
      child: TickerMode(
        enabled: active || outgoing,
        child: ExcludeFocus(
          excluding: !active,
          child: ExcludeSemantics(
            excluding: !active,
            child: IgnorePointer(
              ignoring: !active || opacity == 0,
              child: FractionalTranslation(
                translation: Offset(offset, 0),
                child: Opacity(opacity: opacity, child: child),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _SetupFields extends StatelessWidget {
  const _SetupFields({required this.children, this.actions = const []});
  final List<Widget> children;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => SafeArea(
    top: false,
    child: LayoutBuilder(
      builder: (context, viewport) => SingleChildScrollView(
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: viewport.maxHeight),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: 16,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  spacing: 14,
                  children: children,
                ),
                if (actions.isNotEmpty)
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: actions,
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _SetupHeading extends StatelessWidget {
  const _SetupHeading({
    required this.step,
    required this.title,
    required this.description,
    required this.illustration,
  });
  final int step;
  final String title;
  final String description;
  final String illustration;

  static const _artworkWidth = 164.0;
  static const _artworkAspectRatio = 153 / 105;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final cupertino = AdaptiveThemeHelper.isIos(context)
        ? CupertinoTheme.of(context).textTheme
        : null;
    final headingText = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            style:
                cupertino?.navLargeTitleTextStyle ??
                theme.textTheme.headlineMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
          ),
        ),
        ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 240),
          child: Text(
            description,
            style: (cupertino?.textStyle ?? theme.textTheme.bodyLarge)?.copyWith(
              color: colors.onSurfaceVariant,
            ),
          ),
        ),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Semantics(
          label: 'Setup step $step of 3',
          child: Row(
            spacing: 6,
            children: [
              for (var index = 1; index <= 3; index++)
                Expanded(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: index <= step
                          ? colors.primary
                          : colors.outlineVariant,
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: const SizedBox(height: 4),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: 28),
        SizedBox(
          width: _artworkWidth,
          child: AspectRatio(
            aspectRatio: _artworkAspectRatio,
            child: SvgPicture.asset(
              illustration,
              colorMapper: IllustrationColorMapper(colors),
              excludeFromSemantics: true,
            ),
          ),
        ),
        const SizedBox(height: 20),
        headingText,
      ],
    );
  }
}

class _SetupTextField extends StatelessWidget {
  const _SetupTextField({
    required this.label,
    required this.controller,
    required this.enabled,
    this.decimal = false,
    this.hint,
  });
  final String label;
  final TextEditingController controller;
  final bool enabled;
  final bool decimal;
  final String? hint;

  @override
  Widget build(BuildContext context) {
    final keyboard = decimal
        ? const TextInputType.numberWithOptions(decimal: true)
        : TextInputType.text;
    if (AdaptiveThemeHelper.isIos(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Text(label),
          Semantics(
            label: label,
            child: CupertinoTextField(
              controller: controller,
              enabled: enabled,
              keyboardType: keyboard,
              placeholder: hint,
              padding: const EdgeInsets.all(14),
            ),
          ),
        ],
      );
    }
    return TextField(
      controller: controller,
      enabled: enabled,
      keyboardType: keyboard,
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        border: const OutlineInputBorder(),
      ),
    );
  }
}

class _SetupChoice<T> extends StatelessWidget {
  const _SetupChoice({
    required this.label,
    required this.value,
    required this.choices,
    required this.onChanged,
  });
  final String label;
  final T value;
  final Map<T, String> choices;
  final ValueChanged<T>? onChanged;

  @override
  Widget build(BuildContext context) {
    if (AdaptiveThemeHelper.isIos(context)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 6,
        children: [
          Text(label),
          CupertinoButton(
            color: CupertinoColors.secondarySystemGroupedBackground.resolveFrom(
              context,
            ),
            onPressed: onChanged == null
                ? null
                : () async {
                    final picked = await showCupertinoModalPopup<T>(
                      context: context,
                      builder: (popup) => CupertinoActionSheet(
                        title: Text(label),
                        actions: [
                          for (final entry in choices.entries)
                            CupertinoActionSheetAction(
                              onPressed: () =>
                                  Navigator.of(popup).pop(entry.key),
                              child: Text(entry.value),
                            ),
                        ],
                        cancelButton: CupertinoActionSheetAction(
                          onPressed: () => Navigator.of(popup).pop(),
                          child: const Text('Cancel'),
                        ),
                      ),
                    );
                    if (picked != null && context.mounted) {
                      onChanged?.call(picked);
                    }
                  },
            child: Row(
              children: [
                Expanded(child: Text(choices[value]!)),
                const Icon(CupertinoIcons.chevron_down, size: 16),
              ],
            ),
          ),
        ],
      );
    }
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<T>(
          isDense: true,
          isExpanded: true,
          value: value,
          items: [
            for (final entry in choices.entries)
              DropdownMenuItem(
                value: entry.key,
                child: Text(entry.value, overflow: TextOverflow.ellipsis),
              ),
          ],
          onChanged: onChanged == null
              ? null
              : (picked) {
                  if (picked != null) onChanged!(picked);
                },
        ),
      ),
    );
  }
}
