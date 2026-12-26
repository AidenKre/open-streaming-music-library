import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/features/library/view/library_artists.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/ui/common/cover.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/pressables.dart' show pressKey;
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart'
    show expectLinesFit, linesOf, targetsOf;
import '../../player/view/player_stage.dart' show longArtist;
import '../fake_library_commands.dart';
import 'library_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _playTests();
  _offTests();
  _factTests();
  _stripTests();
  _largeTextTests();
  _focusTests();
  _menuButtonTests();
}

Future<FakeLibraryCommands> _showArtists(
  WidgetTester tester,
  LibraryState state, {
  required Size window,
}) async {
  final commands = FakeLibraryCommands();
  await showLibrarySliver(
    tester,
    LibraryArtists(state, commands, isWide: window == wideWindow),
    window: window,
  );
  return commands;
}

void _playTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('Play and Shuffle on an artist name that artist and do not '
        'open their page, ${window.width} wide', (tester) async {
      final commands = await _showArtists(
        tester,
        libraryState(),
        window: window,
      );

      for (final (label, sends) in [
        ('Play Bo', 'play artist b'),
        ('Shuffle Bo', 'shuffle artist b'),
        ('Play Cy', 'play artist a'),
      ]) {
        commands.calls.clear();
        await tester.tap(spokenPart(label));
        await tester.pump();
        expect(commands.calls, [sends]);
      }
    });
  }
}

void _offTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('while nothing of an artist can play their Play and Shuffle '
        'are off, those of the others work, and the artist still opens, '
        '${window.width} wide', (tester) async {
      final commands = await _showArtists(
        tester,
        libraryState(
          rows: [artistRow('b', 'Ann', canPlay: false), artistRow('a', 'Bo')],
        ),
        window: window,
      );

      for (final label in ['Play Ann', 'Shuffle Ann']) {
        await tester.tap(spokenPart(label), warnIfMissed: false);
        await tester.pump();
        expect(commands.calls, isNot(contains(contains('artist'))));
      }
      commands.calls.clear();
      await tester.tap(spokenPart('Shuffle Bo'));
      expect(commands.calls, ['shuffle artist a']);

      commands.calls.clear();
      final row = tester.getRect(libraryRowOf('b'));
      await tester.tapAt(row.topLeft + const Offset(125, 14));
      expect(commands.calls, ['tap row b']);
    });
  }
}

/// What the row or card of the artist [id] types, line by line from the top.
String _typed(WidgetTester tester, String id) => [
  for (final (:text, rect: _) in linesOf(tester, libraryRowOf(id))) text,
].join('\n');

void _factTests() {
  for (final (window, lines) in [
    (compactWindow, ['1 album · 7 singles', '8 tracks']),
    (wideWindow, ['1 album · 7 singles · 8 tracks']),
  ]) {
    testWidgets(
      'an artist has the facts that are known, and only a name before '
      'they are read, ${window.width} wide',
      (tester) async {
        await _showArtists(
          tester,
          libraryState(
            rows: [
              artistRow('b', 'Ann', facts: factsOf(singles: 7, seconds: null)),
              artistRow('a', 'Bo', download: null),
              artistRow(
                'c',
                'Cy',
                facts: factsOf(),
                isPlaying: true,
                download: const CollectionDownloading(
                  counts: (saved: 3, total: 12),
                ),
              ),
            ],
          ),
          window: window,
        );

        for (final line in lines) {
          expect(_typed(tester, 'b'), contains(line));
        }
        final spoken = spokenLabels(tester);
        expect(spoken, contains('Artist, Ann, ${lines.join(', ')}'));
        expect(spoken, contains('Artist, Bo'));
        expect(
          spoken.singleWhere((label) => label.startsWith('Artist, Cy')),
          endsWith('Playing, Downloading, 3 of 12'),
        );
        expect(spoken.join(), isNot(contains('null')));
      },
    );
  }
}

/// The covers of the artist [id], without that of the artist.
List<int?> _strip(WidgetTester tester, String id) => [
  for (final cover in tester.widgetList<Cover>(
    inLibraryRow(id, find.byType(Cover)),
  ))
    if (cover.shape == .square) cover.coverArtId,
];

void _stripTests() {
  testWidgets('a card has a strip of the first albums and says how many more '
      'there are', (tester) async {
    await _showArtists(
      tester,
      libraryState(
        rows: [
          artistRow(
            'b',
            'Ann',
            cover: 40,
            facts: factsOf(albums: 9, covers: [16, 15, 14, 13, 12, 11]),
          ),
          artistRow('a', 'Bo', facts: factsOf(albums: 2, covers: [21, 20])),
        ],
      ),
      window: wideWindow,
    );

    expect(_strip(tester, 'b'), [16, 15, 14, 13, 12]);
    expect(_typed(tester, 'b'), contains('+4'));
    expect(_strip(tester, 'a'), [21, 20]);
    expect(_typed(tester, 'a'), isNot(contains('+')));
    final round = tester
        .widgetList<Cover>(inLibraryRow('b', find.byType(Cover)))
        .where((cover) => cover.shape == .round);
    expect(round.single.coverArtId, 40);
  });
}

