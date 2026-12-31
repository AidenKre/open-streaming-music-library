import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/suggestions/suggestions.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/suggestions.dart' show SuggestionRail;
import 'package:frontend/models/ui/row_download.dart';
import 'package:frontend/ui/common/cover.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/loading_cover.dart';
import 'package:frontend/ui/design/shimmer.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import 'suggestions_section_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _railTests();
  _statusTests();
  _loadingTests();
  _commandTests();
  _menuButtonTests();
  _cardTests();
  _placeTests();
}

const _rediscover = SuggestionRail.rediscover;
const _moreFromArtists = SuggestionRail.moreFromArtists;

const _aboutRediscover = [
  'Rediscover',
  'Tracks you enjoyed, but haven’t played in two weeks',
];
const _aboutMoreFromArtists = [
  'More from your artists',
  'Music you haven’t played through yet, from artists you listened to in the '
      'last 30 days',
];

/// What a screen reader says in the section, from the top.
List<String> _spoken(WidgetTester tester) => [
  for (final label in spokenLabels(tester))
    if (label.isNotEmpty) label,
];

void _railTests() {
  testWidgets('each rail has its heading, its sentence and its cards in the '
      'order of the picks', (tester) async {
    await showSuggestions(
      tester,
      suggestionsState([
        readyRail(_rediscover, [
          suggestion('b', 'Night Drive'),
          suggestion('a', 'Amber Lines', artist: 'Oda Brink'),
        ]),
        readyRail(_moreFromArtists, [suggestion('c', 'Tidewater')]),
      ]),
      window: compactWindow,
    );

    expect(_spoken(tester), [
      ..._aboutRediscover,
      'Track, Night Drive, Mira Velde',
      'Track, Amber Lines, Oda Brink',
      ..._aboutMoreFromArtists,
      'Track, Tidewater, Mira Velde',
    ]);
    final first = tester.getRect(spokenPart('Track, Night Drive, Mira Velde'));
    final second = tester.getRect(spokenPart('Track, Amber Lines, Oda Brink'));
    expect(second.top, first.top);
    expect(second.left, greaterThanOrEqualTo(first.right));
  });

  testWidgets('a rail that is not there leaves no heading, and without any the '
      'section takes no room', (tester) async {
    await showSuggestions(
      tester,
      suggestionsState([
        readyRail(_moreFromArtists, [suggestion('c', 'Tidewater')]),
      ]),
      window: compactWindow,
    );
    expect(_spoken(tester), [
      ..._aboutMoreFromArtists,
      'Track, Tidewater, Mira Velde',
    ]);

    await changeSuggestions(tester, suggestionsState(const []));
    expect(_spoken(tester), isEmpty);
    expect(
      tester
          .getSize(find.byType(SuggestionsSection, skipOffstage: false))
          .height,
      0,
    );
  });
}

void _statusTests() {
  testWidgets('a rail that loads, failed or is emptied by the filter says so '
      'under its heading, and the other keeps its cards', (tester) async {
    for (final (status, says) in const [
      (LoadingStatus(), ['Loading…']),
      (loadFailed, ["Couldn't load suggestions.", 'Try again']),
      (emptiedByFilter, ['No downloaded suggestions']),
    ]) {
      await showSuggestions(
        tester,
        suggestionsState([
          railWithoutRows(_rediscover, status),
          readyRail(_moreFromArtists, [suggestion('c', 'Tidewater')]),
        ]),
        window: compactWindow,
      );

      expect(_spoken(tester), [
        ..._aboutRediscover,
        ...says,
        ..._aboutMoreFromArtists,
        'Track, Tidewater, Mira Velde',
      ], reason: '$status');
      expect(
        // The cover of the card loads too.
        find.byType(NameShimmer),
        status is LoadingStatus ? findsWidgets : findsNothing,
        reason: '$status',
      );
    }
  });

  testWidgets('Try again reads again, also below the cards of a rail that '
      'could not be read again', (tester) async {
    for (final (rail, message) in [
      (railWithoutRows(_rediscover, loadFailed), "Couldn't load suggestions."),
      (
        readyRail(_rediscover, [
          suggestion('b', 'Night Drive'),
        ], updateStatus: updateFailed),
        "Couldn't update suggestions.",
      ),
    ]) {
      final commands = await showSuggestions(
        tester,
        suggestionsState([rail]),
        window: compactWindow,
      );

      expect(_spoken(tester), [
        ..._aboutRediscover,
        if (rail.rows.isNotEmpty) 'Track, Night Drive, Mira Velde',
        message,
        'Try again',
      ]);
      await tester.tap(spokenPart('Try again'));
      await tester.pump();
      expect(commands.calls, ['retry']);
    }
  });
}

