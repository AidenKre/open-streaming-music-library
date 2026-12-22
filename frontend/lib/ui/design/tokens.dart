import 'package:flutter/widgets.dart';

/// The colours, each declared here and nowhere else, with its value in every
/// theme.
enum OsmlColor {
  background(dark: Color(0xFF09090B)),
  panel(dark: Color(0xFF101014)),
  panelAlt(dark: Color(0xFF18181E)),
  selection(dark: Color(0xFF1A1E2C)),
  border(dark: Color(0xFF33343E)),
  borderStrong(dark: Color(0xFF6A6B7A)),
  text(dark: Color(0xFFDAD7D0)),
  textMuted(dark: Color(0xFF9A98A2)),

  /// Text on a filled ground of [text] or an accent.
  textInverse(dark: Color(0xFF09090B)),

  /// The first print ink (blue).
  accent(dark: Color(0xFF7898D4)),

  /// The second print ink (mauve).
  accent2(dark: Color(0xFFB27AAA)),

  /// [accent] as the ground of a large printed area.
  accentPlate(dark: Color(0xFF4F72C4)),

  /// [accent2] as the ground of a large printed area.
  accent2Plate(dark: Color(0xFF9C5296)),

  /// What shows under a press.
  tap(dark: Color(0xFFA9C4EE)),
  error(dark: Color(0xFFD08C9E)),
  success(dark: Color(0xFF8FB0B4)),
  warning(dark: Color(0xFFC3B6CE));

  const OsmlColor({required Color dark}) : _dark = dark;

  final Color _dark;
}

/// The distances, smallest first, in logical pixels; the same in every theme.
enum OsmlSpace {
  xxs(2),
  xs(4),
  sm(8),
  md(12),
  lg(18),
  xl(24),
  xxl(36);

  const OsmlSpace(this._pixels);

  final double _pixels;
}

/// The text styles, smallest first; the same in every theme. They carry no
/// colour.
enum OsmlType {
  label(11, FontWeight.w700),
  detail(12.66, FontWeight.w400),
  body(14.24, FontWeight.w400),
  title(15.82, FontWeight.w700),
  heading(20, FontWeight.w700),
  display(30, FontWeight.w700);

  const OsmlType(this._size, this._weight);

  final double _size;
  final FontWeight _weight;

  TextStyle get _style =>
      TextStyle(fontSize: _size, fontWeight: _weight, height: 1.3);
}

/// What the tokens are in one theme: `context.osml.color(.panel)`,
/// `context.osml.space(.md)`, `context.osml.type(.title)`.
@immutable
class OsmlTokens {
  const OsmlTokens({required this.color});

  /// The dark 'overprint zine' theme.
  static const dark = OsmlTokens(color: _darkColor);

  final Color Function(OsmlColor token) color;

  double space(OsmlSpace step) => step._pixels;

  TextStyle type(OsmlType step) => step._style;
}

Color _darkColor(OsmlColor token) => token._dark;
