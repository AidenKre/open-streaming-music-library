import 'dart:ui' show CheckedState;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/ui/common/cover_tick_box.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/sign.dart';
import 'package:frontend/ui/design/tick_box.dart';

import '../../helpers/app_fonts.dart';
import '../../helpers/pressables.dart';
import '../../helpers/typed_parts.dart';
import '../design/print_piece.dart';
import 'card_samples.dart';
import 'collection_row_samples.dart';
import 'track_row_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  for (final kind in TileKind.values) {
    _shownTests(kind);
    _compactTests(kind);
    _reportTests(kind);
    _dimmedTests(kind);
    _menuTests(kind);
    _hoveredGroundTests(kind);
  }
  for (final kind in const <TileKind>[.track, .album, .artist]) {
    _pickingTests(kind);
    _unpickableTests(kind);
    _tickedGroundTests(kind);
  }
}

void _shownTests(TileKind kind) {
  for (final (:alwaysShowsMore, :atRest) in [
    (alwaysShowsMore: true, atRest: ['...']),
    (alwaysShowsMore: false, atRest: <String>[]),
  ]) {
    testWidgets('a wide ${kind.name} card shows its actions and then the menu '
        'button under a mouse and while the keyboard is in it, at rest '
        '$atRest', (tester) async {
      await showTile(
        tester,
        kind,
        sampleTile(kind, RowReports(), alwaysShowsMore: alwaysShowsMore),
      );
      expect(typedButtons(tester), atRest);

      final mouse = await hoverOver(tester, kind.sampleName);
      expect(typedButtons(tester), rowButtons);
      final [playNext, queue, more] = [
        for (final word in rowButtons) placeOf(tester, word),
      ];
      expect(playNext.right, lessThan(queue.left));
      expect(playNext.top, moreOrLessEquals(queue.top, epsilon: 1));
      expect(
        more.left > queue.right || more.top > queue.bottom,
        isTrue,
        reason: 'the menu button at $more is not after $queue',
      );
      await mouse.moveTo(Offset.zero);
      await tester.pump();
      expect(typedButtons(tester), atRest);

      await pressKey(tester, LogicalKeyboardKey.tab);
      expect(typedButtons(tester), rowButtons);
      await dropFocus(tester);
      expect(typedButtons(tester), atRest);
    });
  }
}

void _compactTests(TileKind kind) {
  testWidgets('a compact ${kind.name} card never shows its actions', (
    tester,
  ) async {
    await showTile(
      tester,
      kind,
      sampleTile(kind, RowReports(), alwaysShowsMore: true),
      screen: .compact,
    );
    expect(typedButtons(tester), ['...']);

    await pressKey(tester, LogicalKeyboardKey.tab);
    await hoverOver(tester, kind.sampleName);
    expect(typedButtons(tester), ['...']);
  });
}

/// A card with every button that one of [kind] can have, and what they report.
(Widget, List<String>) _withAllButtons(TileKind kind, RowReports reports) {
  final hasPlay = kind == .album || kind == .framedArtist;
  final hasShuffle = kind == .framedArtist;
  return (
    sampleTile(kind, reports, hasPlay: hasPlay, hasShuffle: hasShuffle),
    [
      if (hasPlay) 'play c9',
      if (hasShuffle) 'shuffle c9',
      'Play next',
      'Queue',
      'more c9',
    ],
  );
}

