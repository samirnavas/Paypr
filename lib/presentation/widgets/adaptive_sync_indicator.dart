import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../data/models/sync_model.dart';
import '../providers/auth_providers.dart';
import '../providers/company_providers.dart';
import '../providers/profile_session_controller.dart';
import '../providers/profile_session_state.dart';
import '../providers/sync_providers.dart';

class AdaptiveSyncIndicator extends ConsumerWidget {
  final VoidCallback? onTap;

  const AdaptiveSyncIndicator({super.key, this.onTap});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final guest = ref.watch(isGuestSessionProvider);
    final syncStatus = ref.watch(workspaceSyncStatusProvider);
    final pending = ref.watch(pendingSyncCountProvider);
    final pendingCount = pending.asData?.value ?? 0;
    final cloudEnabled = ref.watch(activeCompanyProvider).isCloudSyncEnabled;
    final offline = ref.watch(
      profileSessionProvider.select(
        (session) =>
            session is ActiveProfileReadySessionState && session.isOffline,
      ),
    );
    final needsAttention =
        syncStatus == SyncStatus.error || syncStatus == SyncStatus.partial;
    final statusText = switch ((cloudEnabled, offline, syncStatus)) {
      _ when guest => 'On this device',
      (false, _, _) => 'Cloud sync off',
      (_, true, _) => 'Offline',
      (_, _, SyncStatus.syncing || SyncStatus.error || SyncStatus.partial) =>
        syncStatus.label,
      _ when pendingCount > 0 => '$pendingCount pending',
      _ when pending.hasError => 'Queue unavailable',
      _ when pending.isLoading => 'Checking sync',
      _ => syncStatus.label,
    };
    final syncing =
        !guest && cloudEnabled && !offline && syncStatus == SyncStatus.syncing;

    if (isIos) {
      // iOS: Exclusively use LiquidGlassCard and Cupertino components
      return GestureDetector(
        onTap: onTap,
        child: LiquidGlassCard(
          borderRadius: 14,
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (syncing)
                const CupertinoActivityIndicator(radius: 6)
              else
                Icon(
                  needsAttention
                      ? CupertinoIcons.exclamationmark_triangle_fill
                      : pendingCount > 0
                      ? CupertinoIcons.arrow_2_circlepath_circle
                      : CupertinoIcons.cloud,
                  size: 14,
                  color: needsAttention
                      ? CupertinoColors.destructiveRed
                      : pendingCount > 0
                      ? CupertinoColors.activeOrange
                      : CupertinoColors.activeGreen,
                ),
              const SizedBox(width: 6),
              Text(
                statusText,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: CupertinoColors.label.resolveFrom(context),
                ),
              ),
            ],
          ),
        ),
      );
    }

    // Android/Desktop: Material Design 3 Expressive styling
    final colorScheme = Theme.of(context).colorScheme;
    final Color badgeBg = syncing
        ? colorScheme.primaryContainer
        : needsAttention
        ? colorScheme.errorContainer
        : pendingCount > 0
        ? colorScheme.tertiaryContainer
        : colorScheme.surfaceContainerHighest;

    final Color badgeFg = syncing
        ? colorScheme.onPrimaryContainer
        : needsAttention
        ? colorScheme.onErrorContainer
        : pendingCount > 0
        ? colorScheme.onTertiaryContainer
        : colorScheme.onSurfaceVariant;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(16),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: badgeBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: badgeFg.withValues(alpha: 0.2), width: 1),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (syncing)
              SizedBox(
                width: 12,
                height: 12,
                child: CircularProgressIndicator(
                  strokeWidth: 2,
                  color: badgeFg,
                ),
              )
            else
              Icon(
                needsAttention
                    ? Icons.warning_amber_rounded
                    : pendingCount > 0
                    ? Icons.cloud_upload_outlined
                    : Icons.cloud_outlined,
                size: 14,
                color: badgeFg,
              ),
            const SizedBox(width: 6),
            Text(
              statusText,
              style: TextStyle(
                fontSize: 12,
                fontWeight: FontWeight.bold,
                color: badgeFg,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