void _largeTextTests() {
  for (final scale in [1.3, 2.0]) {
    testWidgets('with the text at $scale the name, the facts and the buttons '
        'of an artist neither overlap nor are cut on a phone', (tester) async {
      setTextScale(tester, scale);
      final facts = factsOf(albums: 5, singles: 7, tracks: 56, seconds: 12114);
      await _showArtists(
        tester,
        libraryState(
          rows: [
            artistRow('c', 'The Quiet Engines', facts: facts),
            artistRow('b', longArtist, facts: facts),
            artistRow('a', 'Supercalifragilisticexpialidocious', facts: facts),
          ],
        ),
        window: compactWindow,
      );

      for (final (id, name) in [
        ('c', 'The Quiet Engines'),
        ('b', longArtist),
        ('a', 'Supercalifragilisticexpialidocious'),
      ]) {
        _expectWhole(tester, id, name);
      }
      final typed = _typed(tester, 'c');
      expect(typed, contains('5 albums · 7 singles'));
      expect(typed, contains('56 tracks · 202 min'));
    });
  }
}

/// Checks that the row of the artist [id] has its three buttons, each apart
/// from the others and from every line of text, and all of it in the window.
void _expectWhole(WidgetTester tester, String id, String name) {
  final row = libraryRowOf(id);
  expectLinesFit(tester, row, name: name);
  final buttons = [
    for (final target in targetsOf(tester, row))
      if (target.name.startsWith('button')) target,
  ];
  expect(
    [for (final button in buttons) button.name],
    unorderedEquals([
      'button Play $name',
      'button Shuffle $name',
      'button More',
    ]),
  );
  final place = tester.getRect(row);
  expect(place.right, lessThanOrEqualTo(compactWindow.width));
  final room = (Offset.zero & place.size).inflate(0.1);
  final words = linesOf(tester, row).where(
    // The signs of the buttons are typed too.
    (line) => RegExp('[a-z]{2}').hasMatch(line.text),
  );
  for (final (at, button) in buttons.indexed) {
    expect(room.expandToInclude(button.rect), room, reason: button.name);
    for (final other in [
      ...buttons.skip(at + 1).map((other) => other.rect),
      // A round button may reach a little under the name, outside its ring.
      ...words.map((line) => line.rect.deflate(4)),
    ]) {
      expect(
        button.rect.deflate(0.5).overlaps(other.deflate(0.5)),
        isFalse,
        reason: '${button.name} and $other',
      );
    }
  }
}

void _focusTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('Tab reaches each artist and its buttons once and in order, '
        'and the focus stays when artists come before it, '
        '${window.width} wide', (tester) async {
      final rows = [artistRow('b', 'Ann'), artistRow('a', 'Bo')];
      await _showArtists(tester, libraryState(rows: rows), window: window);

      for (final name in ['Ann', 'Bo']) {
        final buttons = [
          'Play $name',
          'Shuffle $name',
          'More',
          // These come with the focus.
          if (window == wideWindow) ...['Play next', '+ Queue'],
        ];
        await pressKey(tester, LogicalKeyboardKey.tab);
        expect(focusedLabel(tester), 'Artist, $name');
        final reached = <String?>[];
        while (reached.length < buttons.length) {
          await pressKey(tester, LogicalKeyboardKey.tab);
          reached.add(focusedLabel(tester));
        }
        expect(reached, unorderedEquals(buttons));
      }

      for (var presses = 0; presses < 20; presses++) {
        if (focusedLabel(tester) == 'Shuffle Bo') break;
        await pressKey(tester, LogicalKeyboardKey.tab);
      }
      await _showArtists(
        tester,
        libraryState(rows: [artistRow('d', 'Aaron'), ...rows]),
        window: window,
      );
      expect(focusedLabel(tester), 'Shuffle Bo');
    });
  }
}

void _menuButtonTests() {
  testWidgets("where '...' waits for a pointer it comes to the hovered artist "
      'only', (tester) async {
    await _showArtists(
      tester,
      libraryState(alwaysShowsRowMenu: false),
      window: wideWindow,
    );
    Finder moreOf(String id) =>
        inLibraryRow(id, find.bySemanticsLabel('More')).hitTestable();
    expect(moreOf('b'), findsNothing);

    final mouse = await mouseAt(tester, tester.getCenter(libraryRowOf('b')));
    addTearDown(mouse.removePointer);
    await tester.pump();
    expect(moreOf('b'), findsWidgets);
    expect(moreOf('c'), findsNothing);
  });
}
