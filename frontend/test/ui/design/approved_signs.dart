import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

const compact = Size(390, 844);
const wide = Size(1280, 800);

/// Where an approved page has the characters of a sign, how wide they are
/// together, and the text size they are set in. The size is null for a sign of
/// placed characters, and the width where the page does not tell it.
typedef DrawnLetters = ({Offset middle, double? width, double? size});

/// A sign where an approved page has it. [target] is what is pressed, when the
/// sign is the name of it, and [isOnSlab] says that this is filled with the
/// text colour.
class DrawnSign {
  const DrawnSign(
    this.sign,
    this.label,
    this.letters, {
    this.target,
    this.size = SignSize.small,
    this.weight = SignWeight.heavy,
    this.ink = OsmlColor.text,
    this.isPrintedTwice = false,
    this.isOnSlab = false,
  });

  final OsmlSign sign;
  final String label;
  final DrawnLetters letters;
  final Rect? target;
  final SignSize size;
  final SignWeight weight;
  final OsmlColor ink;
  final bool isPrintedTwice;
  final bool isOnSlab;
}

/// What an approved page has of signs, tick boxes and switches, each where it
/// has them, with the words beside a sign.
class DrawnPage {
  const DrawnPage(
    this.name,
    this.screen, {
    this.isApprovedInLight = true,
    this.signs = const [],
    this.words = const {},
    this.tickBoxes = const {},
    this.switches = const {},
  });

  final String name;
  final Size screen;
  final bool isApprovedInLight;
  final List<DrawnSign> signs;
  final Map<Rect, String> words;

  /// By the rectangle of the characters.
  final Map<Rect, ({String label, TickBoxLook look})> tickBoxes;

  /// By the rectangle of the box, without the word.
  final Map<Rect, ({String label, bool isOn})> switches;
}

Rect _at(double left, double top, double width, double height) =>
    Rect.fromLTWH(left, top, width, height);

/// The size comes from the height: a line of 14.24 is 18 high on every approved
/// page, but its characters are set closer or wider.
DrawnLetters _letters(double left, double top, double width, double height) => (
  middle: _at(left, top, width, height).center,
  width: width,
  size: height * 14.24 / 18,
);

DrawnLetters _around(double x, double y, {double? size}) =>
    (middle: Offset(x, y), width: null, size: size);

final approvedPages = [
  _playerCompact,
  _playerWide,
  _volume,
  _settingsCompact,
  _settingsWide,
  _homeCompact,
  _homeWide,
  _searchCompact,
  _searchWide,
  _bannersCompact,
  _bannersWide,
  _menu,
  _album,
  _undo,
  _deletions,
  _notifications,
  _tickBoxes,
];

/// One of the round buttons of the player.
DrawnSign _control(
  OsmlSign sign,
  String label,
  Offset middle,
  DrawnLetters letters, {
  SignSize size = SignSize.small,
  bool isOn = false,
}) => DrawnSign(
  sign,
  label,
  letters,
  target: Rect.fromCenter(center: middle, width: 44, height: 44),
  size: size,
  ink: isOn ? .firstInk : .text,
  isPrintedTwice: true,
);

/// The buttons that play, in a row with its middle at [y], each with the middle
/// of its button across. Pause is set in [pauseSize], the others in [size], and
/// shuffle and repeat are on.
List<DrawnSign> _controls(
  double y,
  List<(OsmlSign, String, double, DrawnLetters)> controls, {
  required SignSize size,
  required SignSize pauseSize,
}) => [
  for (final (sign, label, x, letters) in controls)
    _control(
      sign,
      label,
      Offset(x, y),
      letters,
      size: sign == .pause ? pauseSize : size,
      isOn: sign == .shuffle || sign == .repeat,
    ),
];

/// The signs of the bottom bar. That of the [open] page stands on a slab.
List<DrawnSign> _bottomBar({OsmlSign? open}) => [
  for (final (index, (sign, label, left, width)) in const [
    (OsmlSign.home, 'Home', 34.8, 28.4),
    (OsmlSign.library, 'Library', 131.8, 28.4),
    (OsmlSign.searchPage, 'Search', 234.5, 19.0),
    (OsmlSign.queue, 'Queue 7', 331.5, 19.0),
  ].indexed)
    DrawnSign(
      sign,
      label,
      _letters(left, 792, width, 19),
      target: sign == open
          ? _at(index * 97.5 + 10, 789, 78, 40)
          : _at(index * 97.5, 788, 97.5, 44),
      size: .regular,
      weight: sign == open ? .heavy : .regular,
      ink: switch (sign) {
        _ when sign == open => .textInverse,
        .queue => .text,
        _ => .textMuted,
      },
      isOnSlab: sign == open,
    ),
];

