/// The colours, distances and type of the design layer, and where the measures
/// in its files come from.
///
/// They were read off the approved drawing of the app, made for a window of 390
/// and one of 1280 pixels, and have no other derivation: a size, a strength or
/// a share is what looks as it does there, and a seed only picks one pattern of
/// marks. The drawing itself is not in this repository. The places and sizes
/// that were read off it are in the `approved_*.dart` files of
/// `test/ui/design/` and `test/ui/common/`.
///
/// To check a measure, run the `*_render_test.dart` of its part there with
/// `OSML_RENDER_DIR` set to a folder. It writes a picture at each size of the
/// window, with a list of the places on it.
library;

import 'package:flutter/widgets.dart';

/// The colours, each declared here and nowhere else, with its value in every
/// theme.
enum OsmlColor {
  background(dark: Color(0xFF09090B), light: Color(0xFFFFFFFF)),
  panel(dark: Color(0xFF101014), light: Color(0xFFF3F2FB)),
  panelAlt(dark: Color(0xFF18181E), light: Color(0xFFE9E7F7)),
  selection(dark: Color(0xFF1A1E2C), light: Color(0xFFDCE0F7)),
  border(dark: Color(0xFF33343E), light: Color(0xFFC3C0DE)),
  borderStrong(dark: Color(0xFF6A6B7A), light: Color(0xFF6A6688)),
  text(dark: Color(0xFFDAD7D0), light: Color(0xFF141226)),
  textMuted(dark: Color(0xFF9A98A2), light: Color(0xFF5A5770)),

  /// The label of a part that is muted at rest, while it is disabled.
  textDisabled(dark: Color(0xFF6A6B7A), light: Color(0xFF8581A2)),

  /// Text on a filled ground of [text] or a print ink.
  textInverse(dark: Color(0xFF09090B), light: Color(0xFFFFFFFF)),

  /// The blue print ink.
  firstInk(dark: Color(0xFF7898D4), light: Color(0xFF3760AD)),

  /// The mauve print ink.
  secondInk(dark: Color(0xFFB27AAA), light: Color(0xFF874E7F)),

  /// [firstInk] as the ground of a large printed area.
  firstInkPlate(dark: Color(0xFF4F72C4), light: Color(0xFF4F72C4)),

  /// [secondInk] as the ground of a large printed area.
  secondInkPlate(dark: Color(0xFF9C5296), light: Color(0xFF9C5296)),

  /// What shows under a press.
  tap(dark: Color(0xFFA9C4EE), light: Color(0xFF255FBB)),
  error(dark: Color(0xFFD08C9E), light: Color(0xFFA2425C)),
  success(dark: Color(0xFF8FB0B4), light: Color(0xFF48686C)),
  warning(dark: Color(0xFFC3B6CE), light: Color(0xFF715985)),

  /// What a sheet that lies over the page casts on it, before it is blurred.
  shadow(dark: Color(0xE6000000), light: Color(0x45000000)),

  /// The [background] as it lies over a page behind a sheet or a dialog.
  scrim(dark: Color(0xCC09090B), light: Color(0xCCFFFFFF)),

  /// [scrim] behind a sheet that comes from the bottom.
  bottomSheetScrim(dark: Color(0xB809090B), light: Color(0xCCFFFFFF));

  const OsmlColor({required Color dark, required Color light})
    : _dark = dark,
      _light = light;

  final Color _dark;
  final Color _light;

  /// Every colour a text may have on the bare page, but for [textDisabled].
  static const List<OsmlColor> textsOnPage = [
    text,
    textMuted,
    firstInk,
    secondInk,
    tap,
    error,
    success,
    warning,
  ];
}

/// The distances, smallest first, in logical pixels; the same in every theme.
enum OsmlSpace {
  xxs(2),
  xs(4),
  sm(8),
  md(12),
  lg(18),
  xl(24);

  const OsmlSpace(this._pixels);

  final double _pixels;
}

/// The typefaces the app ships, each with its family in `pubspec.yaml` and the
/// asset that holds its licence.
enum OsmlTypeface {
  /// One file with a weight axis.
  text(
    'Atkinson Hyperlegible Mono',
    licence: 'assets/fonts/AtkinsonHyperlegibleMono-OFL.txt',
  ),

  /// A typewriter slab, in a regular and a bold file. The drawing prints it
  /// condensed.
  headline(
    'IBM Plex Mono',
    licence: 'assets/fonts/IBMPlexMono-OFL.txt',
    horizontalScale: 0.74,
  );

  const OsmlTypeface(
    this.family, {
    required this.licence,
    double horizontalScale = 1,
  }) : _horizontalScale = horizontalScale;

  final String family;
  final String licence;
  final double _horizontalScale;
}

/// The text styles, smallest first; the same in every theme. They carry no
/// colour.
enum OsmlType {
  label(OsmlTypeface.text, 11, FontWeight.w700),
  detail(OsmlTypeface.text, 12.66, FontWeight.w400),
  body(OsmlTypeface.text, 14.24, FontWeight.w400),
  title(OsmlTypeface.text, 15.82, FontWeight.w700),

