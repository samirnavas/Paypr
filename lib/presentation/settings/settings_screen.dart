import 'dart:io' show Platform;

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:home_widget/home_widget.dart';

import '../../core/services/widget_entry_service.dart';
import '../../core/services/widget_setup_service.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_page_entrance.dart';
import '../../core/widgets/adaptive_controls.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../data/models/sync_model.dart';
import '../accounting/bank_reconciliation_screen.dart';
import '../expense/expense_reports_screen.dart';
import '../home/party_list_tab.dart';
import '../home/sync_settings_sheet.dart';
import '../ledger/chart_of_accounts_screen.dart';
import '../ledger/manual_journal_screen.dart';
import '../providers/auth_providers.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_creation_provider.dart';
import '../../data/models/company_model.dart';
import '../providers/sync_providers.dart';
import '../reports/reporting_hub_screen.dart';
import '../providers/theme_provider.dart';
import '../providers/widget_sync_provider.dart';
import '../reports/audit_log_screen.dart';
import 'about_screen.dart';
import 'backup_restore_screen.dart';
import 'business_accounting_settings_screen.dart';
import 'help_screen.dart';
import 'team_permissions_screen.dart';
import 'widget_setup_dialog.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key, this.embedded = false});

  final bool embedded;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark =
        Theme.of(context).brightness == Brightness.dark ||
        CupertinoTheme.of(context).brightness == Brightness.dark;
    final themeMode = ref.watch(appThemeModeProvider);
    final activeCompany = ref.watch(activeCompanyProvider);
    final isExpense = activeCompany.mode == CompanyMode.expenseTracker;
    final canSync =
        ref.watch(authControllerProvider).isAuthenticated &&
        !ref.watch(isGuestSessionProvider);
    final syncStatus = ref.watch(workspaceSyncStatusProvider);
    final isSyncing = syncStatus == SyncStatus.syncing;
    final showWidgetSettings = !kIsWeb && Platform.isAndroid;
    final widgetKeypad = showWidgetSettings
        ? ref.watch(widgetKeypadEnabledProvider).value
        : null;

    final content = AdaptivePageEntrance(
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 700),
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 16),
            children: [
              if (!isExpense) ...[
                _buildSectionHeader(context, 'LEDGER'),
                const SizedBox(height: 8),
                _buildCard(
                  context,
                  isDark,
                  isIos,
                  children: [
                    for (final (title, subtitle, icon, page) in [
                      (
                        'Manage Entities',
                        'Add, find and restore entities',
                        isIos ? CupertinoIcons.person_2 : Icons.people_outline,
                        const ManageEntitiesScreen(),
                      ),
                      (
                        'Chart of Accounts',
                        'Accounts and opening balances',
                        isIos
                            ? CupertinoIcons.folder
                            : Icons.account_balance_outlined,
                        const ChartOfAccountsScreen(),
                      ),
                      (
                        'Reports',
                        'Financial statements and exports',
                        isIos
                            ? CupertinoIcons.chart_bar
                            : Icons.bar_chart_outlined,
                        const ReportingHubScreen(),
                      ),
                      (
                        'Journal entry',
                        'Post a manual journal',
                        isIos ? CupertinoIcons.book : Icons.menu_book_outlined,
                        const ManualJournalScreen(),
                      ),
                    ])
                      _buildInfoLink(
                        context,
                        isIos: isIos,
                        icon: icon,
                        title: title,
                        subtitle: subtitle,
                        onTap: () => Navigator.of(
                          context,
                        ).push(createAdaptivePageRoute(builder: (_) => page)),
                      ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
              if (kDebugMode) ...[
                _buildSectionHeader(context, 'DEVELOPMENT'),
                const SizedBox(height: 8),
                _buildCard(
                  context,
                  isDark,
                  isIos,
                  children: [
                    SwitchListTile(
                      title: const Text('Allow Ledger creation'),
                      value: ref.watch(ledgerCreationEnabledProvider),
                      onChanged: ref
                          .read(ledgerCreationEnabledProvider.notifier)
                          .setEnabled,
                    ),
                  ],
                ),
                const SizedBox(height: 24),
              ],
              // 1. APPEARANCE
              _buildSectionHeader(context, 'APPEARANCE'),
              const SizedBox(height: 8),
              _buildThemeSelectorCard(context, ref, themeMode, isDark, isIos),

              if (WidgetSetupService.isAvailable) ...[
                const SizedBox(height: 24),
                _buildSectionHeader(context, 'HOME SCREEN WIDGET'),
                const SizedBox(height: 8),
                _buildCard(
                  context,
                  isDark,
                  isIos,
                  children: [
                    _buildInfoLink(
                      context,
                      isIos: isIos,
                      icon: isIos
                          ? CupertinoIcons.square_grid_2x2
                          : Icons.widgets_outlined,
                      title: 'Home screen widget setup',
                      subtitle:
                          'Preview the Paypr widget and see how to add it.',
                      onTap: () =>
                          showWidgetSetupDialog(context, activeCompany),
                    ),
                    if (showWidgetSettings)
                      SwitchListTile(
                        title: const Text('Add from home screen'),
                        subtitle: const Text(
                          'Show a keypad on the Expense widget. Turn off to open Quick Add in the app.',
                        ),
                        value: widgetKeypad ?? false,
                        onChanged: widgetKeypad == null
                            ? null
                            : (enabled) async {
                                try {
                                  await HomeWidget.saveWidgetData(
                                    WidgetEntryService.enabledKey,
                                    enabled,
                                  );
                                  ref.invalidate(widgetKeypadEnabledProvider);
                                  await WidgetEntryService.refresh();
                                } catch (_) {
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Could not update widget settings',
                                      ),
                                    ),
                                  );
                                }
                              },
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 24),

              const SizedBox(height: 24),
              _buildSectionHeader(context, 'DATA & STORAGE'),
              const SizedBox(height: 8),
              _buildCard(
                context,
                isDark,
                isIos,
                children: [
                  if (canSync) ...[
                    _buildInfoLink(
                      context,
                      isIos: isIos,
                      icon: isIos
                          ? CupertinoIcons.cloud
                          : Icons.cloud_sync_outlined,
                      title: 'Sync & storage',
                      subtitle: isSyncing
                          ? 'Syncing…'
                          : 'Manage cloud sync for this workspace',
                      onTap: () => SyncSettingsSheet.show(context),
                    ),
                    const Divider(height: 1),
                  ],
                  if (isExpense)
                    _buildInfoLink(
                      context,
                      isIos: isIos,
                      icon: isIos
                          ? CupertinoIcons.square_arrow_up
                          : Icons.ios_share,
                      title: 'Export data',
                      subtitle:
                          'Export transactions as CSV, PDF, or workspace JSON',
                      onTap: () => ExpenseReportsScreen.showExportSheet(
                        context: context,
                        ref: ref,
                      ),
                    ),
                  if (!isExpense) ...[
                    const Divider(height: 1),
                    _buildInfoLink(
                      context,
                      isIos: isIos,
                      icon: isIos
                          ? CupertinoIcons.slider_horizontal_3
                          : Icons.tune_rounded,
                      title: 'Business & accounting settings',
                      subtitle:
                          'Financial year, formats, numbering & period locking',
                      onTap: () => Navigator.of(context).push(
                        createAdaptivePageRoute(
                          builder: (_) =>
                              const BusinessAccountingSettingsScreen(),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    _buildInfoLink(
                      context,
                      isIos: isIos,
                      icon: isIos
                          ? CupertinoIcons.checkmark_shield
                          : Icons.account_balance_outlined,
                      title: 'Bank reconciliation',
                      subtitle:
                          'Import bank statements, match & adjust entries',
                      onTap: () => Navigator.of(context).push(
                        createAdaptivePageRoute(
                          builder: (_) => const BankReconciliationScreen(),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    _buildInfoLink(
                      context,
                      isIos: isIos,
                      icon: isIos
                          ? CupertinoIcons.person_2
                          : Icons.group_outlined,
                      title: 'Team & permissions',
                      subtitle: 'Manage Admin & Staff workspace roles',
                      onTap: () => Navigator.of(context).push(
                        createAdaptivePageRoute(
                          builder: (_) => const TeamPermissionsScreen(),
                        ),
                      ),
                    ),
                    const Divider(height: 1),
                    _buildInfoLink(
                      context,
                      isIos: isIos,
                      icon: isIos
                          ? CupertinoIcons.doc_text_search
                          : Icons.history_rounded,
                      title: 'Audit log',
                      subtitle: 'Review recorded changes to this ledger',
                      onTap: () => Navigator.of(context).push(
                        createAdaptivePageRoute(
                          builder: (_) => const AuditLogScreen(),
                        ),
                      ),
                    ),
                  ],
                  const Divider(height: 1),
                  _buildInfoLink(
                    context,
                    isIos: isIos,
                    icon: isIos
                        ? CupertinoIcons.arrow_2_circlepath
                        : Icons.settings_backup_restore_rounded,
                    title: 'Backup & restore',
                    subtitle: 'Validate and restore workspace JSON backups',
                    onTap: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const BackupRestoreScreen(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 24),

              _buildSectionHeader(context, 'HELP & ABOUT'),
              const SizedBox(height: 8),
              _buildCard(
                context,
                isDark,
                isIos,
                children: [
                  _buildInfoLink(
                    context,
                    isIos: isIos,
                    icon: isIos
                        ? CupertinoIcons.question_circle
                        : Icons.help_outline_rounded,
                    title: 'Help & support',
                    subtitle: 'Getting started and common questions',
                    onTap: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => HelpScreen(isExpense: isExpense),
                      ),
                    ),
                  ),
                  const Divider(height: 1),
                  _buildInfoLink(
                    context,
                    isIos: isIos,
                    icon: isIos
                        ? CupertinoIcons.info_circle
                        : Icons.info_outline_rounded,
                    title: 'About Paypr',
                    subtitle:
                        'App version, privacy policy, terms and open-source licences',
                    onTap: () => Navigator.of(context).push(
                      createAdaptivePageRoute(
                        builder: (_) => const AboutScreen(),
                      ),
                    ),
                  ),
                ],
              ),

              const SizedBox(height: 24),
              const SizedBox(height: 32),
            ],
          ),
        ),
      ),
    );
    return embedded
        ? content
        : AdaptiveScaffold(title: 'Settings', body: content);
  }

  Widget _buildInfoLink(
    BuildContext context, {
    required bool isIos,
    required IconData icon,
    required String title,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    final colors = Theme.of(context).colorScheme;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      leading: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: colors.secondaryContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Icon(icon, color: colors.onSecondaryContainer, size: 22),
      ),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(subtitle),
      trailing: Icon(
        isIos ? CupertinoIcons.chevron_forward : Icons.chevron_right_rounded,
        color: colors.onSurfaceVariant,
      ),
      onTap: () {
        HapticFeedback.lightImpact();
        onTap();
      },
    );
  }

  Widget _buildSectionHeader(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Text(
        title,
        style: const TextStyle(
          fontSize: 11,
          fontWeight: FontWeight.bold,
          color: Colors.grey,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _buildCard(
    BuildContext context,
    bool isDark,
    bool isIos, {
    required List<Widget> children,
  }) {
    if (isIos) {
      return LiquidGlassCard(
        borderRadius: 20,
        padding: EdgeInsets.zero,
        child: Material(
          type: MaterialType.transparency,
          child: Column(children: children),
        ),
      );
    }

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.5),
        ),
      ),
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(28),
        child: Column(children: children),
      ),
    );
  }

  Widget _buildThemeSelectorCard(
    BuildContext context,
    WidgetRef ref,
    ThemeMode currentMode,
    bool isDark,
    bool isIos,
  ) {
    final dynamicColorEnabled = ref.watch(dynamicColorEnabledProvider);
    final deviceColorsAvailable = ref.watch(deviceColorSchemesProvider) != null;
    final cardBody = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: isIos
                    ? CupertinoTheme.of(
                        context,
                      ).primaryColor.withValues(alpha: 0.15)
                    : Theme.of(
                        context,
                      ).colorScheme.primary.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(
                currentMode == ThemeMode.dark
                    ? (isIos
                          ? CupertinoIcons.moon_fill
                          : Icons.dark_mode_rounded)
                    : (currentMode == ThemeMode.light
                          ? (isIos
                                ? CupertinoIcons.sun_max_fill
                                : Icons.light_mode_rounded)
                          : (isIos
                                ? CupertinoIcons.device_phone_portrait
                                : Icons.brightness_auto_rounded)),
                color: isIos
                    ? CupertinoTheme.of(context).primaryColor
                    : Theme.of(context).colorScheme.primary,
                size: 22,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Color Theme',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  Text(
                    _getThemeDescription(currentMode),
                    style: TextStyle(
                      fontSize: 12,
                      color: isIos
                          ? (isDark
                                ? CupertinoColors.systemGrey
                                : CupertinoColors.secondaryLabel)
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),

        if (deviceColorsAvailable) ...[
          AdaptiveSwitch(
            key: const Key('dynamic_color_switch'),
            label: 'Use device colors',
            value: dynamicColorEnabled,
            onChanged: (enabled) => ref
                .read(dynamicColorEnabledProvider.notifier)
                .setEnabled(enabled),
          ),
          const SizedBox(height: 16),
        ],
        // iOS: Native Cupertino Sliding Segmented Control
        // Android / Material: M3 Expressive Morphing Button Group
        if (isIos)
          _buildIosSegmentedControl(context, ref, currentMode, isDark)
        else
          _buildM3ExpressiveMorphingButtonGroup(
            context,
            ref,
            currentMode,
            isDark,
          ),
      ],
    );

    if (isIos) {
      return LiquidGlassCard(
        borderRadius: 20,
        child: Padding(padding: const EdgeInsets.all(16), child: cardBody),
      );
    }

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(28),
        side: BorderSide(
          color: Theme.of(
            context,
          ).colorScheme.outlineVariant.withValues(alpha: isDark ? 0.35 : 0.5),
        ),
      ),
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(padding: const EdgeInsets.all(16), child: cardBody),
    );
  }

  Widget _buildIosSegmentedControl(
    BuildContext context,
    WidgetRef ref,
    ThemeMode currentMode,
    bool isDark,
  ) {
    return SizedBox(
      width: double.infinity,
      child: CupertinoSlidingSegmentedControl<ThemeMode>(
        groupValue: currentMode,
        backgroundColor: isDark
            ? CupertinoColors.systemGrey6.darkColor
            : CupertinoColors.systemGrey5,
        thumbColor: Theme.of(context).colorScheme.surfaceContainerHigh,
        children: {
          ThemeMode.light: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  CupertinoIcons.sun_max_fill,
                  size: 16,
                  color: currentMode == ThemeMode.light
                      ? CupertinoTheme.of(context).primaryColor
                      : CupertinoColors.secondaryLabel,
                ),
                const SizedBox(width: 6),
                Text(
                  'Light',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: currentMode == ThemeMode.light
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: currentMode == ThemeMode.light
                        ? Theme.of(context).colorScheme.onSurface
                        : CupertinoColors.secondaryLabel,
                  ),
                ),
              ],
            ),
          ),
          ThemeMode.dark: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  CupertinoIcons.moon_fill,
                  size: 16,
                  color: currentMode == ThemeMode.dark
                      ? CupertinoTheme.of(context).primaryColor
                      : CupertinoColors.secondaryLabel,
                ),
                const SizedBox(width: 6),
                Text(
                  'Dark',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: currentMode == ThemeMode.dark
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: currentMode == ThemeMode.dark
                        ? Theme.of(context).colorScheme.onSurface
                        : CupertinoColors.secondaryLabel,
                  ),
                ),
              ],
            ),
          ),
          ThemeMode.system: Padding(
            padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(
                  CupertinoIcons.device_phone_portrait,
                  size: 16,
                  color: currentMode == ThemeMode.system
                      ? CupertinoTheme.of(context).primaryColor
                      : CupertinoColors.secondaryLabel,
                ),
                const SizedBox(width: 6),
                Text(
                  'System',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: currentMode == ThemeMode.system
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: currentMode == ThemeMode.system
                        ? Theme.of(context).colorScheme.onSurface
                        : CupertinoColors.secondaryLabel,
                  ),
                ),
              ],
            ),
          ),
        },
        onValueChanged: (val) {
          if (val != null) {
            HapticFeedback.selectionClick();
            ref.read(appThemeModeProvider.notifier).setThemeMode(val);
          }
        },
      ),
    );
  }

  Widget _buildM3ExpressiveMorphingButtonGroup(
    BuildContext context,
    WidgetRef ref,
    ThemeMode currentMode,
    bool isDark,
  ) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final options = [
      (
        mode: ThemeMode.light,
        label: 'Light',
        selectedIcon: Icons.light_mode_rounded,
        unselectedIcon: Icons.light_mode_outlined,
      ),
      (
        mode: ThemeMode.dark,
        label: 'Dark',
        selectedIcon: Icons.dark_mode_rounded,
        unselectedIcon: Icons.dark_mode_outlined,
      ),
      (
        mode: ThemeMode.system,
        label: 'System',
        selectedIcon: Icons.brightness_auto_rounded,
        unselectedIcon: Icons.brightness_auto_outlined,
      ),
    ];

    final selectedIndex = options.indexWhere((opt) => opt.mode == currentMode);

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
      child: Row(
        children: List.generate(options.length, (index) {
          final opt = options[index];
          final isSelected = index == selectedIndex;
          final borderRadius = _getM3ExpressiveCornerRadius(
            index,
            options.length,
            selectedIndex,
          );

          // In M3 Expressive: Selected button has high-emphasis solid fill; unselected has soft tonal container
          final containerBg = isSelected
              ? (isDark ? scheme.primary : scheme.onSurface)
              : (isDark
                    ? scheme.surfaceContainerHighest.withValues(alpha: 0.6)
                    : scheme.secondaryContainer.withValues(alpha: 0.7));

          final fgColor = isSelected
              ? (isDark ? scheme.onPrimary : scheme.surface)
              : (isDark ? scheme.onSurface : scheme.onSecondaryContainer);

          return Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: GestureDetector(
                onTap: () {
                  HapticFeedback.selectionClick();
                  ref
                      .read(appThemeModeProvider.notifier)
                      .setThemeMode(opt.mode);
                },
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 300),
                  curve: Curves.easeOutCubic,
                  height: 48,
                  decoration: BoxDecoration(
                    color: containerBg,
                    borderRadius: borderRadius,
                    boxShadow: isSelected
                        ? [
                            BoxShadow(
                              color: scheme.shadow.withValues(alpha: 0.12),
                              blurRadius: 10,
                              offset: const Offset(0, 3),
                            ),
                          ]
                        : null,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      AnimatedScale(
                        scale: isSelected ? 1.15 : 1.0,
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOutBack,
                        child: Icon(
                          isSelected ? opt.selectedIcon : opt.unselectedIcon,
                          size: 18,
                          color: fgColor,
                        ),
                      ),
                      const SizedBox(width: 8),
                      AnimatedDefaultTextStyle(
                        duration: const Duration(milliseconds: 300),
                        curve: Curves.easeOutCubic,
                        style: TextStyle(
                          fontFamily: theme.textTheme.labelLarge?.fontFamily,
                          fontSize: 13,
                          fontWeight: isSelected
                              ? FontWeight.w700
                              : FontWeight.w500,
                          letterSpacing: isSelected ? 0.1 : 0,
                          color: fgColor,
                        ),
                        child: Text(
                          opt.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        }),
      ),
    );
  }

  BorderRadius _getM3ExpressiveCornerRadius(
    int index,
    int total,
    int selectedIndex,
  ) {
    const double fullRadius = 9999.0;
    const double innerRadius = 4.0;
    const double neighborRadius = 8.0;

    // 1. Selected item morphs into a complete standalone pill (all 4 corners rounded)
    if (index == selectedIndex) {
      return BorderRadius.circular(fullRadius);
    }

    // 2. Determine left edge radius:
    final bool isFirstInGroup = (index == 0);
    final bool isLeftNeighborSelected = (selectedIndex == index - 1);
    final double leftRadius = isFirstInGroup
        ? fullRadius
        : (isLeftNeighborSelected ? neighborRadius : innerRadius);

    // 3. Determine right edge radius:
    final bool isLastInGroup = (index == total - 1);
    final bool isRightNeighborSelected = (selectedIndex == index + 1);
    final double rightRadius = isLastInGroup
        ? fullRadius
        : (isRightNeighborSelected ? neighborRadius : innerRadius);

    return BorderRadius.only(
      topLeft: Radius.circular(leftRadius),
      bottomLeft: Radius.circular(leftRadius),
      topRight: Radius.circular(rightRadius),
      bottomRight: Radius.circular(rightRadius),
    );
  }

  String _getThemeDescription(ThemeMode mode) {
    switch (mode) {
      case ThemeMode.light:
        return 'Daylight light theme always active';
      case ThemeMode.dark:
        return 'Midnight OLED dark theme always active';
      case ThemeMode.system:
        return 'Dynamically follows device system settings';
    }
  }
}
