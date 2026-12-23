import 'package:flutter/widgets.dart';

import 'tokens.dart';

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
    _Mark('[', at: Offset(-0.81, -0.12), size: 0.77),
    _Mark('<', at: Offset(-0.19, -0.17), size: 1.62),
    _Mark(')', at: Offset(0.46, -0.12), size: 0.77, isFaint: true),
    _Mark(')', at: Offset(0.77, -0.12), size: 1.08, isFaint: true),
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
  more('...'),

  /// [more] in a row too low for a frame around it.
  moreInRow('[...]'),
  back('<'),
  forward('>'),
  seeAll('>>'),

  /// Opens what lies above, such as the player.
  up('^'),

  /// Closes to below, or opens a menu.
  down('v'),

  /// Also cancels, clears and removes, and marks what failed.
  close('x'),
  add('+'),
  minus('-'),
  ticked('[√]'),
  unticked('[ ]'),
  unpickable('[-]'),
  done('*'),
  pending('~'),
  attention('!'),
  question('?');

  const OsmlSign(String characters) : _typed = characters, _placed = const [];

  /// A sign of characters that are set over each other.
  const OsmlSign.placed(this._placed) : _typed = '';

  final String _typed;
  final List<_Mark> _placed;

  /// Every character of the sign, from left to right.
  String get characters =>
      _placed.isEmpty ? _typed : _placed.map((mark) => mark.character).join();
}

/// One character of a placed sign. All its measures are parts of the size the
/// sign is drawn at.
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
  /// Beside the words of a button or a menu, and in a round button.
  small(13),

  /// On its own, or over a word.
  regular(15),

  /// The main one of several, and beside a text of two lines.
  large(18);

  const SignSize(this._pixels);

  final double _pixels;
}

/// Draws [sign] in heavy letters. Its box is as wide as the characters, holds
/// all of a sign whose characters are placed, with its middle in the middle,
/// and grows with the text scale up to the cap.
class Sign extends StatelessWidget {
  const Sign(
    this.sign, {
    super.key,
    required this.label,
    this.size = SignSize.regular,
    this.ink = OsmlColor.text,
    this.isPrintedTwice = false,
  }) : assert(label != '', 'A sign needs a spoken label.');

  final OsmlSign sign;

  /// What a screen reader says in place of the characters: 'Settings'.
  final String label;
  final SignSize size;
  final OsmlColor ink;

  /// Whether a print in [OsmlColor.secondInk] shows under it, a little to the
  /// left and below. It takes no room of its own.
  final bool isPrintedTwice;

  @override
  Widget build(BuildContext context) =>
      throw UnimplementedError('${sign.name} at ${size._pixels}');
}
