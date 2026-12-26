import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover_play_button.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/osml_themes.dart';
import '../design/approved_places.dart';
import '../design/sample_pictures.dart';
import 'approved_cards.dart';
import 'card_samples.dart';
import 'card_sheets.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _approvedTests();
  _sheetTests();
  _pickingSheetTests();
  _artistCardSheetTests();
}

void _approvedTests() {
  for (final page in approvedCards) {
    testApprovedPlaces<DrawnCard>(
      (theme) =>
          'the cards of the ${page.page} page at ${page.screen.width.round()} '
          'stand where the approved ones do, $theme',
      page: 'cards_${page.page}',
      screen: page.screen,
      parts: page.cards(samplePicture),
      placeOf: (drawn) => atOwnHeight(drawn.at, drawn.card),
      expectAsApproved: (tester, shown, drawn) {
        final card = find.descendant(of: shown, matching: shownRow);
        _expectWords(tester, card, drawn);
        _expectCovers(tester, card, drawn);
        final isHovered = page.mouse != null && drawn.at.contains(page.mouse!);
        expect(typedOnRow(tester, row: card).contains('PLAY NEXT'), isHovered);
      },
      mouse: page.mouse,
      themes: approvedThemes(isApprovedInLight: page.isApprovedInLight),
    );
  }
}

void _expectWords(WidgetTester tester, Finder card, DrawnCard drawn) {
  final near = drawn.words.keys.first;
  for (final MapEntry(key: words, value: place) in drawn.words.entries) {
    expect(
      placeOf(tester, words, row: card).topLeft,
      offsetMoreOrLessEquals(place, epsilon: approvedLetterTolerance),
      reason: '"$words" beside "$near"',
    );
  }
  if (drawn.tick case final place?) {
    expect(
      placeOf(tester, OsmlSign.boxTick, row: card).center,
      offsetMoreOrLessEquals(place, epsilon: 4),
      reason: 'the tick of $near',
    );
  }
}

void _expectCovers(WidgetTester tester, Finder card, DrawnCard drawn) {
  final near = drawn.words.keys.first;
  final cover = find.descendant(of: card, matching: find.byType(ItemCover));
  expect(
    tester.getRect(cover),
    rectMoreOrLessEquals(drawn.cover, epsilon: 2),
    reason: 'the cover of $near',
  );

  final inCover = find.descendant(of: cover, matching: find.byType(RawImage));
  final pictures = find.descendant(of: card, matching: find.byType(RawImage));
  final small = {...pictures.evaluate()}.difference({...inCover.evaluate()});
  expect(small, hasLength(drawn.strip.length), reason: 'the strip of $near');
  for (final (index, picture) in small.indexed) {
    expect(
      tester.getRect(find.byElementPredicate((part) => part == picture)),
      rectMoreOrLessEquals(drawn.strip[index], epsilon: 2),
      reason: 'small cover $index of $near',
    );
  }

  _expectPlay(tester, card, drawn);
}

/// The button on a cover, or Play in the frame of an artist.
final _play = find.byWidgetPredicate(
  (part) =>
      part is CoverPlayButton || (part is Button && part.sign == OsmlSign.play),
);

void _expectPlay(WidgetTester tester, Finder card, DrawnCard drawn) {
  final near = drawn.words.keys.first;
  final button = find.descendant(of: card, matching: _play);
  final place = drawn.play;
  if (place == null) {
    expect(button, findsNothing, reason: 'Play of $near');
    return;
  }
  expect(
    tester.getRect(button),
    rectMoreOrLessEquals(place.at, epsilon: 3),
    reason: 'Play or Pause of $near',
  );
  final sign = find.descendant(of: button, matching: find.byType(Sign));
  expect(
    tester.widget<Sign>(sign).sign,
    place.sign,
    reason: 'the sign on the button of $near',
  );
}

typedef _SheetSize = ({Size screen, double tileWidth});

const _SheetSize _compact = (screen: Size(390, 1300), tileWidth: 180);
const _SheetSize _wide = (screen: Size(1280, 800), tileWidth: 156);
const _SheetSize _wideFramed = (screen: Size(1280, 800), tileWidth: 376);

void _sheetTests() {
  for (final MapEntry(key: name, value: cards) in cardSheets.entries) {
    for (final size in [_compact, _wide]) {
      for (final theme in osmlThemes.keys) {
        testWidgets('$name: each card fits at both text sizes, '
            '${size.screen.width.round()}, $theme', (tester) async {
          await _testSheet(tester, 'card_$name', cards(), size, theme);
        });
      }
    }
  }
}

void _pickingSheetTests() {
  for (final (kind, size, facts) in const [
    (TileKind.track, _compact, ['Mira Velde']),
    (TileKind.album, _wide, ['Mira Velde', 'Added today']),
    (TileKind.artist, _compact, ['6 albums']),
    (TileKind.artist, _wide, ['5 albums', '56 tracks']),
  ]) {
    for (final theme in osmlThemes.keys) {
      testWidgets('${kind.name} cards while they are picked fit at both text '
          'sizes with the facts $facts, ${size.screen.width.round()}, '
          '$theme', (tester) async {
        await _testSheet(
          tester,
          'card_${kind.name}_picking',
          pickingSheet(kind, facts: facts),
          size,
          theme,
          hasActions: false,
        );
      });
    }
  }
}

void _artistCardSheetTests() {
  for (final MapEntry(key: name, value: cards) in artistCardSheets.entries) {
    for (final theme in osmlThemes.keys) {
      testWidgets('$name of the framed artist card: each fits at both text '
          'sizes, $theme', (tester) async {
        await _testSheet(
          tester,
          'artist_card_$name',
          cards(),
          _wideFramed,
          theme,
        );
      });
    }
  }
}

Future<void> _testSheet(
  WidgetTester tester,
  String page,
  List<Widget> cards,
  _SheetSize size,
  String theme, {
  bool hasActions = true,
}) => drawRowSheet(
  tester,
  page,
  cards,
  screen: size.screen,
  width: size.screen.width,
  tileWidth: size.tileWidth,
  theme: theme,
  expectRow: (index, row) => expectActionsWhereActive(
    tester,
    index,
    row,
    isWide: hasActions && size != _compact,
  ),
);
