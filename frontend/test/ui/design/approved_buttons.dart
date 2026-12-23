import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/round_button.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'approved_screens.dart';

/// A part where an approved page has it. [letters] is where all it types begins
/// and how wide that is, null where the page does not tell it. They stand
/// [rise] above a line in the middle of the part, by the pixels of the picture.
/// [frame] is its frame or slab, null where it has none.
typedef DrawnPart = ({
  Rect at,
  Widget part,
  String typed,
  ({double left, double width})? letters,
  double rise,
  Rect? frame,
});

/// The parts an approved page has of buttons and chips.
class DrawnButtons {
  const DrawnButtons(
    this.name,
    this.screen,
    this.parts, {
    this.isApprovedInLight = true,
    this.ground = OsmlColor.background,
    this.bar,
  });

  final String name;
  final Size screen;
  final List<DrawnPart> parts;
  final bool isApprovedInLight;

  /// What [parts] stand on.
  final OsmlColor ground;

  /// The bar along the bottom of the page, on [OsmlColor.panel], with its upper
  /// edge and the parts on it.
  final ({double top, List<DrawnPart> parts})? bar;

  List<DrawnPart> get allParts => [...parts, ...?bar?.parts];
}

void _ignore() {}

/// A button that fills [at], 44 pixels high as most are.
DrawnPart _button(
  String label,
  (double left, double top, double width) at,
  (double left, double width)? letters, {
  required String typed,
  ButtonKind kind = .outlined,
  ButtonSize size = .regular,
  OsmlSign? sign,
  bool opensMenu = false,
  bool enabled = true,
  double height = 44,
  double frameInset = 0,
  double? rise,
}) => (
  at: Rect.fromLTWH(at.$1, at.$2, at.$3, height),
  part: Button(
    label: label,
    kind: kind,
    size: size,
    sign: sign,
    opensMenu: opensMenu,
    enabled: enabled,
    onTap: _ignore,
  ),
  typed: typed,
  letters: letters == null ? null : (left: letters.$1, width: letters.$2),
  rise: rise ?? (size == .small || kind == .textOnly ? 1.5 : 0),
  frame: kind == .textOnly
      ? null
      : Rect.fromLTRB(
          at.$1,
          at.$2 + frameInset,
          at.$1 + at.$3,
          at.$2 + height - frameInset,
        ),
);

/// The '...' of a page, which opens the menu of what the page shows.
DrawnPart _more((double left, double top, double width) at, double letters) => (
  at: Rect.fromLTWH(at.$1, at.$2, at.$3, 44),
  part: const Button.signOnly(sign: .more, label: 'More', onTap: _ignore),
  typed: '...',
  letters: (left: letters, width: 28.2),
  rise: 0,
  frame: Rect.fromLTWH(at.$1, at.$2, at.$3, 44),
);

/// A button at the end of a row of a list.
DrawnPart _rowButton(
  String label,
  (double left, double top, double width) at,
  (double left, double width) letters, {
  required String typed,
  ButtonKind kind = .outlined,
}) => _button(
  label,
  at,
  letters,
  typed: typed,
  kind: kind,
  size: .low,
  frameInset: 4,
);

DrawnPart _back(
  double left,
  double top,
  double width,
  double letters, {
  ButtonKind kind = .quiet,
}) => _button(
  'Back',
  (left, top, width),
  (letters, 65.8),
  typed: '<BACK',
  kind: kind,
  sign: .back,
);

/// The buttons of the player in a row with its top at [top], each with the left
/// edge of its button and of its sign. Shuffle and repeat are on.
List<DrawnPart> _controls(
  double top,
  RoundButtonSize size,
  List<(OsmlSign, String, double left, double letters, double width)> controls,
) => [
  for (final (sign, label, left, letters, width) in controls)
    (
      at: Rect.fromLTWH(left, top, 44, 44),
      part: RoundButton(
        sign: sign,
        label: label,
        size: size,
        isOn: sign == .shuffle || sign == .repeat ? true : null,
        onTap: _ignore,
      ),
      typed: sign.characters,
      letters: (left: letters, width: width),
      rise: 0,
      frame: null,
    ),
];

/// The chip that narrows the Library to what is on this device, on a phone.
DrawnPart approvedDownloadedChip({required bool isChosen}) => (
  at: const Rect.fromLTWH(196, 166, 178, 44),
  part: Chip(label: 'Downloaded', isChosen: isChosen, onTap: _ignore),
  typed: isChosen ? '[√]Downloaded' : '[]Downloaded',
  letters: (left: 202, width: 126),
  rise: 0,
  frame: null,
);

final approvedButtons = [
  _albumCompact,
  _albumWide,
  _albumSelect,
  _uploadsCompact,
  _uploadsWide,
  _downloadedCompact,
  _downloadedWide,
  _deleteCompact,
  _deleteWide,
  _convert,
  _albums,
  _tracksOffline,
  _settings,
  _playerCompact,
  _playerWide,
];