void _reportTests(TileKind kind) {
  testWidgets('a click on each button of a hovered ${kind.name} card is '
      'reported once by that button and does not open the item', (
    tester,
  ) async {
    final reports = RowReports();
    final (tile, buttons) = _withAllButtons(kind, reports);
    await showTile(tester, kind, tile);
    final mouse = await hoverOver(tester, kind.sampleName);

    for (final Rect(center: place) in buttonPlaces(tester)) {
      await mouse.moveTo(place);
      await tester.pump();
      await mouse.down(place);
      await mouse.up();
      await tester.pump();
    }

    expect(reports.all, unorderedEquals(buttons));
  });

  testWidgets('the keyboard goes from the ${kind.name} card through all of its '
      'buttons, and each reports itself once', (tester) async {
    final reports = RowReports();
    final (tile, buttons) = _withAllButtons(kind, reports);
    await showTile(tester, kind, tile);

    for (var stop = 0; stop <= buttons.length; stop++) {
      await pressKey(tester, LogicalKeyboardKey.tab);
      await pressKey(tester, LogicalKeyboardKey.enter);
    }

    expect(reports.all.first, 'tap c9');
    expect(reports.all.skip(1), unorderedEquals(buttons));
  });
}

void _dimmedTests(TileKind kind) {
  testWidgets('a dimmed ${kind.name} card, in which nothing can play, still '
      'opens in every way, and its actions are not off', (tester) async {
    final reports = RowReports();
    await showTile(tester, kind, sampleTile(kind, reports));
    final plain = await inkOf(tester, kind.sampleName);
    await showTile(tester, kind, sampleTile(kind, reports, canPlay: false));
    expect(await inkOf(tester, kind.sampleName), lessThan(0.8 * plain));

    await tapWords(tester, kind.sampleName);
    await tester.tapAt(coverPlace(tester).center);
    await tester.pump();
    tapSpokenRow(tester, kind.sampleName);
    await pressKey(tester, LogicalKeyboardKey.tab);
    await pressKey(tester, LogicalKeyboardKey.enter);
    expect(reports.all, List.filled(4, 'tap c9'));

    reports.all.clear();
    await tapWords(tester, 'PLAY NEXT');
    expect(reports.all, ['Play next']);
  });
}

void _menuTests(TileKind kind) {
  testWidgets('every way to the menu of the ${kind.name} card gives the id and '
      'where the whole card stands on the screen', (tester) async {
    final reports = RowReports();
    await showTile(
      tester,
      kind,
      sampleTile(kind, reports, alwaysShowsMore: true),
    );

    await askRowForMenu(tester, kind.sampleName);

    expect(reports.all, rowMenuReports);
    final place = rowPlace(tester);
    expect(
      (place.left, place.top, place.width),
      (464, 120, kind.widthOn(.wide)),
    );
    for (final (index, anchor) in reports.anchors.indexed) {
      expect(
        anchor,
        rectMoreOrLessEquals(place, epsilon: 0.1),
        reason: '$index: ${reports.all[index]}',
      );
    }
  });

  testWidgets('the ${kind.name} card of a page that wants no menu button has '
      'none, also under a mouse', (tester) async {
    await showTile(
      tester,
      kind,
      sampleTile(kind, RowReports(), hasMore: false),
    );
    await hoverOver(tester, kind.sampleName);

    expect(typedButtons(tester), ['PLAY NEXT', 'QUEUE']);
  });
}

void _hoveredGroundTests(TileKind kind) {
  testWidgets('a hovered ${kind.name} card lies on a ground, one at rest on '
      'the page', (tester) async {
    await showTile(tester, kind, sampleTile(kind, RowReports()));
    expect(await groundOfRow(tester, within: kind.bare), lessThan(0.005));

    await hoverOver(tester, kind.sampleName);
    expect(await groundOfRow(tester, within: kind.bare), greaterThan(0.02));
  });
}

