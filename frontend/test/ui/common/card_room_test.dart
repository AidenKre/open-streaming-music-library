import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _coverButtonTests();
  _titleTests();
  _longTitleTests();
  _hoveredTests();
}

void _coverButtonTests() {
  // The covers of the Artist page, of Home and of the grid of all albums.
  for (final (:width, :coverSize) in [
    (width: 186.0, coverSize: 96.0),
    (width: 160.0, coverSize: 118.0),
    (width: 156.0, coverSize: null),
  ]) {
    for (final button in ['Play', 'Pause', null]) {
      testWidgets('no two buttons of a hovered album card overlap, at both '
          'text sizes, and its actions stand just above '
          '${button ?? 'the foot of the cover'}, cover: '
          '${coverSize ?? 'as wide as the card'}', (tester) async {
        final mouse = await hoverOverNothing(tester);
        final tile = sampleTile(
          .album,
          RowReports(),
          coverSize: coverSize,
          hasPlay: button != null,
          hasPause: button == 'Pause',
        );
        for (final textScale in [1.0, 1.3]) {
          setTextScale(tester, textScale);
          await showRow(tester, tile, width: width);
          await mouse.moveTo(coverPlace(tester).center);
          await tester.pump();

          final reason = 'at $textScale';
          expectButtonsApart(
            tester,
            count: button == null ? 3 : 4,
            reason: reason,
          );
          final cover = coverPlace(tester);
          final foot = button == null
              ? cover.bottom
              : buttonOf(tester, '$button White Room').top;
          final actions = placeOf(tester, 'PLAY NEXT');
          expect(actions.top, greaterThan(cover.top), reason: reason);
          // Between the letters and the foot is the edge of the button.
          expect(
            foot - actions.bottom,
            inInclusiveRange(0, 24),
            reason: reason,
          );
        }
        expect(tester.takeException(), isNull);
      });
    }
  }
}

RenderParagraph _paragraphOf(WidgetTester tester, String text) =>
    tester.renderObject(find.text(text, findRichText: true));

void _titleTests() {
  for (final (kind, screen, :width, :title, :first) in [
    (
      TileKind.album,
      RowScreen.compact,
      width: 107.0,
      title: 'Salt and Signal',
      first: 'Salt and',
    ),
    (
      TileKind.track,
      RowScreen.compact,
      width: 180.0,
      title: 'Northbound Light',
      first: 'Northbound',
    ),
    (
      TileKind.album,
      RowScreen.wide,
      width: 156.0,
      title: 'Northbound Light',
      first: 'Northbound',
    ),
    (
      TileKind.artist,
      RowScreen.wide,
      width: 184.0,
      title: 'The Quiet Engines',
      first: 'The Quiet',
    ),
    (
      TileKind.framedArtist,
      RowScreen.wide,
      width: 376.0,
      title: 'Lantern Coast and the Tide',
      first: 'Lantern Coast and',
    ),
  ]) {
    testWidgets('at 130% the title "$title" stands whole on two lines of a '
        '${kind.name} card of ${width.round()} pixels, over the facts', (
      tester,
    ) async {
      setTextScale(tester, 1.3);
      await showRow(
        tester,
        sampleTile(kind, RowReports(), name: title),
        screen: screen,
        width: width,
      );

      final lines = [
        for (final (:text, :rect) in linesOf(tester, shownRow))
          if (title.contains(text)) (text, rect),
      ];
      expect([for (final (text, _) in lines) text].join(' '), title);
      expect(lines, hasLength(2));
      expect(lines.first.$1, first);

      final letters = _paragraphOf(tester, title);
      expect(letters.didExceedMaxLines, isFalse);
      expect(
        letters.size.height,
        greaterThanOrEqualTo(
          letters.getMinIntrinsicHeight(letters.size.width) - 0.1,
        ),
        reason: 'nothing cuts the second line',
      );
      expectLinesFit(tester, shownRow, name: 'the card');
      expect(tester.takeException(), isNull);
    });
  }
}

void _longTitleTests() {
  testWidgets('a title that needs more than two lines has two on every card, '
      'at both text sizes', (tester) async {
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      for (final kind in TileKind.values) {
        await showTile(
          tester,
          kind,
          sampleTile(kind, RowReports(), name: endlessName),
        );
        expect(
          linesOfEndlessName(tester),
          hasLength(2),
          reason: '${kind.name} at $textScale',
        );
        expectLinesFit(tester, shownRow, name: kind.name);
      }
    }
  });
}

void _hoveredTests() {
  for (final kind in TileKind.values) {
    testWidgets('nothing on a ${kind.name} card moves when a mouse brings its '
        'buttons, and a title keeps its lines', (tester) async {
      final mouse = await hoverOverNothing(tester);
      final wraps = kind != .framedArtist;
      for (final (title, lines) in [
        ('Long Division', 1),
        ('The Quiet Engines', wraps ? 2 : 1),
      ]) {
        await showTile(
          tester,
          kind,
          sampleTile(kind, RowReports(), name: title, facts: ['2021']),
        );
        List<String> typedOfTitle() => [
          for (final (:text, rect: _) in linesOf(tester, shownRow))
            if (title.contains(text)) text,
        ];
        expect(typedOfTitle(), hasLength(lines), reason: title);
        final card = rowPlace(tester);
        final cover = coverPlace(tester);
        final facts = placeOf(tester, '2021');

        await mouse.moveTo(cover.center);
        await tester.pump();

        expect(typedButtons(tester), rowButtons);
        expect(rowPlace(tester), card);
        expect(coverPlace(tester), cover);
        expect(placeOf(tester, '2021'), facts);
        expect(typedOfTitle(), hasLength(lines), reason: title);
        expectLinesFit(tester, shownRow, name: 'the hovered card');
        await mouse.moveTo(Offset.zero);
        await tester.pump();
      }
    });
  }
}
