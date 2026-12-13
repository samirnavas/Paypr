import 'dart:async';
import 'dart:io' show Platform;
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'core/widgets/adaptive_layout.dart';
import 'core/config/supabase_config.dart';
import 'core/constants/strings.dart';
import 'core/services/notification_deep_link_handler.dart';
import 'core/services/notification_service.dart';
import 'core/services/widget_sync_service.dart';
import 'core/services/widget_entry_service.dart';
import 'core/services/widget_background_service.dart';
import 'core/theme/android_theme.dart';
import 'core/theme/app_color_theme.dart';
import 'core/theme/ios_theme.dart';
import 'data/models/company_mode.dart';
import 'presentation/auth/app_root_gate.dart';
import 'presentation/expense/quick_add_transaction_sheet.dart';
import 'presentation/home/widget_onboarding_gate.dart';
import 'package:home_widget/home_widget.dart';
import 'presentation/providers/auth_providers.dart';
import 'presentation/providers/guest_transfer_provider.dart';
import 'presentation/providers/notification_providers.dart';
import 'presentation/providers/company_providers.dart';
import 'presentation/providers/expense_providers.dart';
import 'presentation/providers/budget_providers.dart';
import 'presentation/providers/profile_session_controller.dart';
import 'presentation/providers/profile_session_state.dart';
import 'presentation/providers/recurring_providers.dart';
import 'presentation/providers/sync_providers.dart';
import 'presentation/providers/theme_provider.dart';
import 'presentation/providers/widget_sync_provider.dart';
import 'presentation/providers/widget_background_provider.dart';

@pragma('vm:entry-point')
Future<void> widgetEntryMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WidgetEntryService.start();
}

@pragma('vm:entry-point')
Future<void> widgetBackgroundMain() async {
  WidgetsFlutterBinding.ensureInitialized();
  await WidgetBackgroundService.start();
}

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final deviceSchemesFuture = AppColorTheme.loadDeviceSchemes();
  SharedPreferences? sharedPreferences;
  try {
    sharedPreferences = await SharedPreferences.getInstance();
  } catch (e) {
    if (kDebugMode) {
      debugPrint('SharedPreferences init notice: $e');
    }
  }

  if (SupabaseConfig.isConfigured) {
    try {
      await Supabase.initialize(
        url: SupabaseConfig.url,
        // ignore: deprecated_member_use
        anonKey: SupabaseConfig.anonKey,
      );
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Supabase init notice: $e');
      }
    }
  }
  final deviceSchemes = await deviceSchemesFuture;
  runApp(
    ProviderScope(
      overrides: [
        deviceColorSchemesProvider.overrideWithValue(deviceSchemes),
        if (sharedPreferences != null)
          sharedPreferencesProvider.overrideWithValue(sharedPreferences),
      ],
      child: const PayprApp(),
    ),
  );
}

class PayprApp extends ConsumerStatefulWidget {
  static final GlobalKey<NavigatorState> rootNavigatorKey =
      GlobalKey<NavigatorState>();

  const PayprApp({super.key});

  @override
  ConsumerState<PayprApp> createState() => _PayprAppState();
}

class _PayprAppState extends ConsumerState<PayprApp> {
  AppLifecycleListener? _lifecycleListener;
  Timer? _recurringTimer;
  String? _widgetEntryRevision;
  StreamSubscription<dynamic>? _notificationSub;

