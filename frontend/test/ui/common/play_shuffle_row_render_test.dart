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
  _artistTests();
  _besideQueueTests();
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
            final approved = approvedIn(window);
            _expectState(tester, window, playShuffleRow, state);
            _expectAsApproved(tester, approved);
            if (state == .ready && textScale == 1) {
              _expectApprovedLook(tester, approved);
            }
          },
        ),
      );
    }
  }
}

void _artistTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets(
      'the row of an artist is as narrow as the approved one at both widths, '
      'and keeps its buttons beside each other with the text at 130%, $theme',
      (tester) => _draw(
        tester,
        .artist,
        .ready,
        theme: theme,
        expectPlaced: (window, textScale) {
          _expectBeside(tester, window, playShuffleRow);
          if (textScale == 1) {
            _expectAsApproved(tester, approvedArtistIn(window));
            _expectApprovedLook(tester, approvedArtistIn(window));
          }
        },
      ),
    );
  }
}

void _besideQueueTests() {
  for (final theme in osmlThemes.keys) {
    testWidgets(
      'in the library beside the docked queue the two buttons are as wide as '
      'without it at both text sizes, $theme',
      (tester) => _draw(
        tester,
        .libraryBesideQueue,
        .ready,
        theme: theme,
        windows: const [wideWindow],
        expectPlaced: (window, _) {
          _expectBelowFilters(tester, window, .ready);
          expect(
            tester.getRect(playShuffleRow).right,
            lessThan(dockedQueueLeft),
          );
        },
      ),
    );
    testWidgets(
      'on the album page beside the docked queue the two buttons are as narrow '
      'as the approved ones, and with the text at 130% below each other, '
      '$theme',
      (tester) => _draw(
        tester,
        .albumBesideQueue,
        .ready,
        theme: theme,
        windows: const [wideWindow],
        expectPlaced: (_, textScale) {
          if (textScale == 1) {
            _expectAsApproved(tester, approvedBesideQueue);
            _expectApprovedLook(tester, approvedBesideQueue);
            return;
          }
          final [play, shuffle] = targetsOf(tester, playShuffleRow);
          expect(shuffle.rect.top, greaterThan(play.rect.bottom));
        },
      ),
    );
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

/// Draws the row in [state] at [place], in each of [windows] and at both text
/// sizes.
Future<void> _draw(
  WidgetTester tester,
  RowPlace place,
  RowState state, {
  required String theme,
  List<Size> windows = const [compactWindow, wideWindow],
  required void Function(Size window, double textScale) expectPlaced,
}) async {
  final cover = sampleCover();
  for (final window in windows) {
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

/// Checks that [row] is in the [window] with Play and Shuffle beside each
/// other, and answers where they are from its corner.
List<({String name, Rect rect})> _expectBeside(
  WidgetTester tester,
  Size window,
  Finder row,
) {
  final place = tester.getRect(row);
  expect(place.left, greaterThanOrEqualTo(0));
  expect(place.right, lessThanOrEqualTo(window.width));

  final buttons = targetsOf(tester, row);
  final [play, shuffle] = buttons;
  expect(play.name, 'button Play');
  expect(shuffle.name, 'button Shuffle');
  expect(shuffle.rect.left, greaterThan(play.rect.right));
  expect(shuffle.rect.top, play.rect.top);
  return buttons;
}

/// Checks that [row] is in the [window] with both buttons beside each other, as
/// wide as those of the approved album, and that it gives the reason of [state]
/// alone.
void _expectState(
  WidgetTester tester,
  Size window,
  Finder row,
  RowState state,
) {
  final buttons = _expectBeside(tester, window, row);
  for (final (:name, :rect) in buttons) {
    final approved = approvedIn(window).buttons[name]!;
    expect(rect.width, closeTo(approved.width, 0.5), reason: name);
  }

  final reasons = [
    for (final (:text, :rect) in linesOf(tester, row))
      if (rect.top >= buttons.first.rect.bottom) text,
  ];
  expect(reasons, [?state.disabledBecause]);
}

void _expectBelowFilters(WidgetTester tester, Size window, RowState state) {
  _expectState(tester, window, playShuffleRow, state);
  final row = tester.getRect(playShuffleRow);
  for (final above in [find.byType(Chip), find.byType(SelectButton)]) {
    expect(row.top, greaterThan(tester.getRect(above).bottom));
  }
  final list = state == .empty
      ? find.text('No results for “quasar”.')
      : find.byType(RawImage);
  final first = find.descendant(
    of: find.byType(CustomScrollView),
    matching: list,
  );
  expect(tester.getRect(first.first).top, greaterThan(row.bottom));
}

void _expectAsApproved(WidgetTester tester, ApprovedRow approved) {
  final corner = tester.getTopLeft(playShuffleRow);
  for (final (:name, :rect) in targetsOf(tester, playShuffleRow)) {
    expect(
      rect.shift(corner),
      rectMoreOrLessEquals(approved.buttons[name]!, epsilon: 0.5),
      reason: name,
    );
  }
}

/// Checks the slab of Play and the letters of both, of the ready row at the
/// plain text size.
void _expectApprovedLook(WidgetTester tester, ApprovedRow approved) {
  final slab = find.descendant(of: playShuffleRow, matching: find.byType(Slab));
  expect(
    tester.getRect(slab),
    rectMoreOrLessEquals(approved.buttons['button Play']!, epsilon: 0.5),
  );
  final (:typed, :place) = lettersIn(tester, playShuffleRow);
  expect(typed, '|>PLAY>x>SHUFFLE');
  final letters = place.shift(tester.getTopLeft(playShuffleRow));
  final (:left, :right) = approved.letters;
  expect(letters.left, closeTo(left, approvedLetterTolerance));
  expect(letters.right, closeTo(right, approvedLetterTolerance));
}
