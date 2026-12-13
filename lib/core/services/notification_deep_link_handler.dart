import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/models/company_model.dart';
import '../../data/models/notification_settings.dart';
import '../../presentation/expense/budgets_screen.dart';
import '../../presentation/expense/expense_reports_screen.dart';
import '../../presentation/expense/quick_add_transaction_sheet.dart';
import '../../presentation/expense/recurring_screen.dart';
import '../../presentation/providers/company_providers.dart';
import '../../presentation/providers/profile_session_controller.dart';
import '../../presentation/providers/profile_session_state.dart';
import '../../presentation/reports/receivables_payables_screen.dart';
import '../../presentation/reports/reporting_hub_screen.dart';
import '../utils/adaptive_page_route.dart';
import 'notification_transport.dart';

class NotificationDeepLinkHandler {
  static Future<void> handle({
    required NotificationResponseEvent event,
    required WidgetRef ref,
    required GlobalKey<NavigatorState> navigatorKey,
    required bool Function() isMounted,
  }) async {
    final payload = NotificationPayload.decode(event.payload);
    if (payload == null) return;

    for (var attempt = 0; attempt < 40 && isMounted(); attempt++) {
      final session = ref.read(profileSessionProvider);
      if (session is! LoadingProfilesSessionState &&
          session is! SessionInitializingState) {
        break;
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    if (!isMounted()) return;

    final session = ref.read(profileSessionProvider);
    if (session is! ActiveProfileReadySessionState) return;

    if (payload.workspaceId != session.activeProfile.id) {
      final target = session.availableProfiles
          .where((w) => w.id == payload.workspaceId)
          .firstOrNull;
      if (target == null) return;
      await ref.read(profileSessionProvider.notifier).switchProfile(target);
    }
    if (!isMounted()) return;

    final company = ref.read(activeCompanyProvider);
    if (company.id != payload.workspaceId) return;

    final navigator = navigatorKey.currentState;
    if (navigator == null || QuickAddTransactionSheet.isSheetOpen) return;

    final route = event.actionId == 'add_expense'
        ? PayprNotificationRoute.quickAdd
        : payload.route;

    if (route == PayprNotificationRoute.quickAdd) {
      if (company.isExpense && navigator.mounted && !navigator.canPop()) {
        await QuickAddTransactionSheet.show(navigator.context);
      }
      return;
    }

    Widget? destination;
    switch (route) {
      case PayprNotificationRoute.reports:
        destination = company.isExpense
            ? const ExpenseReportsScreen()
            : const ReportingHubScreen();
      case PayprNotificationRoute.budgets:
        if (company.isExpense && company.isModuleEnabled(AppModule.budgets)) {
          destination = const BudgetsScreen();
        }
      case PayprNotificationRoute.recurring:
        if (company.isExpense && company.isModuleEnabled(AppModule.recurring)) {
          destination = const RecurringScreen();
        }
      case PayprNotificationRoute.receivables:
        if (company.isLedger) {
          destination = const ReceivablesPayablesScreen(
            initialIsPayables: false,
          );
        }
      case PayprNotificationRoute.payables:
        if (company.isLedger) {
          destination = const ReceivablesPayablesScreen(
            initialIsPayables: true,
          );
        }
      case PayprNotificationRoute.dashboard:
      case PayprNotificationRoute.quickAdd:
        destination = null;
    }

    if (destination != null && navigator.mounted) {
      await navigator.push(
        createAdaptivePageRoute<void>(builder: (_) => destination!),
      );
    }
  }
}