final _playerCompact = DrawnPage(
  'player',
  compact,
  signs: [
    DrawnSign(
      .closeDown,
      'Close',
      _letters(25, 17, 9.4, 16),
      target: _at(10, 4, 105.2, 44),
      size: .word,
      weight: .regular,
      ink: .textMuted,
    ),
    DrawnSign(
      .more,
      '...',
      _letters(341.9, 17, 28.2, 16),
      target: _at(332, 4, 48, 44),
      size: .word,
      weight: .regular,
    ),
    ..._controls(
      520,
      [
        (.shuffle, 'shuffle', 51, _letters(39, 511.1, 24, 16.8)),
        (.previous, 'prev', 109, _letters(97, 511.1, 24, 16.8)),
        (.pause, 'pause', 167, _letters(156.2, 508.1, 21.7, 22.8)),
        (.next, 'next', 225, _letters(213, 511.1, 24, 16.8)),
        (.repeat, 'repeat', 283, _letters(271, 511.1, 24, 16.8)),
      ],
      size: .small,
      pauseSize: .large,
    ),
    _control(.speaker, 'volume', const Offset(341, 520), _around(341, 520)),
    DrawnSign(
      .album,
      'ALBUM',
      _letters(38.8, 593, 22.8, 14.2),
      target: _at(16, 580, 114, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .artist,
      'ARTIST',
      _letters(157, 593, 22.8, 14.2),
      target: _at(138, 580, 114, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .download,
      'DOWNLOAD',
      _letters(275.2, 593, 15.2, 14.2),
      target: _at(260, 580, 114, 44),
      size: .chip,
      ink: .firstInk,
    ),
    ..._bottomBar(),
  ],
  words: {
    _at(53.2, 17, 47, 16): 'CLOSE',
    _at(69.2, 593, 38, 14.2): 'ALBUM',
    _at(187.4, 593, 45.6, 14.2): 'ARTIST',
    _at(298, 593, 60.8, 14.2): 'DOWNLOAD',
  },
);

final _playerWide = DrawnPage(
  'player',
  wide,
  signs: [
    DrawnSign(
      .more,
      '...',
      _letters(1177.9, 105, 28.2, 16),
      target: _at(1168, 92, 48, 44),
      size: .word,
      weight: .regular,
    ),
    ..._controls(
      334,
      [
        (.shuffle, 'shuffle', 738, _letters(724.7, 324.1, 26.6, 18.7)),
        (.previous, 'prev', 808, _letters(794.7, 324.1, 26.6, 18.7)),
        (.pause, 'pause', 878, _letters(866, 320.9, 23.9, 25.2)),
        (.next, 'next', 948, _letters(934.7, 324.1, 26.6, 18.7)),
        (.repeat, 'repeat', 1018, _letters(1004.7, 324.1, 26.6, 18.7)),
      ],
      size: .regular,
      pauseSize: .extraLarge,
    ),
    _control(.speaker, 'volume', const Offset(1194, 334), _around(1194, 334)),
  ],
);

final _volume = DrawnPage(
  'player_volume',
  compact,
  isApprovedInLight: false,
  signs: [
    _control(
      .speaker,
      'volume',
      const Offset(341, 520),
      _around(341, 520),
      isOn: true,
    ),
    for (final (sign, label, left) in const [
      (OsmlSign.minus, 'Quieter', 66.0),
      (OsmlSign.add, 'Louder', 341.0),
    ])
      DrawnSign(
        sign,
        label,
        _letters(left, 576, 9, 18),
        size: .regular,
        weight: .regular,
      ),
  ],
  words: {_at(24, 576, 27, 18): '70%'},
);

final _settingsCompact = DrawnPage(
  'settings',
  compact,
  signs: [
    DrawnSign(
      .back,
      'Back',
      _letters(25, 17, 9.4, 16),
      target: _at(10, 4, 95.8, 44),
      size: .word,
      weight: .regular,
      ink: .textMuted,
    ),
    DrawnSign(
      .search,
      'Search settings',
      _around(40, 80),
      size: .regular,
      ink: .textMuted,
    ),
  ],
  words: {_at(53.2, 17, 37.6, 16): 'BACK'},
  switches: {
    _at(290, 361, 36.6, 25.3): (label: 'Wi-Fi-only downloads', isOn: true),
    _at(290, 415, 36.6, 25.3): (label: 'Notify about changes', isOn: true),
  },
);

final _settingsWide = DrawnPage(
  'settings',
  wide,
  signs: [
    DrawnSign(
      .done,
      'online',
      _around(54, 606, size: 15),
      size: .regular,
      ink: .success,
    ),
  ],
  switches: {
    _at(660, 277, 36.6, 25.3): (label: 'Wi-Fi-only downloads', isOn: true),
    _at(660, 331, 36.6, 25.3): (label: 'Notify about changes', isOn: true),
    _at(1156, 183, 36.6, 25.3): (label: 'Reduce motion', isOn: false),
  },
);

final _homeCompact = DrawnPage(
  'home',
  compact,
  signs: [
    DrawnSign(
      .settings,
      'Settings',
      _letters(183.3, 18, 25.2, 17.7),
      target: _at(174, 6, 128, 44),
      ink: .textMuted,
    ),
    DrawnSign(
      .notifications,
      '3',
      _letters(320.2, 18, 25.2, 17.7),
      target: _at(310, 6, 64, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .pause,
      'Pause',
      _letters(58.6, 362, 16.8, 17.7),
      target: _at(20, 350, 150, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .up,
      'Open player',
      _letters(215.6, 362, 8.4, 17.7),
      target: _at(182, 350, 188, 44),
    ),
    ..._controls(
      761.5,
      [
        (.previous, 'prev', 264, _letters(255.3, 754.9, 17.3, 12.2)),
        (.pause, 'pause', 308, _letters(300, 752.6, 16, 16.8)),
        (.next, 'next', 352, _letters(343.3, 754.9, 17.3, 12.2)),
      ],
      size: .mini,
      pauseSize: .small,
    ),
    ..._bottomBar(open: .home),
  ],
  words: {
    _at(217.5, 19, 75.2, 16): 'SETTINGS',
    _at(233, 363, 103.4, 16): 'OPEN PLAYER',
  },
);

final _homeWide = DrawnPage(
  'home',
  wide,
  signs: [
    DrawnSign(
      .pause,
      'Pause',
      _letters(390.6, 272, 16.8, 17.7),
      target: _at(352, 260, 150, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .up,
      'Open player',
      _letters(543.6, 272, 8.4, 17.7),
      target: _at(516, 260, 176, 44),
    ),
    DrawnSign(
      .album,
      'GO TO ALBUM',
      _letters(364, 359, 24.6, 15.2),
      target: _at(352, 346, 147, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .artist,
      'GO TO ARTIST',
      _letters(525, 359, 24.6, 15.2),
      target: _at(513, 346, 155.2, 44),
      size: .chip,
      ink: .firstInk,
    ),
    ..._controls(
      769,
      [
        (.shuffle, 'shuffle', 690, _letters(680.7, 762, 18.6, 13.1)),
        (.previous, 'prev', 736, _letters(726.7, 762, 18.6, 13.1)),
        (.pause, 'pause', 782, _letters(773.5, 759.5, 17.1, 18)),
        (.next, 'next', 828, _letters(818.7, 762, 18.6, 13.1)),
        (.repeat, 'repeat', 874, _letters(864.7, 762, 18.6, 13.1)),
      ],
      size: .mini,
      pauseSize: .small,
    ),
  ],
  words: {
    _at(561, 273, 103.4, 16): 'OPEN PLAYER',
    _at(396.8, 359, 90.2, 15.2): 'GO TO ALBUM',
    _at(557.8, 359, 98.4, 15.2): 'GO TO ARTIST',
  },
);

final _searchCompact = DrawnPage(
  'search',
  compact,
  signs: [
    DrawnSign(
      .shuffle,
      'SHUFFLE RESULTS',
      _letters(26, 89, 22.8, 14.2),
      target: _at(14, 76, 168.4, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .sort,
      'SORT',
      _letters(208.4, 89, 15.2, 14.2),
      target: _at(196.4, 76, 77.2, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .unticked,
      'SELECT',
      _letters(299.6, 89, 22.8, 14.2),
      target: _at(287.6, 76, 100, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .play,
      '|>',
      _letters(245, 498, 18, 19),
      target: _at(232, 486, 44, 44),
      size: .regular,
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .seeAll,
      '>>',
      _letters(347, 498, 18, 19),
      target: _at(334, 486, 44, 44),
      size: .regular,
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .more,
      '...',
      _letters(338.5, 596, 27, 17.7),
      target: _at(330, 583, 44, 44),
    ),
  ],
  words: {
    _at(56.4, 89, 114, 14.2): 'SHUFFLE RESULTS',
    _at(231.2, 89, 30.4, 14.2): 'SORT',
    _at(330, 89, 45.6, 14.2): 'SELECT',
  },
);

final _searchWide = DrawnPage(
  'search',
  wide,
  signs: [
    DrawnSign(
      .shuffle,
      'SHUFFLE RESULTS',
      _letters(76, 159, 24.6, 15.2),
      target: _at(64, 146, 179.8, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .sort,
      'SORT',
      _letters(269.8, 159, 16.4, 15.2),
      target: _at(257.8, 146, 81.4, 44),
      size: .chip,
      ink: .firstInk,
    ),
    DrawnSign(
      .unticked,
      'SELECT',
      _letters(365.2, 159, 24.6, 15.2),
      target: _at(353.2, 146, 106, 44),
      size: .chip,
      ink: .firstInk,
    ),
  ],
  words: {
    _at(108.8, 159, 123, 15.2): 'SHUFFLE RESULTS',
    _at(294.4, 159, 32.8, 15.2): 'SORT',
    _at(398, 159, 49.2, 15.2): 'SELECT',
  },
);

/// The signs of a banner, with its [mark], and of the row under it, which
/// begins with [more].
List<DrawnSign> _bannerSigns({
  required Offset mark,
  required Offset more,
  required DrawnLetters forward,
  required Offset dismissBanner,
  required Offset dismissRow,
}) => [
  DrawnSign(
    .close,
    'Offline',
    _around(mark.dx, mark.dy, size: 20),
    size: .extraLarge,
    ink: .warning,
  ),
  DrawnSign(
    .add,
    'More',
    _around(more.dx, more.dy, size: 16),
    size: .regular,
    ink: .secondInk,
  ),
  DrawnSign(.forward, 'Open', forward, size: .regular, ink: .firstInk),
  for (final corner in [dismissBanner, dismissRow])
    DrawnSign(
      .close,
      'dismiss',
      _around(corner.dx + 22, corner.dy + 22.6, size: 12),
      target: corner & const Size(44, 44),
      size: .chip,
      ink: .textMuted,
    ),
];

final _bannersCompact = DrawnPage(
  'banners',
  compact,
  isApprovedInLight: false,
  signs: [
    DrawnSign(
      .notifications,
      '3',
      _letters(196.2, 20, 25.2, 17.7),
      target: _at(182, 8, 72, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .shuffle,
      'Shuffle',
      _letters(270.9, 20, 25.2, 17.7),
      target: _at(262, 8, 52, 44),
    ),
    DrawnSign(
      .settings,
      'Settings',
      _letters(330.9, 20, 25.2, 17.7),
      target: _at(322, 8, 52, 44),
      ink: .textMuted,
    ),
    ..._bannerSigns(
      mark: const Offset(34, 627),
      more: const Offset(32, 684),
      forward: _letters(309, 674, 9, 18),
      dismissBanner: const Offset(330, 605),
      dismissRow: const Offset(334, 662),
    ),
  ],
  words: {
    _at(54, 607, 63, 18): 'Offline',
    _at(54, 628, 272, 16): 'Only 70 downloaded tracks can play',
    _at(50, 675, 180, 18): '2 more notifications',
  },
);

final _bannersWide = DrawnPage(
  'banners',
  wide,
  isApprovedInLight: false,
  signs: _bannerSigns(
    mark: const Offset(908, 641),
    more: const Offset(902, 698),
    forward: _letters(1145, 688, 9, 18),
    dismissBanner: const Offset(1168, 619),
    dismissRow: const Offset(1170, 676),
  ),
  words: {
    _at(928, 621, 63, 18): 'Offline',
    _at(928, 642, 240, 16): 'Only 70 downloaded tracks play',
    _at(920, 689, 180, 18): '2 more notifications',
  },
);

final _menu = DrawnPage(
  'search_menu',
  compact,
  isApprovedInLight: false,
  signs: [
    for (final (sign, name, left, top, width, target) in [
      (OsmlSign.play, 'Play', 36.0, 433.0, 16.8, _at(22, 420, 346, 44)),
      (OsmlSign.shuffle, 'Shuffle', 36.0, 477.0, 25.2, _at(22, 464, 346, 44)),
      (OsmlSign.queue, '+ Queue', 36.0, 521.0, 16.8, _at(24, 511, 168, 38)),
      (
        OsmlSign.playNext,
        'Play next',
        210.0,
        521.0,
        16.8,
        _at(198, 511, 168, 38),
      ),
      (OsmlSign.unticked, 'Select', 36.0, 565.0, 25.2, _at(22, 552, 346, 44)),
      (OsmlSign.download, 'Download', 36.0, 609.0, 16.8, _at(22, 596, 346, 44)),
      (
        OsmlSign.close,
        'Delete downloads',
        36.0,
        653.0,
        8.4,
        _at(22, 640, 346, 44),
      ),
      (OsmlSign.info, 'Get info', 36.0, 697.0, 25.2, _at(22, 684, 346, 44)),
      (OsmlSign.convert, 'Convert', 36.0, 741.0, 16.8, _at(22, 728, 346, 44)),
    ])
      DrawnSign(
        sign,
        name,
        _letters(left, top, width, 16.4),
        target: target,
        ink: sign == .close ? .error : .firstInk,
      ),
  ],
  words: {
    _at(70, 433, 36, 18): 'Play',
    _at(70, 477, 63, 18): 'Shuffle',
    _at(70, 521, 63, 18): '+ Queue',
    _at(244, 521, 81, 18): 'Play next',
    _at(70, 565, 54, 18): 'Select',
    _at(70, 609, 72, 18): 'Download',
    _at(70, 653, 144, 18): 'Delete downloads',
    _at(70, 697, 72, 18): 'Get info',
    _at(70, 741, 63, 18): 'Convert',
  },
);

final _album = DrawnPage(
  'album',
  wide,
  signs: [
    for (var row = 0; row < 8; row++)
      DrawnSign(
        .moreInRow,
        'more ...',
        _letters(1166, 350.0 + row * 44, 45, 18),
        target: _at(1166, 336.0 + row * 44, 45, 44),
        size: .regular,
      ),
  ],
);

final _undo = DrawnPage(
  'album_playnext',
  compact,
  isApprovedInLight: false,
  signs: [
    DrawnSign(
      .undo,
      'UNDO',
      _letters(304.8, 668, 15.2, 14.2),
      target: _at(292.8, 655, 77.2, 44),
      size: .chip,
      ink: .firstInk,
    ),
  ],
  words: {_at(327.6, 668, 30.4, 14.2): 'UNDO'},
);

final _deletions = DrawnPage(
  'deletions',
  compact,
  isApprovedInLight: false,
  signs: [
    for (final (sign, label, y, ink) in const [
      (OsmlSign.pending, 'Deleting', 194.0, OsmlColor.firstInk),
      (OsmlSign.done, 'Deleted', 302.0, OsmlColor.success),
      (OsmlSign.attention, 'Not all deleted', 384.0, OsmlColor.warning),
    ])
      DrawnSign(sign, label, _around(24, y, size: 18), size: .large, ink: ink),
  ],
  words: {
    _at(44, 179, 189, 18): 'Deleting  ·  3 tracks',
    _at(44, 287, 180, 18): 'Deleted  ·  3 tracks',
    _at(44, 369, 180, 18): 'Some tracks were not',
  },
);

final _notifications = DrawnPage(
  'banners_popup',
  compact,
  isApprovedInLight: false,
  signs: [
    for (final (sign, label, y, ink) in const [
      (OsmlSign.close, 'Offline', 198.0, OsmlColor.warning),
      (OsmlSign.question, 'Edit conflict', 300.0, OsmlColor.secondInk),
      (OsmlSign.attention, 'Changed', 450.0, OsmlColor.warning),
    ])
      DrawnSign(sign, label, _around(40, y, size: 18), size: .large, ink: ink),
  ],
  words: {
    _at(60, 188, 63, 18): 'Offline',
    _at(60, 290, 144, 18): '2 edit conflicts',
    _at(60, 440, 297, 18): '3 downloads changed on the server',
  },
);

final _tickBoxes = DrawnPage(
  'tracks_pickmix',
  compact,
  isApprovedInLight: false,
  tickBoxes: {
    for (final (index, (label, look)) in const [
      ('check Salt Line', TickBoxLook.ticked),
      ('check Night Drive', TickBoxLook.ticked),
      ('check Velvet Notes', TickBoxLook.ticked),
      ('check Soft Moon', TickBoxLook.unpickable),
      ('check Hollow Road', TickBoxLook.ticked),
      ('check Second Sky', TickBoxLook.unpickable),
      ('check Amber Garden', TickBoxLook.unpickable),
      ('check Distant Tide', TickBoxLook.empty),
    ].indexed)
      look == .unpickable
          ? _at(16, 213.0 + index * 52, 27, 18)
          : _at(14, 212.0 + index * 52, 29.4, 19.6): (
        label: label,
        look: look,
      ),
  },
);
