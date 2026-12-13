import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme/adaptive_theme.dart';
import '../utils/adaptive_page_route.dart';
import 'adaptive_layout.dart';
import 'adaptive_confirm_dialog.dart';

enum AdaptiveSheetEdge { left, right }

Future<bool> confirmAdaptiveSheetDiscard(BuildContext context) async =>
    await showAdaptiveConfirmDialog(
      context: context,
      title: 'Discard unsaved changes?',
      message: 'If you leave now, your changes will be lost.',
      confirmLabel: 'Discard',
      cancelLabel: 'Keep editing',
      isDestructive: true,
    ) ==
    true;

/// Opens an existing screen in a contextual sheet when a rail is available.
Future<T?> openAdaptiveContextualPage<T>(
  BuildContext context, {
  required WidgetBuilder builder,
}) {
  if (!AdaptiveLayout.useRail(context)) {
    return Navigator.of(
      context,
    ).push(createAdaptivePageRoute<T>(builder: builder));
  }
  return showAdaptiveSheet<T>(
    context: context,
    builder: builder,
    isScrollControlled: true,
    resizable: true,
    sideWidth: 520,
  );
}

/// Shows the same content as a bottom or side sheet as the viewport changes.
Future<T?> showAdaptiveSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  AdaptiveSheetEdge edge = AdaptiveSheetEdge.right,
  bool resizable = false,
  bool fitSideToContent = false,
  double sideWidth = 480,
  Future<bool> Function()? confirmDismiss,
  bool isDismissible = true,
  bool enableDrag = true,
  bool useRootNavigator = false,
  bool isScrollControlled = false,
  bool useSafeArea = false,
  bool? showDragHandle,
  double? elevation,
  Color? backgroundColor,
  Color? barrierColor,
  ShapeBorder? shape,
}) {
  final navigator = Navigator.of(context, rootNavigator: useRootNavigator);
  return navigator.push(
    _AdaptiveSheetRoute<T>(
      builder: builder,
      themes: InheritedTheme.capture(from: context, to: navigator.context),
      edge: edge,
      resizable: resizable,
      fitSideToContent: fitSideToContent,
      sideWidth: sideWidth,
      confirmDismiss: confirmDismiss,
      barrierDismissible: isDismissible,
      enableDrag: enableDrag,
      useSafeArea: useSafeArea,
      isScrollControlled: isScrollControlled,
      showDragHandle: showDragHandle,
      elevation: elevation,
      backgroundColor: backgroundColor,
      barrierColor: barrierColor ?? Colors.black54,
      barrierLabel:
          Localizations.of<MaterialLocalizations>(
            context,
            MaterialLocalizations,
          )?.modalBarrierDismissLabel ??
          CupertinoLocalizations.of(context).modalBarrierDismissLabel,
      reducedMotion: MediaQuery.disableAnimationsOf(context),
      shape: shape,
    ),
  );
}

bool isAdaptiveSideSheet(BuildContext context) =>
    context.dependOnInheritedWidgetOfExactType<_SheetLayout>()?.side ?? false;

class _SheetLayout extends InheritedWidget {
  const _SheetLayout({required this.side, required super.child});

  final bool side;

  @override
  bool updateShouldNotify(_SheetLayout oldWidget) => side != oldWidget.side;
}

class _AdaptiveSheetRoute<T> extends PopupRoute<T> {
  _AdaptiveSheetRoute({
    required this.builder,
    required this.themes,
    required this.edge,
    required this.resizable,
    required this.fitSideToContent,
    required this.sideWidth,
    required this.confirmDismiss,
    required this.barrierDismissible,
    required this.enableDrag,
    required this.useSafeArea,
    required this.isScrollControlled,
    required this.showDragHandle,
    required this.elevation,
    required this.backgroundColor,
    required this.barrierColor,
    required this.barrierLabel,
    required this.reducedMotion,
    required this.shape,
  }) : super(traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop);

