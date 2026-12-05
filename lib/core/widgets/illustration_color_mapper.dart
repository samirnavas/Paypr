import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// Maps the shared illustration source palette to the current theme.
class IllustrationColorMapper extends ColorMapper {
  const IllustrationColorMapper(this.colors);

  final ColorScheme colors;

  @override
  Color substitute(
    String? id,
    String elementName,
    String attributeName,
    Color color,
  ) => switch (color) {
    const Color(0xfff4b99d) => colors.primary,
    const Color(0xff503426) => colors.primaryContainer,
    const Color(0xff73503c) => colors.secondaryContainer,
    const Color(0xff30251f) => colors.surface,
    const Color(0xff805039) =>
      attributeName == 'stroke' ? colors.onSecondaryContainer : colors.primary,
    const Color(0xfffff5ef) =>
      attributeName == 'stroke'
          ? colors.onPrimary
          : colors.surfaceContainerLowest,
    const Color(0xfffbd8c9) => colors.secondaryContainer,
    const Color(0xffe9c4b4) => colors.primaryContainer,
    // These marks sit on the solid primary badges in the setup artwork.
    const Color(0xffffffff) when attributeName == 'stroke' => colors.onPrimary,
    // Workspace deletion artwork.
    const Color(0xffcce6df) => colors.secondaryContainer,
    const Color(0xffa9d8ca) => colors.primaryContainer,
    const Color(0xff29443d) => colors.onSurface,
    const Color(0xfff7fbf9) => colors.surfaceContainerLowest,
    const Color(0xfff9dcd7) => colors.errorContainer,
    const Color(0xffe8b8b0) => colors.error.withValues(alpha: 0.4),
    const Color(0xffa83c32) => colors.onErrorContainer,
    const Color(0xff50796e) => colors.onSecondaryContainer,
    _ => color,
  };

  @override
  bool operator ==(Object other) =>
      other is IllustrationColorMapper && other.colors == colors;

  @override
  int get hashCode => colors.hashCode;
}
