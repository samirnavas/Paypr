import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/adaptive_page_route.dart';
import '../../core/widgets/adaptive_bottom_nav.dart';
import '../../core/widgets/adaptive_scaffold.dart';
import '../../core/widgets/spring_morphing_fab.dart';
import '../../data/models/sync_model.dart';
import '../../data/models/voucher_model.dart';
import '../ledger/ledger_workspace_views.dart';
import '../ledger/voucher_composer_screen.dart';
import '../ledger/chart_of_accounts_screen.dart';
import '../reports/reporting_hub_screen.dart';
import '../profile/profile_screen.dart';
import '../providers/company_providers.dart';
import '../providers/ledger_providers.dart';
import '../providers/sync_providers.dart';
import '../widgets/active_profile_indicator_pill.dart';
import '../widgets/account_header_button.dart';
import 'create_company_flow.dart';
import 'dashboard_sidebar_drawer.dart';
import '../ledger/ledger_home_view.dart';
import '../ledger/transaction_type_sheet.dart';
import '../ledger/manual_journal_screen.dart';
import 'widget_onboarding_gate.dart';
import 'party_list_tab.dart';
import 'add_party_dialog.dart';
import 'sync_settings_sheet.dart';

class DashboardTabNotifier extends Notifier<int> {
  @override
  int build() {
    ref.watch(activeCompanyIdProvider);
    return 0;
  }

  void setTab(int index) => state = index.clamp(0, 4);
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
  bool _fabExtended = true;
  late final PageController _pageController;
  ({int index, Object token})? _navTransition;

  @override
  void initState() {
    super.initState();
    final initialIndex = ref
        .read(dashboardTabProvider)
        .clamp(0, _labels.length - 1);
    _pageController = PageController(
      initialPage: initialIndex,
      keepPage: false,
    );
  }

  @override
  void dispose() {
    _pageController.dispose();
    super.dispose();
  }

  bool _handleScroll(UserScrollNotification notification) {
    if (notification.depth == 0 &&
        notification.metrics.axis == Axis.vertical &&
        notification.direction != ScrollDirection.idle) {
      final extended = notification.direction == ScrollDirection.forward;
      if (_fabExtended != extended) setState(() => _fabExtended = extended);
    }
    return false;
  }

  static const _labels = [
    'Home',
    'Transactions',
    'Entities',
    'Accounts',
    'Reports',
  ];
  static const _material = [
    Icons.home_outlined,
    Icons.receipt_long_outlined,
    Icons.people_outline,
    Icons.account_balance_outlined,
    Icons.assessment_outlined,
  ];
  static const _cupertino = [
    CupertinoIcons.home,
    CupertinoIcons.doc_text,
    CupertinoIcons.person_2,
    CupertinoIcons.chart_pie,
    CupertinoIcons.chart_bar,
  ];

