import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/features/artist/view/artist_section_heading.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/ui/common/order_button.dart';
import 'package:frontend/ui/design/menu.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import 'artist_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _backTests();
  _leavingTests();
  _orderTests();
  _moreTests();
  _emptyTests();
  _emptyWidthTests();
}

final _waysBack = {
  'the Back button': (WidgetTester tester) => pressOnPage(tester, 'Back'),
  "the system's back": (WidgetTester tester) => tester.binding.handlePopRoute(),
  'Escape': (WidgetTester tester) =>
      tester.sendKeyEvent(LogicalKeyboardKey.escape),
};

List<LibraryTrackRow> _tracks(int count) => [
  for (var number = count; number > 0; number--)
    trackRow('t$number', 'Track $number', album: 'Air'),
];

void _backTests() {
  for (final MapEntry(key: name, value: ask) in _waysBack.entries) {
    testWidgets('$name returns from a full list, also after another order, to '
        'the overview at the place it was left', (tester) async {
      final overview = artistState();
      final commands = await showArtist(
        tester,
        overview,
        // So low that the overview scrolls.
        window: const Size(390, 500),
      );
      await scrollArtistTo(tester, 40);

      final list = fullList(.tracks, rows: _tracks(40));
      await changeArtist(tester, artistState(content: list));
      expect(artistScroll(tester).pixels, 0);
      await scrollArtistTo(tester, 700);
      await changeArtist(
        tester,
        artistState(
          content: fullList(.tracks, sort: .title, rows: list.rows),
        ),
      );
      expect(artistScroll(tester).pixels, 0, reason: 'another order');

      commands
        ..calls.clear()
        ..stepBack = () {
          giveArtist(tester, overview);
          return true;
        };
      await ask(tester);
      await tester.pumpAndSettle();
      expect(commands.calls, ['back']);
      expect(find.text('No albums'), findsNothing);
      expect(artistRowOf(.albums, 'b'), findsOneWidget);
      expect(artistScroll(tester).pixels, 40);
    });
  }
}

void _leavingTests() {
  testWidgets('on the overview Back asks for no step of the page', (
    tester,
  ) async {
    final commands = await showArtist(
      tester,
      artistState(),
      window: compactWindow,
    );
    await pressOnPage(tester, 'Back');
    await tester.pumpAndSettle();
    expect(commands.calls, isEmpty);
  });
}

void _orderTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('a full list offers the orders of its section, and the chosen '
        'one is asked for, ${window.width} wide', (tester) async {
      final commands = await showArtist(
        tester,
        artistState(content: fullList(.tracks)),
        window: window,
      );
      await pressOnPage(tester, window == wideWindow ? 'Album' : 'Sort: Album');
      await tester.pumpAndSettle();
      expect(
        [
          for (final item in tester.widget<Menu>(find.byType(Menu)).items)
            if (item is MenuChoice) (item.label, item.isChosen),
        ],
        [
          ('Album', true),
          ('Title', false),
          ('Year', false),
          ('Recently added', false),
        ],
      );
      await tester.tap(find.text('Title'));
      await tester.pumpAndSettle();
      expect(commands.calls, ['sort title']);
    });
  }

  testWidgets('on a phone the button of the order is as high for every order', (
    tester,
  ) async {
    for (final section in ArtistSection.values) {
      for (final (:sort, :label) in section.sorts) {
        await showArtist(
          tester,
          artistState(content: fullList(section, sort: sort)),
          window: compactWindow,
        );
        final height = tester.getSize(find.byType(OrderButton)).height;
        expect(height, closeTo(48, 0.1), reason: '$section by $label');
      }
    }
  });

  testWidgets('the overview offers no order', (tester) async {
    for (final window in [compactWindow, wideWindow]) {
      await showArtist(tester, artistState(), window: window);
      expect(artistRowOf(.albums, 'b'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp('Sort')), findsNothing);
    }
  });
}

void _moreTests() {
  testWidgets('more rows are asked for near the end of a full list, while more '
      'may follow', (tester) async {
    for (final (moreStatus, calls) in <(LoadStatus, List<String>)>[
      (const LoadingStatus(), ['load more']),
      (const ReadyStatus(), []),
    ]) {
      final commands = await showArtist(
        tester,
        artistState(
          content: fullList(.tracks, rows: _tracks(60), moreStatus: moreStatus),
        ),
        window: compactWindow,
      );
      expect(commands.calls, isEmpty, reason: 'at the top');
      await scrollArtistTo(tester, artistScroll(tester).maxScrollExtent);
      expect(commands.calls, calls);
    }
  });

  testWidgets('rows that could not be read say so at the end of the list, and '
      'are read again', (tester) async {
    for (final section in ArtistSection.values) {
      final commands = await showArtist(
        tester,
        artistState(
          content: fullList(
            section,
            moreStatus: const ErrorStatus(
              message: artistRowsFailedMessage,
              canRetry: true,
            ),
          ),
        ),
        window: compactWindow,
      );
      expect(spokenLabels(tester), contains(artistRowsFailedMessage));
      await pressOnPage(tester, 'Try again');
      expect(commands.calls, ['retry'], reason: section.name);
    }
  });
}

void _emptyTests() {
  testWidgets('a full list that has lost its last row says so', (tester) async {
    await showArtist(
      tester,
      artistState(content: fullList(.singles, rows: [])),
      window: compactWindow,
    );
    expect(wordsOfPage(tester), contains('No singles'));
  });
}

void _emptyWidthTests() {
  testWidgets('on a wide page the sentence of an empty full list ends at the '
      'right margin', (tester) async {
    await showArtist(
      tester,
      artistState(content: fullList(.singles, rows: [])),
      window: wideWindow,
    );
    // The window is 1280 wide, its rows end 54 before that, and the sentence
    // stands 16 inside them.
    expect(
      tester.getRect(find.byType(EmptyArtistSection)).right,
      closeTo(1210, 0.1),
    );
  });
}