void _pickingTests(TileKind kind) {
  for (final look in TickBoxLook.values) {
    for (final screen in RowScreen.values) {
      testWidgets('the ${kind.name} card has no button while its box is '
          '${look.name}, and a press on it, on the box at the corner of its '
          'cover too, ${look.canBePicked ? 'is one tap' : 'reports nothing'}, '
          '${screen.name}', (tester) async {
        final reports = RowReports();
        await showTile(
          tester,
          kind,
          sampleTile(
            kind,
            reports,
            canPlay: false,
            tickBox: look,
            alwaysShowsMore: true,
            hasPlay: kind == .album,
          ),
          screen: screen,
        );
        await pressKey(tester, LogicalKeyboardKey.tab);
        await hoverOver(tester, kind.sampleName);

        expect(typedButtons(tester), isEmpty);
        expect(buttonPlaces(tester), isEmpty);
        expect(spokenLabels(tester), [_spokenOf(kind)]);
        expect(
          spokenRow(tester, kind.sampleName).flagsCollection.isChecked,
          look.isTicked ? CheckedState.isTrue : CheckedState.isFalse,
        );

        final onCover = find.byType(CoverTickBox);
        expect(
          linesOf(tester, onCover).map((line) => line.text.trim()).join(),
          _markIn(look),
        );
        expect(_strengthOf(tester, onCover), 0.5);
        final box = tester.getCenter(onCover);
        expect((box - coverPlace(tester).topLeft).distance, lessThan(24));
        await tester.tapAt(box);
        await tester.pump();
        await tapWords(tester, kind.sampleName);
        expect(reports.all, look.canBePicked ? ['tap c9', 'tap c9'] : isEmpty);
      });
    }
  }
}

/// A card can be one that plays and still cannot be picked.
void _unpickableTests(TileKind kind) {
  testWidgets('the ${kind.name} card that can play is dimmed only while it '
      'cannot be picked, and the box on its cover with it', (tester) async {
    for (final look in TickBoxLook.values) {
      await showTile(
        tester,
        kind,
        sampleTile(kind, RowReports(), tickBox: look),
      );
      final strength = look.canBePicked ? 1.0 : 0.5;
      for (final part in [
        find.byType(CoverTickBox),
        find.byType(ItemCover),
        find.text(kind.sampleName),
      ]) {
        expect(_strengthOf(tester, part), strength, reason: '$look, $part');
      }
    }
  });
}

/// How strongly the card lets [part] of it be drawn: 1 where it is not dimmed.
double _strengthOf(WidgetTester tester, Finder part) => tester
    .widgetList<Opacity>(
      find.descendant(
        of: shownRow,
        matching: find.ancestor(of: part, matching: find.byType(Opacity)),
      ),
    )
    .fold(1, (strength, dimmed) => strength * dimmed.opacity);

/// All that a screen reader says of the sample card of [kind] while nothing in
/// it can play.
String _spokenOf(TileKind kind) => [
  switch (kind) {
    .track => 'Track',
    .album => 'Album',
    .artist || .framedArtist => 'Artist',
  },
  kind.sampleName,
  ...kind.facts,
  'Can’t play now',
].join(', ');

/// What is typed in the box on a cover: no brackets, for its frame is drawn.
String _markIn(TickBoxLook look) => switch (look) {
  .ticked => OsmlSign.boxTick,
  .empty => '',
  .unpickable => '-',
};

void _tickedGroundTests(TileKind kind) {
  testWidgets('a ticked ${kind.name} card lies on a stronger ground than a '
      'hovered one, also below its words, and one that is not ticked on the '
      'page', (tester) async {
    Future<void> show(TickBoxLook? tickBox) => showTile(
      tester,
      kind,
      sampleTile(kind, RowReports(), tickBox: tickBox),
    );
    Rect foot() {
      final Size(:width, :height) = rowPlace(tester).size;
      return Rect.fromLTRB(20, height - 5, width - 20, height - 3);
    }

    await show(.empty);
    expect(await groundOfRow(tester), lessThan(0.005));
    expect(await groundOfRow(tester, within: foot()), lessThan(0.005));

    await show(.ticked);
    final ticked = await groundOfRow(tester);
    expect(await groundOfRow(tester, within: foot()), greaterThan(0.02));

    await show(null);
    await hoverOver(tester, kind.sampleName);
    expect(ticked, greaterThan(await groundOfRow(tester) + 0.02));
  });
}
