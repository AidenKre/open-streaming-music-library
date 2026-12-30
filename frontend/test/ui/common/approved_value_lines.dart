import 'dart:ui';

import 'package:frontend/ui/common/value_line.dart';
import 'package:frontend/ui/design/tokens.dart';

/// A value line where an approved page has it, with the left ends of its number
/// and label and of its value.
typedef DrawnValue = ({Rect at, ValueLine line, double label, double value});

/// The value lines of an approved page, on [ground].
typedef DrawnValues = ({
  String name,
  bool isApprovedInLight,
  OsmlColor ground,
  List<DrawnValue> lines,
});

/// The value lines the approved pages have, all of them on a wide screen.
final approvedValues = <DrawnValues>[
  (
    name: 'conversions',
    isApprovedInLight: false,
    ground: .background,
    lines: [
      for (final (top, label, value) in [
        (560.0, 'MP3 or AAC  ·  320 kbps', 'about 12 MB'),
        (604.0, 'ALAC  ·  lossless, as FLAC', 'about 35 MB'),
      ])
        (
          at: Rect.fromLTWH(50, top, 568, 18),
          line: ValueLine(label: label, value: value),
          label: 50,
          value: 519,
        ),
    ],
  ),
  (
    name: 'uploads',
    isApprovedInLight: true,
    ground: .panel,
    lines: [
      for (final (top, label, value, left) in [
        (550.0, 'This batch', '164 MB', 1142.0),
        (594.0, 'Room left', '12 MB', 1151.0),
      ])
        (
          at: Rect.fromLTWH(860, top, 336, 18),
          line: ValueLine(label: label, value: value),
          label: 860,
          value: left,
        ),
    ],
  ),
  (
    name: 'stats',
    isApprovedInLight: true,
    ground: .background,
    lines: _topLists(left: 782, width: 432, album: 'Salt and Signal'),
  ),
  (
    name: 'stats_docked',
    isApprovedInLight: false,
    ground: .background,
    lines: _topLists(left: 530.6, width: 284.1, album: 'Salt and Sign…'),
  ),
];

/// The three top lists of the statistics in a column from [left] on. The values
/// end at its right end, in letters that are 9 pixels wide. A page with a
/// narrow column cuts the name of the first [album] itself.
List<DrawnValue> _topLists({
  required double left,
  required double width,
  required String album,
}) => [
  for (final (top, number, name, plays) in [
    (366.0, 1, 'Mira Velde', '78 plays'),
    (396.0, 2, 'Halcyon Pier', '20 plays'),
    (426.0, 3, 'Lantern Coast', '17 plays'),
    (494.0, 1, album, '42 plays'),
    (524.0, 2, 'Paper Hearts', '15 plays'),
    (554.0, 3, 'Quiet Hours', '14 plays'),
    (622.0, 1, 'Salt Line', '18 plays'),
    (652.0, 2, 'Night Drive', '7 plays'),
    (682.0, 3, 'Velvet Notes', '5 plays'),
  ])
    (
      at: Rect.fromLTWH(left, top, width, 18),
      line: ValueLine(number: number, label: name, value: plays),
      label: left,
      value: left + width - 9 * plays.length,
    ),
];
