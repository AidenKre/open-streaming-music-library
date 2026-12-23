import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/playing_bars.dart';
import 'package:frontend/ui/common/track_row.dart';
import 'package:frontend/ui/design/layout.dart';
import 'package:frontend/ui/design/motion.dart';
import 'package:frontend/ui/design/tokens.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/osml_app.dart';
import '../../helpers/osml_themes.dart';
import '../../helpers/painted_pixels.dart';
import '../../helpers/render_capture.dart';
import '../design/covered_page_sample.dart' show sampleCover;
import '../design/motion_stage.dart' show runFor;
import '../design/print_piece.dart';
import 'approved_track_rows.dart';
import 'track_row_sheets.dart';
import 'track_row_stage.dart';

/// The times the approved frames are drawn at, by the name of the picture.
const _frames = {
  't00': Duration.zero,
  't13': Duration(milliseconds: 1300),
  't26': Duration(milliseconds: 2600),
  't39': Duration(milliseconds: 3900),
};

/// How long a title that scrolls stands in its place first.
const _rest = Duration(seconds: 3);

const _pageKey = ValueKey('page');

/// How far a letter may stand from its approved place.
const _tolerance = 3.0;

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _sheetTests();
}

void _approvedTests() {
  for (final page in approvedRows) {
    for (final MapEntry(key: theme, value: tokens) in osmlThemes.entries) {
      testWidgets('the track rows of the ${page.name} page at '
          '${page.screen.width.round()} stand where the approved ones do, '
          '$theme', (tester) async {
        final rows = page.rows(
          (album) => RawImage(image: sampleCover(album), fit: BoxFit.fill),
        );
        for (final MapEntry(key: name, value: time) in _frames.entries) {
          if (!page.moves && time > Duration.zero) break;
          await _drawPage(
            tester,
            page,
            rows,
            tokens,
            state: page.moves ? '${theme}_$name' : theme,
            time: time,
          );
        }
      });
    }
  }
}

Future<void> _drawPage(
  WidgetTester tester,
  DrawnRows page,
  List<DrawnRow> rows,
  OsmlTokens tokens, {
  required String state,
  required Duration time,
}) async {
  TestGesture? mouse;
  await captureRenders(
    tester,
    page: 'track_rows_${page.name}',
    state: state,
    widths: [page.screen.width],
    height: page.screen.height,
    builder: (_) => osmlApp(tokens, _ApprovedPlaces(page, rows, tokens)),
    beforeCapture: (tester) async {
      await tester.pump();
      for (final row in rows) {
        if (row.ground != .hovered) continue;
        mouse = await mouseAt(tester, row.at.centerLeft + const Offset(60, 0));
      }
      await runFor(tester, time);

      expect(tester.takeException(), isNull);
      if (time <= _rest) {
        for (final (index, row) in rows.indexed) {
          _expectInPlace(tester, index, row);
        }
      }
      await _expectGrounds(tester, page, rows, tokens);
    },
  );
  await mouse?.removePointer();
}

/// The rows of [page], each where the approved picture has it.
class _ApprovedPlaces extends StatelessWidget {
  const _ApprovedPlaces(this.page, this.rows, this.tokens);

  final DrawnRows page;
  final List<DrawnRow> rows;
  final OsmlTokens tokens;

