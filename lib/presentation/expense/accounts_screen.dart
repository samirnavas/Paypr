import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/widgets/adaptive_layout.dart';
import '../../core/widgets/adaptive_sheet.dart';
import '../../core/widgets/adaptive_surface_card.dart';
import '../../core/constants/colors.dart';
import '../../core/constants/mode_strings.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_confirm_dialog.dart';
import '../../core/widgets/adaptive_controls.dart';
import '../../core/widgets/adaptive_form_sheet.dart';
import '../../core/widgets/adaptive_list_row.dart';
import '../../core/widgets/adaptive_page_entrance.dart';
import '../../core/widgets/adaptive_picker.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_section_header.dart';
import '../../core/widgets/adaptive_segmented_control.dart';
import '../../core/widgets/amount_text.dart';
import '../../core/widgets/app_feedback.dart';
import '../../core/widgets/empty_state_view.dart';
import '../../core/widgets/skeleton_list_tile.dart';
import '../../core/widgets/spring_morphing_fab.dart';
import '../../data/models/account_model.dart';
import '../../data/models/company_model.dart';
import '../../data/models/expense/expense_wallet_model.dart';
import '../../data/models/user_profile_model.dart';
import '../auth/email_auth_flow.dart';
import '../auth/phone_input_screen.dart';
import '../home/company_switcher_sheet.dart';
import '../home/edit_profile_sheet.dart';
import '../settings/delete_account_tile.dart';
import '../providers/auth_providers.dart';
import '../providers/guest_transfer_provider.dart';
import '../providers/company_providers.dart';
import '../providers/expense_providers.dart';
import '../providers/profile_provider.dart';
import '../providers/workspace_appearance.dart';
import 'archived_categories_screen.dart';
import 'arrange_categories_screen.dart';
import 'recurring_screen.dart';
import 'archived_wallets_screen.dart';
import 'wallet_activity_screen.dart';
import 'wallet_report_screen.dart';
import 'wallet_transfer_screen.dart';
import 'widgets/wallet_overview.dart';
import 'widgets/category_icons.dart';

/// Manages the profile, wallets, and categories for Expense mode.
class ExpenseAccountsScreen extends ConsumerStatefulWidget {
  static Future<void> showAddWalletSheet(BuildContext context, WidgetRef ref) =>
      _ExpenseAccountsScreenState.showAddWalletDialogStatic(
        context,
        ref,
        ref.read(activeCompanyProvider),
      );

  final int initialTab;
  final bool isStandalone;

  const ExpenseAccountsScreen({
    super.key,
    this.initialTab = 0,
    this.isStandalone = false,
  });

  /// Opens dialog to add a wallet or category.
  /// Creates a category without leaving the current transaction form.
  static Future<AccountModel?> showAddCategorySheet(
    BuildContext context,
    WidgetRef ref, {
    required AccountType categoryType,
  }) async {
    final categories = await ref
        .read(expenseRepositoryProvider)
        .getCategories();
    if (!context.mounted) return null;
    return _ExpenseAccountsScreenState.showAddOrEditCategoryDialogStatic(
      context,
      ref,
      categories,
      categoryType: categoryType,
    );
  }

