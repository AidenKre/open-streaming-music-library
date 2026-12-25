import 'package:flutter/widgets.dart';
import 'package:frontend/ui/design/choice_list.dart';
import 'package:frontend/ui/design/tab_strip.dart';
import 'package:frontend/ui/design/tokens.dart';

import 'approved_screens.dart';

/// A tab strip or a choice list where an approved page has it, with what a user
/// sees of it, everything in places on the page.
class DrawnChoices {
  const DrawnChoices(
    this.name,
    this.screen, {
    required this.at,
    required this.part,
    required this.targets,
    required this.slab,
    required this.lines,
    this.isApprovedInLight = true,
    this.ground = OsmlColor.background,
  });

  final String name;
  final Size screen;

  /// The place that the page gives [part].
  final Rect at;
  final Widget part;

  /// What can be pressed, by the words of a screen reader.
  final Map<String, Rect> targets;

  /// The slab of the chosen one, as it is before it is turned; null where
  /// nothing is chosen.
  final Rect? slab;

  /// Every line of text with its left edge and the height of its middle.
  final List<(String text, double left, double middle)> lines;

  final bool isApprovedInLight;

  /// What [part] stands on.
  final OsmlColor ground;
}

void _ignore(String _) {}

/// A tab that has its label as its value, with the left edge and the width of
/// its target and the left edge of its words.
typedef _DrawnTab = (
  String label,
  int? count,
  double left,
  double width,
  double words,
);

/// A strip from [left] to [right] with the top of its tabs at [top].
DrawnChoices _strip(
  String name,
  Size screen,
  TabStripLook look, {
  required double left,
  required double right,
  required double top,
  required double margin,
  required String chosen,
  required List<_DrawnTab> tabs,
  bool isApprovedInLight = true,
}) {
  final targets = {
    for (final (label, count, left, width, _) in tabs)
      ['tab $label', ?count].join(' '): Rect.fromLTWH(left, top, width, 44),
  };
  final (_, _, chosenLeft, chosenWidth, chosenWords) = tabs.singleWhere(
    (tab) => tab.$1 == chosen,
  );
  final wordsWidth = chosenWidth - 2 * (chosenWords - chosenLeft);
  return DrawnChoices(
    name,
    screen,
    at: Rect.fromLTRB(left, top, right, top + 44),
    part: TabStrip<String>(
      look: look,
      margin: margin,
      tabs: [
        for (final (label, count, _, _, _) in tabs)
          StripTab(label, label: label, count: count),
      ],
      chosen: chosen,
      onChosen: _ignore,
    ),
    targets: targets,
    slab: switch (look) {
      .plain => Rect.fromLTWH(chosenWords - 8, top + 11, wordsWidth + 16, 26),
      .small => Rect.fromLTWH(chosenWords - 8, top + 8, wordsWidth + 16, 30),
      .framed => Rect.fromLTWH(chosenLeft, top, chosenWidth, 44),
    },
    lines: [
      for (final (label, count, _, _, words) in tabs)
        (
          [
            look == .framed ? label.toUpperCase() : label,
            if (count != null) '($count)',
          ].join(' '),
          words,
          top +
              switch (look) {
                .plain => 23.5,
                .small => 22.4,
                .framed => 21,
              },
        ),
    ],
    isApprovedInLight: isApprovedInLight,
  );
}

