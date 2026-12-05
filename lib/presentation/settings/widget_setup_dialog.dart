import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../core/services/widget_setup_service.dart';
import '../../core/theme/adaptive_theme.dart';
import '../../core/utils/currency_formatter.dart';
import '../../core/widgets/adaptive_button.dart';
import '../../core/widgets/illustration_color_mapper.dart';
import '../../data/models/company_model.dart';

Future<void> showWidgetSetupDialog(
  BuildContext context,
  Company company, {
  bool onboarding = false,
}) {
  final content = _WidgetSetupSheet(company: company, onboarding: onboarding);
  if (AdaptiveThemeHelper.isIos(context)) {
    return showCupertinoSheet<void>(
      context: context,
      showDragHandle: true,
      topGap: .2,
      builder: (_) => CupertinoPageScaffold(
        child: SafeArea(
          top: false,
          child: Align(alignment: Alignment.topCenter, child: content),
        ),
      ),
    );
  }
  return showModalBottomSheet<void>(
    context: context,
    useRootNavigator: true,
    useSafeArea: true,
    isScrollControlled: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 480),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(32)),
    ),
    builder: (_) => SafeArea(top: false, child: content),
  );
}

class _WidgetSetupSheet extends StatefulWidget {
  const _WidgetSetupSheet({required this.company, required this.onboarding});

  final Company company;
  final bool onboarding;

  @override
  State<_WidgetSetupSheet> createState() => _WidgetSetupSheetState();
}

class _WidgetSetupSheetState extends State<_WidgetSetupSheet> {
  bool _showInstructions = false;
  bool _requesting = false;

