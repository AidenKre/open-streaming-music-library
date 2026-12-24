import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/rule.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../design/approved_places.dart';
import '../design/covered_page_sample.dart' show SamplePicture, sampleCover;
import '../design/print_piece.dart';
import 'approved_collection_rows.dart';
import 'approved_item_covers.dart';
import 'collection_row_sheets.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedRowTests();
  _approvedCoverTests();
  _sheetTests();
  _buttonSheetTests();
}

/// The stand-in for [picture]. It is made once the test runs.
Widget _pictureOf(SamplePicture picture) => Builder(
  builder: (_) => RawImage(image: sampleCover(picture), fit: BoxFit.fill),
);

void _approvedRowTests() {
  for (final page in approvedCollectionRows) {
    testApprovedPlaces<DrawnCollectionRow>(
      (theme) =>
          'the rows of the ${page.page} page at ${page.screen.width.round()} '
          'stand where the approved ones do, $theme',
      page: 'collection_rows_${page.page}',
      screen: page.screen,
      parts: page.rows(_pictureOf),
      placeOf: (drawn) => atOwnHeight(drawn.at, drawn.row),
      expectAsApproved: (tester, shown, drawn) {
        _expectRow(tester, shown, drawn);
        final isHovered = page.mouse != null && drawn.at.contains(page.mouse!);
        final row = find.descendant(of: shown, matching: shownRow);
        expect(typedOnRow(tester, row: row).contains('PLAY NEXT'), isHovered);
      },
      mouse: page.mouse,
      themes: approvedThemes(isApprovedInLight: page.isApprovedInLight),
    );
  }
}

void _expectRow(WidgetTester tester, Finder shown, DrawnCollectionRow drawn) {
  final row = find.descendant(of: shown, matching: shownRow);
  final near = drawn.words.keys.first;
  expect(
    tester.getRect(row),
    rectMoreOrLessEquals(drawn.at, epsilon: approvedLetterTolerance),
    reason: near,
  );
  for (final MapEntry(key: words, value: place) in drawn.words.entries) {
    expect(
      placeOf(tester, words, row: row).topLeft,
      offsetMoreOrLessEquals(place, epsilon: approvedLetterTolerance),
      reason: '"$words" beside "$near"',
    );
  }
  expect(
    tester.getRect(find.descendant(of: row, matching: find.byType(RawImage))),
    rectMoreOrLessEquals(drawn.cover, epsilon: 2),
    reason: 'the cover of $near',
  );
  final rule = find.descendant(of: row, matching: find.byType(Rule));
  if (drawn.rule case final place?) {
    expect(
      tester.getRect(rule).centerLeft,
      offsetMoreOrLessEquals(place, epsilon: approvedLetterTolerance),
      reason: 'the rule below $near',
    );
  } else {
    expect(rule, findsNothing);
  }
}

void _approvedCoverTests() {
  for (final page in approvedItemCovers) {
    testApprovedPlaces<DrawnItemCover>(
      (theme) =>
          'the covers of the ${page.page} page at '
          '${page.screen.width.round()} have the label "Playing" where the '
          'approved ones do, $theme',
      page: 'item_covers_${page.page}',
      screen: page.screen,
      parts: page.covers,
      placeOf: (drawn) => (at: drawn.at, part: _coverOf(drawn, page.covers)),
      expectAsApproved: (tester, shown, drawn) {
        final cover = find.descendant(
          of: shown,
          matching: find.byType(ItemCover),
        );
        expect(
          tester.getRect(cover),
          rectMoreOrLessEquals(drawn.at, epsilon: 0.1),
        );
        expect(
          [
            for (final (:text, :rect) in linesOf(tester, cover))
              (text, rect.shift(drawn.at.topLeft).center),
          ],
          switch (drawn.label) {
            null => isEmpty,
            final place => [
              isA<(String, Offset)>()
                  .having((line) => line.$1, 'word', 'PLAYING')
                  .having(
                    (line) => line.$2,
                    'middle',
                    offsetMoreOrLessEquals(place, epsilon: 4),
                  ),
            ],
          },
        );
      },
      themes: approvedThemes(isApprovedInLight: page.isApprovedInLight),
    );
  }
}

Widget _coverOf(DrawnItemCover drawn, List<DrawnItemCover> all) {
  final picture = _pictureOf(drawn.picture);
  return ItemCover(
    shape: drawn.shape,
    isPlaying: drawn.isPlaying,
    seed: all.indexOf(drawn),
    child: switch (drawn.shape) {
      .square => picture,
      .round => ClipOval(child: picture),
    },
  );
}

typedef _SheetSize = ({Size screen, double width});

const _SheetSize _compact = (screen: Size(390, 844), width: 390);
const _SheetSize _wide = (screen: Size(1280, 800), width: 758);
const _SheetSize _narrow = (screen: Size(320, 844), width: 320);

void _sheetTests() {
  for (final MapEntry(key: name, value: rowsOf) in collectionSheets.entries) {
    for (final size in [_compact, _wide]) {
      for (final theme in osmlThemes.keys) {
        testWidgets('$name: each row fits at both text sizes, '
            '${size.screen.width.round()}, $theme', (tester) async {
          await _testSheet(tester, name, rowsOf(sampleCover()), size, theme);
        });
      }
    }
  }
}

void _buttonSheetTests() {
  for (final size in [_narrow, _compact, _wide]) {
    for (final theme in osmlThemes.keys) {
      testWidgets('artists with both play buttons, one, none and both off fit '
          'at both text sizes, ${size.screen.width.round()}, $theme', (
        tester,
      ) async {
        final rows = artistButtonSheet(sampleCover(.lanternCoast));
        await _testSheet(tester, 'artist_buttons', rows, size, theme);
      });
    }
  }
}

Future<void> _testSheet(
  WidgetTester tester,
  String name,
  List<Widget> rows,
  _SheetSize size,
  String theme,
) => drawRowSheet(
  tester,
  'collection_row_$name',
  rows,
  screen: size.screen,
  width: size.width,
  theme: theme,
  expectRow: (index, row) =>
      expectActionsWhereActive(tester, index, row, isWide: size == _wide),
);