  static Future<void> showAddAccountOrCategoryDialog(
    BuildContext context,
    WidgetRef ref,
  ) async {
    final company = ref.read(activeCompanyProvider);
    final categoriesAsync = ref.read(categoriesProvider);
    final allCats = categoriesAsync.asData?.value ?? [];

    await showAdaptiveSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.account_balance_wallet_rounded),
                title: const Text('Add Wallet'),
                subtitle: const Text('Bank account, cash or credit card'),
                onTap: () {
                  Navigator.pop(ctx);
                  _ExpenseAccountsScreenState.showAddWalletDialogStatic(
                    context,
                    ref,
                    company,
                  );
                },
              ),
              ListTile(
                leading: const Icon(Icons.category_rounded),
                title: const Text('Add Category'),
                subtitle: const Text('Expense or income category'),
                onTap: () async {
                  Navigator.pop(ctx);
                  final cats = allCats.isNotEmpty
                      ? allCats
                      : (await ref
                            .read(expenseRepositoryProvider)
                            .getCategories());
                  if (context.mounted) {
                    _ExpenseAccountsScreenState.showAddOrEditCategoryDialogStatic(
                      context,
                      ref,
                      cats,
                    );
                  }
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  ConsumerState<ExpenseAccountsScreen> createState() =>
      _ExpenseAccountsScreenState();
}

class _ExpenseAccountsScreenState extends ConsumerState<ExpenseAccountsScreen> {
  late int _selectedTab; // 0 = Profile, 1 = Wallet, 2 = Category
  late final PageController _pageController;
  Object? _sectionTransition;
  AccountType _selectedCatType = AccountType.expense;

  @override
  void initState() {
    super.initState();
    _selectedTab = widget.initialTab;
    _pageController = PageController(
      initialPage: _selectedTab,
      keepPage: false,
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  Future<void> _selectSection(int index) async {
    if (index == _selectedTab) return;
    if (MediaQuery.disableAnimationsOf(context)) {
      setState(() => _selectedTab = index);
      _pageController.jumpToPage(index);
      return;
    }

    final transition = Object();
    setState(() {
      _selectedTab = index;
      _sectionTransition = transition;
    });
    try {
      await _pageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
      );
    } finally {
      if (mounted && identical(_sectionTransition, transition)) {
        setState(() => _sectionTransition = null);
      }
    }
  }

  Future<void> _addItem() async {
    HapticFeedback.lightImpact();
    switch (_selectedTab) {
      case 0:
        CompanySwitcherSheet.showAddCompanyDialog(context, ref);
      case 1:
        await showAddWalletDialogStatic(
          context,
          ref,
          ref.read(activeCompanyProvider),
        );
      case 2:
        await ExpenseAccountsScreen.showAddCategorySheet(
          context,
          ref,
          categoryType: _selectedCatType,
        );
    }
  }

  // -------------------------------------------------------------
  // WALLET DIALOGS & ACTIONS
  // -------------------------------------------------------------

  static Future<void> showAddWalletDialogStatic(
    BuildContext context,
    WidgetRef ref,
    Company company,
  ) async {
    final nameController = TextEditingController();
    final balanceController = TextEditingController();
    var walletType = ExpenseWalletType.cash;

    Future<void> doSave(BuildContext sheetCtx) async {
      final name = nameController.text.trim();
      if (name.isEmpty ||
          !context.mounted ||
          ref.read(activeCompanyProvider).id != company.id) {
        return;
      }

      HapticFeedback.mediumImpact();
      final cents = CurrencyFormatter.parseToCents(balanceController.text);
      try {
        final repo = ref.read(expenseRepositoryProvider);
        await repo.createWallet(
          name: name,
          type: walletType.isLiability
              ? AccountType.liability
              : AccountType.asset,
          walletType: walletType.toDbValue(),
          openingBalanceInCents: cents,
        );
        if (context.mounted) {
          Navigator.of(sheetCtx).pop();
          showAppFeedback(context, 'Wallet saved successfully');
        }
      } catch (_) {
        if (context.mounted) {
          showAppFeedback(
            context,
            'Could not create the wallet. Check the details and try again.',
            isError: true,
          );
        }
      }
    }

    await showAdaptiveFormSheet<void>(
      context: context,
      title: 'Add Wallet',
      doneLabel: 'Done',
      builder: (sheetContext) => StatefulBuilder(
        builder: (ctx, setDialogState) {
          return SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextField(
                  key: const Key('wallet_name_input'),
                  controller: nameController,
                  autofocus: true,
                  decoration: const InputDecoration(
                    labelText: 'Wallet Name',
                    hintText: 'e.g. ICICI Bank, Petty Cash',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 16),
                AdaptiveDropdownField<ExpenseWalletType>(
                  label: 'Wallet Type',
                  value: walletType,
                  items: [
                    for (final type in ExpenseWalletType.selectable)
                      AdaptivePickerItem(label: type.label, value: type),
                  ],
                  onChanged: (type) {
                    if (type != null && ctx.mounted) {
                      setDialogState(() => walletType = type);
                    }
                  },
                ),
                const SizedBox(height: 16),
                TextField(
                  key: const Key('wallet_opening_balance_input'),
                  controller: balanceController,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Opening Balance (Optional)',
                    prefixText:
                        '${CurrencyFormatter.getSymbol(company.currencyCode)} ',
                    border: const OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 24),
                AdaptiveButton(
                  key: const Key('save_wallet_button'),
                  child: const Text('Save Wallet'),
                  onPressed: () => doSave(sheetContext),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _editWallet(AccountModel wallet, Company company) async {
    try {
      final repo = ref.read(expenseRepositoryProvider);
      final opening = await repo.getWalletOpeningBalance(wallet.id);
      if (!mounted) return;
      var name = wallet.name;
      var balance = (opening / 100).toStringAsFixed(2);
      final changes = await showAdaptiveFormSheet<(String, int)>(
        context: context,
        title: 'Edit Wallet',
        builder: (sheetContext) => Material(
          type: MaterialType.transparency,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                TextFormField(
                  key: const Key('edit_wallet_name'),
                  initialValue: name,
                  onChanged: (value) => name = value,
                  decoration: const InputDecoration(labelText: 'Wallet Name'),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const Key('edit_opening_balance_field'),
                  initialValue: balance,
                  onChanged: (value) => balance = value,
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                    signed: true,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Opening Balance',
                    prefixText:
                        '${CurrencyFormatter.getSymbol(company.currencyCode)} ',
                  ),
                ),
                const SizedBox(height: 24),
                AdaptiveButton(
                  onPressed: () {
                    final updatedName = name.trim();
                    if (updatedName.isEmpty) return;
                    Navigator.of(sheetContext).pop((
                      updatedName,
                      CurrencyFormatter.parseToCents(balance),
                    ));
                  },
                  child: const Text('Save Changes'),
                ),
              ],
            ),
          ),
        ),
      );
      if (!mounted || changes == null) return;
      final (updatedName, updatedOpening) = changes;
      if (updatedName == wallet.name && updatedOpening == opening) return;
      await repo.updateWallet(
        id: wallet.id,
        name: updatedName == wallet.name ? null : updatedName,
        openingBalanceInCents: updatedOpening == opening
            ? null
            : updatedOpening,
      );
      if (mounted) showAppFeedback(context, 'Wallet updated');
    } catch (_) {
      if (mounted) {
        showAppFeedback(
          context,
          'Could not update the wallet. Check the details and try again.',
          isError: true,
        );
      }
    }
  }

  Future<void> _deleteWallet(AccountModel wallet) async {
    try {
      final repo = ref.read(expenseRepositoryProvider);
      if (!await repo.walletHasTransactions(wallet.id)) {
        if (!mounted) return;
        final confirmed = await showAdaptiveConfirmDialog(
          context: context,
          title: 'Delete Wallet?',
          message: 'Delete ${wallet.name}?',
          confirmLabel: 'Delete',
          isDestructive: true,
        );
        if (!confirmed || !mounted) return;
        final deleted = await repo.deleteWallet(wallet.id);
        if (!mounted) return;
        if (deleted) {
          showAppFeedback(context, 'Wallet deleted');
          return;
        }
      }
      if (!mounted) return;
      await showAdaptiveInfoDialog(
        context: context,
        title: 'Wallet in use',
        message:
            '${wallet.name} cannot be deleted because it is used by '
            'one or more transactions.',
      );
    } catch (_) {
      if (mounted) {
        showAppFeedback(
          context,
          'Could not delete the wallet. Try again.',
          isError: true,
        );
      }
    }
  }

  // -------------------------------------------------------------
  // CATEGORY DIALOGS & ACTIONS
  // -------------------------------------------------------------

  static Future<AccountModel?> showAddOrEditCategoryDialogStatic(
    BuildContext context,
    WidgetRef ref,
    List<AccountModel> allCategories, {
    AccountType categoryType = AccountType.expense,
    AccountModel? initialCategory,
  }) async {
    final nameController = TextEditingController(text: initialCategory?.name);
    String? selectedParentId = initialCategory?.parentAccountId;
    String? selectedIconName = initialCategory?.iconName;
    var saving = false;
    final workspaceId = ref.read(activeCompanyProvider).id;
    BuildContext? categorySheetContext;

    final effectiveCategories = allCategories.isNotEmpty
        ? allCategories
        : (await ref.read(expenseRepositoryProvider).getCategories());

    final potentialParents = effectiveCategories
        .where(
          (c) =>
              c.type == categoryType &&
              c.parentAccountId == null &&
              c.id != initialCategory?.id,
        )
        .toList();

    Future<void> doSave(BuildContext sheetCtx) async {
      final name = nameController.text.trim();
      if (name.isEmpty ||
          saving ||
          !context.mounted ||
          ref.read(activeCompanyProvider).id != workspaceId) {
        return;
      }
      saving = true;

      HapticFeedback.mediumImpact();
      try {
        final repo = ref.read(expenseRepositoryProvider);
        AccountModel? createdCategory;
        if (initialCategory != null) {
          await repo.updateCategory(
            id: initialCategory.id,
            name: name,
            parentAccountId: selectedParentId,
            iconName: selectedIconName,
          );
        } else {
          createdCategory = await repo.createCategory(
            name: name,
            type: categoryType,
            parentAccountId: selectedParentId,
            iconName: selectedIconName,
          );
        }
        if (context.mounted) {
          if (sheetCtx.mounted && ModalRoute.of(sheetCtx)?.isCurrent == true) {
            Navigator.of(sheetCtx).pop(createdCategory);
          }
          showAppFeedback(
            context,
            initialCategory != null ? 'Category updated' : 'Category saved',
          );
        }
      } catch (_) {
        if (context.mounted) {
          showAppFeedback(
            context,
            'Could not save the category. Check the details and try again.',
            isError: true,
          );
        }
      } finally {
        saving = false;
      }
    }

    if (!context.mounted) return null;
    return await showAdaptiveFormSheet<AccountModel>(
      context: context,
      title: initialCategory != null
          ? 'Edit Category'
          : 'Add ${categoryType == AccountType.expense ? 'Expense' : 'Income'} Category',
      doneLabel: 'Save',
      onDone: () {
        final sheetContext = categorySheetContext;
        if (sheetContext != null && sheetContext.mounted) doSave(sheetContext);
      },
      builder: (sheetContext) {
        categorySheetContext = sheetContext;
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final pickerItems = [
              const AdaptivePickerItem<String?>(
                value: null,
                label: 'None (Top Level)',
              ),
              ...potentialParents.map(
                (p) => AdaptivePickerItem<String?>(
                  value: p.id,
                  label: p.name,
                  icon: Icon(categoryIcon(p)),
                ),
              ),
            ];

            return Material(
              type: MaterialType.transparency,
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    TextField(
                      key: const Key('category_name_input'),
                      controller: nameController,
                      autofocus: true,
                      decoration: const InputDecoration(
                        labelText: 'Category Name',
                        hintText: 'e.g. Subscriptions, Groceries',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 16),
                    AdaptiveDropdownField<String>(
                      key: const Key('category_icon_picker'),
                      label: 'Category icon',
                      value: categoryIconPresets.containsKey(selectedIconName)
                          ? selectedIconName
                          : 'auto',
                      prefixIcon: Icon(
                        categoryIconPresets[selectedIconName]?.$2 ??
                            categoryIcon(initialCategory),
                      ),
                      items: [
                        for (final preset in categoryIconPresets.entries)
                          AdaptivePickerItem(
                            value: preset.key,
                            label: preset.value.$1,
                            icon: Icon(preset.value.$2),
                          ),
                      ],
                      onChanged: (value) {
                        setDialogState(() => selectedIconName = value);
                      },
                    ),
                    const SizedBox(height: 16),
                    if (potentialParents.isNotEmpty) ...[
                      AdaptiveDropdownField<String?>(
                        label: 'Parent Category',
                        value: selectedParentId,
                        hint: 'None (Top Level)',
                        items: pickerItems,
                        onChanged: (val) {
                          setDialogState(() => selectedParentId = val);
                        },
                      ),
                      const SizedBox(height: 16),
                    ],
                    const SizedBox(height: 8),
                    AdaptiveButton(
                      key: const Key('save_category_button'),
                      onPressed: () => doSave(sheetContext),
                      child: Text(
                        initialCategory != null
                            ? 'Update Category'
                            : 'Save Category',
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _editCategory(AccountModel cat) async {
    final categoriesAsync = ref.read(categoriesProvider);
    final allCats = categoriesAsync.asData?.value ?? [];
    await showAddOrEditCategoryDialogStatic(
      context,
      ref,
      allCats,
      categoryType: cat.type,
      initialCategory: cat,
    );
  }

  Future<void> _deleteCategory(AccountModel cat) async {
    final confirmed = await showAdaptiveConfirmDialog(
      context: context,
      title: 'Delete Category?',
      message:
          'Are you sure you want to delete ${cat.name}? (If it has transactions, it will be safely archived).',
      confirmLabel: 'Delete',
      isDestructive: true,
    );

    if (confirmed) {
      try {
        HapticFeedback.mediumImpact();
        final repo = ref.read(expenseRepositoryProvider);
        final wasDeleted = await repo.deleteCategory(cat.id);
        if (mounted) {
          showAppFeedback(
            context,
            wasDeleted
                ? '${cat.name} was deleted. Tip: Swipe left to delete faster next time.'
                : '${cat.name} was moved to Archived Categories.',
          );
        }
      } catch (_) {
        if (mounted) {
          showAppFeedback(
            context,
            'Could not delete the category. Try again.',
            isError: true,
          );
        }
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final company = ref.watch(activeCompanyProvider);
    final profileIcon = ref
        .watch(workspaceAppearanceForProfileProvider(company.id))
        ?.profileIcon
        ?.icon;
    final profile = ref.watch(userProfileProvider);
    final isGuest = ref.watch(isGuestSessionProvider);
    final transfer = ref.watch(guestTransferProvider);
    final walletsAsync = ref.watch(walletsProvider);
    final categoriesAsync = ref.watch(categoriesProvider);

    final body = AdaptivePageEntrance(
      child: Material(
        color: Colors.transparent,
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              child: AdaptiveSegmentedControl<int>(
                groupValue: _selectedTab,
                children: const {
                  0: Text('Account'),
                  1: Text('Wallet'),
                  2: Text('Category'),
                },
                onValueChanged: _selectSection,
              ),
            ),
            Expanded(
              child: AbsorbPointer(
                absorbing: _sectionTransition != null,
                child: PageView.builder(
                  controller: _pageController,
                  itemCount: 3,
                  onPageChanged: (index) {
                    if (_sectionTransition == null && index != _selectedTab) {
                      setState(() => _selectedTab = index);
                    }
                  },
                  itemBuilder: (context, index) => KeyedSubtree(
                    key: PageStorageKey<int>(index),
                    child: switch (index) {
                      0 => _buildProfileTab(
                        context,
                        company,
                        profile,
                        profileIcon,
                        isGuest,
                        transfer,
                      ),
                      1 => _buildWalletsTab(context, company, walletsAsync),
                      _ => _buildCategoriesTab(
                        context,
                        company,
                        categoriesAsync,
                      ),
                    },
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    if (!widget.isStandalone) return body;

    final isIos = AdaptiveThemeHelper.isIos(context);
    final colors = Theme.of(context).colorScheme;
    final addLabel = [
      'Add workspace',
      'Add wallet',
      'Add category',
    ][_selectedTab];

    void openAutomation() {
      openAdaptiveContextualPage<void>(
        context,
        builder: (_) => const RecurringScreen(),
      );
    }

    return AdaptiveScaffold(
      title: _selectedTab == 1
          ? 'Wallets'
          : ModeStrings.of(company.mode).accountsTab,
      actions: [
        if (_selectedTab != 1 && company.isModuleEnabled(AppModule.recurring))
          if (isIos)
            Tooltip(
              message: 'Automation',
              child: CupertinoButton(
                key: const Key('accounts_recurring_rules_button'),
                padding: const EdgeInsets.symmetric(horizontal: 8),
                onPressed: openAutomation,
                child: const Icon(CupertinoIcons.repeat, size: 22),
              ),
            )
          else
            IconButton(
              key: const Key('accounts_recurring_rules_button'),
              icon: const Icon(Icons.update_rounded),
              tooltip: 'Automation',
              onPressed: openAutomation,
            ),
        if (isIos && _selectedTab != 1)
          Tooltip(
            message: addLabel,
            child: CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              onPressed: _addItem,
              child: const Icon(CupertinoIcons.add, size: 22),
            ),
          ),
      ],
      floatingActionButton: isIos || _selectedTab == 1
          ? null
          : SpringMorphingFab(
              key: ValueKey(addLabel),
              isExtended: true,
              icon: Icons.add,
              label: addLabel,
              backgroundColor: colors.primaryContainer,
              foregroundColor: colors.onPrimaryContainer,
              onPressed: _addItem,
            ),
      body: body,
    );
  }

  // -------------------------------------------------------------
  // TAB 0: PROFILE VIEW
  // -------------------------------------------------------------

  Widget _buildProfileTab(
    BuildContext context,
    Company company,
    UserProfile profile,
    IconData? profileIcon,
    bool isGuest,
    GuestTransferProgress? transfer,
  ) {
    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 90),
      children: [
        // 1. Profile Hero Avatar Card
        AdaptiveSurfaceCard(
          padding: const EdgeInsets.all(20),
          margin: const EdgeInsets.only(bottom: 16),
          accentColor: primaryColor,
          child: Column(
            children: [
              Row(
                children: [
                  CircleAvatar(
                    radius: 32,
                    backgroundColor: primaryColor.withValues(alpha: 0.15),
                    child: Text(
                      profile.name.trim().isNotEmpty
                          ? profile.name.trim()[0].toUpperCase()
                          : 'U',
                      style: TextStyle(
                        fontSize: 26,
                        fontWeight: FontWeight.bold,
                        color: primaryColor,
                      ),
                    ),
                  ),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          profile.name.isNotEmpty
                              ? profile.name
                              : 'My Accounts',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (profile.phoneNumber.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            profile.phoneNumber,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        if (profile.email.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(
                            profile.email,
                            style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant,
                            ),
                          ),
                        ],
                        const SizedBox(height: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: primaryColor.withValues(alpha: 0.12),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            'Active: ${company.name} (${company.currencyCode})',
                            style: TextStyle(
                              fontSize: 11,
                              fontWeight: FontWeight.w700,
                              color: primaryColor,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Edit profile',
                    icon: Icon(Icons.edit_outlined, color: primaryColor),
                    onPressed: () => _openEditProfileSheet(context, profile),
                  ),
                ],
              ),
            ],
          ),
        ),

        // 3. Company & Currency Card
        AdaptiveSurfaceCard(
          padding: const EdgeInsets.all(16),
          margin: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AdaptiveSectionHeader(
                title: 'Workspace',
                padding: const EdgeInsets.only(bottom: 12),
              ),
              AdaptiveListRow(
                leading: Icon(
                  profileIcon ?? Icons.business_rounded,
                  color: primaryColor,
                ),
                title: 'Active workspace',
                subtitle: '${company.name} · Switch or manage workspaces',
                trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                onTap: () => CompanySwitcherSheet.show(context),
              ),
              const Divider(height: 1),
              AdaptiveListRow(
                leading: Icon(
                  Icons.currency_exchange_rounded,
                  color: primaryColor,
                ),
                title: 'Base currency',
                subtitle:
                    '${company.currencyCode} (${CurrencyFormatter.getSymbol(company.currencyCode)})',
                trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                onTap: () => showWorkspaceCurrencyPicker(context, ref, company),
              ),
            ],
          ),
        ),

        // 4. Cloud Sync & Account Actions Card
        AdaptiveSurfaceCard(
          padding: const EdgeInsets.all(16),
          margin: const EdgeInsets.only(bottom: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              AdaptiveSectionHeader(
                title: 'Account management',
                padding: const EdgeInsets.only(bottom: 12),
              ),
              if (isGuest)
                AdaptiveListRow(
                  leading: Icon(Icons.cloud_outlined, color: primaryColor),
                  title: 'Sign in / Create account',
                  subtitle: 'Back up your workspaces and sync across devices',
                  trailing: const Icon(Icons.chevron_right_rounded, size: 20),
                  onTap: () => Navigator.of(context).push(
                    createAdaptivePageRoute(
                      builder: (_) => const PhoneInputScreen(
                        initialMode: AuthMode.login,
                        convertingGuest: true,
                      ),
                    ),
                  ),
                ),
              if (transfer != null && transfer.total > 0) ...[
                AdaptiveListRow(
                  leading: Icon(
                    Icons.cloud_upload_outlined,
                    color: primaryColor,
                  ),
                  title: transfer.failed
                      ? 'Guest transfer paused'
                      : transfer.completed == transfer.total
                      ? 'Guest transfer complete'
                      : 'Transferring guest workspaces',
                  subtitle: transfer.failed
                      ? 'Your data is saved on this device. Tap to retry.'
                      : '${transfer.completed} of ${transfer.total} workspaces synced',
                  onTap: transfer.failed
                      ? () => ref.read(guestTransferProvider.notifier).resume()
                      : null,
                ),
                const Divider(height: 1),
              ],
              if (ref.watch(authControllerProvider).isAuthenticated) ...[
                _buildEmailAccountActions(context, ref, primaryColor),
                AdaptiveListRow(
                  leading: Icon(
                    Icons.logout_rounded,
                    color: Theme.of(context).colorScheme.expense,
                  ),
                  title: 'Sign out',
                  subtitle: 'Log out of current account',
                  onTap: () => _confirmSignOut(context),
                ),
              ],
            ],
          ),
        ),
        const DeleteAccountSection(margin: EdgeInsets.only(bottom: 16)),
      ],
    );
  }

  Widget _buildEmailAccountActions(
    BuildContext context,
    WidgetRef ref,
    Color color,
  ) {
    final repository = ref.read(authRepositoryProvider);
    final email = repository.currentUserEmail;
    final hasEmail = email?.isNotEmpty ?? false;
    final verified = repository.isCurrentEmailVerified;
    final pending = repository.pendingEmail;
    final status = switch (verified) {
      true => 'Verified',
      false => 'Verification pending',
      null => 'Verification status unavailable',
    };
    return Column(
      children: [
        AdaptiveListRow(
          leading: Icon(Icons.email_outlined, color: color),
          title: hasEmail ? email! : 'Add email address',
          subtitle: pending?.isNotEmpty == true
              ? 'Continue email verification'
              : hasEmail
              ? status
              : 'Add email and password sign-in',
          trailing: const Icon(Icons.chevron_right_rounded, size: 20),
          onTap: () async {
            final verified = await Navigator.of(context).push<bool>(
              createAdaptivePageRoute(
                builder: (_) => AuthAddressScreen(
                  purpose: AuthAddressPurpose.emailChange,
                  initialAddress: pending ?? '',
                ),
              ),
            );
            if (verified == true && context.mounted) {
              showAppFeedback(context, 'Email address verified.');
            }
          },
        ),
        if (hasEmail && verified == true)
          AdaptiveListRow(
            leading: Icon(Icons.lock_outline_rounded, color: color),
            title: 'Change password',
            trailing: const Icon(Icons.chevron_right_rounded, size: 20),
            onTap: () async {
              final updated = await Navigator.of(context).push<bool>(
                createAdaptivePageRoute(
                  builder: (_) => NewPasswordScreen(email: email!),
                ),
              );
              if (updated == true && context.mounted) {
                showAppFeedback(context, 'Password updated.');
              }
            },
          ),
      ],
    );
  }

  Future<void> _openEditProfileSheet(
    BuildContext context,
    UserProfile profile,
  ) async {
    final nameCtrl = TextEditingController(text: profile.name);
    final phoneCtrl = TextEditingController(text: profile.phoneNumber);
    final emailCtrl = TextEditingController(text: profile.email);

    BuildContext? accountSheetContext;
    var saving = false;
    Future<void> saveAccount(BuildContext sheetCtx) async {
      if (saving) return;
      final name = nameCtrl.text.trim();
      if (name.isEmpty) {
        showAppFeedback(context, 'Enter your full name');
        return;
      }
      saving = true;
      final updated = ref
          .read(userProfileProvider)
          .copyWith(
            name: name,
            phoneNumber: phoneCtrl.text.trim(),
            email: emailCtrl.text.trim(),
          );
      final saved = await ref
          .read(userProfileProvider.notifier)
          .saveProfile(updated);
      saving = false;
      if (!context.mounted || !sheetCtx.mounted) return;
      if (!saved) {
        showAppFeedback(context, 'Could not save your account details');
        return;
      }
      Navigator.of(sheetCtx).pop();
      showAppFeedback(context, 'Account updated successfully');
    }

    await showAdaptiveFormSheet<void>(
      context: context,
      title: 'Personal details',
      doneLabel: 'Save',
      onDone: () {
        final sheetCtx = accountSheetContext;
        if (sheetCtx != null) saveAccount(sheetCtx);
      },
      builder: (sheetCtx) {
        accountSheetContext = sheetCtx;
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(
                  labelText: 'Full Name',
                  prefixIcon: Icon(Icons.person_outline_rounded),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Phone Number',
                  prefixIcon: Icon(Icons.phone_outlined),
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: emailCtrl,
                keyboardType: TextInputType.emailAddress,
                decoration: const InputDecoration(
                  labelText: 'Email Address',
                  prefixIcon: Icon(Icons.email_outlined),
                ),
              ),
              const SizedBox(height: 20),
              AdaptiveButton(
                isFullWidth: true,
                height: 48,
                onPressed: () => saveAccount(sheetCtx),
                child: const Text('Save Account'),
              ),
            ],
          ),
        );
      },
    );
  }

  Future<void> _confirmSignOut(BuildContext context) async {
    final confirm = await showAdaptiveConfirmDialog(
      context: context,
      title: 'Sign Out?',
      message: 'Are you sure you want to sign out and change account?',
      confirmLabel: 'Sign Out',
      cancelLabel: 'Cancel',
      isDestructive: true,
    );
    if (confirm && context.mounted) {
      ref.read(authControllerProvider.notifier).logout();
      Navigator.of(context).pushAndRemoveUntil(
        createAdaptivePageRoute(builder: (_) => const PhoneInputScreen()),
        (route) => false,
      );
    }
  }

  Future<void> _archiveWallet(AccountModel wallet) async {
    final confirmed = await showAdaptiveConfirmDialog(
      context: context,
      title: 'Archive wallet?',
      message:
          '${wallet.name} will be excluded from your total. Its transaction history will remain available.',
      confirmLabel: 'Archive',
    );
    if (!confirmed ||
        !mounted ||
        ref.read(activeCompanyProvider).id != wallet.companyId) {
      return;
    }
    try {
      await ref
          .read(expenseRepositoryProvider)
          .updateWallet(id: wallet.id, isActive: false);
      if (mounted) showAppFeedback(context, 'Wallet archived');
    } catch (_) {
      if (mounted) {
        showAppFeedback(
          context,
          'Could not archive the wallet.',
          isError: true,
        );
      }
    }
  }

  // -------------------------------------------------------------
  // TAB 1: WALLETS VIEW
  // -------------------------------------------------------------

  String? _selectedWalletId;

  Widget _buildWalletsTab(
    BuildContext context,
    Company company,
    AsyncValue<List<AccountModel>> walletsAsync,
  ) {
    final hideBalances = ref.watch(hideWalletBalancesProvider);
    final defaultWalletId = ref.watch(defaultWalletIdProvider).asData?.value;

    return walletsAsync.when(
      data: (wallets) {
        final selected = wallets
            .where((wallet) => wallet.id == _selectedWalletId)
            .firstOrNull;
        return AdaptiveListDetail(
          detail: selected == null
              ? const Center(child: Text('Select a wallet'))
              : WalletReportScreen(
                  key: ValueKey(selected.id),
                  wallet: selected,
                  embedded: true,
                ),
          list: Builder(
            builder: (context) => ListView(
              key: const PageStorageKey('wallets-list'),
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
              children: [
                WalletOverview(
                  wallets: wallets,
                  currency: company.currencyCode,
                  hideBalances: hideBalances,
                  onToggleBalances: ref
                      .read(hideWalletBalancesProvider.notifier)
                      .toggle,
                  onAdd: () => showAddWalletDialogStatic(context, ref, company),
                  onTransfer: wallets.length < 2
                      ? null
                      : () => _openWalletTransfer(context, company),
                  onActivity: () => _openWalletActivity(context, company),
                ),
                const SizedBox(height: 24),
                const AdaptiveSectionHeader(
                  title: 'Your wallets',
                  padding: EdgeInsets.only(bottom: 12),
                ),
                if (wallets.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'Add a wallet to track cash, bank balances, or credit cards.',
                    ),
                  ),
                for (final wallet in wallets)
                  _walletRow(
                    context,
                    company,
                    wallet,
                    isDefault: wallet.id == defaultWalletId,
                    hideBalances: hideBalances,
                  ),
                const SizedBox(height: 12),
                AdaptiveListRow(
                  title: 'Archived wallets',
                  leading: const Icon(Icons.archive_outlined),
                  trailing: const Icon(Icons.chevron_right_rounded),
                  showDivider: false,
                  onTap: () => openAdaptiveContextualPage<void>(
                    context,
                    builder: (_) =>
                        ArchivedWalletsScreen(workspaceId: company.id),
                  ),
                ),
              ],
            ),
          ),
        );
      },
      loading: () => ListView.builder(
        itemCount: 4,
        itemBuilder: (_, index) => const SkeletonListTile(),
      ),
      error: (e, _) => Center(
        child: Text('Could not load wallets. Reopen this screen to retry.'),
      ),
    );
  }

  Future<void> _openWalletTransfer(
    BuildContext context,
    Company company,
  ) async {
    final hideBalances = ref.read(hideWalletBalancesProvider);
    final saved = await Navigator.of(context).push(
      createAdaptivePageRoute<bool>(
        builder: (_) => WalletTransferScreen(
          workspace: company,
          hideBalances: hideBalances,
        ),
      ),
    );
    if (saved == true && context.mounted) {
      showAppFeedback(context, 'Transfer recorded');
    }
  }

  void _openWalletActivity(BuildContext context, Company company) {
    final hideBalances = ref.read(hideWalletBalancesProvider);
    Navigator.of(context).push(
      createAdaptivePageRoute<void>(
        builder: (_) => WalletActivityScreen(
          workspace: company,
          hideBalances: hideBalances,
        ),
      ),
    );
  }

  Widget _walletRow(
    BuildContext context,
    Company company,
    AccountModel wallet, {
    required bool isDefault,
    required bool hideBalances,
  }) {
    final theme = Theme.of(context);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final kind = WalletKind.of(wallet);
    final color = kind.color(context);
    final liability = wallet.type == AccountType.liability;
    final balance = wallet.currentBalanceInCents;
    final label = kind == WalletKind.other ? 'Asset Wallet' : kind.label;
    final actions = {
      'default': isDefault ? 'Clear default wallet' : 'Set as default wallet',
      if (!hideBalances) 'edit': 'Edit',
      'archive': 'Archive',
      'delete': 'Delete',
    };

    Future<void> selectAction(String action) async {
      if (!mounted || ref.read(activeCompanyProvider).id != company.id) return;
      switch (action) {
        case 'edit':
          await _editWallet(wallet, company);
        case 'archive':
          await _archiveWallet(wallet);
        case 'delete':
          await _deleteWallet(wallet);
        case 'default':
          try {
            await ref
                .read(expenseRepositoryProvider)
                .setDefaultWalletId(isDefault ? null : wallet.id);
          } catch (_) {
            if (context.mounted) {
              showAppFeedback(
                context,
                'Could not change the default wallet.',
                isError: true,
              );
            }
          }
      }
    }

    final menuKey = Key('wallet_menu_${wallet.id}');
    final menu = isIos
        ? CupertinoButton(
            key: menuKey,
            padding: EdgeInsets.zero,
            onPressed: () async {
              final selected = await showCupertinoModalPopup<String>(
                context: context,
                builder: (popupContext) => CupertinoActionSheet(
                  title: Text(wallet.name),
                  actions: [
                    for (final entry in actions.entries)
                      CupertinoActionSheetAction(
                        isDestructiveAction: entry.key == 'delete',
                        onPressed: () =>
                            Navigator.of(popupContext).pop(entry.key),
                        child: Text(entry.value),
                      ),
                  ],
                  cancelButton: CupertinoActionSheetAction(
                    onPressed: () => Navigator.of(popupContext).pop(),
                    child: const Text('Cancel'),
                  ),
                ),
              );
              if (selected != null) await selectAction(selected);
            },
            child: const Icon(
              CupertinoIcons.ellipsis,
              semanticLabel: 'Wallet options',
            ),
          )
        : PopupMenuButton<String>(
            key: menuKey,
            tooltip: 'Wallet options',
            onSelected: selectAction,
            itemBuilder: (_) => [
              for (final entry in actions.entries)
                PopupMenuItem(value: entry.key, child: Text(entry.value)),
            ],
          );

    return LayoutBuilder(
      builder: (context, constraints) => AdaptiveListRow(
        key: Key('wallet_card_${wallet.id}'),
        title: wallet.name,
        subtitle: isDefault ? '$label · Default' : label,
        padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 4),
        onTap: () {
          if (AdaptiveListDetail.isSplit(context)) {
            setState(() => _selectedWalletId = wallet.id);
          } else {
            Navigator.of(context).push(
              createAdaptivePageRoute<void>(
                builder: (_) => WalletReportScreen(wallet: wallet),
              ),
            );
          }
        },
        leading: Container(
          width: 42,
          height: 42,
          decoration: BoxDecoration(
            color: color.withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Icon(kind.icon(context), color: color, size: 21),
        ),
        trailing: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: constraints.maxWidth * 0.56),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Flexible(
                child: WalletAmountTransition(
                  hideBalances: hideBalances,
                  alignment: AlignmentDirectional.topEnd,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (hideBalances)
                        const Text('••••', semanticsLabel: 'Balance hidden')
                      else
                        AmountText(
                          amountInCents: balance,
                          currencyCode: company.currencyCode,
                          overrideColor: liability && balance > 0
                              ? color
                              : theme.colorScheme.onSurface,
                        ),
                      if (!hideBalances && liability && balance != 0)
                        Text(
                          balance > 0 ? 'Owed' : 'Credit',
                          style: theme.textTheme.labelSmall,
                        ),
                    ],
                  ),
                ),
              ),
              menu,
            ],
          ),
        ),
      ),
    );
  }

  // -------------------------------------------------------------
  // TAB 2: CATEGORIES VIEW
  // -------------------------------------------------------------

  Widget _buildCategoriesTab(
    BuildContext context,
    Company company,
    AsyncValue<List<AccountModel>> categoriesAsync,
  ) {
    final theme = Theme.of(context);
    final primaryColor = theme.colorScheme.primary;

    return categoriesAsync.when(
      data: (allCategories) {
        return LayoutBuilder(
          builder: (context, constraints) {
            final split = constraints.maxWidth >= AdaptiveLayout.expanded;
            if (split) {
              return AdaptiveContentWidth(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.end,
                        children: [_buildArchiveCategoriesButton(context)],
                      ),
                    ),
                    Expanded(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Expanded(
                            child: _buildCategoryTypePane(
                              context,
                              company: company,
                              allCategories: allCategories,
                              type: AccountType.expense,
                              primaryColor: primaryColor,
                              showHeader: true,
                            ),
                          ),
                          const VerticalDivider(width: 1),
                          Expanded(
                            child: _buildCategoryTypePane(
                              context,
                              company: company,
                              allCategories: allCategories,
                              type: AccountType.income,
                              primaryColor: primaryColor,
                              showHeader: true,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              );
            }

            final filtered = allCategories
                .where((c) => c.type == _selectedCatType)
                .toList();

            return Column(
              children: [
                // Expense / Income Segmented Toggle
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
                  child: AdaptiveSegmentedControl<AccountType>(
                    groupValue: _selectedCatType,
                    children: const {
                      AccountType.expense: Text('Expense Categories'),
                      AccountType.income: Text('Income Categories'),
                    },
                    onValueChanged: (t) => setState(() => _selectedCatType = t),
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 4,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildArrangeCategoriesButton(
                        context,
                        company: company,
                        type: _selectedCatType,
                        filtered: filtered,
                      ),
                      _buildArchiveCategoriesButton(context),
                    ],
                  ),
                ),
                Expanded(
                  child: _buildCategoryTypePane(
                    context,
                    company: company,
                    allCategories: allCategories,
                    type: _selectedCatType,
                    primaryColor: primaryColor,
                    showHeader: false,
                  ),
                ),
              ],
            );
          },
        );
      },
      loading: () => ListView.builder(
        itemCount: 5,
        itemBuilder: (_, index) => const SkeletonListTile(),
      ),
      error: (e, _) => const Center(
        child: Text('Could not load categories. Reopen this screen to retry.'),
      ),
    );
  }

  Widget _buildArrangeCategoriesButton(
    BuildContext context, {
    required Company company,
    required AccountType type,
    required List<AccountModel> filtered,
  }) {
    final topLevel = filtered.where((c) => c.parentAccountId == null).toList();
    final Map<String, List<AccountModel>> subCats = {};
    for (final c in filtered) {
      if (c.parentAccountId != null) {
        subCats.putIfAbsent(c.parentAccountId!, () => []).add(c);
      }
    }
    final canArrange =
        topLevel.length > 1 ||
        subCats.values.any((children) => children.length > 1);

    return AdaptiveButton(
      key: Key('arrange_categories_${type.name}'),
      type: AdaptiveButtonType.text,
      height: 44,
      onPressed: !canArrange
          ? null
          : () => openAdaptiveContextualPage<void>(
              context,
              builder: (_) => ArrangeCategoriesScreen(
                workspaceId: company.id,
                type: type,
                categories: filtered,
              ),
            ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [Icon(Icons.swap_vert_rounded, size: 18), Text('Arrange')],
      ),
    );
  }

  Widget _buildArchiveCategoriesButton(BuildContext context) {
    return AdaptiveButton(
      type: AdaptiveButtonType.text,
      height: 44,
      onPressed: () => Navigator.of(context).push(
        createAdaptivePageRoute(
          builder: (_) => const ArchivedCategoriesScreen(),
        ),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        spacing: 6,
        children: [
          Icon(Icons.archive_outlined, size: 18),
          Text('View archive'),
        ],
      ),
    );
  }

  Widget _buildCategoryTypePane(
    BuildContext context, {
    required Company company,
    required List<AccountModel> allCategories,
    required AccountType type,
    required Color primaryColor,
    required bool showHeader,
  }) {
    final filtered = allCategories.where((c) => c.type == type).toList();
    final topLevel = filtered.where((c) => c.parentAccountId == null).toList();
    final Map<String, List<AccountModel>> subCats = {};
    for (final c in filtered) {
      if (c.parentAccountId != null) {
        subCats.putIfAbsent(c.parentAccountId!, () => []).add(c);
      }
    }

    final title = type == AccountType.expense
        ? 'Expense Categories'
        : 'Income Categories';

    final listContent = filtered.isEmpty
        ? EmptyStateView(
            title: showHeader ? 'No $title' : 'No Categories',
            subtitle: 'Create a category to organize your transactions.',
            icon: Icons.category_outlined,
          )
        : ListView(
            key: PageStorageKey<String>('categories_${type.name}'),
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 90),
            children: topLevel.map((parent) {
              final children = subCats[parent.id] ?? [];

              return Padding(
                padding: const EdgeInsets.only(bottom: 10),
                child: AdaptiveSurfaceCard(
                  margin: EdgeInsets.zero,
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  clipBehavior: Clip.antiAlias,
                  child: Column(
                    children: [
                      AdaptiveDestructiveDismissible(
                        key: Key('cat_dismiss_${parent.id}'),
                        confirmDestructive: () async {
                          await _deleteCategory(parent);
                          return false;
                        },
                        child: AdaptiveListRow(
                          leading: Icon(
                            categoryIcon(parent),
                            color: primaryColor,
                          ),
                          title: parent.name,
                          subtitle: children.isNotEmpty
                              ? '${children.length} subcategories'
                              : (parent.description ?? ''),
                          showDivider: children.isNotEmpty,
                          onTap: () => _editCategory(parent),
                          trailing: PopupMenuButton<String>(
                            icon: const Icon(Icons.more_vert, size: 18),
                            onSelected: (val) {
                              if (val == 'edit') {
                                _editCategory(parent);
                              } else if (val == 'delete') {
                                _deleteCategory(parent);
                              }
                            },
                            itemBuilder: (ctx) => [
                              PopupMenuItem(
                                key: Key('edit_cat_${parent.id}'),
                                value: 'edit',
                                child: const Row(
                                  children: [
                                    Icon(Icons.edit_outlined, size: 18),
                                    SizedBox(width: 8),
                                    Text('Edit'),
                                  ],
                                ),
                              ),
                              PopupMenuItem(
                                key: Key('delete_cat_${parent.id}'),
                                value: 'delete',
                                child: const Row(
                                  children: [
                                    Icon(Icons.delete_outline, size: 18),
                                    SizedBox(width: 8),
                                    Text('Delete'),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),

                      // Subcategories if present
                      if (children.isNotEmpty)
                        ...children.map((sub) {
                          return AdaptiveDestructiveDismissible(
                            key: Key('cat_dismiss_${sub.id}'),
                            confirmDestructive: () async {
                              await _deleteCategory(sub);
                              return false;
                            },
                            child: AdaptiveListRow(
                              padding: const EdgeInsets.only(
                                left: 48,
                                right: 16,
                                top: 4,
                                bottom: 4,
                              ),
                              leading: Icon(
                                categoryIcon(sub),
                                size: 18,
                                color: primaryColor.withValues(alpha: 0.8),
                              ),
                              title: sub.name,
                              showDivider: false,
                              onTap: () => _editCategory(sub),
                              trailing: PopupMenuButton<String>(
                                icon: const Icon(Icons.more_vert, size: 18),
                                onSelected: (val) {
                                  if (val == 'edit') {
                                    _editCategory(sub);
                                  } else if (val == 'delete') {
                                    _deleteCategory(sub);
                                  }
                                },
                                itemBuilder: (ctx) => [
                                  PopupMenuItem(
                                    key: Key('edit_cat_${sub.id}'),
                                    value: 'edit',
                                    child: const Row(
                                      children: [
                                        Icon(Icons.edit_outlined, size: 18),
                                        SizedBox(width: 8),
                                        Text('Edit'),
                                      ],
                                    ),
                                  ),
                                  PopupMenuItem(
                                    key: Key('delete_cat_${sub.id}'),
                                    value: 'delete',
                                    child: const Row(
                                      children: [
                                        Icon(Icons.delete_outline, size: 18),
                                        SizedBox(width: 8),
                                        Text('Delete'),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        }),
                    ],
                  ),
                ),
              );
            }).toList(),
          );

    if (!showHeader) {
      return listContent;
    }

    return Column(
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
          child: Row(
            children: [
              Expanded(
                child: AdaptiveSectionHeader(
                  title: title,
                  padding: EdgeInsets.zero,
                ),
              ),
              _buildArrangeCategoriesButton(
                context,
                company: company,
                type: type,
                filtered: filtered,
              ),
              IconButton(
                key: Key('add_category_${type.name}'),
                icon: const Icon(Icons.add_rounded),
                tooltip: 'Add ${type == AccountType.expense ? 'expense' : 'income'} category',
                onPressed: () => ExpenseAccountsScreen.showAddCategorySheet(
                  context,
                  ref,
                  categoryType: type,
                ),
              ),
            ],
          ),
        ),
        Expanded(child: listContent),
      ],
    );
  }
}
