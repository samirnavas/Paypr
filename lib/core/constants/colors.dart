import 'package:flutter/material.dart';

abstract final class FinancialColors {
  static const lightIncome = Color(0xFF216C46);
  static const darkIncome = Color(0xFF81D99D);
  static const lightExpense = Color(0xFFB3261E);
  static const darkExpense = Color(0xFFFFB4AB);
  static const lightTransfer = Color(0xFF365E9D);
  static const darkTransfer = Color(0xFFADC6FF);
  static const lightWarning = Color(0xFF8A5900);
  static const darkWarning = Color(0xFFFFBA49);
  static const lightNeutral = Color(0xFF59636E);
  static const darkNeutral = Color(0xFFC0CAD5);
}

/// Financial roles depend only on brightness, regardless of wallpaper colors.
extension SemanticColorScheme on ColorScheme {
  bool get _isDark => brightness == Brightness.dark;

  Color get income =>
      _isDark ? FinancialColors.darkIncome : FinancialColors.lightIncome;
  Color get expense =>
      _isDark ? FinancialColors.darkExpense : FinancialColors.lightExpense;
  Color get transfer =>
      _isDark ? FinancialColors.darkTransfer : FinancialColors.lightTransfer;
  Color get warning =>
      _isDark ? FinancialColors.darkWarning : FinancialColors.lightWarning;
  Color get adjustment =>
      _isDark ? FinancialColors.darkNeutral : FinancialColors.lightNeutral;

  /// Foreground for controls that use a financial color as their fill.
  Color get onFinancial => _isDark ? Colors.black : Colors.white;
}

abstract final class AppColors {
  static Color income(BuildContext context) =>
      Theme.of(context).colorScheme.income;
  static Color expense(BuildContext context) =>
      Theme.of(context).colorScheme.expense;
  static Color transfer(BuildContext context) =>
      Theme.of(context).colorScheme.transfer;

  // Chart category breakdown palettes
  static const List<Color> categoryPaletteDark = [
    Color(0xFF818CF8), // Indigo / Periwinkle
    Color(0xFF34D399), // Emerald / Mint
    Color(0xFFFBBF24), // Amber / Warm Yellow
    Color(0xFFF472B6), // Pink / Rose
    Color(0xFFA78BFA), // Purple / Violet
    Color(0xFF22D3EE), // Cyan / Sky
    Color(0xFFF87171), // Coral Red
    Color(0xFF2DD4BF), // Teal
    Color(0xFF60A5FA), // Bright Blue
    Color(0xFFA3E635), // Lime
  ];

  static const List<Color> categoryPaletteLight = [
    Color(0xFF4F46E5), // Indigo
    Color(0xFF059669), // Emerald
    Color(0xFFD97706), // Amber
    Color(0xFFDB2777), // Pink
    Color(0xFF7C3AED), // Purple
    Color(0xFF0891B2), // Cyan
    Color(0xFFDC2626), // Coral Red
    Color(0xFF0D9488), // Teal
    Color(0xFF2563EB), // Bright Blue
    Color(0xFF65A30D), // Lime
  ];
}
