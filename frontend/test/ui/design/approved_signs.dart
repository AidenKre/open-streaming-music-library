import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tick_box.dart';
import 'package:frontend/ui/design/tokens.dart';

const compact = Size(390, 844);
const wide = Size(1280, 800);

/// A sign where an approved page has it. [letters] is the rectangle of its
/// characters there, or for a sign of placed characters the square around its
/// middle. [target] is what is pressed, when the sign is the name of it, and
/// [isOnSlab] says that this is filled with the text colour.
class DrawnSign {
  const DrawnSign(
    this.sign,
    this.label,
    this.letters, {
    this.target,
    this.size = SignSize.small,
    this.ink = OsmlColor.text,
    this.isPrintedTwice = false,
    this.isOnSlab = false,
  });

  final OsmlSign sign;
  final String label;
  final Rect letters;
  final Rect? target;
  final SignSize size;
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

  /// By the middle of the box.
  final Map<Offset, ({String label, TickBoxLook look})> tickBoxes;

  /// By the middle of the left edge of the box.
  final Map<Offset, ({String label, bool isOn})> switches;
}

Rect _at(double left, double top, double width, double height) =>
    Rect.fromLTWH(left, top, width, height);

Rect _around(double x, double y, [double side = 1]) =>
    Rect.fromCenter(center: Offset(x, y), width: side, height: side);

final approvedPages = [
  _playerCompact,
  _playerWide,
  _settingsCompact,
  _settingsWide,
  _homeCompact,
  _homeWide,
  _searchCompact,
  _searchWide,
  _bannersCompact,
  _bannersWide,
  _menu,
  _tickBoxes,
];