  final WidgetBuilder builder;
  final CapturedThemes themes;
  final AdaptiveSheetEdge edge;
  final bool resizable;
  final bool fitSideToContent;
  final double sideWidth;
  final Future<bool> Function()? confirmDismiss;
  final bool enableDrag;
  final bool useSafeArea;
  final bool isScrollControlled;
  final bool? showDragHandle;
  final double? elevation;
  final Color? backgroundColor;
  final ShapeBorder? shape;
  final bool reducedMotion;

  @override
  final bool barrierDismissible;
  @override
  final Color barrierColor;
  @override
  final String barrierLabel;
  @override
  Duration get transitionDuration =>
      reducedMotion ? Duration.zero : AppMotion.content;

  @override
  Widget buildModalBarrier() {
    if (barrierDismissible) return super.buildModalBarrier();

    // A protected editor uses its compact tap policy until it reflows to a side sheet.
    return Builder(
      builder: (context) => AnimatedModalBarrier(
        color: animation!.drive(
          ColorTween(
            begin: barrierColor.withValues(alpha: 0),
            end: offstage ? barrierColor.withValues(alpha: 0) : barrierColor,
          ).chain(CurveTween(curve: barrierCurve)),
        ),
        dismissible: AdaptiveLayout.useRail(context),
        semanticsLabel: barrierLabel,
      ),
    );
  }

  @override
  Widget buildPage(
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
  ) => themes.wrap(
    _SheetFrame<T>(
      route: this,
      animation: animation,
      sheetAnimation: controller!,
      content: Builder(builder: builder),
    ),
  );
}

class _SheetFrame<T> extends StatefulWidget {
  const _SheetFrame({
    required this.route,
    required this.animation,
    required this.sheetAnimation,
    required this.content,
  });

  final _AdaptiveSheetRoute<T> route;
  final Animation<double> animation;
  final AnimationController sheetAnimation;
  final Widget content;

  @override
  State<_SheetFrame<T>> createState() => _SheetFrameState<T>();
}

class _SheetFrameState<T> extends State<_SheetFrame<T>> {
  static const _sideHandleHeight = 44.0;

  final _contentKey = GlobalKey();
  double? _width;
  double _dragDistance = 0;
  bool _checkingDismissal = false;
  bool get _left => widget.route.edge == AdaptiveSheetEdge.left;

  void _requestClose() => Navigator.of(context).maybePop();

  Future<void> _confirmClose() async {
    final confirm = widget.route.confirmDismiss;
    if (_checkingDismissal || confirm == null) return;
    _checkingDismissal = true;
    try {
      if (await confirm() && mounted && widget.route.isCurrent) {
        Navigator.of(context).pop();
      }
    } finally {
      _checkingDismissal = false;
    }
  }

  void _finishDrag([double velocity = 0]) {
    final dismiss = _dragDistance >= 80 || velocity > 700;
    setState(() => _dragDistance = 0);
    if (dismiss) _requestClose();
  }