  @override
  Widget build(BuildContext context) => RepaintBoundary(
    key: _pageKey,
    child: ColoredBox(
      color: tokens.color(page.paper),
      child: OsmlMotion(
        allowed: page.moves,
        child: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: page.pageWidth,
            child: OsmlLayoutBuilder(
              builder: (_, _) => Stack(
                clipBehavior: Clip.none,
                children: [
                  for (final (index, row) in rows.indexed)
                    Positioned.fromRect(
                      key: ValueKey(index),
                      rect: row.at,
                      child: row.row,
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Finder _rowAt(int index) => find.descendant(
  of: find.byKey(ValueKey(index)),
  matching: find.byType(TrackRow),
);

void _expectInPlace(WidgetTester tester, int index, DrawnRow row) {
  final shown = _rowAt(index);
  expect(tester.getRect(shown), rectMoreOrLessEquals(row.at, epsilon: 0.1));
  for (final MapEntry(key: words, value: place) in row.words.entries) {
    expect(
      placeOf(tester, words, row: shown).topLeft,
      offsetMoreOrLessEquals(place, epsilon: _tolerance),
      reason: '"$words" of row $index',
    );
  }
  for (final words in row.leftOut) {
    expect(
      typedOnRow(tester, row: shown),
      isNot(contains(words)),
      reason: 'row $index',
    );
  }
  final picture = find.descendant(of: shown, matching: find.byType(RawImage));
  if (row.cover case final cover?) {
    expect(
      tester.getRect(picture),
      rectMoreOrLessEquals(cover, epsilon: 1.5),
      reason: 'the cover of row $index',
    );
  } else {
    expect(picture, findsNothing);
  }
}

/// Checks what each row lies on, that the playing one alone has bars, and that
/// the number stands out on the playing and on the next one alone.
Future<void> _expectGrounds(
  WidgetTester tester,
  DrawnRows page,
  List<DrawnRow> rows,
  OsmlTokens tokens,
) async {
  final pixels = await PaintedPixels.of(tester, find.byKey(_pageKey));
  final paper = tokens.color(page.paper);
  final firstInk = tokens.color(.firstInk);
  if (page.bars == null) expect(find.byType(PlayingBars), findsNothing);
  for (final (index, row) in rows.indexed) {
    expect(
      pixels.inkOn(paper, page.blank.shift(row.at.topLeft)),
      row.ground == .page ? lessThan(0.005) : greaterThan(0.02),
      reason: 'the ground of row $index',
    );
    // A button of the hovered row may stand there.
    if (page.bars case final bars? when row.ground != .hovered) {
      final hasBars = pixels
          .pixelsIn(bars.shift(row.at.topLeft))
          .any((pixel) => colourDistance(pixel.color, firstInk) < 0.1);
      expect(hasBars, row.row.isPlaying, reason: 'the bars of row $index');
    }
    if (row.row.number case final number?) {
      final shown = _rowAt(index);
      final typed = placeOf(
        tester,
        row.row.cover == null ? '$number'.padLeft(2, '0') : '$number',
        row: shown,
      );
      final isInked = pixels
          .pixelsIn(typed)
          .any((pixel) => colourDistance(pixel.color, firstInk) < 0.1);
      expect(
        isInked,
        row.row.isPlaying || row.row.isNext,
        reason: 'the ink of the number of row $index',
      );
    }
  }
}

void _sheetTests() {
  for (final name in rowSheets.keys) {
    for (final screen in RowScreen.values) {
      for (final theme in osmlThemes.keys) {
        testWidgets(
          '$name of a track row: each fits at both text sizes, '
          '${screen.name}, $theme',
          (tester) => _testSheet(tester, name, screen: screen, theme: theme),
        );
      }
    }
  }
}

Future<void> _testSheet(
  WidgetTester tester,
  String name, {
  required RowScreen screen,
  required String theme,
}) async {
  final cover = sampleCover();
  for (final textScale in [1.0, 1.3]) {
    await _drawSheet(
      tester,
      'track_row_$name',
      rowSheets[name]!(cover),
      screen: screen,
      theme: theme,
      textScale: textScale,
    );
  }
}

/// Draws [rows] with the keyboard on the first and a mouse over the second.
Future<void> _drawSheet(
  WidgetTester tester,
  String page,
  List<TrackRow> rows, {
  required RowScreen screen,
  required String theme,
  required double textScale,
}) async {
  TestGesture? mouse;
  await captureRenders(
    tester,
    page: page,
    state: theme,
    widths: [screen.size.width],
    height: screen.size.height,
    textScales: [textScale],
    builder: (_) => osmlApp(
      osmlThemes[theme]!,
      OsmlLayoutBuilder(
        builder: (_, _) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: screen.width,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: rows,
            ),
          ),
        ),
      ),
    ),
    beforeCapture: (tester) async {
      await tester.pump();
      mouse = await mouseAt(
        tester,
        tester.getCenter(find.byType(TrackRow).at(1)),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      await tester.pump();

      expect(tester.takeException(), isNull);
      for (var index = 0; index < rows.length; index++) {
        _expectFits(tester, screen, index);
      }
    },
  );
  await mouse?.removePointer();
}

/// Checks that the row at [index] is on the screen, that all it types is on the
/// row, and that no text runs into another.
void _expectFits(WidgetTester tester, RowScreen screen, int index) {
  final row = find.byType(TrackRow).at(index);
  final place = tester.getRect(row);
  final whole = Offset.zero & screen.size;
  expect(whole.expandToInclude(place), whole, reason: 'row $index');

  final room = (Offset.zero & place.size).inflate(1);
  final lines = linesOf(tester, row);
  for (final (at, line) in lines.indexed) {
    expect(
      room.expandToInclude(line.rect),
      room,
      reason: '"${line.text}" of row $index leaves the row',
    );
    for (final other in lines.skip(at + 1)) {
      expect(
        line.rect.deflate(3).overlaps(other.rect.deflate(3)),
        isFalse,
        reason: '"${line.text}" and "${other.text}" of row $index',
      );
    }
  }

  final hasActions = screen == .wide && index < 2;
  expect(
    typedOnRow(tester, row: row).contains('PLAY NEXT'),
    hasActions,
    reason: 'row $index',
  );
}
