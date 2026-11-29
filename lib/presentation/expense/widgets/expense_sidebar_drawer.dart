import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/constants/strings.dart';
import '../../../core/theme/adaptive_theme.dart';
import '../../../core/utils/adaptive_page_route.dart';
import '../../../core/widgets/paypr_logo.dart';
import '../../../data/models/company_model.dart';
import '../../home/company_switcher_sheet.dart';
import '../../providers/company_providers.dart';
import '../../providers/workspace_appearance.dart';
import '../../settings/settings_screen.dart';
import '../accounts_screen.dart';
import '../recurring_screen.dart';

/// Platform-adaptive drawer for Expense Tracker mode.
/// Exposes workspace navigation and shortcuts to account tools.
class ExpenseSidebarDrawer extends ConsumerWidget {
  const ExpenseSidebarDrawer({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark =
        Theme.of(context).brightness == Brightness.dark ||
        CupertinoTheme.of(context).brightness == Brightness.dark;
    final colorScheme = Theme.of(context).colorScheme;

    final activeCompany = ref.watch(activeCompanyProvider);
    final profileIcon = ref
        .watch(workspaceAppearanceForProfileProvider(activeCompany.id))
        ?.profileIcon
        ?.icon;
    final modeStrings = ModeStrings.of(activeCompany.mode);
    final isRecurringEnabled = activeCompany.isModuleEnabled(
      AppModule.recurring,
    );

    final drawerBg = isIos
        ? (isDark
              ? Theme.of(context).colorScheme.surface.withValues(alpha: 0.93)
              : Theme.of(context).colorScheme.surface.withValues(alpha: 0.93))
        : colorScheme.surfaceContainerLow;
    final shortcutColor = isIos
        ? CupertinoTheme.of(context).primaryColor
        : colorScheme.primary;

    Widget accountShortcut(String label, IconData icon, int tab) => ListTile(
      leading: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: shortcutColor.withValues(alpha: 0.12),
          borderRadius: BorderRadius.circular(isIos ? 10 : 14),
        ),
        child: Icon(icon, color: shortcutColor, size: 20),
      ),
      title: Text(
        label,
        style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 14),
      ),
      trailing: Icon(
        isIos ? CupertinoIcons.chevron_forward : Icons.chevron_right_rounded,
        size: isIos ? 14 : 20,
        color: isIos
            ? CupertinoColors.tertiaryLabel
            : colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
      ),
      onTap: () {
        HapticFeedback.lightImpact();
        final navigator = Navigator.of(context);
        navigator.pop();
        navigator.push(
          createAdaptivePageRoute<void>(
            builder: (_) =>
                ExpenseAccountsScreen(initialTab: tab, isStandalone: true),
          ),
        );
      },
    );

    return Drawer(
      backgroundColor: drawerBg,
      child: SafeArea(
        child: Column(
          children: [
            // Drawer Header with App & Active Company Info
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: isIos
                    ? (isDark
                          ? Theme.of(context).colorScheme.surfaceContainerHigh
                                .withValues(alpha: 0.55)
                          : Colors.white.withValues(alpha: 0.8))
                    : colorScheme.surfaceContainer,
                border: Border(
                  bottom: BorderSide(
                    color: isIos
                        ? (isDark
                              ? Colors.white.withValues(alpha: 0.12)
                              : Colors.black.withValues(alpha: 0.08))
                        : colorScheme.outlineVariant.withValues(alpha: 0.5),
                    width: 1,
                  ),
                ),
              ),
              child: Row(
                children: [
                  Container(
                    padding: const EdgeInsets.all(8),
                    decoration: BoxDecoration(
                      color:
                          (isIos
                                  ? CupertinoTheme.of(context).primaryColor
                                  : colorScheme.primary)
                              .withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Icon(
                      profileIcon ??
                          (isIos
                              ? CupertinoIcons.money_dollar_circle_fill
                              : Icons.account_balance_wallet_rounded),
                      size: 24,
                      color: isIos
                          ? CupertinoTheme.of(context).primaryColor
                          : colorScheme.primary,
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          activeCompany.name,
                          style: const TextStyle(
                            fontSize: 18,
                            fontWeight: FontWeight.bold,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Text(
                          modeStrings.entitySubtitlePlaceholder,
                          style: TextStyle(
                            fontSize: 12,
                            color: isIos
                                ? CupertinoColors.secondaryLabel
                                : colorScheme.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),

            // Navigation Items List
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(vertical: 8),
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 12, 16, 8),
                    child: Text(
                      'QUICK ACTIONS & TOOLS',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.bold,
                        color: Colors.grey,
                        letterSpacing: 0.8,
                      ),
                    ),
                  ),

                  // 1. Company Switcher
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color:
                            (isIos
                                    ? CupertinoTheme.of(context).primaryColor
                                    : colorScheme.primary)
                                .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(isIos ? 10 : 14),
                      ),
                      child: Icon(
                        isIos
                            ? CupertinoIcons.arrow_2_squarepath
                            : Icons.swap_horizontal_circle_rounded,
                        color: isIos
                            ? CupertinoTheme.of(context).primaryColor
                            : colorScheme.primary,
                        size: 20,
                      ),
                    ),
                    title: Text(
                      modeStrings.switchEntity,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      activeCompany.name,
                      style: TextStyle(
                        fontSize: 11,
                        color: isIos
                            ? CupertinoColors.secondaryLabel
                            : colorScheme.onSurfaceVariant,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                    trailing: Icon(
                      isIos
                          ? CupertinoIcons.chevron_forward
                          : Icons.chevron_right_rounded,
                      size: isIos ? 14 : 20,
                      color: isIos
                          ? CupertinoColors.tertiaryLabel
                          : colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      Navigator.pop(context);
                      CompanySwitcherSheet.show(context);
                    },
                  ),

                  accountShortcut(
                    'Wallet',
                    isIos
                        ? CupertinoIcons.creditcard
                        : Icons.account_balance_wallet_rounded,
                    1,
                  ),
                  accountShortcut(
                    'Category',
                    isIos ? CupertinoIcons.tag : Icons.category_rounded,
                    2,
                  ),

                  // Automation (only if module enabled)
                  if (isRecurringEnabled)
                    ListTile(
                      leading: Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color:
                              (isIos
                                      ? CupertinoTheme.of(context).primaryColor
                                      : colorScheme.primary)
                                  .withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(isIos ? 10 : 14),
                        ),
                        child: Icon(
                          isIos ? CupertinoIcons.repeat : Icons.update_rounded,
                          color: isIos
                              ? CupertinoTheme.of(context).primaryColor
                              : colorScheme.primary,
                          size: 20,
                        ),
                      ),
                      title: const Text(
                        'Automation',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 14,
                        ),
                      ),
                      subtitle: Text(
                        'Automated repeating transactions',
                        style: TextStyle(
                          fontSize: 11,
                          color: isIos
                              ? CupertinoColors.secondaryLabel
                              : colorScheme.onSurfaceVariant,
                        ),
                      ),
                      trailing: Icon(
                        isIos
                            ? CupertinoIcons.chevron_forward
                            : Icons.chevron_right_rounded,
                        size: isIos ? 14 : 20,
                        color: isIos
                            ? CupertinoColors.tertiaryLabel
                            : colorScheme.onSurfaceVariant.withValues(
                                alpha: 0.6,
                              ),
                      ),
                      onTap: () {
                        HapticFeedback.lightImpact();
                        Navigator.pop(context);
                        Navigator.of(context).push(
                          createAdaptivePageRoute(
                            builder: (context) => const RecurringScreen(),
                          ),
                        );
                      },
                    ),

                  // Settings
                  ListTile(
                    leading: Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color:
                            (isIos
                                    ? CupertinoColors.systemPurple
                                    : colorScheme.tertiary)
                                .withValues(alpha: 0.12),
                        borderRadius: BorderRadius.circular(isIos ? 10 : 14),
                      ),
                      child: Icon(
                        isIos
                            ? CupertinoIcons.gear_alt_fill
                            : Icons.settings_rounded,
                        color: isIos
                            ? CupertinoTheme.of(context).primaryColor
                            : colorScheme.primary,
                        size: 20,
                      ),
                    ),
                    title: const Text(
                      'Settings',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 14,
                      ),
                    ),
                    subtitle: Text(
                      'Preferences, theme, account & system',
                      style: TextStyle(
                        fontSize: 11,
                        color: isIos
                            ? CupertinoColors.secondaryLabel
                            : colorScheme.onSurfaceVariant,
                      ),
                    ),
                    trailing: Icon(
                      isIos
                          ? CupertinoIcons.chevron_forward
                          : Icons.chevron_right_rounded,
                      size: isIos ? 14 : 20,
                      color: isIos
                          ? CupertinoColors.tertiaryLabel
                          : colorScheme.onSurfaceVariant.withValues(alpha: 0.6),
                    ),
                    onTap: () {
                      HapticFeedback.lightImpact();
                      Navigator.pop(context);
                      Navigator.of(context).push(
                        createAdaptivePageRoute(
                          builder: (context) => const SettingsScreen(),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),

            // Footer with App Logo
            Padding(
              padding: const EdgeInsets.all(16.0),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  const PayprLogo(size: 16),
                  const SizedBox(width: 8),
                  const Text(
                    AppStrings.appName,
                    style: TextStyle(
                      fontSize: 12,
                      color: Colors.grey,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