  Future<void> _refreshWidgetEntries() async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    final revisions = await Future.wait([
      HomeWidget.getWidgetData<String>(WidgetEntryService.revisionKey),
      HomeWidget.getWidgetData<String>(WidgetBackgroundService.revisionKey),
    ]);
    final revision = revisions.whereType<String>().join(':');
    if (!mounted || revision.isEmpty || revision == _widgetEntryRevision) {
      return;
    }
    _widgetEntryRevision = revision;
    ref.invalidate(expenseRepositoryProvider);
    ref.invalidate(budgetRepositoryProvider);
  }

  Future<void> _processRecurringIfDue() async {
    try {
      final company = ref.read(activeCompanyProvider);
      if (ref
          .read(guestTransferProvider.notifier)
          .isPendingWorkspace(company.id)) {
        return;
      }
      if (company.mode == CompanyMode.expenseTracker &&
          company.isModuleEnabled(AppModule.recurring)) {
        await ref.read(recurringServiceProvider).generateDue(DateTime.now());
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Background recurring check failed: $e');
      }
    }
  }

  void _startRecurringChecks() {
    _recurringTimer?.cancel();
    final next = ref.read(nextRecurringRunProvider).asData?.value;
    if (next == null) return;
    final delay = next.difference(DateTime.now());
    _recurringTimer = Timer(
      delay.isNegative ? Duration.zero : delay,
      _processRecurringIfDue,
    );
  }

  void _stopRecurringChecks() {
    _recurringTimer?.cancel();
    _recurringTimer = null;
  }

  @override
  void initState() {
    super.initState();
    // Setup app lifecycle listener to auto-sync each time app is opened / resumed from background
    _lifecycleListener = AppLifecycleListener(
      onResume: () async {
        await _refreshWidgetEntries();
        if (!mounted) return;
        ref.read(guestTransferProvider.notifier).resume();
        ref.read(syncControllerProvider.notifier).autoSyncOnAppOpen();
        if (WidgetsBinding.instance.lifecycleState ==
            AppLifecycleState.resumed) {
          _startRecurringChecks();
          ref.invalidate(notificationPermissionProvider);
          if (kReleaseMode) {
            ref.invalidate(notificationExactAlarmAccessProvider);
          } else {
            ref.invalidate(notificationDiagnosticsProvider);
          }
          ref.invalidate(notificationCoordinatorProvider);
        }
      },
      onHide: _stopRecurringChecks,
    );

    // Setup widget click handler for deep linking safely after the initial frame
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _startRecurringChecks();
      }

      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final notifications = NotificationService.instance;
        unawaited(() async {
          await notifications.initialize();
          _notificationSub = notifications.responses.listen((event) {
            if (!mounted) return;
            unawaited(
              NotificationDeepLinkHandler.handle(
                event: event,
                ref: ref,
                navigatorKey: PayprApp.rootNavigatorKey,
                isMounted: () => mounted,
              ),
            );
          });
          final launchEvent = await notifications.getLaunchEvent();
          if (launchEvent != null && mounted) {
            await NotificationDeepLinkHandler.handle(
              event: launchEvent,
              ref: ref,
              navigatorKey: PayprApp.rootNavigatorKey,
              isMounted: () => mounted,
            );
          }
        }());

        WidgetSyncService.initialize(
          onWidgetClick: (uri) async {
            final companyId = uri.queryParameters['company_id'];
            final quickAdd = uri.queryParameters['action'] == 'quick_add';
            for (var attempt = 0; attempt < 40 && mounted; attempt++) {
              final session = ref.read(profileSessionProvider);
              if (session is! LoadingProfilesSessionState &&
                  session is! SessionInitializingState) {
                break;
              }
              await Future<void>.delayed(const Duration(milliseconds: 100));
            }
            if (!mounted) return;
            final navigator = PayprApp.rootNavigatorKey.currentState;
            if (navigator == null || QuickAddTransactionSheet.isSheetOpen) {
              return;
            }
            // Leave open editors and their drafts in place when a widget is tapped.
            if (navigator.canPop()) return;

            final session = ref.read(profileSessionProvider);
            if (session is! ActiveProfileReadySessionState) return;
            if (companyId != null && companyId != session.activeProfile.id) {
              final target = session.availableProfiles
                  .where((workspace) => workspace.id == companyId)
                  .firstOrNull;
              if (target == null) return;
              await ref
                  .read(profileSessionProvider.notifier)
                  .switchProfile(target);
            }
            if (!mounted) return;
            final company = ref.read(activeCompanyProvider);
            if (companyId != null && company.id != companyId) return;
            if (quickAdd &&
                company.isExpense &&
                navigator.mounted &&
                !navigator.canPop()) {
              await QuickAddTransactionSheet.show(navigator.context);
            }
            final moduleParam =
                uri.queryParameters['module'] ??
                (uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null);
            if (moduleParam != null) {
              final module = AppModule.fromName(moduleParam);
              if (module != null) {
                final company = ref.read(activeCompanyProvider);
                if (!company.isModuleEnabled(module)) {
                  if (kDebugMode) {
                    debugPrint(
                      'Deep link ignored: module ${module.name} is disabled',
                    );
                  }
                  return;
                }
              }
            }
          },
        );
      }
    });
  }

  @override
  void dispose() {
    _notificationSub?.cancel();
    _stopRecurringChecks();
    _lifecycleListener?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (kIsWeb) {
      ref.listen(authControllerProvider.select((state) => state.userId), (
        previous,
        next,
      ) {
        if (previous == null || previous == next) return;
        // Discard browser routes that still hold the old account's data.
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) {
            PayprApp.rootNavigatorKey.currentState?.popUntil(
              (route) => route.isFirst,
            );
          }
        });
      });
    }
    // Profiles load after the first frame; check again when the active workspace
    // becomes ready or the user switches companies.
    ref.listen(activeCompanyProvider, (previous, next) {
      if (previous?.id != next.id ||
          previous?.mode != next.mode ||
          previous?.isModuleEnabled(AppModule.recurring) !=
              next.isModuleEnabled(AppModule.recurring)) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _processRecurringIfDue();
        });
      }
    });
    // Keep native home screen widget synced with active company & business totals
    if (!kIsWeb) {
      ref.listen(widgetSyncProvider, (_, _) {});
      ref.listen(widgetEntryContextProvider, (_, _) {});
      ref.listen(widgetBackgroundPlanProvider, (_, _) {});
      ref.listen(notificationCoordinatorProvider, (_, _) {});
    }
    ref.listen(nextRecurringRunProvider, (_, _) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        _startRecurringChecks();
      }
    });
    // Keep data synchronized automatically each time the app opens or switches company
    ref.listen(autoSyncProvider, (_, _) {});

    final isIos = !kIsWeb && Platform.isIOS;
    final themeMode = ref.watch(appThemeModeProvider);

    if (isIos) {
      final isDark =
          themeMode == ThemeMode.dark ||
          (themeMode == ThemeMode.system &&
              MediaQuery.platformBrightnessOf(context) == Brightness.dark);
      final cupertinoTheme = isDark ? IosTheme.darkTheme : IosTheme.lightTheme;
      return CupertinoApp(
        navigatorKey: PayprApp.rootNavigatorKey,
        navigatorObservers: [widgetOnboardingRouteObserver],
        title: AppStrings.appName,
        debugShowCheckedModeBanner: false,
        theme: cupertinoTheme,
        builder: (context, child) => Theme(
          data:
              AndroidTheme.getTheme(
                brightness: isDark ? Brightness.dark : Brightness.light,
              ).copyWith(
                platform: TargetPlatform.iOS,
                cupertinoOverrideTheme: cupertinoTheme,
              ),
          child: AdaptiveViewport(child: child ?? const SizedBox.shrink()),
        ),
        home: const AppRootGate(),
      );
    }

    final deviceSchemes = ref.watch(effectiveDeviceColorSchemesProvider);
    return MaterialApp(
      navigatorKey: PayprApp.rootNavigatorKey,
      navigatorObservers: [widgetOnboardingRouteObserver],
      title: AppStrings.appName,
      debugShowCheckedModeBanner: false,
      theme: AndroidTheme.getLight(deviceSchemes?.light),
      darkTheme: AndroidTheme.getDark(deviceSchemes?.dark),
      themeMode: themeMode,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: AndroidTheme.systemBars(Theme.of(context).colorScheme),
        child: AdaptiveViewport(child: child ?? const SizedBox.shrink()),
      ),
      home: const AppRootGate(),
    );
  }
}
