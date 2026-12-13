import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../core/widgets/adaptive_sheet.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/draggable_modal_sheet.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../data/models/sync_model.dart';
import '../providers/auth_providers.dart';
import '../providers/company_providers.dart';
import '../providers/sync_providers.dart';
import '../widgets/adaptive_sync_indicator.dart';

class SyncSettingsSheet extends ConsumerWidget {
  final ScrollController scrollController;

  const SyncSettingsSheet({super.key, required this.scrollController});

  static Future<void> show(BuildContext context) {
    return showAdaptiveDraggableModal(
      context: context,
      edge: AdaptiveSheetEdge.left,
      initialChildSize: 0.65,
      minChildSize: 0.35,
      maxChildSize: 0.9,
      builder: (ctx, scrollCtrl) =>
          SyncSettingsSheet(scrollController: scrollCtrl),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (ref.watch(isGuestSessionProvider) ||
        !ref.watch(authControllerProvider).isAuthenticated) {
      return ListView(
        controller: scrollController,
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
        children: [
          Text('Storage', style: Theme.of(context).textTheme.titleLarge),
          const SizedBox(height: 12),
          const Text(
            'Your workspace is stored on this device. Sign in from My Accounts to back it up and sync across devices.',
          ),
        ],
      );
    }
    final isIos = AdaptiveThemeHelper.isIos(context);
    final activeCompany = ref.watch(activeCompanyProvider);
    final syncStatus = ref.watch(workspaceSyncStatusProvider);
    final pendingCountAsync = ref.watch(pendingSyncCountProvider);

    final pendingCount = pendingCountAsync.asData?.value;
    final pendingLabel = pendingCount != null
        ? '$pendingCount'
        : pendingCountAsync.hasError
        ? 'Unavailable'
        : 'Checking…';
    final syncing = ref.watch(syncControllerProvider) == SyncStatus.syncing;

    return ListView(
      controller: scrollController,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 12),
      children: [
        Wrap(
          spacing: 12,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              'Sync & storage',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const AdaptiveSyncIndicator(),
          ],
        ),
        const SizedBox(height: 12),
        Text(
          activeCompany.isCloudSyncEnabled
              ? 'Workspace records are stored on this device. Queued changes are waiting to sync.'
              : 'Workspace records are stored on this device. Cloud sync is off.',
        ),
        const SizedBox(height: 8),
        const Text(
          'A restorable backup requires a separate copy of your records.',
        ),
        const SizedBox(height: 16),
        if (isIos) ...[
          LiquidGlassCard(
            borderRadius: 16,
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Queued changes',
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      Text(
                        pendingLabel,
                        style: TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.bold,
                          color: CupertinoTheme.of(context).primaryColor,
                        ),
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'Cloud sync',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            Text(
                              'Sync workspace changes when you open Paypr.',
                              style: TextStyle(
                                fontSize: 12,
                                color: CupertinoColors.secondaryLabel,
                              ),
                            ),
                          ],
                        ),
                      ),
                      CupertinoSwitch(
                        value: activeCompany.isCloudSyncEnabled,
                        onChanged: (val) {
                          ref
                              .read(companyControllerProvider.notifier)
                              .updateCompanySettings(
                                companyId: activeCompany.id,
                                isCloudSyncEnabled: val,
                                isDropboxSyncEnabled: val
                                    ? false
                                    : activeCompany.isDropboxSyncEnabled,
                              );
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
        ] else ...[
          Card(
            elevation: 0,
            color: Theme.of(context).colorScheme.surfaceContainerLow,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text(
                        'Queued changes',
                        style: Theme.of(context).textTheme.bodyLarge,
                      ),
                      Chip(
                        label: Text(pendingLabel),
                        backgroundColor: Theme.of(
                          context,
                        ).colorScheme.primaryContainer,
                      ),
                    ],
                  ),
                  const Divider(height: 24),
                  SwitchListTile(
                    title: const Text('Cloud sync'),
                    subtitle: const Text(
                      'Sync workspace changes when you open Paypr.',
                    ),
                    value: activeCompany.isCloudSyncEnabled,
                    onChanged: (val) {
                      ref
                          .read(companyControllerProvider.notifier)
                          .updateCompanySettings(
                            companyId: activeCompany.id,
                            isCloudSyncEnabled: val,
                            isDropboxSyncEnabled: val
                                ? false
                                : activeCompany.isDropboxSyncEnabled,
                          );
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
        ],
        if (activeCompany.isCloudSyncEnabled) ...[
          if (syncStatus == SyncStatus.error ||
              syncStatus == SyncStatus.partial)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Text(
                ref.read(syncControllerProvider.notifier).workspaceIssue ??
                    "Check your connection and try again. Pending changes are saved on this device.",
              ),
            ),
          AdaptiveButton(
            isFullWidth: true,
            isLoading: syncing,
            onPressed: () async {
              await ref.read(syncControllerProvider.notifier).triggerSync();
            },
            child: Text(
              syncStatus == SyncStatus.error || syncStatus == SyncStatus.partial
                  ? 'Retry sync'
                  : 'Sync now',
            ),
          ),
        ],
      ],
    );
  }
}
