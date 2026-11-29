import 'package:flutter/material.dart';
import '../constants/colors.dart';
import '../constants/typography.dart';
import '../utils/currency_formatter.dart';

enum AmountVariant { large, medium, small }

class AmountText extends StatelessWidget {
  final int amountInCents;
  final AmountVariant variant;
  final bool showSign;
  final bool absolute;
  final Color? overrideColor;
  final bool isReceivablePositive;
  final String currencyCode;
  final TextStyle? customStyle;

  AmountText({
    super.key,
    int? amountInCents,
    double? amount,
    this.variant = AmountVariant.medium,
    this.showSign = false,
    this.absolute = false,
    Color? overrideColor,
    Color? color,
    TextStyle? style,
    this.isReceivablePositive = true,
    this.currencyCode = 'INR',
  }) : amountInCents = amountInCents ?? ((amount ?? 0) * 100).round(),
       overrideColor = overrideColor ?? color,
       customStyle = style;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final positive = (amountInCents > 0) == isReceivablePositive;
    final textColor =
        overrideColor ??
        (amountInCents == 0
            ? colors.adjustment
            : positive
            ? colors.income
            : colors.expense);

    TextStyle style;
    switch (variant) {
      case AmountVariant.large:
        style = AppTypography.amountLarge.copyWith(color: textColor);
        break;
      case AmountVariant.medium:
        style = AppTypography.amountMedium.copyWith(color: textColor);
        break;
      case AmountVariant.small:
        style = AppTypography.amountSmall.copyWith(color: textColor);
        break;
    }

    if (customStyle != null) {
      style = style
          .merge(customStyle)
          .copyWith(color: overrideColor ?? customStyle!.color ?? textColor);
    }

    final formatted = CurrencyFormatter.format(
      amountInCents,
      currencyCode: currencyCode,
      showSign: showSign,
      absolute: absolute,
    );

    return Text(
      formatted,
      style: style,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
  }
}
