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

  /// Text on a filled ground of [text] or a print ink.
  textInverse(dark: Color(0xFF09090B)),

  /// The blue print ink.
  firstInk(dark: Color(0xFF7898D4)),

  /// The mauve print ink.
  secondInk(dark: Color(0xFFB27AAA)),

  /// [firstInk] as the ground of a large printed area.
  firstInkPlate(dark: Color(0xFF4F72C4)),

  /// [secondInk] as the ground of a large printed area.
  secondInkPlate(dark: Color(0xFF9C5296)),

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

/// The typefaces the app ships, each with its family in `pubspec.yaml`.
enum _Typeface {
  /// One file with a weight axis.
  text('Atkinson Hyperlegible Mono'),

  /// A typewriter slab, in a regular and a bold file.
  headline('IBM Plex Mono');

  const _Typeface(this._family);

  final String _family;
}

/// The text styles, smallest first; the same in every theme. They carry no
/// colour.
enum OsmlType {
  label(_Typeface.text, 11, FontWeight.w700),
  detail(_Typeface.text, 12.66, FontWeight.w400),
  body(_Typeface.text, 14.24, FontWeight.w400),
  title(_Typeface.text, 15.82, FontWeight.w700),

  /// The heading of a section on compact.
  headingCompact(_Typeface.headline, 18, FontWeight.w700),

  /// The heading of a section on wide.
  heading(_Typeface.headline, 22, FontWeight.w700),

  /// The title of an album, an artist or a dialog on compact.
  displaySmall(_Typeface.headline, 28, FontWeight.w700),

  /// The title of a page on compact.
  displayCompact(_Typeface.headline, 32, FontWeight.w700),

  /// The title of a page on wide, and of the playing track on compact.
  display(_Typeface.headline, 38, FontWeight.w700),

  /// The title of an album, an artist or the playing track on wide.
  displayLarge(_Typeface.headline, 54, FontWeight.w700);

  const OsmlType(this._typeface, this._size, this._weight);

  final _Typeface _typeface;
  final double _size;
  final FontWeight _weight;

  TextStyle get _style => TextStyle(
    fontFamily: _typeface._family,
    fontSize: _size,
    fontWeight: _weight,
    height: 1.3,
    // Under a Material widget a text would take over the spacing set there.
    letterSpacing: 0,
  );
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
