import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/widget_background_service.dart';
import '../../core/services/widget_setup_service.dart';
import '../../data/models/company_model.dart';
import '../../domain/models/workspace_profile_header.dart';
import 'auth_providers.dart';
import 'company_providers.dart';
import 'guest_transfer_provider.dart';
import 'profile_session_controller.dart';
import 'profile_session_state.dart';
import 'recurring_providers.dart';

final widgetBackgroundPlanProvider = Provider<void>((ref) {
  if (!WidgetSetupService.isAvailable) return;
  final session = ref.watch(profileSessionProvider);
  final auth = ref.watch(authControllerProvider);
  if (auth.isLoading) return;
  if (session is UnauthenticatedSessionState || session is SessionErrorState) {
    Future.microtask(() async {
      if (ref.mounted) await WidgetBackgroundService.clear();
    });
    return;
  }
  if (session is! ActiveProfileReadySessionState) return;
  final company = ref.watch(activeCompanyProvider);
  if (company.id != session.activeProfile.id) return;
  final transfer = ref.watch(guestTransferProvider);
  if (transfer != null &&
      ref.read(guestTransferProvider.notifier).isPendingWorkspace(company.id)) {
    Future.microtask(() async {
      if (ref.mounted) await WidgetBackgroundService.clear();
    });
    return;
  }
  final canAutomate =
      session.activeProfile.role != ProfileRole.viewer &&
      company.isModuleEnabled(AppModule.recurring);
  final next = canAutomate ? ref.watch(nextRecurringRunProvider).asData : null;
  if (canAutomate && next == null) return;
  Future.microtask(() {
    if (!ref.mounted) return;
    unawaited(
      WidgetBackgroundService.configure(
        userId: session.userId,
        company: company,
        nextRecurring: next?.value,
      ),
    );
  });
});
