import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/design/chip.dart';
import 'package:frontend/ui/design/select_button.dart';
import 'package:frontend/ui/design/slab.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/render_capture.dart';
import '../design/approved_places.dart';
import '../design/buttons.dart';
import '../design/covered_page_sample.dart' show sampleCover;
import '../design/page_stage.dart' show compactWindow, wideWindow;
import '../design/print_piece.dart';
import 'play_shuffle_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _libraryTests();
  _albumTests();
  _aloneTests();
}

void _libraryTests() {
  for (final theme in osmlThemes.keys) {
    for (final state in RowState.values) {
      testWidgets(
        'the ${state.name} row stands between the filters of the library and '
        'its list at both widths and text sizes, $theme',
        (tester) => _draw(
          tester,
          .library,
          state,
          theme: theme,
          expectPlaced: (window, _) =>
              _expectBelowFilters(tester, window, state),
        ),
      );
    }
  }
}

void _albumTests() {
  for (final theme in osmlThemes.keys) {
    for (final state in RowState.values) {
      testWidgets(
        'the ${state.name} row stands under the header of an album where the '
        'approved buttons do, at both widths and text sizes, $theme',
        (tester) => _draw(
          tester,
          .album,
          state,
          theme: theme,
          expectPlaced: (window, textScale) {
            _expectAsApproved(tester, window, state);
            if (state == .ready && textScale == 1) {
              _expectApprovedLook(tester, window);
            }
          },
        ),
      );
    }
  }
}

void _aloneTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets(
      'the row alone fits in each of its states at both widths and text sizes, '
      '$theme',
      (tester) => _draw(
        tester,
        .alone,
        .ready,
        theme: theme,
        expectPlaced: (window, _) {
          for (final (index, state) in RowState.values.indexed) {
            _expectState(tester, window, playShuffleRow.at(index), state);
          }
        },
      ),
    );
  }
}

/// Draws the row in [state] at [place], in every window and at both text sizes.
Future<void> _draw(
  WidgetTester tester,
  RowPlace place,
  RowState state, {
  required String theme,
  required void Function(Size window, double textScale) expectPlaced,
}) async {
  final cover = sampleCover();
  for (final window in const [compactWindow, wideWindow]) {
    for (final textScale in const [1.0, 1.3]) {
      await captureRenders(
        tester,
        page: 'play_shuffle_row_${place.name}',
        state: place == .alone ? theme : '${theme}_${state.name}',
        widths: [window.width],
        height: window.height,
        textScales: [textScale],
        builder: (_) =>
            osmlApp(osmlThemes[theme]!, place.build(window, state, cover)),
        beforeCapture: (tester) async {
          await tester.pump();
          expect(tester.takeException(), isNull);
          expectPlaced(window, textScale);
        },
      );
    }
  }
}

/// Checks that [row] is in the [window] with both buttons beside each other, as
/// wide as the approved ones, and that it gives the reason of [state] alone.
void _expectState(
  WidgetTester tester,
  Size window,
  Finder row,
  RowState state,
) {
  final place = tester.getRect(row);
  expect(place.left, greaterThanOrEqualTo(0));
  expect(place.right, lessThanOrEqualTo(window.width));

  final [play, shuffle] = targetsOf(tester, row);
  expect(play.name, 'button Play');
  expect(shuffle.name, 'button Shuffle');
  expect(shuffle.rect.left, greaterThan(play.rect.right));
  expect(shuffle.rect.top, play.rect.top);
  for (final (:name, :rect) in [play, shuffle]) {
    final approved = approvedPlaces(window)[name]!;
    expect(rect.width, closeTo(approved.width, 0.5), reason: name);
  }

  final reasons = [
    for (final (:text, :rect) in linesOf(tester, row))
      if (rect.top >= play.rect.bottom) text,
  ];
  expect(reasons, [?state.disabledBecause]);
}

void _expectBelowFilters(WidgetTester tester, Size window, RowState state) {
  _expectState(tester, window, playShuffleRow, state);
  final row = tester.getRect(playShuffleRow);
  for (final above in [find.byType(Chip), find.byType(SelectButton)]) {
    expect(row.top, greaterThan(tester.getRect(above).bottom));
  }
  final list = state == .empty ? find.text('No albums') : find.byType(RawImage);
  final first = find.descendant(
    of: find.byType(CustomScrollView),
    matching: list,
  );
  expect(tester.getRect(first.first).top, greaterThan(row.bottom));
}

void _expectAsApproved(WidgetTester tester, Size window, RowState state) {
  _expectState(tester, window, playShuffleRow, state);
  final corner = tester.getTopLeft(playShuffleRow);
  for (final (:name, :rect) in targetsOf(tester, playShuffleRow)) {
    expect(
      rect.shift(corner),
      rectMoreOrLessEquals(approvedPlaces(window)[name]!, epsilon: 0.5),
      reason: name,
    );
  }
}

/// Checks the slab of Play and the letters of both, of the ready row at the
/// plain text size.
void _expectApprovedLook(WidgetTester tester, Size window) {
  final slab = find.descendant(of: playShuffleRow, matching: find.byType(Slab));
  expect(
    tester.getRect(slab),
    rectMoreOrLessEquals(approvedPlaces(window)['button Play']!, epsilon: 0.5),
  );
  final (:typed, :place) = lettersIn(tester, playShuffleRow);
  expect(typed, '|>PLAY>x>SHUFFLE');
  final letters = place.shift(tester.getTopLeft(playShuffleRow));
  final approved = approvedLetters(window);
  expect(letters.left, closeTo(approved.left, approvedLetterTolerance));
  expect(letters.right, closeTo(approved.right, approvedLetterTolerance));
}
