import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'auth_providers.dart';
import 'database_providers.dart';
import 'profile_session_controller.dart';
import 'profile_session_state.dart';

enum WorkspaceColor {
  primary('Primary'),
  secondary('Secondary'),
  tertiary('Tertiary'),
  inverse('Inverse');

  const WorkspaceColor(this.label);

  final String label;

  (Color background, Color foreground) resolve(ColorScheme scheme) =>
      switch (this) {
        primary => (scheme.primaryContainer, scheme.onPrimaryContainer),
        secondary => (scheme.secondaryContainer, scheme.onSecondaryContainer),
        tertiary => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
        inverse => (scheme.inverseSurface, scheme.onInverseSurface),
      };
}

enum WorkspaceProfileIcon {
  wallet('Wallet', Icons.account_balance_wallet_outlined),
  person('Person', Icons.person_outline_rounded),
  home('Home', Icons.home_outlined),
  savings('Savings', Icons.savings_outlined),
  bank('Bank', Icons.account_balance_outlined),
  business('Business', Icons.business_center_outlined),
  target('Target', Icons.track_changes_outlined),
  travel('Travel', Icons.explore_outlined);

  const WorkspaceProfileIcon(this.label, this.icon);

  final String label;
  final IconData icon;

  static WorkspaceProfileIcon? fromSavedValue(String value) =>
      values.asNameMap()[value] ??
      switch (value) {
        '💸' => wallet,
        '🌱' => savings,
        '🏠' => home,
        '☕' => person,
        '✨' => savings,
        '🎯' => target,
        '🌈' => person,
        '🧭' => travel,
        _ => null,
      };
}

typedef WorkspaceAppearance = ({
  WorkspaceColor color,
  WorkspaceProfileIcon? profileIcon,
});

String workspaceAppearanceKey(String userId, String workspaceId) =>
    'workspace_appearance.$userId.$workspaceId';

final workspaceAppearanceProvider = Provider.autoDispose
    .family<WorkspaceAppearance?, (String, String)>((ref, workspace) {
      final saved = ref
          .watch(sharedPreferencesProvider)
          ?.getStringList(workspaceAppearanceKey(workspace.$1, workspace.$2));
      if (saved == null || saved.length != 2) return null;
      final color = WorkspaceColor.values.asNameMap()[saved.first];
      if (color == null) return null;
      return (
        color: color,
        profileIcon: WorkspaceProfileIcon.fromSavedValue(saved.last),
      );
    });

final workspaceAppearanceForProfileProvider = Provider.autoDispose
    .family<WorkspaceAppearance?, String>((ref, workspaceId) {
      final sessionUserId = ref.watch(profileSessionProvider.select((session) {
        return switch (session) {
          ActiveProfileReadySessionState(:final userId) => userId,
          ProfileSelectionRequiredSessionState(:final userId) => userId,
          _ => null,
        };
      }));
      final userId = sessionUserId ?? ref.watch<String>(activeUserIdProvider);
      return ref.watch(workspaceAppearanceProvider((userId, workspaceId)));
    });
