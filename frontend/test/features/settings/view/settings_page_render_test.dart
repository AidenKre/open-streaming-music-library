import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/settings/settings.dart';
import 'package:frontend/features/settings/settings_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/osml_themes.dart';
import '../../../ui/shell/sample_app_frame.dart';
import 'settings_page_stage.dart';
import 'settings_samples.dart';

/// The page in the frame of the app, with the sample content of the approved
/// pages, at the places that they have it.
void main() {
  setUpAll(loadAppFonts);

  _listTests();
  _searchTests();
  _nothingFoundTests();
  _rowTests();
  _otherListTests();
}

/// Where the page is drawn: on a phone, wide, and wide beside the docked queue.
enum _Place {
  phone(compactWindow),
  wide(wideWindow),
  docked(wideWindow);

  const _Place(this.window);

  final Size window;
}

/// Draws the page in [place] as `settings_<name>_<width>w_1x.png`, with
/// `docked` after the name beside the queue.
Future<void> _draw(
  WidgetTester tester,
  _Place place,
  SettingsState state, {
  required String name,
  String theme = 'dark',
  Future<void> Function()? prepare,
  required void Function() expectDrawn,
}) => drawInSampleFrame(
  tester,
  openSettings(),
  page: 'settings',
  name: place == .docked ? '${name}_docked' : name,
  tab: .home,
  overrides: [
    ...settingsFakes(state),
    navigationProvider.overrideWithBuild(
      (_, _) => const NavigationState(
        tab: .home,
        stacks: {
          .home: [OpenSettings()],
        },
      ),
    ),
  ],
  windows: [place.window],
  theme: theme,
  isQueueOpen: place == .docked,
  prepare: (_) async => prepare?.call(),
  expectDrawn: (_) => expectDrawn(),
);

void _listTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets('on a phone the list stands where the approved page has it, in '
        'the $theme theme', (tester) async {
      await _draw(
        tester,
        .phone,
        approvedSettings(isWide: false),
        name: 'list_$theme',
        theme: theme,
        expectDrawn: () => _expectPhoneList(tester),
      );
    });

    testWidgets('on a wide layout the rows stand in two columns where the '
        'approved page has them, in the $theme theme', (tester) async {
      await _draw(
        tester,
        .wide,
        approvedSettings(isWide: true),
        name: 'list_$theme',
        theme: theme,
        expectDrawn: () {
          _expectWideColumn(tester);
          _expectTwoColumns(tester);
        },
      );
    });
  }

  testWidgets('beside the docked queue the rows stand in one column', (
    tester,
  ) async {
    await _draw(
      tester,
      .docked,
      approvedSettings(isWide: true),
      name: 'list',
      expectDrawn: () {
        _expectWideColumn(tester);
        expectButtonsAt(tester, const {
          'Change Stream quality': Rect.fromLTWH(698, 120, 118, 44),
          'Manage downloads': Rect.fromLTWH(645, 421 - 54, 171, 44),
        });
        expectTextsAt(tester, const {
          'Stream quality': Offset(308, 122),
          'DOWNLOADS': Offset(306, 180),
          'Notify about changes': Offset(308, 270),
        });
        expect(linesReading(tester, 'HOME').single.left, closeTo(306, 1));
      },
    );
  });
}

void _expectPhoneList(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Back': Rect.fromLTWH(10, 4, 95.8, 44),
    'Change Stream quality': Rect.fromLTWH(293, 204, 81, 44),
  });
  expectTextsAt(tester, const {
    'Search settings': Offset(62, 71),
    'Playback': Offset(24, 124),
    'Downloads': Offset(113.2, 124),
    'Home': Offset(210.8, 124),
    'Appearance': Offset(266.4, 124),
    'PLAYBACK': Offset(18, 170),
    'Stream quality': Offset(20, 206),
    'Original (FLAC)': Offset(20, 227),
    'DOWNLOADS': Offset(18, 264),
    'Download quality': Offset(20, 300),
    '192 kbps · new downloads only': Offset(20, 321),
    // The approved page has one row more above these.
    'Notify about changes': Offset(20, 408 - 54),
    'On this device': Offset(20, 464 - 54),
    '352 MB of 32 GB': Offset(239, 466 - 54),
    '70 tracks downloaded at 192 kbps': Offset(20, 518 - 54),
    // On the approved page the link is no row of its own.
    'Manage downloads': Offset(20, 546 - 54),
    'HOME': Offset(18, 546),
  });
}

/// Checks the column at the left.
void _expectWideColumn(WidgetTester tester) {
  expectTextsAt(tester, const {
    'SETTINGS': Offset(40, 74.1),
    'Search settings': Offset(86, 149),
    'Playback': Offset(48, 212),
    'Downloads': Offset(48, 256),
    'Home': Offset(48, 300),
    'Appearance': Offset(48, 344),
    'Sync & storage': Offset(48, 388),
    'Library tools': Offset(48, 432),
    'About': Offset(48, 476),
  });
}

void _expectTwoColumns(WidgetTester tester) {
  expectButtonsAt(tester, const {
    'Change Stream quality': Rect.fromLTWH(626, 120, 118, 44),
    'Change Cover style': Rect.fromLTWH(1122, 120, 118, 44),
    'Details History sync': Rect.fromLTWH(1150, 268, 90, 44),
    'Open Notifications': Rect.fromLTWH(1177, 322, 63, 44),
    // The approved page has one row more above this.
    'Manage downloads': Rect.fromLTWH(573, 421 - 54, 171, 44),
  });
  expectTextsAt(tester, const {
    'PLAYBACK': Offset(306, 86),
    'Stream quality': Offset(308, 122),
    'Original (FLAC)  ·  this device': Offset(308, 143),
    'DOWNLOADS': Offset(306, 180),
    // The approved page has one row more above these.
    'On this device': Offset(308, 380 - 54),
    'HOME': Offset(306, 460 - 54),
    'APPEARANCE': Offset(798, 86),
    'Reduce motion': Offset(800, 176),
    'SYNC & STORAGE': Offset(798, 234),
    'LIBRARY TOOLS': Offset(798, 382),
    'Possible duplicates': Offset(800, 526),
    'ABOUT': Offset(798, 584),
  });
}

