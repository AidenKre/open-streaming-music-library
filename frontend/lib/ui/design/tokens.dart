import 'package:flutter/widgets.dart';

/// The colours of one theme. Every theme has the same names.
@immutable
class OsmlColors {
  const OsmlColors({
    required this.background,
    required this.panel,
    required this.panelAlt,
    required this.selection,
    required this.border,
    required this.borderStrong,
    required this.text,
    required this.textMuted,
    required this.textInverse,
    required this.accent,
    required this.accent2,
    required this.accentPlate,
    required this.accent2Plate,
    required this.tap,
    required this.error,
    required this.success,
    required this.warning,
  });

  final Color background;
  final Color panel;
  final Color panelAlt;
  final Color selection;
  final Color border;
  final Color borderStrong;
  final Color text;
  final Color textMuted;

  /// Text on a filled ground of [text] or an accent.
  final Color textInverse;

  /// The first print ink (blue).
  final Color accent;

  /// The second print ink (mauve).
  final Color accent2;

  /// [accent] as the ground of a large printed area.
  final Color accentPlate;

  /// [accent2] as the ground of a large printed area.
  final Color accent2Plate;

  /// What shows under a press.
  final Color tap;
  final Color error;
  final Color success;
  final Color warning;
}

/// Distances in logical pixels, smallest first.
@immutable
class OsmlSpacing {
  const OsmlSpacing({
    required this.xxs,
    required this.xs,
    required this.sm,
    required this.md,
    required this.lg,
    required this.xl,
    required this.xxl,
  });

  final double xxs;
  final double xs;
  final double sm;
  final double md;
  final double lg;
  final double xl;
  final double xxl;
}

/// Text styles, smallest first. They carry no colour.
@immutable
class OsmlType {
  const OsmlType({
    required this.label,
    required this.detail,
    required this.body,
    required this.title,
    required this.heading,
    required this.display,
  });

  final TextStyle label;
  final TextStyle detail;
  final TextStyle body;
  final TextStyle title;
  final TextStyle heading;
  final TextStyle display;
}

/// One theme's token set.
@immutable
class OsmlTokens {
  const OsmlTokens({
    required this.colors,
    required this.space,
    required this.type,
  });

  /// The dark 'overprint zine' set.
  static OsmlTokens get dark => _dark;

  final OsmlColors colors;
  final OsmlSpacing space;
  final OsmlType type;
}

const _dark = OsmlTokens(
  colors: OsmlColors(
    background: Color(0xFF09090B),
    panel: Color(0xFF101014),
    panelAlt: Color(0xFF18181E),
    selection: Color(0xFF1A1E2C),
    border: Color(0xFF33343E),
    borderStrong: Color(0xFF6A6B7A),
    text: Color(0xFFDAD7D0),
    textMuted: Color(0xFF9A98A2),
    textInverse: Color(0xFF09090B),
    accent: Color(0xFF7898D4),
    accent2: Color(0xFFB27AAA),
    accentPlate: Color(0xFF4F72C4),
    accent2Plate: Color(0xFF9C5296),
    tap: Color(0xFFA9C4EE),
    error: Color(0xFFD08C9E),
    success: Color(0xFF8FB0B4),
    warning: Color(0xFFC3B6CE),
  ),
  space: OsmlSpacing(xxs: 2, xs: 4, sm: 8, md: 12, lg: 18, xl: 24, xxl: 36),
  type: OsmlType(
    label: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, height: 1.3),
    detail: TextStyle(
      fontSize: 12.66,
      fontWeight: FontWeight.w400,
      height: 1.3,
    ),
    body: TextStyle(fontSize: 14.24, fontWeight: FontWeight.w400, height: 1.3),
    title: TextStyle(fontSize: 15.82, fontWeight: FontWeight.w700, height: 1.3),
    heading: TextStyle(fontSize: 20, fontWeight: FontWeight.w700, height: 1.3),
    display: TextStyle(fontSize: 30, fontWeight: FontWeight.w700, height: 1.3),
  ),
);
