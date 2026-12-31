import 'dart:math';

import 'package:flutter/widgets.dart';

import 'osml_theme.dart';
import 'text_scale_cap.dart';
import 'tokens.dart';
import 'typed_width.dart';

// The measures here are from the approved drawing: see tokens.dart.

/// Where a second print lies, from the first.
const _secondPrintShift = Offset(-1, 1.2);
const _secondPrintOpacity = 0.75;

/// The signs, each declared here and nowhere else with its characters.
enum OsmlSign {
  play('|>'),
  pause('||'),
  previous('<<-'),
  next('->>'),
  shuffle('>x>'),
  repeat('<-o'),

  /// A cabinet and its cone, with two waves of sound.
  speaker.placed([
    _Mark('[', at: Offset(-0.77, -0.11), size: 0.73),
    _Mark('<', at: Offset(-0.18, -0.16), size: 1.53),
    _Mark(')', at: Offset(0.44, -0.11), size: 0.73, isFaint: true),
    _Mark(')', at: Offset(0.73, -0.11), size: 1.02, isFaint: true),
  ]),
  playNext('>|'),
  queue(':='),

  /// A magnifier, for a search field.
  search.placed([
    _Mark('o', at: Offset(0, -0.1), size: 1),
    _Mark(r'\', at: Offset(0.52, 0.42), size: 0.8),
  ]),

  /// The magnifier in one line, beside [home] and [library].
  searchPage(r'o\'),
  home(r'/^\'),
  library('[#]'),
  settings('=o='),
  notifications('(!)'),
  album('[o]'),
  artist('(@)'),
  info('(i)'),
  download('v_'),
  convert('~>'),
  sort('^v'),
  undo('<-'),
  refresh('<~>'),
  more('...'),

  /// [more] in a row too low for a frame around it.
  moreInRow('[...]'),
  back('<'),
  forward('>'),
  seeAll('>>'),

  /// Opens what lies above, such as the player.
  up('^'),

  /// The arrow of a field that opens a list.
  down('v'),

  /// Closes what [up] opens. As tall as the capitals of the word beside it.
  closeDown('V'),

  /// Closes what stands at the right edge of the window.
  closeRight('>>'),

  /// Alone in a button that opens a menu. As tall as the capitals of the button
  /// beside it.
  openMenu('V'),

  /// Also cancels, clears and removes, and marks what failed.
  close('x'),
  add('+'),
  minus('-'),
  ticked('$boxLeft$boxTick$boxRight'),
  unticked('$boxLeft $boxRight'),
  unpickable('$boxLeft-$boxRight'),
  done('*'),
  pending('~'),
  attention('!'),
  question('?');

  const OsmlSign(String characters) : _typed = characters, _placed = const [];

  /// A sign of characters that are set over each other.
  const OsmlSign.placed(this._placed) : _typed = '';

  /// The parts of [ticked] and [unticked], for a box that is put together from
  /// them.
  static const boxLeft = '[';
  static const boxTick = '√';
  static const boxRight = ']';

  final String _typed;
  final List<_Mark> _placed;

  /// Every character of the sign, from left to right.
  String get characters => _marks.map((mark) => mark.character).join();

  List<_Mark> get _marks =>
      _placed.isEmpty ? [_Mark(_typed, at: Offset.zero, size: 1)] : _placed;
}

/// One character of a placed sign, or all of a typed one. All its measures are
/// parts of the size the sign is drawn at.
@immutable
class _Mark {
  const _Mark(
    this.character, {
    required this.at,
    required this.size,
    this.isFaint = false,
  });

  final String character;

  /// The middle of the character, from the middle of the sign.
  final Offset at;
  final double size;

  /// Whether it is drawn in [OsmlColor.textMuted] in a sign that is in
  /// [OsmlColor.text].
  final bool isFaint;
}

/// The sizes a sign is drawn at, smallest first.
enum SignSize {
  /// In the round buttons of the mini player.
  miniPlayer(9.6, letterSpacing: -0.3),

  /// In the round buttons of the player bar of a wide frame.
  mini(10),

  /// In a small button, and in a small box of its own.
  extraSmall(11.6),

  /// As large as the letters of a button and as far apart, for a sign that is
  /// typed like a word: '...'.
  word.ofStep(.detail, letterSpacing: 1.4),

  /// The main one in the mini player.
  miniPlayerMain(13.3, letterSpacing: -0.4),

  /// Beside the words of any other button and of a menu, alone in a button
  /// without a ground, in most round buttons, and for what clears a field.
  small(13.7),

  /// On its own, over a word, and as a tick box, also that of a chip.
  regular(15),

  /// The main one of several, and beside a text of two lines.
  large(18),

  /// The mark of a banner, and the main one of several on a wide page.
  extraLarge(20);

  const SignSize(double this._pixels, {double letterSpacing = 0})
    : _step = null,
      _spacing = letterSpacing;

  const SignSize.ofStep(OsmlType this._step, {double letterSpacing = 0})
    : _pixels = null,
      _spacing = letterSpacing;

  /// Null for the size of [_step].
  final double? _pixels;
  final OsmlType? _step;

  /// The room after each character, at the text scale 1; below 0 they stand
  /// closer together than typed.
  final double _spacing;

  double _pixelsIn(OsmlTokens osml) => _pixels ?? osml.type(_step!).fontSize!;
}

/// How thick the characters of a sign are.
enum SignWeight {
  /// For what stands back, such as a page that is not the open one or an empty
  /// box, and for a sign in the place of a label.
  regular(FontWeight(540)),
  heavy(FontWeight.w800);

  const SignWeight(this._weight);

  final FontWeight _weight;
}

/// Draws [sign] in typed characters. Its box is as wide as they are, holds all
/// of a sign whose characters are placed, with its middle in the middle, and
/// grows with the text scale up to the cap.
class Sign extends StatelessWidget {
  const Sign(
    this.sign, {
    super.key,
    required this.label,
    this.size = SignSize.regular,
    this.weight = SignWeight.heavy,
    this.ink = OsmlColor.text,
    this.isPrintedTwice = false,
  }) : assert(label != '', 'A sign needs a spoken label.');

  final OsmlSign sign;

  /// What a screen reader says in place of the characters: 'Settings'.
  final String label;
  final SignSize size;
  final SignWeight weight;
  final OsmlColor ink;

  /// Whether a print in [OsmlColor.secondInk] shows under it, a little to the
  /// left and below. It takes no room of its own.
  final bool isPrintedTwice;

  /// How wide it is at [context], which is below an [OsmlTextScaleCap].
  double widthAt(BuildContext context) {
    final scale = textScaleOf(context);
    final style = _styleIn(context.osml);
    final pixels = size._pixelsIn(context.osml);
    return sign._marks
        .map((mark) {
          final character = TextSpan(
            text: mark.character,
            style: style.copyWith(
              fontSize: pixels * mark.size,
              letterSpacing: size._spacing * scale,
            ),
          );
          return typedWidth(context, character) +
              2 * mark.at.dx.abs() * pixels * scale;
        })
        .reduce(max);
  }

  TextStyle _styleIn(OsmlTokens osml) =>
      osml.type(.body).copyWith(fontWeight: weight._weight);

  @override
  Widget build(BuildContext context) => OsmlTextScaleCap(
    child: Semantics(
      label: label,
      excludeSemantics: true,
      child: Builder(builder: _buildPrints),
    ),
  );

  /// [context] is below the [OsmlTextScaleCap].
  Widget _buildPrints(BuildContext context) {
    final osml = context.osml;
    final pixels = size._pixelsIn(osml);
    final scaledSize = MediaQuery.textScalerOf(context).scale(pixels);
    final style = _styleIn(osml);
    final secondInk = osml
        .color(.secondInk)
        .withValues(alpha: _secondPrintOpacity);

    Widget printIn(Color Function(_Mark mark) inkOf) => Stack(
      alignment: Alignment.center,
      children: [
        for (final mark in sign._marks)
          _centredAt(
            mark.at * scaledSize,
            Text(
              mark.character,
              softWrap: false,
              textScaler: TextScaler.noScaling,
              style: style.copyWith(
                fontSize: scaledSize * mark.size,
                letterSpacing: size._spacing * scaledSize / pixels,
                color: inkOf(mark),
              ),
            ),
          ),
      ],
    );

    // Where there is less room than the sign needs, it is drawn past its box
    // and its characters keep their places.
    return OverflowBox(
      fit: .deferToChild,
      minWidth: 0,
      maxWidth: double.infinity,
      minHeight: 0,
      maxHeight: double.infinity,
      child: Stack(
        children: [
          if (isPrintedTwice)
            Transform.translate(
              offset: _secondPrintShift,
              child: printIn((_) => secondInk),
            ),
          printIn(
            (mark) =>
                osml.color(mark.isFaint && ink == .text ? .textMuted : ink),
          ),
        ],
      ),
    );
  }
}

/// [child] with its middle at [shift] from the middle of the box around it,
/// which is just large enough for that.
Widget _centredAt(Offset shift, Widget child) => Padding(
  padding: EdgeInsets.only(
    left: max(0, 2 * shift.dx),
    right: max(0, -2 * shift.dx),
    top: max(0, 2 * shift.dy),
    bottom: max(0, -2 * shift.dy),
  ),
  child: child,
);
