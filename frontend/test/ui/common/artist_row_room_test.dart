import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

/// A name of short words that fills any two lines.
final _endless = List.filled(80, 'a').join(' ');

/// The lines of the endless name, where they stand on the screen.
List<Rect> _linesOfName(WidgetTester tester) => [
  for (final (:text, :rect) in linesOf(tester, shownRow))
    if (RegExp(r'^[a ]+$').hasMatch(text)) rect.shift(rowPlace(tester).topLeft),
];

/// Checks that each button is on the row and that no two take the same press.
void _expectApart(WidgetTester tester, {required int count, String? reason}) {
  final places = buttonPlaces(tester);
  expect(places, hasLength(count), reason: reason);
  final row = rowPlace(tester).inflate(0.1);
  for (final (index, place) in places.indexed) {
    expect(row.expandToInclude(place), row, reason: reason);
    for (final other in places.skip(index + 1)) {
      expect(
        place.deflate(0.05).overlaps(other.deflate(0.05)),
        isFalse,
        reason: '$place and $other, $reason',
      );
    }
  }
}

void main() {
  setUpAll(loadAppFonts);

  _nameTests();
  _factTests();
  _hoveredTests();
}

void _nameTests() {
  for (final (:hasMore, :hasButtons) in const [
    (hasMore: true, hasButtons: true),
    (hasMore: true, hasButtons: false),
    (hasMore: false, hasButtons: true),
    (hasMore: false, hasButtons: false),
  ]) {
    testWidgets('at 320 pixels and 130% a long name of an artist takes the '
        'whole width beside the picture on two lines, over the play buttons, '
        'menu button: $hasMore, play buttons: $hasButtons', (tester) async {
      setTextScale(tester, 1.3);
      await showRowIn(
        tester,
        sampleRow(
          .artist,
          RowReports(),
          name: _endless,
          hasMore: hasMore,
          hasPlay: hasButtons,
          hasShuffle: hasButtons,
        ),
        width: 320,
        screenWidth: 320,
      );

      final lines = _linesOfName(tester);
      expect(lines, hasLength(2));
      final end = hasMore ? placeOf(tester, '...').left : 320.0;
      // Room for a gap or a margin, and for a word that did not fit.
      expect(lines.first.right, inInclusiveRange(end - 46, end));
      final picture = tester.getRect(find.byKey(rowCover));
      expect(
        lines.first.left - picture.right,
        inInclusiveRange(4, 20),
        reason: 'beside the picture',
      );
      for (final label in [
        if (hasButtons) ...['Play', 'Shuffle'],
      ]) {
        expect(
          tester.getRect(roundButton('$label $_endless')).top,
          // The ring stands further inside its target than that.
          greaterThan(lines.last.bottom - 4),
          reason: label,
        );
      }
      _expectApart(tester, count: (hasMore ? 1 : 0) + (hasButtons ? 2 : 0));
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a name of an artist that fits on two lines is not cut', (
    tester,
  ) async {
    const name = 'Lantern Coast and the Tide';
    setTextScale(tester, 1.3);
    await showRowIn(
      tester,
      sampleRow(.artist, RowReports(), name: name),
      width: 320,
      screenWidth: 320,
    );

    expect(typedOnRow(tester), startsWith('Lantern Coast'));
    final typed = [for (final line in linesOf(tester, shownRow)) line.text];
    expect(typed, isNot(contains(name)));
    expect(typed.join(' '), contains(name));
  });
}

void _factTests() {
  testWidgets('at 390 pixels the facts of an artist are whole beside both play '
      'buttons and the menu button, at both text sizes', (tester) async {
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      await showRow(tester, sampleRow(.artist, RowReports()), screen: .compact);

      final typed = [for (final line in linesOf(tester, shownRow)) line.text];
      expect(
        typed,
        containsAll(['5 albums · 7 singles', '56 tracks · 202 min']),
        reason: 'at $textScale',
      );
      expectLinesFit(tester, shownRow, name: 'the row at $textScale');
      _expectApart(tester, count: 3, reason: 'at $textScale');
    }
  });
}

void _hoveredTests() {
  for (final kind in RowKind.values) {
    testWidgets('no two buttons of a hovered ${kind.name} row overlap, in a '
        'narrow place of a wide page too, at both text sizes', (tester) async {
      final mouse = await mouseAt(tester, const Offset(0, 399));
      addTearDown(mouse.removePointer);
      for (final textScale in [1.0, 1.3]) {
        setTextScale(tester, textScale);
        for (final width in [384.0, 758.0]) {
          await showRowIn(
            tester,
            sampleRow(kind, RowReports()),
            width: width,
            screenWidth: 1280,
          );
          await mouse.moveTo(rowPlace(tester).center);
          await tester.pump();

          _expectApart(
            tester,
            count: kind == .artist ? 5 : 3,
            reason: '$width pixels wide at $textScale',
          );
          expect(tester.takeException(), isNull);
          await mouse.moveTo(const Offset(0, 399));
          await tester.pump();
        }
      }
    });
  }
}