  Future<void> _add(bool isIos, bool dark) async {
    setState(() => _requesting = true);
    final accepted = isIos
        ? await WidgetSetupService.showIosInstructions(dark: dark)
        : await WidgetSetupService.requestPin();
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    if (accepted) {
      Navigator.of(context).pop();
    } else {
      setState(() {
        _requesting = false;
        _showInstructions = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final ios = AdaptiveThemeHelper.isIos(context);
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final expense = widget.company.mode == CompanyMode.expenseTracker;
    final currency = CurrencyFormatter.getSymbol(widget.company.currencyCode);
    final title = _showInstructions
        ? 'Add the Paypr widget'
        : 'Paypr on your home screen';
    final description = expense
        ? 'See your spending and budget progress at a glance, and start a new transaction from your home screen.'
        : 'See what you’re owed and what you owe at a glance. Tap the widget to open your dashboard.';
    final steps = ios
        ? const [
            'Touch and hold an empty area on your Home Screen until the apps jiggle.',
            'Tap Edit, then Add Widget. On older versions, tap the + button.',
            'Search for Paypr, choose a size, tap Add Widget, then tap Done.',
          ]
        : const [
            'Touch and hold an empty area on your home screen.',
            'Open Widgets and find Paypr.',
            'Touch and hold the Paypr widget, then drag it onto your home screen.',
          ];
    return PopScope(
      canPop: !_requesting,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxWidth: 480,
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: SingleChildScrollView(
          padding: EdgeInsets.fromLTRB(24, ios ? 24 : 4, 24, 16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Semantics(
                header: true,
                child: Text(
                  title,
                  textAlign: TextAlign.center,
                  style: ios
                      ? CupertinoTheme.of(context).textTheme.navTitleTextStyle
                      : theme.textTheme.headlineSmall,
                ),
              ),
              const SizedBox(height: 16),
              if (_showInstructions) ...[
                if (!ios)
                  ExcludeSemantics(
                    child: SvgPicture.asset(
                      'assets/icons/onboarding_workspace.svg',
                      height: 92,
                      colorMapper: IllustrationColorMapper(colors),
                    ),
                  ),
                for (final (index, step) in steps.indexed)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text('${index + 1}. $step'),
                  ),
              ] else ...[
                Text(description, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                _WidgetPreview(
                  expense: expense,
                  currency: currency,
                  isIos: ios,
                  dark: theme.brightness == Brightness.dark,
                ),
                const SizedBox(height: 8),
                Text(
                  'Wide widget preview · Sample data',
                  textAlign: TextAlign.center,
                  style: theme.textTheme.labelMedium,
                ),
              ],
              const SizedBox(height: 24),
              AdaptiveButton(
                isFullWidth: true,
                height: null,
                isLoading: _requesting,
                onPressed: _showInstructions
                    ? () => Navigator.of(context).pop()
                    : () => _add(ios, theme.brightness == Brightness.dark),
                child: Text(
                  _showInstructions ? 'Done' : 'Add home screen widget',
                  textAlign: TextAlign.center,
                ),
              ),
              if (!_showInstructions)
                AdaptiveButton(
                  type: AdaptiveButtonType.text,
                  onPressed: _requesting
                      ? null
                      : () => Navigator.of(context).pop(),
                  child: Text(widget.onboarding ? 'Maybe later' : 'Close'),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _WidgetPreview extends StatefulWidget {
  const _WidgetPreview({
    required this.expense,
    required this.currency,
    required this.isIos,
    required this.dark,
  });

  final bool expense;
  final String currency;
  final bool isIos;
  final bool dark;

  @override
  State<_WidgetPreview> createState() => _WidgetPreviewState();
}

class _WidgetPreviewState extends State<_WidgetPreview> {
  late Future<Uint8List?> _image;

  @override
  void initState() {
    super.initState();
    _loadImage();
  }

  @override
  void didUpdateWidget(_WidgetPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.expense != widget.expense ||
        oldWidget.dark != widget.dark ||
        oldWidget.currency != widget.currency) {
      _loadImage();
    }
  }

  void _loadImage() {
    _image = WidgetSetupService.preview(
      expense: widget.expense,
      dark: widget.dark,
      currency: widget.currency,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      image: true,
      label: widget.expense
          ? 'Wide Paypr widget with sample spending, budget progress, top categories, and an add transaction button.'
          : 'Wide Paypr widget with sample incoming and outgoing balances.',
      excludeSemantics: true,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 380),
          child: AspectRatio(
            aspectRatio: 340 / 164,
            child: FutureBuilder(
              future: _image,
              builder: (context, snapshot) {
                final image = snapshot.data;
                if (image != null) {
                  return ClipRRect(
                    borderRadius: BorderRadius.circular(widget.isIos ? 22 : 0),
                    child: Image.memory(
                      image,
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                    ),
                  );
                }
                return _fallbackPreview(context);
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _fallbackPreview(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final (background, foreground, track, fill) = switch ((
      widget.isIos,
      widget.dark,
      widget.expense,
    )) {
      (true, true, true) => (
        const Color(0xff17241a),
        const Color(0xffe3ede3),
        const Color(0xff29422e),
        const Color(0xff66ba6b),
      ),
      (true, false, true) => (
        const Color(0xff9cd499),
        const Color(0xff1d431b),
        const Color(0xffc2eac0),
        const Color(0xff467244),
      ),
      (true, true, false) => (
        const Color(0xff1a241c),
        const Color(0xffe6f0e6),
        const Color(0xff384d3d),
        const Color(0xff384d3d),
      ),
      (true, false, false) => (
        const Color(0xff9cd6a3),
        const Color(0xff0d1f12),
        const Color(0xff527357),
        const Color(0xff527357),
      ),
      _ => (
        colors.primaryContainer,
        colors.onPrimaryContainer,
        colors.surfaceContainerHighest,
        colors.primary,
      ),
    };
    final currency = widget.currency;
    return MediaQuery.withNoTextScaling(
      child: FittedBox(
        child: Container(
          width: 340,
          height: 164,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(widget.isIos ? 22 : 28),
            color: background,
          ),
          child: DefaultTextStyle.merge(
            style: TextStyle(color: foreground, fontSize: 14, height: 1),
            child: widget.expense
                ? Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const Text(
                              'Paypr',
                              style: TextStyle(fontWeight: FontWeight.bold),
                            ),
                            const Spacer(),
                            const Text('Today'),
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                '$currency 2,000',
                                style: const TextStyle(
                                  fontSize: 30,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            const Spacer(),
                            LinearProgressIndicator(
                              value: .5,
                              minHeight: 8,
                              borderRadius: BorderRadius.circular(8),
                              color: fill,
                              backgroundColor: track,
                            ),
                            const SizedBox(height: 6),
                            const FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text(
                                'Month: 2,000/4,000    50%',
                                style: TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(width: 16),
                      SizedBox(
                        width: 108,
                        child: Column(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            Icon(
                              CupertinoIcons.plus,
                              color: foreground,
                              size: 18,
                            ),
                            Center(
                              child: Container(
                                width: 45,
                                height: 45,
                                decoration: BoxDecoration(
                                  shape: BoxShape.circle,
                                  gradient: SweepGradient(
                                    colors: [
                                      fill,
                                      fill,
                                      track,
                                      track,
                                      foreground,
                                      foreground,
                                    ],
                                    stops: const [0, .45, .45, .75, .75, 1],
                                  ),
                                ),
                                alignment: Alignment.center,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: background,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const SizedBox.square(dimension: 28),
                                ),
                              ),
                            ),
                            const FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerRight,
                              child: Text(
                                '• Food & Dining\n• Groceries\n• Travel',
                                style: TextStyle(fontSize: 11),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  )
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Paypr',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 12),
                      Expanded(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            for (final (label, amount) in [
                              ("↓ YOU’LL GET", '2,000'),
                              ("↑ YOU’LL GIVE", '1,000'),
                            ])
                              Expanded(
                                child: Container(
                                  margin: const EdgeInsets.symmetric(
                                    horizontal: 3,
                                  ),
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: track.withValues(alpha: .3),
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    mainAxisAlignment: MainAxisAlignment.center,
                                    children: [
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          label,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                      ),
                                      FittedBox(
                                        fit: BoxFit.scaleDown,
                                        child: Text(
                                          '$currency $amount',
                                          style: const TextStyle(fontSize: 23),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ],
                  ),
          ),
        ),
      ),
    );
  }
}