void _loadingTests() {
  testWidgets('a rail that loads has covers where those of its cards will '
      'stand, up to the edge of the page', (tester) async {
    for (final window in [compactWindow, wideWindow]) {
      List<Offset> placesOf(Type cover) => [
        for (final element in find.byType(cover).evaluate())
          tester.getTopLeft(find.byElementPredicate((e) => e == element)),
      ];
      await showSuggestions(
        tester,
        suggestionsState([railWithoutRows(_rediscover, const LoadingStatus())]),
        window: window,
      );
      final loading = placesOf(LoadingCover);

      await changeSuggestions(
        tester,
        suggestionsState([readyRail(_rediscover, manySuggestions(20))]),
      );
      final ready = placesOf(ItemCover);
      expect(loading, ready.take(loading.length), reason: '$window');
      expect(
        ready[loading.length].dx,
        greaterThanOrEqualTo(window.width),
        reason: '$window',
      );
    }
  });
}

void _commandTests() {
  for (final rail in SuggestionRail.values) {
    testWidgets('all that is done with a card names its own rail, '
        '${rail.name}', (tester) async {
      const spoken = 'Track, Night Drive, Mira Velde';
      final commands = await showSuggestions(
        tester,
        // The same track can be in both.
        suggestionsState([
          for (final shown in SuggestionRail.values)
            readyRail(shown, [
              suggestion('b', shown == rail ? 'Night Drive' : 'The other'),
            ]),
        ]),
        window: wideWindow,
      );
      final card = tester.getRect(spokenPart(spoken));
      final cover = card.topLeft + const Offset(40, 40);

      await tester.tapAt(cover);
      await tester.longPressAt(cover);
      await rightClickAt(tester, cover);
      final mouse = await mouseAt(tester, cover);
      addTearDown(mouse.removePointer);
      await tester.pump();
      final more = tester.getRect(spokenPart('More'));
      for (final button in ['Play next', '+ Queue', 'More']) {
        await tester.tap(spokenPart(button));
        await tester.pump();
      }

      final name = '${rail.name} b';
      expect(commands.calls, [
        'tap $name',
        'long press $name',
        'right click $name',
        'playNext $name',
        'addToQueue $name',
        'more $name',
      ]);
      expect(commands.anchors, [cover & Size.zero, cover & Size.zero, more]);
    });
  }

  testWidgets('while something starts, the buttons on a card are off', (
    tester,
  ) async {
    final commands = await showSuggestions(
      tester,
      suggestionsState([
        readyRail(_rediscover, [suggestion('b', 'Night Drive')]),
      ], isBusy: true),
      window: wideWindow,
    );
    final mouse = await mouseAt(
      tester,
      tester.getCenter(spokenPart('Track, Night Drive, Mira Velde')),
    );
    addTearDown(mouse.removePointer);
    await tester.pump();

    for (final button in ['Play next', '+ Queue']) {
      await tester.tap(find.bySemanticsLabel(button), warnIfMissed: false);
    }
    await tester.pump();
    expect(commands.calls, isEmpty);
  });
}

void _menuButtonTests() {
  testWidgets("'...' stands under a card where the device always shows it, "
      'and never on a compact layout, which has no room for it', (
    tester,
  ) async {
    for (final (window, always, more) in [
      (wideWindow, true, findsOneWidget),
      (wideWindow, false, findsNothing),
      (compactWindow, true, findsNothing),
    ]) {
      await showSuggestions(
        tester,
        suggestionsState([
          readyRail(_rediscover, [suggestion('b', 'Night Drive')]),
        ], alwaysShowsRowMenu: always),
        window: window,
      );
      expect(
        find.bySemanticsLabel('More'),
        more,
        reason: '$window, always: $always',
      );
    }
  });
}