/// The five qualities of a dialog, [width] wide and with the first at [left]
/// and [top]. [marked] is the place of the one with [mark], which ends at
/// [left] and [width] less 16.
DrawnChoices _qualities(
  String name,
  Size screen, {
  required double left,
  required double top,
  required double width,
  required List<(String title, String detail)> qualities,
  required int? chosen,
  required int marked,
  required String mark,
  required double markLeft,
  bool isApprovedInLight = true,
}) {
  double topOf(int index) => top + 54 * index;
  Rect rowOf(int index) => Rect.fromLTWH(left, topOf(index), width, 48);
  return DrawnChoices(
    name,
    screen,
    at: Rect.fromLTWH(left, top, width, 264),
    part: ChoiceList<String>(
      choices: [
        for (final (index, (title, detail)) in qualities.indexed)
          Choice(
            title,
            title: title,
            detail: detail,
            mark: index == marked ? mark : null,
          ),
      ],
      chosen: chosen == null ? null : qualities[chosen].$1,
      onChosen: _ignore,
    ),
    targets: {
      for (final (index, (title, detail)) in qualities.indexed)
        ['row $title', detail, if (index == marked) mark].join(' '): rowOf(
          index,
        ),
    },
    slab: chosen == null ? null : rowOf(chosen),
    lines: [
      if (chosen != null) ('√', left + 21.7, topOf(chosen) + 23.6),
      for (final (index, (title, detail)) in qualities.indexed) ...[
        (title, left + 54, topOf(index) + 15),
        (detail, left + 54, topOf(index) + 35),
      ],
      (mark.toUpperCase(), markLeft, topOf(marked) + 14),
    ],
    isApprovedInLight: isApprovedInLight,
    ground: .panelAlt,
  );
}

const _onCompact = [
  ('Original', 'As is · 430 MB an hour'),
  ('320 kbps', 'AAC · 144 MB an hour'),
  ('256 kbps', 'AAC · 115 MB an hour'),
  ('192 kbps', 'AAC · 86 MB an hour'),
  ('128 kbps', 'AAC · 58 MB an hour'),
];

const _onWide = [
  ('Original', 'As is · about 430 MB an hour'),
  ('320 kbps', 'AAC · about 144 MB an hour'),
  ('256 kbps', 'AAC · about 115 MB an hour'),
  ('192 kbps', 'AAC · about 86 MB an hour'),
  ('128 kbps', 'AAC · about 58 MB an hour'),
];

const _framesOnCompact = <_DrawnTab>[
  ('Day', null, 14, 42.2, 21),
  ('Week', null, 62.2, 51.6, 69.2),
  ('Month', null, 119.8, 61, 126.8),
  ('Year', null, 186.8, 51.6, 193.8),
  ('All time', null, 244.4, 89.2, 251.4),
];

const _framesOnWide = <_DrawnTab>[
  ('Day', null, 48, 62.2, 65),
  ('Week', null, 122.2, 71.6, 139.2),
  ('Month', null, 205.8, 81, 222.8),
  ('Year', null, 298.8, 71.6, 315.8),
  ('All time', null, 382.4, 109.2, 399.4),
];

