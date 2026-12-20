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
  static OsmlTokens get dark => throw UnimplementedError();

  final OsmlColors colors;
  final OsmlSpacing space;
  final OsmlType type;
}