/// One of the round buttons of the player.
DrawnSign _control(
  OsmlSign sign,
  String label,
  Offset middle,
  Rect letters, {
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

final _playerCompact = DrawnPage(
  'player',
  compact,
  signs: [
    DrawnSign(
      .down,
      'Close',
      _at(25, 17, 9.4, 16),
      target: _at(10, 4, 105.2, 44),
      size: .regular,
      ink: .textMuted,
    ),
    DrawnSign(
      .more,
      '...',
      _at(341.9, 17, 28.2, 16),
      target: _at(332, 4, 48, 44),
      size: .regular,
    ),
    _control(
      .shuffle,
      'shuffle',
      const Offset(51, 520),
      _at(39, 511.1, 24, 16.8),
      isOn: true,
    ),
    _control(
      .previous,
      'prev',
      const Offset(109, 520),
      _at(97, 511.1, 24, 16.8),
    ),
    _control(
      .pause,
      'pause',
      const Offset(167, 520),
      _at(156.2, 508.1, 21.7, 22.8),
      size: .large,
    ),
    _control(.next, 'next', const Offset(225, 520), _at(213, 511.1, 24, 16.8)),
    _control(
      .repeat,
      'repeat',
      const Offset(283, 520),
      _at(271, 511.1, 24, 16.8),
      isOn: true,
    ),
    _control(.speaker, 'volume', const Offset(341, 520), _around(341, 520)),
    DrawnSign(
      .album,
      'ALBUM',
      _at(38.8, 593, 22.8, 14.2),
      target: _at(16, 580, 114, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .artist,
      'ARTIST',
      _at(157, 593, 22.8, 14.2),
      target: _at(138, 580, 114, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .download,
      'DOWNLOAD',
      _at(275.2, 593, 15.2, 14.2),
      target: _at(260, 580, 114, 44),
      ink: .firstInk,
    ),
    for (final (index, (sign, label, left, width, ink)) in const [
      (OsmlSign.home, 'Home', 34.8, 28.4, OsmlColor.textMuted),
      (OsmlSign.library, 'Library', 131.8, 28.4, OsmlColor.textMuted),
      (OsmlSign.searchPage, 'Search', 234.5, 19.0, OsmlColor.textMuted),
      (OsmlSign.queue, 'Queue 7', 331.5, 19.0, OsmlColor.text),
    ].indexed)
      DrawnSign(
        sign,
        label,
        _at(left, 792, width, 19),
        target: _at(index * 97.5, 788, 97.5, 44),
        size: .regular,
        ink: ink,
      ),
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
      _at(1177.9, 105, 28.2, 16),
      target: _at(1168, 92, 48, 44),
      size: .regular,
    ),
    _control(
      .shuffle,
      'shuffle',
      const Offset(738, 334),
      _at(724.7, 324.1, 26.6, 18.7),
      size: .regular,
      isOn: true,
    ),
    _control(
      .previous,
      'prev',
      const Offset(808, 334),
      _at(794.7, 324.1, 26.6, 18.7),
      size: .regular,
    ),
    _control(
      .pause,
      'pause',
      const Offset(878, 334),
      _at(866, 320.9, 23.9, 25.2),
      size: .large,
    ),
    _control(
      .next,
      'next',
      const Offset(948, 334),
      _at(934.7, 324.1, 26.6, 18.7),
      size: .regular,
    ),
    _control(
      .repeat,
      'repeat',
      const Offset(1018, 334),
      _at(1004.7, 324.1, 26.6, 18.7),
      size: .regular,
      isOn: true,
    ),
    _control(.speaker, 'volume', const Offset(1194, 334), _around(1194, 334)),
  ],
);

final _settingsCompact = DrawnPage(
  'settings',
  compact,
  signs: [
    DrawnSign(
      .back,
      'Back',
      _at(25, 17, 9.4, 16),
      target: _at(10, 4, 95.8, 44),
      size: .regular,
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
    const Offset(290, 374): (label: 'Wi-Fi-only downloads', isOn: true),
    const Offset(290, 428): (label: 'Notify about changes', isOn: true),
  },
);

final _settingsWide = DrawnPage(
  'settings',
  wide,
  signs: [
    DrawnSign(
      .done,
      'online',
      _around(54, 606, 9.5),
      size: .regular,
      ink: .success,
    ),
  ],
  switches: {
    const Offset(660, 290): (label: 'Wi-Fi-only downloads', isOn: true),
    const Offset(660, 344): (label: 'Notify about changes', isOn: true),
    const Offset(1156, 196): (label: 'Reduce motion', isOn: false),
  },
);

final _homeCompact = DrawnPage(
  'home',
  compact,
  signs: [
    DrawnSign(
      .settings,
      'Settings',
      _at(183.3, 18, 25.2, 17.7),
      target: _at(174, 6, 128, 44),
      ink: .textMuted,
    ),
    DrawnSign(
      .notifications,
      '3',
      _at(320.2, 18, 25.2, 17.7),
      target: _at(310, 6, 64, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .pause,
      'Pause',
      _at(58.6, 362, 16.8, 17.7),
      target: _at(20, 350, 150, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .up,
      'Open player',
      _at(215.6, 362, 8.4, 17.7),
      target: _at(182, 350, 188, 44),
    ),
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
      _at(390.6, 272, 16.8, 17.7),
      target: _at(352, 260, 150, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .up,
      'Open player',
      _at(543.6, 272, 8.4, 17.7),
      target: _at(516, 260, 176, 44),
    ),
    DrawnSign(
      .album,
      'GO TO ALBUM',
      _at(364, 359, 24.6, 15.2),
      target: _at(352, 346, 147, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .artist,
      'GO TO ARTIST',
      _at(525, 359, 24.6, 15.2),
      target: _at(513, 346, 155.2, 44),
      ink: .firstInk,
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
      _at(26, 89, 22.8, 14.2),
      target: _at(14, 76, 168.4, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .sort,
      'SORT',
      _at(208.4, 89, 15.2, 14.2),
      target: _at(196.4, 76, 77.2, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .unticked,
      'SELECT',
      _at(299.6, 89, 22.8, 14.2),
      target: _at(287.6, 76, 100, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .play,
      '|>',
      _at(245, 498, 18, 19),
      target: _at(232, 486, 44, 44),
      size: .regular,
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .seeAll,
      '>>',
      _at(347, 498, 18, 19),
      target: _at(334, 486, 44, 44),
      size: .regular,
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .more,
      '...',
      _at(338.5, 596, 27, 17.7),
      target: _at(330, 583, 44, 44),
      size: .regular,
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
      _at(76, 159, 24.6, 15.2),
      target: _at(64, 146, 179.8, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .sort,
      'SORT',
      _at(269.8, 159, 16.4, 15.2),
      target: _at(257.8, 146, 81.4, 44),
      ink: .firstInk,
    ),
    DrawnSign(
      .unticked,
      'SELECT',
      _at(365.2, 159, 24.6, 15.2),
      target: _at(353.2, 146, 106, 44),
      ink: .firstInk,
    ),
  ],
  words: {
    _at(108.8, 159, 123, 15.2): 'SHUFFLE RESULTS',
    _at(294.4, 159, 32.8, 15.2): 'SORT',
    _at(398, 159, 49.2, 15.2): 'SELECT',
  },
);

/// The signs of a banner and of the row under it. The row begins at [left].
List<DrawnSign> _bannerSigns({
  required double left,
  required double top,
  required Rect forward,
  required Offset dismissBanner,
  required Offset dismissRow,
}) => [
  DrawnSign(
    .close,
    'Offline',
    _around(left + (left > 100 ? 28 : 24), top + 29, 12.6),
    size: .large,
    ink: .warning,
  ),
  DrawnSign(
    .add,
    'More',
    _around(left + 22, top + 86, 10.1),
    size: .regular,
    ink: .secondInk,
  ),
  DrawnSign(.forward, 'Open', forward, size: .regular, ink: .firstInk),
  for (final corner in [dismissBanner, dismissRow])
    DrawnSign(
      .close,
      'dismiss',
      Rect.fromCenter(
        center: corner + const Offset(22, 22.6),
        width: 7.6,
        height: 15.2,
      ),
      target: corner & const Size(44, 44),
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
      _at(196.2, 20, 25.2, 17.7),
      target: _at(182, 8, 72, 44),
      ink: .textInverse,
      isOnSlab: true,
    ),
    DrawnSign(
      .shuffle,
      'Shuffle',
      _at(270.9, 20, 25.2, 17.7),
      target: _at(262, 8, 52, 44),
    ),
    DrawnSign(
      .settings,
      'Settings',
      _at(330.9, 20, 25.2, 17.7),
      target: _at(322, 8, 52, 44),
      ink: .textMuted,
    ),
    ..._bannerSigns(
      left: 10,
      top: 598,
      forward: _at(309, 674, 9, 18),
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
    left: 880,
    top: 612,
    forward: _at(1145, 688, 9, 18),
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
        _at(left, top, width, 16.4),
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
      Offset(28.7, 222 + index * 52): (label: label, look: look),
  },
);
