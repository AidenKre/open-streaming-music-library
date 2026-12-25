import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/artist_row_places.dart';
import 'package:frontend/ui/common/playing_bars.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/mouse.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _nameTests();
  _factTests();
  _ringTests();
  _barsTests();
  _hoveredTests();
  _hoveredNameTests();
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
          name: endlessName,
          hasMore: hasMore,
          hasPlay: hasButtons,
          hasShuffle: hasButtons,
        ),
        width: 320,
        screenWidth: 320,
      );

      final lines = linesOfEndlessName(tester);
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
          tester.getRect(roundButton('$label $endlessName')).top,
          // The ring stands further inside its target than that.
          greaterThan(lines.last.bottom - 4),
          reason: label,
        );
      }
      expectButtonsApart(
        tester,
        count: (hasMore ? 1 : 0) + (hasButtons ? 2 : 0),
      );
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
      expectButtonsApart(tester, count: 3, reason: 'at $textScale');
    }
  });
}

void _ringTests() {
  testWidgets('the ring of Play of an artist stays on its button when the text '
      'grows', (tester) async {
    for (final textScale in [1.3, 2.0]) {
      await pumpPiece(
        tester,
        sampleRow(.artist, RowReports()),
        width: 390,
        textScale: textScale,
        tokens: plainInks,
      );

      final button = tester
          .getRect(roundButton('Play ${RowKind.artist.sampleName}'))
          .shift(const Offset(-pieceMargin, -pieceMargin));
      expect(button.size, const Size.square(ArtistRowPlaces.buttonSize));
      // Only Play and its ring are in this ink here.
      final ring = (await paintingOf(
        tester,
      )).boundsOf(greenInk, within: button.inflate(6))!;
      expect(ring.width, greaterThan(40), reason: 'at $textScale');
      // A pixel that a mark covers in part counts as a whole one.
      final room = button.inflate(0.5);
      expect(room.expandToInclude(ring), room, reason: 'at $textScale');
    }
  });
}

void _barsTests() {
  for (final facts in [
    const <String>[],
    ['5 albums'],
  ]) {
    for (final screen in RowScreen.values) {
      testWidgets('the moving bars of an artist with the facts $facts stay on '
          'the row and leave the facts where they are under the name, at both '
          'text sizes, ${screen.name}', (tester) async {
        for (final textScale in [1.0, 1.3]) {
          setTextScale(tester, textScale);
          final resting = await _factsUnderName(tester, facts, screen);
          final playing = await _factsUnderName(
            tester,
            facts,
            screen,
            isPlaying: true,
          );
          // Places are given in tenths of a pixel.
          expect(playing, moreOrLessEquals(resting, epsilon: 0.3));

          final row = rowPlace(tester);
          final bars = tester.getRect(find.byType(PlayingBars));
          expect(row.expandToInclude(bars), row, reason: 'at $textScale');
          expect(bars.height, moreOrLessEquals(24 * textScale));
        }
      });
    }
  }
}

/// Shows an artist with [facts] and without play buttons, and checks that the
/// facts are on the row. Gives how far below the name they begin, 0 where there
/// are none.
Future<double> _factsUnderName(
  WidgetTester tester,
  List<String> facts,
  RowScreen screen, {
  bool isPlaying = false,
}) async {
  await showRow(
    tester,
    sampleRow(
      .artist,
      RowReports(),
      facts: facts,
      isPlaying: isPlaying,
      hasPlay: false,
      hasShuffle: false,
    ),
    screen: screen,
  );
  if (facts.isEmpty) return 0;
  final row = rowPlace(tester);
  final place = placeOf(tester, facts.single);
  expect(row.expandToInclude(place), row, reason: 'playing: $isPlaying');
  return place.top - placeOf(tester, RowKind.artist.sampleName).top;
}

void _hoveredNameTests() {
  testWidgets('a name of an artist on one line stays on it when the actions '
      'come beside it, and the facts stay where they are', (tester) async {
    const name = 'The Quiet Engines';
    final mouse = await mouseAt(tester, belowRow);
    addTearDown(mouse.removePointer);
    await showRowIn(
      tester,
      sampleRow(
        .artist,
        RowReports(),
        name: name,
        facts: ['4 albums'],
        hasPlay: false,
        hasShuffle: false,
      ),
      width: 384,
      screenWidth: 1280,
    );
    final height = rowPlace(tester).height;
    final facts = placeOf(tester, '4 albums');
    expect(placeOf(tester, name).bottom, lessThan(facts.top + 3));

    await mouse.moveTo(rowPlace(tester).center);
    await tester.pump();

    expect(typedOnRow(tester), contains('PLAY NEXT'));
    expect(rowPlace(tester).height, height);
    expect(placeOf(tester, '4 albums'), facts);
    final named = [
      for (final line in linesOf(tester, shownRow))
        if (name.contains(line.text)) line.text,
    ];
    expect(named, [allOf(startsWith('The'), isNot(name))]);
    final letters = tester.renderObject<RenderParagraph>(
      find.text(name, findRichText: true),
    );
    expect(letters.didExceedMaxLines, isTrue, reason: 'it ends in "…"');
  });
}

void _hoveredTests() {
  for (final kind in RowKind.values) {
    testWidgets('no two buttons of a hovered ${kind.name} row overlap, in a '
        'narrow place of a wide page too, at both text sizes', (tester) async {
      final mouse = await mouseAt(tester, belowRow);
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

          expectButtonsApart(
            tester,
            count: kind == .artist ? 5 : 3,
            reason: '$width pixels wide at $textScale',
          );
          expect(tester.takeException(), isNull);
          await mouse.moveTo(belowRow);
          await tester.pump();
        }
      }
    });
  }
}