final approvedChoices = [
  _strip(
    'albums',
    compact,
    .plain,
    left: 0,
    right: 390,
    top: 62,
    margin: 13,
    chosen: 'Albums',
    tabs: const [
      ('Artists', null, 13, 88.5, 24),
      ('Albums', null, 101.5, 79, 112.5),
      ('Singles', null, 180.5, 88.5, 191.5),
      ('Tracks', null, 269, 79, 280),
    ],
  ),
  _strip(
    'albums',
    wide,
    .plain,
    left: 206,
    right: 706,
    top: 66,
    margin: 13,
    chosen: 'Albums',
    tabs: const [
      ('Artists', null, 219, 92.5, 232),
      ('Albums', null, 311.5, 83, 324.5),
      ('Singles', null, 394.5, 92.5, 407.5),
      ('Tracks', null, 487, 83, 500),
    ],
  ),
  // The approved page does not scroll: there the tabs stand 29 pixels further
  // right, and the last one runs off the screen.
  _strip(
    'tracks_pickmix',
    compact,
    .plain,
    left: 0,
    right: 390,
    top: 62,
    margin: 13,
    chosen: 'Tracks',
    tabs: const [
      ('Artists', null, -13, 82.5, -5),
      ('Albums', 3, 69.5, 111, 77.5),
      ('Singles', null, 180.5, 82.5, 188.5),
      ('Tracks', 4, 263, 111, 271),
    ],
    isApprovedInLight: false,
  ),
  _strip(
    'tracks_pickmix',
    wide,
    .plain,
    left: 274,
    right: 774,
    top: 66,
    margin: 13,
    chosen: 'Tracks',
    tabs: const [
      ('Artists', null, 285, 96.5, 300),
      ('Albums', 3, 381.5, 125, 396.5),
      ('Singles', null, 506.5, 96.5, 521.5),
      ('Tracks', 4, 603, 125, 618),
    ],
    isApprovedInLight: false,
  ),
  _strip(
    'settings',
    compact,
    .small,
    left: 0,
    right: 390,
    top: 110,
    margin: 13,
    chosen: 'Playback',
    tabs: const [
      ('Playback', null, 13, 89.2, 24),
      ('Downloads', null, 102.2, 97.6, 113.2),
      ('Home', null, 199.8, 55.6, 210.8),
      ('Appearance', null, 255.4, 106, 266.4),
      ('More', null, 361.4, 55.6, 372.4),
    ],
  ),
  for (final (name, chosen, isApprovedInLight) in [
    ('stats_week', 'Week', false),
    ('stats', 'Month', true),
  ]) ...[
    _strip(
      name,
      compact,
      .framed,
      left: 0,
      right: 390,
      top: 142,
      margin: 14,
      chosen: chosen,
      tabs: _framesOnCompact,
      isApprovedInLight: isApprovedInLight,
    ),
    _strip(
      name,
      wide,
      .framed,
      left: 34,
      right: 634,
      top: 190,
      margin: 14,
      chosen: chosen,
      tabs: _framesOnWide,
      isApprovedInLight: isApprovedInLight,
    ),
  ],
  _strip(
    'recently_added_all',
    compact,
    .framed,
    left: 0,
    right: 390,
    top: 134,
    margin: 14,
    chosen: 'All',
    tabs: const [
      ('All', null, 14, 42.2, 21),
      ('Artists', null, 60.2, 79.8, 67.2),
      ('Albums', null, 144, 70.4, 151),
      ('Singles', null, 218.4, 79.8, 225.4),
      ('Tracks', null, 302.2, 70.4, 309.2),
    ],
    isApprovedInLight: false,
  ),
  _strip(
    'recently_added_all',
    wide,
    .framed,
    left: 34,
    right: 634,
    top: 190,
    margin: 14,
    chosen: 'All',
    tabs: const [
      ('All', null, 48, 62.2, 65),
      ('Artists', null, 122.2, 99.8, 139.2),
      ('Albums', null, 234, 90.4, 251),
      ('Singles', null, 336.4, 99.8, 353.4),
      ('Tracks', null, 448.2, 90.4, 465.2),
    ],
    isApprovedInLight: false,
  ),
  _qualities(
    'quality_dialog',
    compact,
    left: 42,
    top: 306,
    width: 290,
    qualities: _onCompact,
    chosen: 0,
    marked: 0,
    mark: 'In use',
    markLeft: 259.6,
  ),
  _qualities(
    'quality_dialog',
    wide,
    left: 466,
    top: 289,
    width: 348,
    qualities: _onWide,
    chosen: 0,
    marked: 0,
    mark: 'In use',
    markLeft: 741.6,
  ),
  _qualities(
    'dialog_download_quality',
    compact,
    left: 42,
    top: 306,
    width: 290,
    qualities: _onCompact,
    chosen: null,
    marked: 3,
    mark: 'Default',
    markLeft: 250.2,
    isApprovedInLight: false,
  ),
  _qualities(
    'dialog_download_quality',
    wide,
    left: 466,
    top: 289,
    width: 348,
    qualities: _onWide,
    chosen: null,
    marked: 3,
    mark: 'Default',
    markLeft: 732.2,
    isApprovedInLight: false,
  ),
];
