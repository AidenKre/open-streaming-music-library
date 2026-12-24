import 'package:flutter_test/flutter_test.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _countTests();
  _hoveredTests();
  _restingMenuTests();
}

/// What stands on the card for the albums the strip does not show, 3 for '+3';
/// null where there is nothing.
int? _restOf(WidgetTester tester) {
  final rest = RegExp(r'\+ ?(\d+)').firstMatch(typedOnRow(tester));
  return rest == null ? null : int.parse(rest.group(1)!);
}

/// Checks that the strip has the first covers, one beside the other on the
/// card, and that no button takes a press on any of them.
void _expectStripFree(WidgetTester tester, {required String reason}) {
  final strip = stripOf(tester);
  expect(strip.keys, List.generate(strip.length, (index) => index));
  final card = rowPlace(tester);
  final buttons = buttonPlaces(tester);
  for (final MapEntry(key: index, value: cover) in strip.entries) {
    expect(card.expandToInclude(cover), card, reason: reason);
    expect(cover.top, moreOrLessEquals(strip[0]!.top, epsilon: 0.1));
    if (strip[index + 1] case final next?) {
      expect(cover.right, lessThan(next.left), reason: reason);
    }
    for (final button in buttons) {
      expect(
        cover.overlaps(button.deflate(0.05)),
        isFalse,
        reason: 'cover $index at $cover and $button, $reason',
      );
    }
  }
}

void _countTests() {
  for (final (:covers, :albums, :shown, :rest) in const [
    (covers: 0, albums: null, shown: 0, rest: null),
    (covers: 0, albums: 9, shown: 0, rest: null),
    (covers: 1, albums: null, shown: 1, rest: null),
    (covers: 6, albums: null, shown: 6, rest: null),
    (covers: 9, albums: null, shown: 6, rest: 3),
    (covers: 6, albums: 18, shown: 6, rest: 12),
  ]) {
    testWidgets('the strip of an artist with $covers covers, albums: '
        '${albums ?? covers}, has the first $shown and '
        '${rest == null ? 'no number' : '+$rest'} after them', (tester) async {
      await showTile(
        tester,
        .framedArtist,
        sampleTile(.framedArtist, RowReports()),
      );
      final height = rowPlace(tester).height;
      await showTile(
        tester,
        .framedArtist,
        sampleTile(
          .framedArtist,
          RowReports(),
          albumCovers: sampleAlbumCovers(covers),
          albumCount: albums,
        ),
      );

      expect(stripOf(tester), hasLength(shown));
      _expectStripFree(tester, reason: 'at rest');
      expect(_restOf(tester), rest);
      if (rest != null) {
        expect(
          placeOf(tester, '$rest').left,
          greaterThan(stripOf(tester)[shown - 1]!.right),
        );
      }
      if (shown == 0) expect(rowPlace(tester).height, height);
    });
  }
}

void _hoveredTests() {
  for (final width in [340.0, 376.0]) {
    testWidgets('on a hovered artist card of ${width.round()} pixels with 9 '
        'covers the strip has at most the first four and no number, and no '
        'button overlaps one, at both text sizes', (tester) async {
      final mouse = await hoverOverNothing(tester);
      for (final textScale in [1.0, 1.3]) {
        setTextScale(tester, textScale);
        for (final hasMore in [true, false]) {
          await showRow(
            tester,
            sampleTile(
              .framedArtist,
              RowReports(),
              albumCovers: sampleAlbumCovers(9),
              hasPlay: true,
              hasShuffle: true,
              hasMore: hasMore,
            ),
            width: width,
          );
          final reason = 'menu button: $hasMore, at $textScale';
          await mouse.moveTo(coverPlace(tester).center);
          await tester.pump();

          expect(stripOf(tester).length, inInclusiveRange(1, 4));
          _expectStripFree(tester, reason: reason);
          expectButtonsApart(tester, count: hasMore ? 5 : 4, reason: reason);
          expect(_restOf(tester), isNull, reason: reason);
          expectLinesFit(tester, shownRow, name: 'the card, $reason');

          await mouse.moveTo(Offset.zero);
          await tester.pump();
          expect(_restOf(tester), 9 - stripOf(tester).length, reason: reason);
        }
      }
      expect(tester.takeException(), isNull);
    });
  }
}

void _restingMenuTests() {
  testWidgets('a menu button that always shows overlaps no cover of the strip, '
      'and the number after it counts all covers that are not shown', (
    tester,
  ) async {
    for (final textScale in [1.0, 1.3]) {
      setTextScale(tester, textScale);
      await showTile(
        tester,
        .framedArtist,
        sampleTile(
          .framedArtist,
          RowReports(),
          albumCovers: sampleAlbumCovers(9),
          alwaysShowsMore: true,
        ),
      );
      final strip = stripOf(tester);
      expect(strip.length, inInclusiveRange(1, 6));
      _expectStripFree(tester, reason: 'at $textScale');
      expect(_restOf(tester), 9 - strip.length);
      expectLinesFit(tester, shownRow, name: 'the card at $textScale');
    }
  });
}
