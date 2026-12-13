import 'dart:math' as math;
import 'dart:ui' show lerpDouble;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/theme/adaptive_theme.dart';

enum _Feature { reports, wallets, budgets, automation }

extension on _Feature {
  String get title => switch (this) {
    _Feature.reports => 'Reports',
    _Feature.wallets => 'Wallets',
    _Feature.budgets => 'Budgets',
    _Feature.automation => 'Automation',
  };
}

class WelcomeFeatureCarousel extends StatefulWidget {
  const WelcomeFeatureCarousel({super.key});

  @override
  State<WelcomeFeatureCarousel> createState() => _WelcomeFeatureCarouselState();
}

class _WelcomeFeatureCarouselState extends State<WelcomeFeatureCarousel>
    with SingleTickerProviderStateMixin {
  static const _features = _Feature.values;
  static const _curve = Cubic(0.22, 1.0, 0.36, 1.0);
  static const _flipPoint = 0.48;

  static const _deckPoses = <({Offset offset, double angle, double scale})>[
    (offset: Offset.zero, angle: 0.0, scale: 1.0),
    (offset: Offset(4, 6), angle: 0.032, scale: 0.96),
    (offset: Offset(-4, 10), angle: -0.030, scale: 0.92),
    (offset: Offset(0, 14), angle: 0.012, scale: 0.88),
  ];

  late final _slide = AnimationController(
    vsync: this,
    lowerBound: -1,
    value: 0,
  );
  int _index = 0;
  int? _target;
  double _drag = 0;
  bool _settling = false;

  @override
  void dispose() {
    _slide.dispose();
    super.dispose();
  }

  int _wrap(int index) => index % _features.length;

  int get _readingDirection =>
      Directionality.of(context) == TextDirection.ltr ? 1 : -1;

  Duration get _duration => AppMotion.duration(context, AppMotion.layout);

  Future<void> _settle(int index, int direction, {Duration? overrideDuration}) async {
    if (_settling) return;
    final baseDuration = overrideDuration ?? _duration;
    if (baseDuration != Duration.zero) {
      final remaining = direction == 0
          ? _drag.abs().clamp(0.35, 1.0)
          : (1.0 - _drag.abs()).clamp(0.45, 1.0);
      setState(() {
        _settling = true;
        _target = index == _index ? null : index;
      });
      await _slide.animateTo(
        direction.toDouble(),
        duration: baseDuration * remaining,
        curve: _curve,
      );
      if (!mounted) return;
    }
    setState(() {
      _index = index;
      _target = null;
      _drag = 0;
      _settling = false;
      _slide.value = 0;
    });
  }

  Future<void> _select(int index) async {
    if (index == _index || _settling) return;
    final forward = _wrap(index - _index);
    final step = forward <= _features.length ~/ 2 ? 1 : -1;
    final steps = forward <= _features.length ~/ 2
        ? forward
        : _features.length - forward;
    if (_duration == Duration.zero || steps == 1) {
      await _settle(index, step);
      return;
    }
    final stepDuration = Duration(
      milliseconds: (_duration.inMilliseconds * 0.65).round(),
    );
    for (var i = 0; i < steps; i++) {
      if (!mounted) return;
      await _settle(_wrap(_index + step), step, overrideDuration: stepDuration);
    }
  }

  void _updateDrag(DragUpdateDetails details) {
    if (_settling) return;
    final width = (context.size?.width ?? 360) * 0.72;
    _drag = (_drag - details.delta.dx * _readingDirection / width).clamp(
      -1.0,
      1.0,
    );
    if (_duration != Duration.zero) _slide.value = _drag;
  }

  void _endDrag(DragEndDetails details) {
    if (_settling) return;
    final velocity = -(details.primaryVelocity ?? 0) * _readingDirection;
    final direction = _drag.abs() >= 0.16
        ? _drag.sign.toInt()
        : velocity.abs() >= 400
        ? velocity.sign.toInt()
        : 0;
    _settle(_wrap(_index + direction), direction);
  }

  ({Offset offset, double angle, double scale}) _lerpPose(
    int fromDepth,
    int toDepth,
    double t,
  ) {
    final a = _deckPoses[fromDepth];
    final b = _deckPoses[toDepth];
    return (
      offset: Offset.lerp(a.offset, b.offset, t)!,
      angle: lerpDouble(a.angle, b.angle, t)!,
      scale: lerpDouble(a.scale, b.scale, t)!,
    );
  }

  ({Offset offset, double angle, double scale, int zOrder}) _cardStateForDepth(
    int depth,
    double progress,
    double cardWidth,
  ) {
    if (progress == 0) {
      final pose = _deckPoses[depth];
      return (
        offset: pose.offset,
        angle: pose.angle,
        scale: pose.scale,
        zOrder: _features.length - depth,
      );
    }

    final distance = progress.abs().clamp(0.0, 1.0);
    final dir = progress >= 0 ? 1 : -1;
    final visualDir = dir * _readingDirection;
    final swingSign = -visualDir.toDouble();
    final swingX = cardWidth * 0.65;

    if (dir == 1) {
      // Swiping forward: top card swings out, flips behind, and tucks into the back.
      if (depth == 0) {
        if (distance <= _flipPoint) {
          final u = distance / _flipPoint;
          final arc = math.sin(u * math.pi / 2);
          return (
            offset: Offset(swingSign * swingX * arc, -10.0 * arc),
            angle: swingSign * 0.14 * arc,
            scale: lerpDouble(1.0, 0.94, arc)!,
            zOrder: 10,
          );
        }
        final u = (distance - _flipPoint) / (1.0 - _flipPoint);
        final ease = Curves.easeInOutCubic.transform(u);
        final backPose = _deckPoses[_features.length - 1];
        return (
          offset: Offset.lerp(
            Offset(swingSign * swingX, -10.0),
            backPose.offset,
            ease,
          )!,
          angle: lerpDouble(swingSign * 0.14, backPose.angle, ease)!,
          scale: lerpDouble(0.94, backPose.scale, ease)!,
          zOrder: 0,
        );
      }

      final pose = _lerpPose(
        depth,
        depth - 1,
        Curves.easeInOutCubic.transform(distance),
      );
      return (
        offset: pose.offset,
        angle: pose.angle,
        scale: pose.scale,
        zOrder: _features.length - depth + 1,
      );
    }

    // Swiping backward: top card follows the finger and tucks behind the incoming back card.
    if (depth == 0) {
      if (distance <= _flipPoint) {
        final u = distance / _flipPoint;
        final arc = math.sin(u * math.pi / 2);
        return (
          offset: Offset(swingSign * swingX * arc, -8.0 * arc),
          angle: swingSign * 0.14 * arc,
          scale: lerpDouble(1.0, 0.95, arc)!,
          zOrder: 10,
        );
      }
      final u = (distance - _flipPoint) / (1.0 - _flipPoint);
      final ease = Curves.easeInOutCubic.transform(u);
      final secondPose = _deckPoses[1];
      return (
        offset: Offset.lerp(
          Offset(swingSign * swingX, -8.0),
          secondPose.offset,
          ease,
        )!,
        angle: lerpDouble(swingSign * 0.14, secondPose.angle, ease)!,
        scale: lerpDouble(0.95, secondPose.scale, ease)!,
        zOrder: _features.length - 1,
      );
    }

    if (depth == _features.length - 1) {
      final backPose = _deckPoses[depth];
      final peekX = -swingSign * cardWidth * 0.30;
      if (distance <= _flipPoint) {
        final u = distance / _flipPoint;
        final arc = math.sin(u * math.pi / 2);
        return (
          offset: Offset.lerp(backPose.offset, Offset(peekX, 4.0), arc)!,
          angle: lerpDouble(backPose.angle, -swingSign * 0.06, arc)!,
          scale: lerpDouble(backPose.scale, 0.96, arc)!,
          zOrder: 1,
        );
      }
      final u = (distance - _flipPoint) / (1.0 - _flipPoint);
      final ease = Curves.easeInOutCubic.transform(u);
      final frontPose = _deckPoses[0];
      return (
        offset: Offset.lerp(Offset(peekX, 4.0), frontPose.offset, ease)!,
        angle: lerpDouble(-swingSign * 0.06, frontPose.angle, ease)!,
        scale: lerpDouble(0.96, frontPose.scale, ease)!,
        zOrder: 10,
      );
    }

    final pose = _lerpPose(
      depth,
      depth + 1,
      Curves.easeInOutCubic.transform(distance),
    );
    return (
      offset: pose.offset,
      angle: pose.angle,
      scale: pose.scale,
      zOrder: _features.length - depth - 1,
    );
  }

  @override
  Widget build(BuildContext context) {
    final isIos = AdaptiveThemeHelper.isIos(context);
    final shape = isIos
        ? const RoundedSuperellipseBorder(
            borderRadius: BorderRadius.all(Radius.circular(26)),
          )
        : const RoundedRectangleBorder(
            borderRadius: BorderRadius.all(Radius.circular(24)),
          );

    final cards = [
      for (final feature in _features)
        _FeatureCard(key: ValueKey(feature), feature: feature, shape: shape),
    ];

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 440),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onHorizontalDragUpdate: _updateDrag,
            onHorizontalDragEnd: _endDrag,
            onHorizontalDragCancel: () => _settle(_index, 0),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 22),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final cardWidth = constraints.maxWidth;
                  return IntrinsicHeight(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(minHeight: 256),
                      child: AnimatedBuilder(
                        animation: _slide,
                        builder: (context, _) {
                          final progress = _slide.value;
                          final positionedCards = [
                            for (var index = 0; index < cards.length; index++)
                              (
                                index: index,
                                state: _cardStateForDepth(
                                  _wrap(index - _index),
                                  progress,
                                  cardWidth,
                                ),
                              ),
                          ]..sort(
                              (a, b) =>
                                  a.state.zOrder.compareTo(b.state.zOrder),
                            );

                          return Stack(
                            fit: StackFit.expand,
                            clipBehavior: Clip.none,
                            // Keeping every card in layout reserves the same
                            // height for each preview, including at large text sizes.
                            children: [
                              for (final entry in positionedCards)
                                Transform.translate(
                                  key: ValueKey(entry.index),
                                  offset: entry.state.offset,
                                  child: Transform.rotate(
                                    angle: entry.state.angle,
                                    child: Transform.scale(
                                      scale: entry.state.scale,
                                      child: IgnorePointer(
                                        ignoring: entry.index != _index,
                                        child: ExcludeSemantics(
                                          excluding: entry.index != _index,
                                          child: Semantics(
                                            container: true,
                                            liveRegion: entry.index == _index,
                                            label: entry.index == _index
                                                ? 'Feature ${entry.index + 1} of ${_features.length}'
                                                : null,
                                            child: cards[entry.index],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
          CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
                  _settle(
                    _wrap(_index - _readingDirection),
                    -_readingDirection,
                  ),
              const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
                  _settle(_wrap(_index + _readingDirection), _readingDirection),
            },
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                for (final (index, feature) in _features.indexed)
                  _PageIndicator(
                    label:
                        '${feature.title}, ${index + 1} of ${_features.length}',
                    selected: index == _index,
                    highlighted: index == (_target ?? _index),
                    duration: _duration,
                    onPressed: () => _select(index),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _PageIndicator extends StatelessWidget {
  const _PageIndicator({
    required this.label,
    required this.selected,
    required this.highlighted,
    required this.duration,
    required this.onPressed,
  });

  final String label;
  final bool selected;
  final bool highlighted;
  final Duration duration;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final dot = Center(
      child: AnimatedContainer(
        duration: duration,
        curve: _WelcomeFeatureCarouselState._curve,
        width: highlighted ? 22 : 7,
        height: 7,
        decoration: ShapeDecoration(
          shape: const StadiumBorder(),
          color: highlighted ? colors.primary : colors.outline,
        ),
      ),
    );

    return Semantics(
      label: label,
      selected: selected,
      child: SizedBox.square(
        dimension: 48,
        child: AdaptiveThemeHelper.isIos(context)
            ? CupertinoButton(
                padding: EdgeInsets.zero,
                borderRadius: BorderRadius.circular(24),
                onPressed: onPressed,
                child: dot,
              )
            : IconButton(onPressed: onPressed, icon: dot),
      ),
    );
  }
}

class _FeatureCard extends StatelessWidget {
  const _FeatureCard({super.key, required this.feature, required this.shape});

  final _Feature feature;
  final OutlinedBorder shape;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (summary, amount, details) = switch (feature) {
      _Feature.reports => (
        'Total Spent This Month',
        r'$1,078.70',
        const _WeeklySpending(),
      ),
      _Feature.wallets => (
        'Total balance',
        r'$2,460.00',
        const Column(
          spacing: 4,
          children: [
            _PreviewRow(
              'Bank',
              r'$1,850',
              Icons.account_balance_outlined,
              CupertinoIcons.building_2_fill,
            ),
            _PreviewRow(
              'Cash',
              r'$210',
              Icons.payments_outlined,
              CupertinoIcons.money_dollar,
            ),
            _PreviewRow(
              'Savings',
              r'$400',
              Icons.savings_outlined,
              CupertinoIcons.lock_shield,
            ),
          ],
        ),
      ),
      _Feature.budgets => ('Left to spend', r'$421.30', const _BudgetDetails()),
      _Feature.automation => (
        'Upcoming transactions',
        null,
        const Column(
          spacing: 8,
          children: [
            _PreviewRow(
              'Salary',
              r'+$2,500',
              Icons.work_outline,
              CupertinoIcons.briefcase,
              detail: 'Dec 1 · Monthly',
            ),
            _PreviewRow(
              'Rent',
              r'−$650',
              Icons.home_outlined,
              CupertinoIcons.house,
              detail: 'Dec 5 · Monthly',
            ),
            _PreviewRow(
              'Subscription',
              r'−$12.99',
              Icons.music_note_outlined,
              CupertinoIcons.music_note,
              detail: 'Dec 8 · Monthly',
            ),
          ],
        ),
      ),
    };

    return Card(
      color: colors.surfaceContainerLow,
      margin: EdgeInsets.zero,
      elevation: AdaptiveThemeHelper.isIos(context) ? 1 : 2,
      shadowColor: colors.shadow.withValues(alpha: 0.24),
      surfaceTintColor: Colors.transparent,
      shape: shape,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              spacing: 8,
              children: [
                Semantics(
                  header: true,
                  child: Text(
                    feature.title,
                    style: theme.textTheme.labelLarge?.copyWith(
                      color: colors.primary,
                    ),
                  ),
                ),
                Text(
                  'Example data',
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: colors.onSurfaceVariant,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(summary, style: theme.textTheme.titleSmall),
            if (amount != null)
              Text(
                amount,
                style: theme.textTheme.headlineSmall?.copyWith(
                  fontWeight: FontWeight.w700,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            const SizedBox(height: 12),
            details,
          ],
        ),
      ),
    );
  }
}

class _WeeklySpending extends StatelessWidget {
  const _WeeklySpending();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    const weeklySpending = [0.53, 0.76, 0.63, 1.0];
    return Semantics(
      label: 'Spending across four weeks. Week 4 had the highest spending.',
      excludeSemantics: true,
      child: Column(
        spacing: 4,
        children: [
          SizedBox(
            height: 80,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Column(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (var line = 0; line < 4; line++)
                      Divider(height: 1, color: colors.outlineVariant),
                  ],
                ),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    for (final fraction in weeklySpending)
                      Expanded(
                        child: Center(
                          heightFactor: 1,
                          child: Container(
                            width: 24,
                            height: 80 * fraction,
                            decoration: BoxDecoration(
                              color: fraction == 1
                                  ? colors.primary
                                  : colors.primaryContainer,
                              borderRadius: const BorderRadius.vertical(
                                top: Radius.circular(5),
                              ),
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
              ],
            ),
          ),
          Row(
            children: [
              for (var week = 1; week <= weeklySpending.length; week++)
                Expanded(
                  child: Text(
                    'W$week',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _BudgetDetails extends StatelessWidget {
  const _BudgetDetails();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final label = theme.textTheme.labelSmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return Column(
      spacing: 5,
      children: [
        LinearProgressIndicator(
          value: 1078.70 / 1500,
          minHeight: 6,
          borderRadius: BorderRadius.circular(4),
          color: colors.primary,
          backgroundColor: colors.primaryContainer,
          semanticsLabel: 'Monthly budget used',
        ),
        _PreviewAmounts(
          label: Text(r'$1,078.70 spent', style: label),
          amount: Text(r'$1,500 limit', style: label, textAlign: TextAlign.end),
        ),
        _PreviewAmounts(
          label: Text('Food', style: label),
          amount: Text(r'$240 / $350', style: label, textAlign: TextAlign.end),
        ),
        LinearProgressIndicator(
          value: 240 / 350,
          minHeight: 3,
          borderRadius: BorderRadius.circular(4),
          color: colors.secondary,
          backgroundColor: colors.secondaryContainer,
          semanticsLabel: 'Food budget used',
        ),
        _PreviewAmounts(
          label: Text('Shopping', style: label),
          amount: Text(r'$120 / $250', style: label, textAlign: TextAlign.end),
        ),
        LinearProgressIndicator(
          value: 120 / 250,
          minHeight: 3,
          borderRadius: BorderRadius.circular(4),
          color: colors.secondary,
          backgroundColor: colors.secondaryContainer,
          semanticsLabel: 'Shopping budget used',
        ),
      ],
    );
  }
}

class _PreviewRow extends StatelessWidget {
  const _PreviewRow(
    this.label,
    this.amount,
    this.icon,
    this.iosIcon, {
    this.detail,
  });

  final String label;
  final String amount;
  final IconData icon;
  final IconData iosIcon;
  final String? detail;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final isIos = AdaptiveThemeHelper.isIos(context);
    return Row(
      spacing: 8,
      children: [
        Container(
          width: 26,
          height: 26,
          decoration: BoxDecoration(
            color: colors.secondaryContainer,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            isIos ? iosIcon : icon,
            size: 15,
            color: colors.onSecondaryContainer,
          ),
        ),
        Expanded(
          child: _PreviewAmounts(
            label: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: theme.textTheme.labelMedium),
                if (detail case final description?)
                  Text(
                    description,
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: colors.onSurfaceVariant,
                    ),
                  ),
              ],
            ),
            amount: Text(
              amount,
              textAlign: TextAlign.end,
              style: theme.textTheme.labelMedium?.copyWith(
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _PreviewAmounts extends StatelessWidget {
  const _PreviewAmounts({required this.label, required this.amount});

  final Widget label;
  final Widget amount;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisAlignment: MainAxisAlignment.spaceBetween,
    spacing: 8,
    children: [
      Flexible(child: label),
      Flexible(child: amount),
    ],
  );
}