/// Draws a search for [text] that began on the approved list.
Future<void> _drawSearch(
  WidgetTester tester,
  _Place place,
  String text, {
  required String name,
  required void Function() expectDrawn,
}) {
  final isWide = place != .phone;
  return _draw(
    tester,
    place,
    approvedSettings(isWide: isWide),
    name: name,
    prepare: () => changeSettings(
      tester,
      approvedSettings(isWide: isWide, searched: text),
    ),
    expectDrawn: () {
      expect(sectionName(.about), isWide ? findsOneWidget : findsNothing);
      expectDrawn();
    },
  );
}

void _searchTests() {
  for (final (place, left, top, right) in const [
    (_Place.phone, 16.0, 128.0, 374.0),
    (_Place.wide, 304.0, 86.0, 1240.0),
    (_Place.docked, 304.0, 86.0, 816.0),
  ]) {
    testWidgets('what a search finds, ${place.name}', (tester) async {
      await _drawSearch(
        tester,
        place,
        'download',
        name: 'search',
        expectDrawn: () {
          expectTextsAt(tester, {
            '2 SETTINGS MATCH “DOWNLOAD”': Offset(left + 2, top),
            'DOWNLOADS': Offset(left + 4, top + 40),
            'Download quality': Offset(left + 4, top + 62),
            // The approved page has another row between the two.
            'Notify about changes': Offset(left + 4, top + 140),
          });
          final change = place == .phone
              ? Rect.fromLTRB(right - 81, top + 60, right, top + 104)
              : Rect.fromLTRB(right - 118, top + 60, right, top + 104);
          expectButtonsAt(tester, {'Change Download quality': change});
        },
      );
    });
  }
}

void _nothingFoundTests() {
  for (final (place, middle, top) in const [
    (_Place.phone, 195.0, 128.0),
    (_Place.wide, 772.0, 86.0),
    (_Place.docked, 560.0, 86.0),
  ]) {
    testWidgets('a search that finds nothing, ${place.name}', (tester) async {
      await _drawSearch(
        tester,
        place,
        'echo',
        name: 'search_none',
        expectDrawn: () {
          expect(
            linesReading(
              tester,
              place == .phone
                  ? 'Check the spelling or use a shorter word.'
                  : 'Check the spelling, or use a shorter word.',
            ),
            hasLength(1),
          );
          final said = linesReading(tester, 'No setting matches “echo”.');
          expect(
            said.single.topCenter,
            offsetMoreOrLessEquals(Offset(middle, top + 56), epsilon: 3),
          );
          expectButtonsAt(tester, {
            'Clear search': Rect.fromLTWH(middle - 80, top + 120, 160, 44),
          });
        },
      );
    });
  }
}

void _rowTests() {
  for (final MapEntry(key: name, value: rows) in rowKinds.entries) {
    testWidgets('one row of each kind in each of its states, $name', (
      tester,
    ) async {
      for (final place in _Place.values) {
        await _draw(
          tester,
          place,
          settingsState(rows),
          name: name,
          expectDrawn: () => _expectRows(rows.values.expand((rows) => rows)),
        );
      }
    });
  }
}

void _expectRows(Iterable<SettingsRowState> rows) {
  for (final row in rows) {
    expect(find.byKey(settingsRowKey(row.id)), findsOneWidget);
    if (row.control case ValueControl(:final link?)) {
      expect(find.byKey(settingsRowKey(link.id)), findsOneWidget);
    }
  }
}

void _otherListTests() {
  testWidgets('scrolled on a phone, the search and the names of the sections '
      'stay below a small head', (tester) async {
    await _draw(
      tester,
      .phone,
      approvedSettings(isWide: false),
      name: 'scrolled',
      prepare: () => pressSection(tester, .appearance),
      expectDrawn: () {
        expectButtonsAt(tester, const {'Back': Rect.fromLTWH(10, 4, 95.8, 44)});
        expectTextsAt(tester, const {
          // A little lower than below the whole title, as on every page.
          'Search settings': Offset(62, 81),
          'APPEARANCE': Offset(18, 170),
        });
        expect(markedSections(tester), ['Appearance']);
      },
    );
  });

  testWidgets('the rows of Server & account stand at the foot of the wide '
      'column', (tester) async {
    await _draw(
      tester,
      .wide,
      settingsState({
        for (final section in approvedSettings(isWide: true).sections)
          if (section.section != .about) section.section: section.rows,
        SettingsSection.serverAndAccount: [
          settingsRow(
            'server',
            const ValueControl(value: 'music.example.net'),
            title: 'Server',
          ),
          settingsRow('signOut', const ActionControl(), title: 'Sign out'),
        ],
        SettingsSection.about: [
          settingsRow(
            'version',
            const ValueControl(value: '1.0.0'),
            title: 'Version',
          ),
        ],
      }),
      name: 'server',
      expectDrawn: () {
        expect(linesReading(tester, 'Server').single.left, closeTo(48, 3));
        expect(find.bySemanticsLabel('Sign out'), findsOneWidget);
      },
    );
  });
}
