import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_bottom_nav.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../data/models/sync_model.dart';
import '../../data/models/voucher_model.dart';
import '../ledger/ledger_workspace_views.dart';
import '../ledger/voucher_composer_screen.dart';
import '../settings/settings_screen.dart';
import '../profile/profile_screen.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/sync_providers.dart';
import '../widgets/active_profile_indicator_pill.dart';
import '../widgets/account_header_button.dart';
import 'create_company_flow.dart';
import 'dashboard_sidebar_drawer.dart';
import '../ledger/ledger_home_view.dart';
import 'widget_onboarding_gate.dart';
import 'party_list_tab.dart';
import 'sync_settings_sheet.dart';

class DashboardTabNotifier extends Notifier<int> {
  @override
  int build() {
    ref.watch(activeCompanyIdProvider);
    return 0;
  }

  void setTab(int index) => state = index.clamp(0, 3);
}

final dashboardTabProvider = NotifierProvider<DashboardTabNotifier, int>(
  DashboardTabNotifier.new,
);

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  final _scaffoldKey = GlobalKey<ScaffoldState>();
  bool _drawerOpen = false;

  static const _labels = ['Home', 'Debtors', 'Creditors', 'Settings'];
  static const _material = [
    Icons.home_outlined,
    Icons.call_received,
    Icons.call_made,
    Icons.settings_outlined,
  ];
  static const _cupertino = [
    CupertinoIcons.home,
    CupertinoIcons.arrow_down_left,
    CupertinoIcons.arrow_up_right,
    CupertinoIcons.settings,
  ];

  @override
  Widget build(BuildContext context) {
    if (ref.watch(userCompaniesProvider).isEmpty) {
      return const CreateCompanyFlow(isOnboarding: true);
    }

    ref.watch(autoSyncProvider);
    final sync = ref.watch(workspaceSyncStatusProvider);
    final companyId = ref.watch(activeCompanyIdProvider);
    final selected = ref
        .watch(dashboardTabProvider)
        .clamp(0, _labels.length - 1);
    final isWide = MediaQuery.sizeOf(context).width >= 900;
    final searchingParties =
        (selected == 1 || selected == 2) &&
        (ref.watch(isPartySearchActiveProvider) ||
            ref.watch(partySearchQueryProvider).isNotEmpty);
    final isIos = AdaptiveThemeHelper.isIos(context);
    void select(int tab) {
      FocusManager.instance.primaryFocus?.unfocus();
      ref.read(partySearchQueryProvider.notifier).setQuery('');
      ref.read(isPartySearchActiveProvider.notifier).setActive(false);
      HapticFeedback.selectionClick();
      ref.read(dashboardTabProvider.notifier).setTab(tab);
    }

    return PopScope(
      canPop: !_drawerOpen && selected == 0 && !searchingParties,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_scaffoldKey.currentState?.isDrawerOpen ?? false) {
          _scaffoldKey.currentState?.closeDrawer();
          return;
        }
        if (searchingParties) {
          FocusManager.instance.primaryFocus?.unfocus();
          ref.read(partySearchQueryProvider.notifier).setQuery('');
          ref.read(isPartySearchActiveProvider.notifier).setActive(false);
        } else if (selected != 0) {
          select(0);
        }
      },
      child: AdaptiveScaffold(
        scaffoldKey: _scaffoldKey,
        drawer: DashboardSidebarDrawer(
          onOpenArchivedParties: () => showArchivedLedgerParties(context, ref),
        ),
        onDrawerChanged: (open) => setState(() => _drawerOpen = open),
        titleWidget: const Material(
          type: MaterialType.transparency,
          child: ActiveProfileIndicatorPill(),
        ),
        actions: [
          if (isIos)
            Semantics(
              label: sync == SyncStatus.error || sync == SyncStatus.partial
                  ? 'Sync needs attention. Open Sync & storage'
                  : 'Sync & storage',
              button: true,
              child: CupertinoButton(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                onPressed: () => SyncSettingsSheet.show(context),
                child: sync == SyncStatus.syncing
                    ? const CupertinoActivityIndicator(radius: 9)
                    : Icon(
                        sync == SyncStatus.error || sync == SyncStatus.partial
                            ? CupertinoIcons.exclamationmark_triangle
                            : CupertinoIcons.cloud_upload,
                        size: 22,
                      ),
              ),
            )
          else
            IconButton(
              tooltip: sync == SyncStatus.error || sync == SyncStatus.partial
                  ? 'Sync needs attention. Open Sync & storage'
                  : 'Sync & storage',
              onPressed: () => SyncSettingsSheet.show(context),
              icon: sync == SyncStatus.syncing
                  ? const SizedBox.square(
                      dimension: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : Icon(
                      sync == SyncStatus.error || sync == SyncStatus.partial
                          ? Icons.cloud_off_outlined
                          : Icons.cloud_sync_outlined,
                    ),
            ),
          AccountHeaderButton(
            onPressed: () {
              HapticFeedback.lightImpact();
              Navigator.of(context).push(
                createAdaptivePageRoute(
                  builder: (_) => const ProfileScreen(isStandalone: true),
                ),
              );
            },
          ),
        ],
        floatingActionButton: selected == 0
            ? FloatingActionButton(
                tooltip: 'New transaction',
                onPressed: () => Navigator.of(context).push(
                  createAdaptivePageRoute(
                    builder: (_) => const VoucherComposerScreen(
                      initialType: VoucherType.receipt,
                    ),
                  ),
                ),
                child: const Icon(Icons.add),
              )
            : null,
        bottomNavigationBar: isWide
            ? null
            : AdaptiveBottomNav(
                currentIndex: selected,
                onTap: select,
                destinations: [
                  for (var i = 0; i < _labels.length; i++)
                    NavigationDestination(
                      icon: Icon(_material[i]),
                      label: _labels[i],
                    ),
                ],
                iosItems: [
                  for (var i = 0; i < _labels.length; i++)
                    BottomNavigationBarItem(
                      icon: Icon(_cupertino[i]),
                      label: _labels[i],
                    ),
                ],
              ),
        body: WidgetOnboardingGate(
          dashboardVisible: selected == 0 && !_drawerOpen && !searchingParties,
          child: Row(
            children: [
              if (isWide)
                NavigationRail(
                  selectedIndex: selected,
                  onDestinationSelected: select,
                  labelType: NavigationRailLabelType.all,
                  destinations: [
                    for (var i = 0; i < _labels.length; i++)
                      NavigationRailDestination(
                        icon: Icon(_material[i]),
                        label: Text(_labels[i]),
                      ),
                  ],
                ),
              if (isWide) const VerticalDivider(width: 1),
              Expanded(
                child: KeyedSubtree(
                  key: ValueKey((companyId, selected)),
                  child: switch (selected) {
                    0 => LedgerHomeView(
                      onSelectTab: select,
                      onViewTransactions: () => Navigator.of(context).push(
                        createAdaptivePageRoute(
                          builder: (_) => const AdaptiveScaffold(
                            title: 'Transactions',
                            body: LedgerTransactionsView(),
                          ),
                        ),
                      ),
                    ),
                    1 => const PartyListTab(position: EntityPosition.debtor),
                    2 => const PartyListTab(position: EntityPosition.creditor),
                    _ => const SettingsScreen(embedded: true),
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
