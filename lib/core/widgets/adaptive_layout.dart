import 'dart:math' as math;

import 'package:flutter/material.dart';

enum AdaptiveWidth { compact, medium, expanded }

abstract final class AdaptiveLayout {
  static const medium = 600.0;
  static const expanded = 840.0;
  static const contentMax = 1200.0;
  static const expandedRail = 1100.0;
  static const formMax = 560.0;

  static AdaptiveWidth classify(double width) => switch (width) {
    < medium => AdaptiveWidth.compact,
    < expanded => AdaptiveWidth.medium,
    _ => AdaptiveWidth.expanded,
  };

  static AdaptiveWidth of(BuildContext context) =>
      classify(MediaQuery.sizeOf(context).width);

  static bool useRail(BuildContext context) =>
      of(context) != AdaptiveWidth.compact;

  static List<Rect> unobstructedRegions(MediaQueryData media) {
    return DisplayFeatureSubScreen.subScreensInBounds(
      Offset.zero & media.size,
      DisplayFeatureSubScreen.avoidBounds(media),
    ).toList();
  }
}

/// Keeps a single Navigator mounted as the window and display features change.
class AdaptiveViewport extends StatelessWidget {
  const AdaptiveViewport({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final regions = AdaptiveLayout.unobstructedRegions(media);
    final region = regions.reduce((a, b) {
      final aArea = a.width * a.height;
      final bArea = b.width * b.height;
      if (aArea == bArea && Directionality.of(context) == TextDirection.rtl) {
        return a.left >= b.left ? a : b;
      }
      return aArea >= bArea ? a : b;
    });
    return ColoredBox(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          region.left,
          region.top,
          media.size.width - region.right,
          media.size.height - region.bottom,
        ),
        child: MediaQuery(
          data: media.removeDisplayFeatures(region).copyWith(size: region.size),
          child: child,
        ),
      ),
    );
  }
}

/// Opt-in reflow for an existing list and its detail surface.
class AdaptiveListDetail extends StatelessWidget {
  const AdaptiveListDetail({
    super.key,
    required this.list,
    required this.detail,
  });

  final Widget list;
  final Widget detail;

  static bool isSplit(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_ListDetailScope>()?.split ??
      false;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = math.min(constraints.maxWidth, AdaptiveLayout.contentMax);
      final split =
          width >= AdaptiveLayout.expanded ||
          (width >= 640 &&
              AdaptiveLayout.of(context) == AdaptiveWidth.expanded);
      final listWidth = split
          ? (width * .46).clamp(340.0, 560.0)
          : math.min(width, 760.0);
      return Center(
        child: SizedBox(
          width: width,
          height: double.infinity,
          child: _ListDetailScope(
            split: split,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    SizedBox(width: listWidth, child: list),
                    if (split) ...[
                      const VerticalDivider(width: 1),
                      const Spacer(),
                    ],
                  ],
                ),
                PositionedDirectional(
                  end: 0,
                  top: 0,
                  bottom: 0,
                  width: split ? width - listWidth - 1 : 400,
                  child: Offstage(
                    offstage: !split,
                    child: ExcludeFocus(
                      excluding: !split,
                      child: TickerMode(
                        enabled: split,
                        child: ColoredBox(
                          color: Theme.of(context).colorScheme.surface,
                          child: detail,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}

class _ListDetailScope extends InheritedWidget {
  const _ListDetailScope({required this.split, required super.child});
  final bool split;

  @override
  bool updateShouldNotify(_ListDetailScope oldWidget) =>
      split != oldWidget.split;
}

/// Places existing sections side by side when they fit, with natural heights.
class AdaptiveCardGrid extends StatelessWidget {
  const AdaptiveCardGrid({
    super.key,
    required this.children,
    this.minCardWidth = 300,
    this.spacing = 16,
    this.maxColumns = 3,
  });

  final List<Widget> children;
  final double minCardWidth;
  final double spacing;
  final int maxColumns;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      final columns = ((width + spacing) / (minCardWidth + spacing))
          .floor()
          .clamp(1, maxColumns);
      final cardWidth = (width - (columns - 1) * spacing) / columns;
      return Wrap(
        spacing: spacing,
        runSpacing: spacing,
        children: [
          for (final child in children)
            SizedBox(key: child.key, width: cardWidth, child: child),
        ],
      );
    },
  );
}

class AdaptiveContentWidth extends StatelessWidget {
  const AdaptiveContentWidth({
    super.key,
    required this.child,
    this.maxWidth = AdaptiveLayout.contentMax,
  });

  final Widget child;
  final double maxWidth;

  @override
  Widget build(BuildContext context) => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: SizedBox(width: double.infinity, child: child),
    ),
  );
}

/// A supporting panel beside an existing form. The form stays in the same slot.
class AdaptiveFormLayout extends StatelessWidget {
  const AdaptiveFormLayout({
    super.key,
    required this.form,
    required this.supporting,
    this.formWidth = AdaptiveLayout.formMax,
  });

  final Widget form;
  final Widget supporting;
  final double formWidth;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final split = constraints.maxWidth >= AdaptiveLayout.expanded;
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (split)
            Flexible(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: supporting,
              ),
            ),
          if (split) const SizedBox(width: 24),
          Flexible(
            key: const ValueKey('form'),
            child: AdaptiveContentWidth(maxWidth: formWidth, child: form),
          ),
        ],
      );
    },
  );
}