final _albumCompact = DrawnButtons('album', compact, [
  _back(10, 4, 95.8, 25),
  _button(
    'Play',
    (18, 506, 136),
    (54.3, 63.4),
    typed: '|>PLAY',
    kind: .primary,
    sign: .play,
  ),
  _button(
    'Shuffle',
    (166, 506, 146),
    (189, 100),
    typed: '>x>SHUFFLE',
    sign: .shuffle,
  ),
  _more((324, 506, 50), 334.9),
  _button(
    'Download album',
    (18, 560, 153.2),
    (30, 129.2),
    typed: 'v_DOWNLOADALBUM',
    size: .small,
    sign: .download,
  ),
  _button(
    'Select',
    (274, 614, 100),
    (286, 76),
    typed: '[]SELECT',
    size: .small,
    sign: .unticked,
  ),
  ..._controls(739.5, .small, const [
    (.previous, 'Previous', 242, 254.3, 18.3),
    (.pause, 'Pause', 286, 299, 17),
    (.next, 'Next', 330, 342.3, 18.3),
  ]),
]);

final _albumWide = DrawnButtons(
  'album',
  wide,
  [
    _button(
      'Shuffle library',
      (848.8, 8, 201.2),
      (861.8, 175.2),
      typed: '>x>SHUFFLELIBRARY',
      sign: .shuffle,
    ),
    _back(40, 72, 103.6, 58.9, kind: .firstInk),
    _button(
      'Go to artist',
      (62, 572, 155.2),
      (74, 131.2),
      typed: '(@)GOTOARTIST',
      size: .small,
      rise: 0.5,
      sign: .artist,
    ),
    _button(
      'Play',
      (470, 216, 132),
      (504.3, 63.4),
      typed: '|>PLAY',
      kind: .primary,
      sign: .play,
    ),
    _button(
      'Shuffle',
      (616, 216, 150),
      (641, 100),
      typed: '>x>SHUFFLE',
      sign: .shuffle,
    ),
    _button('Play next', (780, 216, 136), (805.7, 84.6), typed: 'PLAYNEXT'),
    _button(
      'Download album',
      (470, 274, 163.4),
      (482, 139.4),
      typed: 'v_DOWNLOADALBUM',
      size: .small,
      rise: 0.5,
      sign: .download,
    ),
    _button(
      'Select',
      (1110, 274, 106),
      (1122, 82),
      typed: '[]SELECT',
      size: .small,
      rise: 0.5,
      sign: .unticked,
    ),
  ],
  bar: (
    top: 726,
    parts: [
      ..._controls(747, .small, const [
        (.shuffle, 'Shuffle', 668, 679.7, 19.6),
        (.previous, 'Previous', 714, 725.7, 19.6),
        (.pause, 'Pause', 760, 772.5, 18.1),
        (.next, 'Next', 806, 817.7, 19.6),
        (.repeat, 'Repeat', 852, 863.7, 19.6),
      ]),
      _button(
        'Now playing',
        (912, 747, 164),
        (933.6, 120.8),
        typed: '^NOWPLAYING',
        sign: .up,
      ),
      _button(
        'Queue 7',
        (1090, 747, 126),
        (1107.2, 91.6),
        typed: ':=QUEUE7',
        sign: .queue,
      ),
    ],
  ),
);

final _albumSelect = DrawnButtons(
  'album_select',
  compact,
  [
    _button(
      'Cancel',
      (274, 56, 100),
      (293.6, 60.8),
      typed: 'xCANCEL',
      kind: .quiet,
      size: .small,
      sign: .close,
    ),
  ],
  bar: (
    top: 671,
    parts: [
      _button(
        'Cancel',
        (258, 678, 116),
        (279.1, 73.8),
        typed: 'xCANCEL',
        kind: .quiet,
        sign: .close,
      ),
      _button(
        'Play',
        (16, 730, 112.7),
        (40.6, 63.4),
        typed: '|>PLAY',
        kind: .primary,
        sign: .play,
      ),
      _button(
        'Play next',
        (138.7, 730, 112.7),
        (152.7, 84.6),
        typed: 'PLAYNEXT',
      ),
    ],
  ),
  isApprovedInLight: false,
);

final _uploadsCompact = DrawnButtons('uploads', compact, [
  _back(10, 4, 95.8, 25),
  _button(
    'Add files',
    (14, 136, 176),
    (59.7, 84.6),
    typed: 'ADDFILES',
    kind: .primary,
  ),
  _button('Add folder', (200, 136, 176), (241, 94), typed: 'ADDFOLDER'),
  _rowButton('Cancel', (291.6, 521, 84.4), (305.6, 56.4), typed: 'CANCEL'),
  _rowButton('Cancel', (291.6, 599, 84.4), (305.6, 56.4), typed: 'CANCEL'),
]);