void _cardTests() {
  testWidgets('a card says how its track stands and leaves out what is not '
      'known', (tester) async {
    await showSuggestions(
      tester,
      suggestionsState([
        readyRail(_rediscover, [
          suggestion('f', 'Playing', isPlaying: true, cover: 17),
          suggestion('e', 'Nameless', artist: null),
          suggestion('d', 'Saved', download: const DownloadSaved(quality: '')),
          suggestion('c', 'Waiting', download: const DownloadWaiting()),
          suggestion(
            'b',
            'Coming',
            download: const DownloadRunning(progress: 0.5),
          ),
          suggestion('a', 'Broken', download: const DownloadDamaged()),
        ]),
      ]),
      window: wideWindow,
    );

    expect(_spoken(tester).skip(2), [
      'Track, Playing, Mira Velde, Playing',
      'Track, Nameless',
      'Track, Saved, Mira Velde, Downloaded',
      'Track, Waiting, Mira Velde, Downloading',
      'Track, Coming, Mira Velde, Downloading',
      'Track, Broken, Mira Velde',
    ]);
    expect(tester.widget<Cover>(find.byType(Cover).first).coverArtId, 17);
  });

  testWidgets('a card that cannot play has no buttons and says why while a '
      'mouse is over it', (tester) async {
    const reason = 'Nothing here plays offline.';
    await showSuggestions(
      tester,
      suggestionsState([
        readyRail(_rediscover, [
          suggestion('b', 'Night Drive', playOffReason: reason),
          suggestion('a', 'Amber Lines'),
        ]),
      ]),
      window: wideWindow,
    );
    Iterable<String> typed() =>
        linesOf(tester, find.byType(WidgetsApp)).map((line) => line.text);
    expect(typed(), isNot(contains(reason)));

    final mouse = await mouseAt(
      tester,
      tester.getCenter(find.bySemanticsLabel(RegExp('^Track, Night Drive'))),
    );
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(typed(), contains(reason));
    expect(find.bySemanticsLabel('Play next'), findsNothing);

    await mouse.moveTo(
      tester.getCenter(spokenPart('Track, Amber Lines, Mira Velde')),
    );
    await tester.pump();
    expect(typed(), isNot(contains(reason)));
    expect(find.bySemanticsLabel('Play next'), findsOneWidget);
  });
}

void _placeTests() {
  testWidgets('a rail with new picks starts at its beginning, and the other '
      'stays where it was', (tester) async {
    final rows = manySuggestions(20);
    await showSuggestions(
      tester,
      suggestionsState([
        readyRail(_rediscover, rows),
        readyRail(_moreFromArtists, rows),
      ]),
      window: compactWindow,
    );
    for (final scroll in railScrolls(tester)) {
      scroll.jumpTo(300);
    }
    await tester.pump();

    await changeSuggestions(
      tester,
      suggestionsState([
        // The same tracks can be picked again.
        readyRail(_rediscover, rows, pickRound: 2),
        readyRail(_moreFromArtists, rows),
      ]),
    );
    expect([for (final rail in railScrolls(tester)) rail.pixels], [0, 300]);
  });

  testWidgets('a rail stays where it was scrolled to when one of its tracks is '
      'replaced or another rail comes above it, and starts at its beginning '
      'after it has loaded', (tester) async {
    final rows = manySuggestions(20);
    await showSuggestions(
      tester,
      suggestionsState([readyRail(_moreFromArtists, rows)]),
      window: compactWindow,
    );
    await tester.drag(
      find.text('Track 2'),
      const Offset(-300, 0),
      warnIfMissed: false,
    );
    await tester.pumpAndSettle();
    final place = railScrolls(tester).single.pixels;
    expect(place, greaterThan(200));

    final replaced = [...rows]..[3] = suggestion('new', 'Replacement');
    await changeSuggestions(
      tester,
      suggestionsState([
        readyRail(_rediscover, manySuggestions(20)),
        readyRail(_moreFromArtists, replaced),
      ]),
    );
    expect(find.text('Replacement'), findsOneWidget);
    expect([for (final rail in railScrolls(tester)) rail.pixels], [0, place]);

    for (final rail in [
      railWithoutRows(_moreFromArtists, const LoadingStatus()),
      readyRail(_moreFromArtists, rows),
    ]) {
      await changeSuggestions(tester, suggestionsState([rail]));
    }
    expect(railScrolls(tester).single.pixels, 0);
  });
}
