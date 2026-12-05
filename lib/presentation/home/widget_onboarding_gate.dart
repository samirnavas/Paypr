import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/services/widget_setup_service.dart';
import '../providers/auth_providers.dart';
import '../providers/company_providers.dart';
import '../providers/profile_session_controller.dart';
import '../providers/profile_session_state.dart';
import '../providers/widget_onboarding_provider.dart';
import '../settings/widget_setup_dialog.dart';

final widgetOnboardingRouteObserver = WidgetOnboardingRouteObserver();

class WidgetOnboardingRouteObserver extends NavigatorObserver
    with ChangeNotifier {
  final _exitingRoutes = <TransitionRoute<dynamic>>{};

  bool get isTransitioning => _exitingRoutes.isNotEmpty;

  @override
  void didPop(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is! TransitionRoute<dynamic>) return;
    _exitingRoutes.add(route);
    unawaited(
      route.completed.then((_) {
        _exitingRoutes.remove(route);
        notifyListeners();
      }),
    );
  }
}

class WidgetOnboardingGate extends ConsumerStatefulWidget {
  const WidgetOnboardingGate({
    super.key,
    required this.dashboardVisible,
    required this.child,
  });

  final bool dashboardVisible;
  final Widget child;

  @override
  ConsumerState<WidgetOnboardingGate> createState() =>
      _WidgetOnboardingGateState();
}

class _WidgetOnboardingGateState extends ConsumerState<WidgetOnboardingGate>
    with WidgetsBindingObserver {
  bool _checking = false;
  bool _scheduled = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widgetOnboardingRouteObserver.addListener(_schedule);
  }

  @override
  void dispose() {
    widgetOnboardingRouteObserver.removeListener(_schedule);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _schedule();
  }

  void _schedule() {
    if (_scheduled || _checking || !mounted || !widget.dashboardVisible) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (mounted) unawaited(_maybeShow());
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool get _canPresent {
    final route = ModalRoute.of(context);
    final lifecycle = WidgetsBinding.instance.lifecycleState;
    return widget.dashboardVisible &&
        (lifecycle == null || lifecycle == AppLifecycleState.resumed) &&
        route?.isCurrent == true &&
        route?.willHandlePopInternally == false &&
        !widgetOnboardingRouteObserver.isTransitioning;
  }

  Future<void> _maybeShow() async {
    if (!_canPresent || !WidgetSetupService.isAvailable) return;
    final session = ref.read(profileSessionProvider);
    if (session is! ActiveProfileReadySessionState ||
        ref.read(widgetOnboardingProvider(session.userId)).asData?.value !=
            true) {
      return;
    }
    final prefs = ref.read(sharedPreferencesProvider);
    if (prefs == null ||
        prefs.getString(widgetOnboardingPreferenceKey(session.userId)) ==
            widgetOnboardingHandled) {
      return;
    }

    _checking = true;
    try {
      final installed = await WidgetSetupService.isInstalled();
      if (!mounted) return;
      final current = ref.read(profileSessionProvider);
      if (current is! ActiveProfileReadySessionState ||
          current.userId != session.userId ||
          current.activeProfile.id != session.activeProfile.id ||
          prefs.getString(widgetOnboardingPreferenceKey(session.userId)) ==
              widgetOnboardingHandled) {
        return;
      }
      if (installed == true || _canPresent) {
        unawaited(markWidgetOnboardingHandled(prefs, session.userId));
        if (installed != true) {
          await showWidgetSetupDialog(
            context,
            ref.read(activeCompanyProvider),
            onboarding: true,
          );
        }
      }
    } finally {
      _checking = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (WidgetSetupService.isAvailable) {
      final session = ref.watch(profileSessionProvider);
      if (session is ActiveProfileReadySessionState) {
        final eligible = ref.watch(widgetOnboardingProvider(session.userId));
        if (eligible.asData?.value == true &&
            ModalRoute.isCurrentOf(context) == true) {
          _schedule();
        }
      }
    }
    return widget.child;
  }
}