  /// The heading of a section on compact.
  headingCompact(OsmlTypeface.headline, 18, FontWeight.w700),

  /// The heading of a section on wide.
  heading(OsmlTypeface.headline, 22, FontWeight.w700),

  /// The title of an album, an artist, a dialog or a sheet on compact, and of a
  /// sheet wider than the narrow one on wide.
  displaySmall(OsmlTypeface.headline, 28, FontWeight.w700),

  /// The headline of an empty page on compact.
  displayEmptyCompact(OsmlTypeface.headline, 30, FontWeight.w700),

  /// The title of a page on compact.
  displayCompact(OsmlTypeface.headline, 32, FontWeight.w700),

  /// The title of a dialog with a list to pick from on medium and wide.
  displayChoiceList(OsmlTypeface.headline, 36, FontWeight.w700),

  /// The title of a page, any other dialog or a narrow sheet on wide, and of
  /// the playing track on compact.
  display(OsmlTypeface.headline, 38, FontWeight.w700),

  /// The title of the sign-in page on compact.
  displaySignIn(OsmlTypeface.headline, 40, FontWeight.w700),

  /// The title of the connect and the new-account page below a wide layout.
  displayConnect(OsmlTypeface.headline, 44, FontWeight.w700),

  /// The title of the sign-in page on its card, on medium and wide.
  displaySignInCard(OsmlTypeface.headline, 46, FontWeight.w700),

  /// The headline of an empty page on medium and wide.
  displayEmpty(OsmlTypeface.headline, 50, FontWeight.w700),

  /// The title of an album, an artist or, on Home, the playing track on wide.
  displayLarge(OsmlTypeface.headline, 54, FontWeight.w700),

  /// The title of the playing track on its own wide page, and the '!' of an
  /// error.
  displayPlayer(OsmlTypeface.headline, 62, FontWeight.w700);

  const OsmlType(this.typeface, this._size, this._weight);

  /// In parts of the type size.
  static const _lineHeight = 1.3;

  final OsmlTypeface typeface;
  final double _size;
  final FontWeight _weight;

  TextStyle get _style => TextStyle(
    fontFamily: typeface.family,
    fontSize: _size,
    fontWeight: _weight,
    height: _lineHeight,
    // Under a Material widget a text would take over the spacing set there, and
    // in a Material app outside of one a yellow underline.
    letterSpacing: 0,
    decoration: TextDecoration.none,
  );
}

/// The type sizes beside the steps, smallest first, for a text that has all
/// else from a step.
enum OsmlTypeSize {
  /// The label of a small button on compact.
  smallButton(11.2),

  /// The label of a small button on wide.
  smallButtonOnWide(12),

  /// The words of a small tab, and the title of a toast on a narrow page.
  small(13.3),

  /// The words of a tab, and the name of a page in the bar at the top.
  tab(15.03),

  /// The title of a track that heads its panel, where two stand beside each
  /// other.
  copyTitle(17.5),

  /// A pitch named under the picture of the sound.
  pitch(10.5),

  /// The tick of a chosen row.
  tick(20),

  /// What is typed in a large field on compact.
  largeField(20),

  /// What is typed in a large field on wide.
  largeFieldOnWide(24);

  const OsmlTypeSize(this._pixels);

  final double _pixels;
}

/// The weights beside the named ones of [FontWeight] that several parts share.
abstract final class OsmlWeight {
  /// Of words that stand back, such as a tab that is not chosen.
  static const quiet = FontWeight(320);

  /// Of a word that stands out a little from plain text.
  static const medium = FontWeight(520);

  /// Of the label of a button and the title of a short notice.
  static const label = FontWeight(560);

  /// Of a small title, and of the words of a marked row.
  static const strong = FontWeight(650);

  /// Of the letters on a slab, which need to be thick to be read there.
  static const onSlab = FontWeight(750);
}

/// What the tokens are in one theme: `context.osml.color(.panel)`,
/// `context.osml.space(.md)`, `context.osml.type(.title)`.
@immutable
class OsmlTokens {
  const OsmlTokens({required this.color});

  /// The dark theme: two print inks, blue and mauve, on near-black paper.
  static const dark = OsmlTokens(color: _darkColor);

  /// The light theme: the same inks, deepened, on white paper.
  static const light = OsmlTokens(color: _lightColor);

  final Color Function(OsmlColor token) color;

  double space(OsmlSpace step) => step._pixels;

  TextStyle type(OsmlType step) => step._style;

  double typeSize(OsmlTypeSize size) => size._pixels;

  /// The width the letters of [step] are drawn at, as a part of their width in
  /// the font. A [TextStyle] cannot carry it.
  double horizontalScale(OsmlType step) => step.typeface._horizontalScale;
}

Color _darkColor(OsmlColor token) => token._dark;

Color _lightColor(OsmlColor token) => token._light;
