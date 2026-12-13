import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/adaptive_page_entrance.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/adaptive_section_header.dart';
import '../../core/widgets/liquid_glass_card.dart';
import '../../data/models/notification_settings.dart';
import '../../domain/models/workspace_profile_header.dart';
import '../providers/company_providers.dart';
import '../providers/notification_providers.dart';
import '../providers/profile_session_controller.dart';
import '../providers/profile_session_state.dart';

class NotificationSettingsScreen extends ConsumerStatefulWidget {
  const NotificationSettingsScreen({super.key, this.initialWorkspaceId});

  final String? initialWorkspaceId;

  @override
  ConsumerState<NotificationSettingsScreen> createState() =>
      _NotificationSettingsScreenState();
}

class _NotificationSettingsScreenState
    extends ConsumerState<NotificationSettingsScreen> {
  String? _selectedWorkspaceId;
  bool _runningTest = false;

  static const _weekdayNames = <int, String>{
    DateTime.monday: 'Monday',
    DateTime.tuesday: 'Tuesday',
    DateTime.wednesday: 'Wednesday',
    DateTime.thursday: 'Thursday',
    DateTime.friday: 'Friday',
    DateTime.saturday: 'Saturday',
    DateTime.sunday: 'Sunday',
  };

  Future<void> _testNotification(bool scheduled) async {
    setState(() => _runningTest = true);
    try {
      await ref
          .read(notificationServiceProvider)
          .testNotification(scheduled: scheduled);
    } finally {
      if (mounted) {
        setState(() => _runningTest = false);
        ref.invalidate(notificationDiagnosticsProvider);
      }
    }
  }

  Widget _diagnostics(BuildContext context) {
    final diagnostics = ref.watch(notificationDiagnosticsProvider);
    return diagnostics.when(
      loading: () => const Center(child: CircularProgressIndicator.adaptive()),
      error: (_, _) => AdaptiveButton(
        type: AdaptiveButtonType.secondary,
        onPressed: () => ref.invalidate(notificationDiagnosticsProvider),
        child: const Text('Retry notification diagnostics'),
      ),
      data: (data) {
        final localizations = MaterialLocalizations.of(context);
        String timestamp(DateTime? at, String fallback) => at == null
            ? fallback
            : '${localizations.formatShortDate(at)} · ${TimeOfDay.fromDateTime(at).format(context)}';
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              title: const Text('Notification permission'),
              subtitle: Text(data.enabled ? 'Allowed' : 'Blocked'),
            ),
            ListTile(
              title: const Text('Scheduling mode'),
              subtitle: Text(data.mode),
            ),
            ListTile(
              title: const Text('Device timezone'),
              subtitle: Text(data.timezone),
            ),
            if (data.background case final background?)
              ListTile(
                title: const Text('Background power'),
                subtitle: Text(background),
                onTap: () => ref
                    .read(notificationServiceProvider)
                    .openAndroidPowerSettings(),
              ),
            ListTile(
              title: const Text('Next scheduled notification'),
              subtitle: Text(timestamp(data.next, 'None reported')),
            ),
            ListTile(
              title: const Text('Pending notifications'),
              subtitle: Text('${data.count}'),
            ),
            ListTile(
              title: const Text('Last execution'),
              subtitle: Text(
                data.last == null
                    ? 'No delivery status recorded'
                    : '${data.last} · ${timestamp(data.lastAt, '')}',
              ),
            ),
            if (data.blockedChannels.isNotEmpty)
              ListTile(
                title: const Text('Blocked Android channels'),
                subtitle: Text(data.blockedChannels.join(', ')),
              ),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  AdaptiveButton(
                    type: AdaptiveButtonType.secondary,
                    onPressed: !data.enabled || _runningTest
                        ? null
                        : () => _testNotification(false),
                    child: const Text('Send test now'),
                  ),
                  AdaptiveButton(
                    type: AdaptiveButtonType.secondary,
                    onPressed: !data.enabled || _runningTest
                        ? null
                        : () => _testNotification(true),
                    child: const Text('Schedule one-minute test'),
                  ),
                  AdaptiveButton(
                    type: AdaptiveButtonType.text,
                    onPressed: () =>
                        ref.invalidate(notificationDiagnosticsProvider),
                    child: const Text('Refresh status'),
                  ),
                  if (data.mode == 'Inexact')
                    AdaptiveButton(
                      type: AdaptiveButtonType.secondary,
                      onPressed: () => ref
                          .read(notificationServiceProvider)
                          .requestExactAlarmAccess(),
                      child: const Text('Allow exact alarms'),
                    ),
                  if ((data.mode == 'Inexact' ||
                          data.mode.startsWith('Exact')) &&
                      (!data.enabled || data.blockedChannels.isNotEmpty))
                    AdaptiveButton(
                      type: AdaptiveButtonType.secondary,
                      onPressed: () => ref
                          .read(notificationServiceProvider)
                          .openAndroidNotificationSettings(),
                      child: const Text('Open system notification settings'),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final isDark =
        Theme.of(context).brightness == Brightness.dark ||
        CupertinoTheme.of(context).brightness == Brightness.dark;
    final activeCompany = ref.watch(activeCompanyProvider);
    final session = ref.watch(profileSessionProvider);
    final workspaces = session is ActiveProfileReadySessionState
        ? session.availableProfiles
        : const <WorkspaceProfileHeader>[];

    final workspaceId =
        _selectedWorkspaceId ?? widget.initialWorkspaceId ?? activeCompany.id;
    final selectedHeader = workspaces
        .where((w) => w.id == workspaceId)
        .firstOrNull;
    final isExpense = selectedHeader != null
        ? selectedHeader.type == ProfileType.expense
        : activeCompany.isExpense;

    final settingsAsync = ref.watch(notificationSettingsProvider(workspaceId));
    final permissionAsync = ref.watch(notificationPermissionProvider);
    final needsExactAlarmAccess =
        kReleaseMode &&
        ref.watch(notificationExactAlarmAccessProvider).value == false;

    return AdaptiveScaffold(
      title: 'Notifications',
      body: AdaptivePageEntrance(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 700),
            child: settingsAsync.when(
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(32),
                  child: CircularProgressIndicator.adaptive(),
                ),
              ),
              error: (err, _) => Center(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text('Could not load notification settings: $err'),
                ),
              ),
              data: (settings) {
                final hasPermission = permissionAsync.value ?? true;
                return ListView(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 16,
                  ),
                  children: [
                    if (!hasPermission) ...[
                      _PermissionBanner(
                        isIos: isIos,
                        onEnable: () async {
                          final granted = await ref
                              .read(notificationServiceProvider)
                              .requestPermission();
                          ref.invalidate(notificationPermissionProvider);
                          if (granted && mounted) {
                            ref.invalidate(notificationCoordinatorProvider);
                            if (!kReleaseMode) {
                              ref.invalidate(notificationDiagnosticsProvider);
                            }
                          }
                        },
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (hasPermission && needsExactAlarmAccess) ...[
                      AdaptiveButton(
                        type: AdaptiveButtonType.secondary,
                        onPressed: () => ref
                            .read(notificationServiceProvider)
                            .requestExactAlarmAccess(),
                        child: const Text('Allow exact alarms'),
                      ),
                      const SizedBox(height: 16),
                    ],
                    if (workspaces.length > 1) ...[
                      const AdaptiveSectionHeader(title: 'WORKSPACE'),
                      const SizedBox(height: 8),
                      _card(
                        context,
                        isDark: isDark,
                        isIos: isIos,
                        children: [
                          ListTile(
                            leading: Icon(
                              isIos
                                  ? CupertinoIcons.briefcase
                                  : Icons.workspaces_outlined,
                            ),
                            title: const Text('Configure for workspace'),
                            subtitle: Text(
                              selectedHeader?.name ?? activeCompany.name,
                            ),
                            trailing: DropdownButton<String>(
                              value: workspaceId,
                              underline: const SizedBox.shrink(),
                              items: [
                                for (final w in workspaces)
                                  DropdownMenuItem(
                                    value: w.id,
                                    child: Text(w.name),
                                  ),
                              ],
                              onChanged: (next) {
                                if (next != null) {
                                  setState(() => _selectedWorkspaceId = next);
                                }
                              },
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 24),
                    ],
                    const AdaptiveSectionHeader(title: 'GENERAL'),
                    const SizedBox(height: 8),
                    _card(
                      context,
                      isDark: isDark,
                      isIos: isIos,
                      children: [
                        SwitchListTile.adaptive(
                          title: const Text('Enable notifications'),
                          subtitle: const Text(
                            'Manage local reminders and alerts for this workspace',
                          ),
                          value: settings.enabled,
                          onChanged: (value) => _save(
                            workspaceId,
                            settings.copyWith(enabled: value),
                          ),
                        ),
                        const Divider(height: 1),
                        SwitchListTile.adaptive(
                          title: const Text('Hide sensitive amounts'),
                          subtitle: const Text(
                            'Omit currency figures from notification previews',
                          ),
                          value: settings.hideSensitiveAmounts,
                          onChanged: settings.enabled
                              ? (value) => _save(
                                  workspaceId,
                                  settings.copyWith(
                                    hideSensitiveAmounts: value,
                                  ),
                                )
                              : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 24),
                    const AdaptiveSectionHeader(title: 'REMINDERS & ALERTS'),
                    const SizedBox(height: 8),
                    _card(
                      context,
                      isDark: isDark,
                      isIos: isIos,
                      children: [
                        if (isExpense) ...[
                          SwitchListTile.adaptive(
                            title: const Text('Daily expense reminder'),
                            subtitle: const Text(
                              'Remind only when no expense is logged that day',
                            ),
                            value: settings.dailyReminderEnabled,
                            onChanged: settings.enabled
                                ? (value) => _save(
                                    workspaceId,
                                    settings.copyWith(
                                      dailyReminderEnabled: value,
                                    ),
                                  )
                                : null,
                          ),
                          if (settings.dailyReminderEnabled)
                            _timeTile(
                              context,
                              isIos: isIos,
                              enabled: settings.enabled,
                              title: 'Daily reminder time',
                              time: settings.dailyReminderTime,
                              onPicked: (t) => _save(
                                workspaceId,
                                settings.copyWith(
                                  dailyReminderHour: t.hour,
                                  dailyReminderMinute: t.minute,
                                ),
                              ),
                            ),
                          const Divider(height: 1),
                          SwitchListTile.adaptive(
                            title: const Text('Budget threshold alerts'),
                            subtitle: Text(
                              'Alert at ${settings.budgetWarningThresholdPercent}% and 100% of budget',
                            ),
                            value: settings.budgetAlertsEnabled,
                            onChanged: settings.enabled
                                ? (value) => _save(
                                    workspaceId,
                                    settings.copyWith(
                                      budgetAlertsEnabled: value,
                                    ),
                                  )
                                : null,
                          ),
                          if (settings.budgetAlertsEnabled)
                            ListTile(
                              enabled: settings.enabled,
                              title: const Text('Warning threshold'),
                              trailing: DropdownButton<int>(
                                value: settings.budgetWarningThresholdPercent,
                                underline: const SizedBox.shrink(),
                                items: const [
                                  DropdownMenuItem(
                                    value: 75,
                                    child: Text('75%'),
                                  ),
                                  DropdownMenuItem(
                                    value: 80,
                                    child: Text('80%'),
                                  ),
                                  DropdownMenuItem(
                                    value: 90,
                                    child: Text('90%'),
                                  ),
                                ],
                                onChanged: settings.enabled
                                    ? (val) {
                                        if (val != null) {
                                          _save(
                                            workspaceId,
                                            settings.copyWith(
                                              budgetWarningThresholdPercent:
                                                  val,
                                            ),
                                          );
                                        }
                                      }
                                    : null,
                              ),
                            ),
                          const Divider(height: 1),
                          SwitchListTile.adaptive(
                            title: const Text(
                              'Recurring transaction reminders',
                            ),
                            subtitle: const Text(
                              'Notify at each recurring transaction?s scheduled time',
                            ),
                            value: settings.recurringRemindersEnabled,
                            onChanged: settings.enabled
                                ? (value) => _save(
                                    workspaceId,
                                    settings.copyWith(
                                      recurringRemindersEnabled: value,
                                    ),
                                  )
                                : null,
                          ),
                        ] else ...[
                          SwitchListTile.adaptive(
                            title: const Text(
                              'Receivable & payable due reminders',
                            ),
                            subtitle: const Text(
                              'Notify when open invoices or bills reach their due date',
                            ),
                            value: settings.ledgerDueRemindersEnabled,
                            onChanged: settings.enabled
                                ? (value) => _save(
                                    workspaceId,
                                    settings.copyWith(
                                      ledgerDueRemindersEnabled: value,
                                    ),
                                  )
                                : null,
                          ),
                          if (settings.ledgerDueRemindersEnabled)
                            _timeTile(
                              context,
                              isIos: isIos,
                              enabled: settings.enabled,
                              title: 'Due-date reminder time',
                              time: settings.ledgerDueReminderTime,
                              onPicked: (t) => _save(
                                workspaceId,
                                settings.copyWith(
                                  ledgerDueReminderHour: t.hour,
                                  ledgerDueReminderMinute: t.minute,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                    const SizedBox(height: 24),
                    const AdaptiveSectionHeader(title: 'FINANCIAL SUMMARIES'),
                    const SizedBox(height: 8),
                    _card(
                      context,
                      isDark: isDark,
                      isIos: isIos,
                      children: [
                        SwitchListTile.adaptive(
                          title: const Text('Weekly summary'),
                          subtitle: const Text(
                            'Totals, top categories, and week-over-week comparison',
                          ),
                          value: settings.weeklySummaryEnabled,
                          onChanged: settings.enabled
                              ? (value) => _save(
                                  workspaceId,
                                  settings.copyWith(
                                    weeklySummaryEnabled: value,
                                  ),
                                )
                              : null,
                        ),
                        if (settings.weeklySummaryEnabled) ...[
                          ListTile(
                            enabled: settings.enabled,
                            title: const Text('Weekly summary day'),
                            trailing: DropdownButton<int>(
                              value: settings.weeklySummaryWeekday,
                              underline: const SizedBox.shrink(),
                              items: [
                                for (final entry in _weekdayNames.entries)
                                  DropdownMenuItem(
                                    value: entry.key,
                                    child: Text(entry.value),
                                  ),
                              ],
                              onChanged: settings.enabled
                                  ? (val) {
                                      if (val != null) {
                                        _save(
                                          workspaceId,
                                          settings.copyWith(
                                            weeklySummaryWeekday: val,
                                          ),
                                        );
                                      }
                                    }
                                  : null,
                            ),
                          ),
                          _timeTile(
                            context,
                            isIos: isIos,
                            enabled: settings.enabled,
                            title: 'Weekly summary time',
                            time: settings.weeklySummaryTime,
                            onPicked: (t) => _save(
                              workspaceId,
                              settings.copyWith(
                                weeklySummaryHour: t.hour,
                                weeklySummaryMinute: t.minute,
                              ),
                            ),
                          ),
                        ],
                        const Divider(height: 1),
                        SwitchListTile.adaptive(
                          title: const Text('Monthly summary'),
                          subtitle: const Text(
                            'Monthly totals and comparison on the last day of each month',
                          ),
                          value: settings.monthlySummaryEnabled,
                          onChanged: settings.enabled
                              ? (value) => _save(
                                  workspaceId,
                                  settings.copyWith(
                                    monthlySummaryEnabled: value,
                                  ),
                                )
                              : null,
                        ),
                        if (settings.monthlySummaryEnabled)
                          _timeTile(
                            context,
                            isIos: isIos,
                            enabled: settings.enabled,
                            title: 'Monthly summary time',
                            time: settings.monthlySummaryTime,
                            onPicked: (time) => _save(
                              workspaceId,
                              settings.copyWith(
                                monthlySummaryHour: time.hour,
                                monthlySummaryMinute: time.minute,
                              ),
                            ),
                          ),
                      ],
                    ),
                    if (!kReleaseMode) ...[
                      const SizedBox(height: 24),
                      const AdaptiveSectionHeader(title: 'DIAGNOSTICS'),
                      _diagnostics(context),
                    ],
                    const SizedBox(height: 32),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _save(String workspaceId, NotificationSettings settings) =>
      updateWorkspaceNotificationSettings(
        ref: ref,
        workspaceId: workspaceId,
        settings: settings,
      );

  Widget _timeTile(
    BuildContext context, {
    required bool isIos,
    required bool enabled,
    required String title,
    required TimeOfDay time,
    required ValueChanged<TimeOfDay> onPicked,
  }) {
    final formatted = time.format(context);
    return ListTile(
      enabled: enabled,
      title: Text(title),
      trailing: Text(
        formatted,
        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
          color: Theme.of(context).colorScheme.primary,
          fontWeight: FontWeight.w600,
        ),
      ),
      onTap: !enabled
          ? null
          : () async {
              final picked = await _pickTime(
                context,
                isIos: isIos,
                initial: time,
              );
              if (picked != null) onPicked(picked);
            },
    );
  }

  Future<TimeOfDay?> _pickTime(
    BuildContext context, {
    required bool isIos,
    required TimeOfDay initial,
  }) async {
    if (!isIos) {
      return showTimePicker(context: context, initialTime: initial);
    }
    var selected = initial;
    return showCupertinoModalPopup<TimeOfDay>(
      context: context,
      builder: (ctx) => Container(
        height: 280,
        color: CupertinoTheme.of(ctx).scaffoldBackgroundColor,
        child: Column(
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                CupertinoButton(
                  onPressed: () => Navigator.of(ctx).pop(),
                  child: const Text('Cancel'),
                ),
                CupertinoButton(
                  onPressed: () => Navigator.of(ctx).pop(selected),
                  child: const Text('Done'),
                ),
              ],
            ),
            Expanded(
              child: CupertinoDatePicker(
                mode: CupertinoDatePickerMode.time,
                initialDateTime: DateTime(
                  2026,
                  1,
                  1,
                  initial.hour,
                  initial.minute,
                ),
                onDateTimeChanged: (dt) {
                  selected = TimeOfDay(hour: dt.hour, minute: dt.minute);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _card(
    BuildContext context, {
    required bool isDark,
    required bool isIos,
    required List<Widget> children,
  }) {
    if (isIos) {
      return LiquidGlassCard(
        padding: EdgeInsets.zero,
        borderRadius: 16,
        child: Material(
          type: MaterialType.transparency,
          child: Column(mainAxisSize: MainAxisSize.min, children: children),
        ),
      );
    }
    final colors = Theme.of(context).colorScheme;
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: isDark ? colors.surfaceContainer : colors.surfaceContainerLow,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      clipBehavior: Clip.antiAlias,
      child: Column(mainAxisSize: MainAxisSize.min, children: children),
    );
  }
}

class _PermissionBanner extends StatelessWidget {
  const _PermissionBanner({required this.isIos, required this.onEnable});

  final bool isIos;
  final VoidCallback onEnable;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: colors.errorContainer.withValues(alpha: 0.7),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: 12,
        children: [
          Row(
            spacing: 12,
            children: [
              Icon(
                isIos
                    ? CupertinoIcons.bell_slash
                    : Icons.notifications_off_outlined,
                color: colors.onErrorContainer,
              ),
              Expanded(
                child: Text(
                  'Notifications are turned off in system settings. Enable permission to receive reminders and alerts.',
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: colors.onErrorContainer,
                  ),
                ),
              ),
            ],
          ),
          AdaptiveButton(
            onPressed: onEnable,
            child: const Text('Enable Notifications'),
          ),
        ],
      ),
    );
  }
}
