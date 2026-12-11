import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/constants/typography.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../core/widgets/paypr_logo.dart';
import '../home/home_shell.dart';
import '../providers/auth_providers.dart';
import '../providers/guest_transfer_provider.dart';
import '../providers/profile_session_controller.dart';
import '../providers/profile_session_state.dart';
import 'first_use_setup_screen.dart';
import 'profile_onboarding_screen.dart';
import 'profile_selector_screen.dart';

/// Central reactive session gate that routes the application based on [ProfileSessionState].
///
/// Ensures strict adherence to the profile lifecycle:
/// 1. Unauthenticated -> welcome and authentication
/// 2. Loading -> Adaptive loading surface
/// 3. Zero profiles or an unfinished first-use workspace -> setup
/// 4. Multiple profiles -> ProfileSelectorScreen
/// 5. Active Profile ready -> HomeShell
/// 6. Revoked membership / Error -> Adaptive error state with Retry / Switch / Logout
class AppRootGate extends ConsumerWidget {
  const AppRootGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessionState = ref.watch(profileSessionProvider);

    if (sessionState is LoadingProfilesSessionState) {
      return _buildLoadingScreen(
        context,
        workspaceName: sessionState.syncingWorkspaceName,
      );
    }
    if (sessionState is SessionInitializingState) {
      return _buildLoadingScreen(context);
    }

    if (sessionState is UnauthenticatedSessionState) {
      return const PayprWelcomeScreen();
    }

    if (sessionState is OnboardingRequiredSessionState) {
      return FirstUseSetupScreen(
        key: ValueKey(sessionState.userId),
        userId: sessionState.userId,
      );
    }

    if (sessionState is ProfileSelectionRequiredSessionState) {
      return ProfileSelectorScreen(
        userId: sessionState.userId,
        profiles: sessionState.profiles,
      );
    }

    if (sessionState is ActiveProfileReadySessionState) {
      final transfer = ref.watch(guestTransferProvider);
      final transferController = ref.read(guestTransferProvider.notifier);
      if (transfer != null &&
          transferController.isPendingWorkspace(
            sessionState.activeProfile.id,
          )) {
        return AdaptiveScaffold(
          title: 'Guest data transfer',
          body: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 360),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Text(
                        transfer.failed
                            ? 'Transfer paused'
                            : 'Syncing your guest workspaces',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 12),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          '${transfer.completed} of ${transfer.total} workspaces synced. '
                          'Your guest data is saved on this device.',
                        ),
                      ),
                      const SizedBox(height: 20),
                      if (transfer.failed)
                        AdaptiveButton(
                          onPressed: transferController.resume,
                          child: const Text('Retry transfer'),
                        )
                      else if (AdaptiveThemeHelper.isIos(context))
                        const CupertinoActivityIndicator()
                      else
                        const LinearProgressIndicator(),
                      if (sessionState.availableProfiles.length > 1) ...[
                        const SizedBox(height: 12),
                        AdaptiveButton(
                          type: AdaptiveButtonType.secondary,
                          onPressed: ref
                              .read(profileSessionProvider.notifier)
                              .showProfileSelector,
                          child: const Text('Choose another workspace'),
                        ),
                      ],
                      if (transfer.failed) ...[
                        const SizedBox(height: 12),
                        AdaptiveButton(
                          type: AdaptiveButtonType.secondary,
                          onPressed: ref
                              .read(authControllerProvider.notifier)
                              .logout,
                          child: const Text('Sign out'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        );
      }
      if (sessionState.activeProfile.isExpense &&
          ref.watch(pendingFirstUseWorkspaceProvider(sessionState.userId)) ==
              sessionState.activeProfile.id) {
        return FirstUseSetupScreen(
          key: ValueKey(sessionState.userId),
          userId: sessionState.userId,
          workspace: sessionState.activeProfile,
        );
      }
      if (kReleaseMode && sessionState.activeProfile.isLedger) {
        return AdaptiveScaffold(
          title: 'Ledger · Coming Soon',
          body: Center(
            child: AdaptiveButton(
              child: const Text('Open or create an Expense workspace'),
              onPressed: () {
                final expense = sessionState.availableProfiles
                    .where((workspace) => workspace.isExpense)
                    .firstOrNull;
                if (expense != null) {
                  ref
                      .read(profileSessionProvider.notifier)
                      .switchProfile(expense);
                } else {
                  Navigator.of(context).push(
                    createAdaptivePageRoute(
                      builder: (_) =>
                          ProfileOnboardingScreen(userId: sessionState.userId),
                    ),
                  );
                }
              },
            ),
          ),
        );
      }
      return HomeShell(
        key: ValueKey((sessionState.userId, sessionState.activeProfile.id)),
      );
    }

