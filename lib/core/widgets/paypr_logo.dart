import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The Paypr mark with contrast and corner accent adapted to the surrounding theme.
class PayprLogo extends StatelessWidget {
  const PayprLogo({super.key, required this.size});

  final double size;

  static const _accentColor = Color(0xFF61EE66);

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return SvgPicture.asset(
      'assets/icons/paypr_black.svg',
      width: size * 253 / 336,
      height: size,
      colorMapper: _LogoColorMapper(
        isDark: isDark,
        primaryColor: theme.colorScheme.primary,
      ),
      excludeFromSemantics: true,
    );
  }
}

class _LogoColorMapper extends ColorMapper {
  const _LogoColorMapper({required this.isDark, required this.primaryColor});

  final bool isDark;
  final Color primaryColor;

  @override
  Color substitute(
    String? id,
    String elementName,
    String attributeName,
    Color color,
  ) {
    if (color == PayprLogo._accentColor) return primaryColor;
    if (isDark && color == Colors.black) return Colors.white;
    return color;
  }
}