final _uploadsWide = DrawnButtons('uploads', wide, [
  _button(
    'Add files',
    (904, 72, 150),
    (936.7, 84.6),
    typed: 'ADDFILES',
    kind: .primary,
  ),
  _button('Add folder', (1066, 72, 150), (1094, 94), typed: 'ADDFOLDER'),
  _rowButton(
    'Review tags',
    (646.6, 460, 133.4),
    (661.6, 103.4),
    typed: 'REVIEWTAGS',
    kind: .primary,
  ),
  _rowButton(
    'Show file',
    (665.4, 522, 114.6),
    (680.4, 84.6),
    typed: 'SHOWFILE',
  ),
  _rowButton('Dismiss', (684.2, 584, 95.8), (699.2, 65.8), typed: 'DISMISS'),
  _rowButton(
    'Upload anyway',
    (627.8, 646, 152.2),
    (642.8, 122.2),
    typed: 'UPLOADANYWAY',
  ),
]);

final _downloadedCompact = DrawnButtons('downloaded', compact, [
  _back(10, 4, 95.8, 25),
  _button(
    'Select',
    (272, 4, 104),
    (278.7, 90.6),
    typed: '[]SELECT',
    sign: .unticked,
  ),
  _button(
    'Shuffle downloaded',
    (14, 198, 218),
    (21.3, 203.4),
    typed: '>x>SHUFFLEDOWNLOADED',
    sign: .shuffle,
  ),
]);

final _downloadedWide = DrawnButtons('downloaded', wide, [
  _button(
    'Shuffle downloaded',
    (982.6, 72, 233.4),
    (997.6, 203.4),
    typed: '>x>SHUFFLEDOWNLOADED',
    sign: .shuffle,
  ),
  _button(
    'Sort: Recent',
    (938, 252, 156),
    (950, 131),
    typed: 'Sort:Recentv',
    opensMenu: true,
  ),
  _button(
    'Select',
    (1106, 252, 110),
    (1115.7, 90.6),
    typed: '[]SELECT',
    sign: .unticked,
  ),
]);

/// The two answers of a dialog in [width] each, the first one at [left].
List<DrawnPart> _deleteAnswers(
  double left,
  double second,
  double width,
  double y,
) => [
  _button(
    'Cancel',
    (left, y, width),
    null,
    typed: 'CANCEL',
    kind: .primary,
    height: 48,
  ),
  _button(
    'Delete',
    (second, y, width),
    null,
    typed: 'DELETE',
    kind: .destructive,
    height: 48,
  ),
];

final _deleteCompact = DrawnButtons(
  'dialog_delete',
  compact,
  _deleteAnswers(34, 201, 155, 533),
  isApprovedInLight: false,
  ground: .panelAlt,
);

final _deleteWide = DrawnButtons(
  'dialog_delete',
  wide,
  _deleteAnswers(456, 647, 177, 511),
  isApprovedInLight: false,
  ground: .panelAlt,
);

final _convert = DrawnButtons(
  'dialog_convert_alac',
  compact,
  [
    _button('Cancel', (30, 634, 155.5), null, typed: 'CANCEL', height: 48),
    _button(
      'Convert',
      (197.5, 634, 155.5),
      null,
      typed: 'CONVERT',
      kind: .primary,
      enabled: false,
      height: 48,
    ),
  ],
  isApprovedInLight: false,
  ground: .panelAlt,
);

final _albums = DrawnButtons('albums', compact, [
  _button(
    'Recently added',
    (16, 166, 168),
    (28, 143),
    typed: 'Recentlyaddedv',
    opensMenu: true,
  ),
  approvedDownloadedChip(isChosen: false),
]);

final _tracksOffline = DrawnButtons('banners', compact, [
  approvedDownloadedChip(isChosen: true),
], isApprovedInLight: false);

final _settings = DrawnButtons('settings', compact, [
  _back(10, 4, 95.8, 25),
  for (final top in [204.0, 298.0])
    _button(
      'Change',
      (293, top, 81),
      (293, 81),
      typed: 'Change>',
      kind: .textOnly,
      sign: .forward,
    ),
]);

final _playerCompact = DrawnButtons('player', compact, [
  _button(
    'Close',
    (10, 4, 105.2),
    (25, 75.2),
    typed: 'VCLOSE',
    kind: .quiet,
    sign: .closeDown,
  ),
  _more((332, 4, 48), 341.9),
  ..._controls(498, .regular, const [
    (.shuffle, 'Shuffle', 29, 38, 25),
    (.previous, 'Previous', 87, 96, 25),
    (.pause, 'Pause', 145, 155.2, 22.7),
    (.next, 'Next', 203, 212, 25),
    (.repeat, 'Repeat', 261, 270, 25),
  ]),
]);

final _playerWide = DrawnButtons('player', wide, [
  _more((1168, 92, 48), 1177.9),
  ..._controls(312, .large, const [
    (.shuffle, 'Shuffle', 716, 723.7, 27.6),
    (.previous, 'Previous', 786, 793.7, 27.6),
    (.pause, 'Pause', 856, 865, 24.9),
    (.next, 'Next', 926, 933.7, 27.6),
    (.repeat, 'Repeat', 996, 1003.7, 27.6),
  ]),
]);