    if (sessionState is SessionErrorState) {
      return _buildErrorScreen(context, ref, sessionState);
    }

    return const PayprWelcomeScreen();
  }

  Widget _buildLoadingScreen(BuildContext context, {String? workspaceName}) {
    return Scaffold(
      backgroundColor: Theme.of(context).colorScheme.surface,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 320),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Center(child: PayprLogo(size: 72)),
                  if (workspaceName != null) ...[
                    const SizedBox(height: 24),
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        'Fetching your data…',
                        style: Theme.of(context).textTheme.titleLarge,
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Downloading $workspaceName for the first time on this device.',
                      style: Theme.of(context).textTheme.bodyMedium,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 20),
                    const LinearProgressIndicator(
                      minHeight: 6,
                      borderRadius: BorderRadius.all(Radius.circular(3)),
                      semanticsLabel: 'Workspace loading progress',
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorScreen(
    BuildContext context,
    WidgetRef ref,
    SessionErrorState errorState,
  ) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark =
        Theme.of(context).brightness == Brightness.dark ||
        CupertinoTheme.of(context).brightness == Brightness.dark;

    final isRevoked = errorState.message.toLowerCase().contains('revoked');

    final title = isRevoked ? 'Access Revoked' : 'Workspace Error';
    final description = isRevoked
        ? 'Your access to the active workspace has been revoked. Please choose an authorized workspace or sign in with another account.'
        : errorState.message;

    return AdaptiveScaffold(
      title: title,
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24.0),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: isIos
                  ? LiquidGlassCard(
                      borderRadius: 24,
                      padding: const EdgeInsets.all(24),
                      child: _buildErrorContent(
                        context,
                        ref,
                        title,
                        description,
                        isRevoked,
                        isDark,
                      ),
                    )
                  : Card(
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(24),
                        side: BorderSide(
                          color: Theme.of(
                            context,
                          ).colorScheme.outlineVariant.withValues(alpha: 0.4),
                        ),
                      ),
                      color: Theme.of(context).colorScheme.surfaceContainerLow,
                      child: Padding(
                        padding: const EdgeInsets.all(24.0),
                        child: _buildErrorContent(
                          context,
                          ref,
                          title,
                          description,
                          isRevoked,
                          isDark,
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildErrorContent(
    BuildContext context,
    WidgetRef ref,
    String title,
    String description,
    bool isRevoked,
    bool isDark,
  ) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            color: Colors.red.withValues(alpha: 0.12),
            shape: BoxShape.circle,
          ),
          child: const Icon(
            Icons.lock_outline_rounded,
            color: Colors.red,
            size: 32,
          ),
        ),
        const SizedBox(height: 20),
        Text(
          title,
          style: AppTypography.titleMedium.copyWith(
            fontWeight: FontWeight.bold,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 8),
        Text(
          description,
          style: AppTypography.bodySmall.copyWith(
            color: isDark ? Colors.white70 : Colors.black54,
          ),
          textAlign: TextAlign.center,
        ),
        const SizedBox(height: 32),
        AdaptiveButton(
          onPressed: () {
            ref.read(profileSessionProvider.notifier).retry();
          },
          isFullWidth: true,
          child: const Text('Retry'),
        ),
        const SizedBox(height: 12),
        AdaptiveButton(
          type: AdaptiveButtonType.secondary,
          isFullWidth: true,
          onPressed: () {
            ref.read(profileSessionProvider.notifier).showProfileSelector();
          },
          child: const Text('Choose Another Workspace'),
        ),
        const SizedBox(height: 12),
        AdaptiveButton(
          type: AdaptiveButtonType.destructive,
          isFullWidth: true,
          onPressed: () async {
            await ref.read(authControllerProvider.notifier).logout();
            ref.read(profileSessionProvider.notifier).logout();
          },
          child: const Text('Log Out'),
        ),
      ],
    );
  }
}