  @override
  Widget build(BuildContext context) {
    final route = widget.route;
    final media = MediaQuery.of(context);
    final side =
        AdaptiveLayout.classify(media.size.width) != AdaptiveWidth.compact;
    final ios = AdaptiveThemeHelper.isIos(context);
    final maxWidth = math.min(720.0, media.size.width - 72);
    double limitWidth(double value) =>
        value.clamp(320.0, math.max(320.0, maxWidth)).toDouble();
    final width = limitWidth(_width ?? route.sideWidth);
    final inward = _left ? 1.0 : -1.0;
    final colors = Theme.of(context).colorScheme;
    final animated = widget.animation.drive(
      CurveTween(curve: Curves.easeOutCubic),
    );

    final panel = BottomSheet(
      animationController: widget.sheetAnimation,
      onClosing: _requestClose,
      enableDrag: !side && route.enableDrag && route.confirmDismiss == null,
      showDragHandle: side || route.confirmDismiss != null
          ? false
          : route.showDragHandle,
      backgroundColor: side
          ? (ios
                ? CupertinoColors.systemGroupedBackground.resolveFrom(context)
                : colors.surfaceContainerLow)
          : route.backgroundColor,
      elevation: route.elevation,
      shape: side
          ? RoundedRectangleBorder(
              borderRadius: _left
                  ? const BorderRadius.horizontal(right: Radius.circular(24))
                  : const BorderRadius.horizontal(left: Radius.circular(24)),
            )
          : route.shape,
      clipBehavior: side ? Clip.antiAlias : null,
      constraints: const BoxConstraints(),
      builder: (context) => _SheetLayout(
        side: side,
        child: Column(
          mainAxisSize: side && !route.fitSideToContent
              ? MainAxisSize.max
              : MainAxisSize.min,
          children: [
            Flexible(
              key: const ValueKey('sheet-content'),
              fit: side && !route.fitSideToContent
                  ? FlexFit.tight
                  : FlexFit.loose,
              child: KeyedSubtree(key: _contentKey, child: widget.content),
            ),
            if (side)
              Semantics(
                label: 'Drag to dismiss panel',
                onDismiss: _requestClose,
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onHorizontalDragUpdate: (details) => setState(() {
                    _dragDistance =
                        (_dragDistance - inward * (details.primaryDelta ?? 0))
                            .clamp(0.0, width)
                            .toDouble();
                  }),
                  onHorizontalDragEnd: (details) =>
                      _finishDrag(-inward * (details.primaryVelocity ?? 0)),
                  onHorizontalDragCancel: _finishDrag,
                  child: const SizedBox(
                    width: double.infinity,
                    height: _sideHandleHeight,
                    child: Center(
                      child: SizedBox(width: 32, child: Divider(thickness: 3)),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );

    return PopScope<T>(
      canPop: route.confirmDismiss == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && route.confirmDismiss != null) _confirmClose();
      },
      child: CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.escape): _requestClose,
        },
        child: Focus(
          canRequestFocus: false,
          child: SafeArea(
            top: side || route.useSafeArea,
            left: side || route.useSafeArea,
            right: side || route.useSafeArea,
            bottom: side,
            child: AnimatedPadding(
              duration: AppMotion.duration(context, AppMotion.selection),
              padding: EdgeInsets.only(
                bottom: side ? media.viewInsets.bottom : 0,
              ),
              child: Builder(
                builder: (context) => MediaQuery.removeViewInsets(
                  context: context,
                  removeBottom: side,
                  child: Align(
                    alignment: side
                        ? (route.fitSideToContent
                              ? (_left
                                    ? Alignment.bottomLeft
                                    : Alignment.bottomRight)
                              : (_left
                                    ? Alignment.centerLeft
                                    : Alignment.centerRight))
                        : Alignment.bottomCenter,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: side
                            ? (route.fitSideToContent
                                  ? media.size.height * 0.85
                                  : double.infinity)
                            : (!route.isScrollControlled
                                  ? media.size.height * 9 / 16
                                  : double.infinity),
                      ),
                      child: SlideTransition(
                        position: animated.drive(
                          Tween(
                            begin: side
                                ? Offset(-inward, 0)
                                : const Offset(0, 1),
                            end: Offset.zero,
                          ),
                        ),
                        child: Transform.translate(
                          offset: Offset(side ? -inward * _dragDistance : 0, 0),
                          child: SizedBox(
                            width: side ? width : double.infinity,
                            child: Stack(
                              children: [
                                panel,
                                if (side && route.resizable)
                                  Positioned(
                                    left: _left ? null : 0,
                                    right: _left ? 0 : null,
                                    top: 0,
                                    bottom: _sideHandleHeight,
                                    width: 12,
                                    child: Semantics(
                                      label: 'Resize panel',
                                      onIncrease: () =>
                                          setState(() => _width = width + 32),
                                      onDecrease: () =>
                                          setState(() => _width = width - 32),
                                      child: MouseRegion(
                                        cursor:
                                            SystemMouseCursors.resizeLeftRight,
                                        child: GestureDetector(
                                          behavior: HitTestBehavior.opaque,
                                          onHorizontalDragUpdate: (details) =>
                                              setState(
                                                () => _width = limitWidth(
                                                  width +
                                                      inward *
                                                          (details.primaryDelta ??
                                                              0),
                                                ),
                                              ),
                                        ),
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
