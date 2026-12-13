import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../theme/adaptive_theme.dart';
import 'adaptive_layout.dart';
import 'adaptive_sheet.dart';

class AdaptiveWorkspaceBody extends StatelessWidget {
  const AdaptiveWorkspaceBody({
    super.key,
    required this.content,
    required this.destinations,
    required this.iosItems,
    required this.selectedIndex,
    required this.onSelected,
    this.navigationMenuBuilder,
  });

  final Widget content;
  final List<NavigationDestination> destinations;
  final List<BottomNavigationBarItem> iosItems;
  final int selectedIndex;
  final ValueChanged<int> onSelected;
  final WidgetBuilder? navigationMenuBuilder;

  @override
  Widget build(BuildContext context) {
    final size = AdaptiveLayout.of(context);
    final isIos = AdaptiveThemeHelper.isIos(context);
    final railBackground = Theme.of(context).brightness == Brightness.light
        ? Colors.transparent
        : null;
    final extended =
        MediaQuery.sizeOf(context).width >= AdaptiveLayout.expandedRail;
    final menuBuilder = navigationMenuBuilder;
    final menu = menuBuilder == null
        ? null
        : Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _WorkspaceMenu(builder: menuBuilder),
          );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (size != AdaptiveWidth.compact)
          SafeArea(
            top: false,
            right: false,
            child: isIos
                ? _cupertinoSidebar(context, menu, railBackground)
                : NavigationRail(
                    backgroundColor: railBackground,
                    minWidth: 72,
                    extended: extended,
                    labelType: extended
                        ? NavigationRailLabelType.none
                        : NavigationRailLabelType.selected,
                    minExtendedWidth: 174,
                    scrollable: true,
                    groupAlignment: 1,
                    trailingAtBottom: true,
                    trailing: menu,
                    selectedIndex: selectedIndex,
                    onDestinationSelected: onSelected,
                    destinations: [
                      for (final destination in destinations)
                        NavigationRailDestination(
                          icon: Tooltip(
                            message: destination.label,
                            excludeFromSemantics: true,
                            child: destination.icon,
                          ),
                          selectedIcon: destination.selectedIcon,
                          label: Text(destination.label),
                        ),
                    ],
                  ),
          ),
        if (size != AdaptiveWidth.compact) const VerticalDivider(width: 1),
        Expanded(key: const ValueKey('workspace-content'), child: content),
      ],
    );
  }

  Widget _cupertinoSidebar(
    BuildContext context,
    Widget? menu,
    Color? railBackground,
  ) {
    final colors = Theme.of(context).colorScheme;
    final showLabels =
        MediaQuery.sizeOf(context).width >= AdaptiveLayout.expandedRail;
    return SizedBox(
      width: showLabels ? 174 : 72,
      child: ColoredBox(
        color: railBackground ??
            CupertinoColors.systemGroupedBackground.resolveFrom(context),
        child: Column(
          children: [
            Expanded(
              child: CustomScrollView(
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.all(8),
                    sliver: SliverFillRemaining(
                      hasScrollBody: false,
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.end,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (index, item) in iosItems.indexed)
                            Semantics(
                              label: showLabels ? null : item.label,
                              selected: index == selectedIndex,
                              child: Tooltip(
                                message: item.label ?? '',
                                child: CupertinoButton(
                                  color: index == selectedIndex
                                      ? colors.primaryContainer
                                      : null,
                                  foregroundColor: index == selectedIndex
                                      ? colors.onPrimaryContainer
                                      : colors.onSurface,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  onPressed: () => onSelected(index),
                                  child: Row(
                                    mainAxisAlignment: showLabels
                                        ? MainAxisAlignment.start
                                        : MainAxisAlignment.center,
                                    children: [
                                      index == selectedIndex
                                          ? item.activeIcon
                                          : item.icon,
                                      if (showLabels) ...[
                                        const SizedBox(width: 8),
                                        Flexible(child: Text(item.label ?? '')),
                                      ],
                                    ],
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            ?menu,
          ],
        ),
      ),
    );
  }
}

class _WorkspaceMenu extends StatelessWidget {
  const _WorkspaceMenu({required this.builder});

  final WidgetBuilder builder;

  @override
  Widget build(BuildContext context) {
    void openMenu() => showAdaptiveSheet<void>(
      context: context,
      edge: AdaptiveSheetEdge.left,
      sideWidth: 336,
      builder: builder,
    );
    return AdaptiveThemeHelper.isIos(context)
        ? CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: openMenu,
            child: const Icon(
              CupertinoIcons.bars,
              semanticLabel: 'Open navigation',
            ),
          )
        : IconButton(
            tooltip: 'Open navigation',
            onPressed: openMenu,
            icon: const Icon(Icons.menu),
          );
  }
}
