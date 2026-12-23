import 'package:frontend/ui/design/tokens.dart';

/// Letters, digits and marks of written text.
const _text =
    r''' !"#$%&'()*+,-./0123456789:;<=>?@'''
    r'''ABCDEFGHIJKLMNOPQRSTUVWXYZ[\]^_`'''
    r'''abcdefghijklmnopqrstuvwxyz{|}~'''
    '·–’“”…';

/// Everything the app draws as characters, with a type step of the typeface
/// that draws it. A new drawing adds an entry, or its characters to one.
final drawnCharacters = <({String what, OsmlType step, String characters})>[
  (what: 'text', step: .body, characters: _text),
  (what: 'headlines', step: .display, characters: _text),
  (what: 'frames and rules', step: .body, characters: r"+-=~_|:!.;'`,^v8<"),
  (
    what: 'plates',
    step: .body,
    characters: r""".:;+x%#@,coO08*?&$M-~='`^"/(X\)Y!|][H1lI{}""",
  ),
  (what: 'slabs', step: .body, characters: "#=MW8:'"),
  (what: 'grain and streaks', step: .body, characters: ".,'`:;*+~-|!"),
  (
    what: 'signs',
    step: .body,
    characters:
        r'|> || <<- ->> >x> <-o <- ~> v_ ^v := =o= o\ /^\ ... '
        '[ ] [-] [#] [o] (@) (i) (!) < > ^ x + √',
  ),
];