  @override
  Widget build(BuildContext context) {
    if (ref.watch(userCompaniesProvider).isEmpty) {
      return const CreateCompanyFlow(isOnboarding: true);
    }

    ref.watch(autoSyncProvider);
    final sync = ref.watch(workspaceSyncStatusProvider);
    final companyId = ref.watch(activeCompanyIdProvider);
    final company = ref.watch(activeCompanyProvider);
    final selected = ref
        .watch(dashboardTabProvider)
        .clamp(0, _labels.length - 1);
    final isWide = MediaQuery.sizeOf(context).width >= 900;
    final searchingParties =
        selected == 2 &&
        (ref.watch(isPartySearchActiveProvider) ||
            ref.watch(partySearchQueryProvider).isNotEmpty);
    final isIos = AdaptiveThemeHelper.isIos(context);
    ref.listen(dashboardTabProvider, (previous, next) {
      final index = next.clamp(0, _labels.length - 1);
      if (_navTransition?.index == index) return;
      if (_pageController.hasClients &&
          (_navTransition != null || _pageController.page?.round() != index)) {
        _pageController.jumpToPage(index);
      }
    });

    void selectTab(int tab) {
      FocusManager.instance.primaryFocus?.unfocus();
      ref.read(partySearchQueryProvider.notifier).setQuery('');
      ref.read(isPartySearchActiveProvider.notifier).setActive(false);
      HapticFeedback.selectionClick();
      setState(() => _fabExtended = true);
      ref.read(dashboardTabProvider.notifier).setTab(tab);
    }

    Future<void> slideToTab(int tab) async {
      final target = tab.clamp(0, _labels.length - 1);
      if (target == selected) return;
      if (!_pageController.hasClients ||
          MediaQuery.disableAnimationsOf(context)) {
        selectTab(target);
        return;
      }

      final transition = (index: target, token: Object());
      _navTransition = transition;
      selectTab(target);
      try {
        await _pageController.animateToPage(
          target,
          duration: AppMotion.selection,
          curve: Curves.easeOutCubic,
        );
      } finally {
        if (mounted && _navTransition == transition) {
          setState(() => _navTransition = null);
        }
      }
    }

    final screens = <Widget>[
      LedgerHomeView(
        key: ValueKey((companyId, 0)),
        onSelectTab: slideToTab,
        onViewTransactions: () => Navigator.of(context).push(
          createAdaptivePageRoute(
            builder: (_) => const LedgerTransactionsView(isStandalone: true),
          ),
        ),
      ),
      LedgerTransactionsView(key: ValueKey((companyId, 1))),
      PartyListTab(key: ValueKey((companyId, 2))),
      ChartOfAccountsScreen(key: ValueKey((companyId, 3)), embedded: true),
      ReportingHubScreen(key: ValueKey((companyId, 4)), embedded: true),
    ];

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
          slideToTab(0);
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
        floatingActionButton: company.isLedger && selected <= 2
            ? SpringMorphingFab(
                key: const Key('ledger_primary_fab'),
                isExtended:
                    _fabExtended &&
                    MediaQuery.textScalerOf(context).scale(14) <= 21,
                icon: Icons.add_rounded,
                label: selected == 2 ? 'Entity' : 'Add transaction',
                backgroundColor: Theme.of(context).colorScheme.primaryContainer,
                foregroundColor: Theme.of(
                  context,
                ).colorScheme.onPrimaryContainer,
                onPressed: () async {
                  if (selected == 2) {
                    showModalBottomSheet<String>(
                      context: context,
                      isScrollControlled: true,
                      useSafeArea: true,
                      backgroundColor: Colors.transparent,
                      builder: (_) => const AddPartyDialog(),
                    );
                    return;
                  }
                  final type = await showTransactionTypeSheet(context);
                  if (!context.mounted || type == null) return;
                  await Navigator.of(context).push(createAdaptivePageRoute(
                    builder: (_) => type == VoucherType.journal
                        ? const ManualJournalScreen()
                        : VoucherComposerScreen(initialType: type),
                  ));
                },
              )
            : null,
        bottomNavigationBar: isWide
            ? null
            : AdaptiveBottomNav(
                currentIndex: selected,
                onTap: slideToTab,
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
          dashboardVisible:
              selected == 0 &&
              !_drawerOpen &&
              !searchingParties &&
              _navTransition == null,
          child: Row(
            children: [
              if (isWide)
                NavigationRail(
                  selectedIndex: selected,
                  onDestinationSelected: slideToTab,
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
                child: AbsorbPointer(
                  absorbing: _navTransition != null,
                  child: PageView(
                    controller: _pageController,
                    onPageChanged: (index) {
                      if (_navTransition != null) return;
                      final selectedIndex = ref
                          .read(dashboardTabProvider)
                          .clamp(0, _labels.length - 1);
                      if (index != selectedIndex) selectTab(index);
                    },
                    children: [
                      for (final screen in screens)
                        NotificationListener<UserScrollNotification>(
                          key: screen.key,
                          onNotification: _handleScroll,
                          child: screen,
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
