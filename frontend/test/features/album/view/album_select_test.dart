import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/ui/common/row_parts.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/design/button.dart';
import 'package:frontend/ui/design/tick_box.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import '../../../ui/design/print_piece.dart' show linesOf, targetsOf;
import '../fake_album_commands.dart';
import 'album_page_stage.dart';

/// The page in select mode: what stays of its header, its rows and its bar.
void main() {
  setUpAll(loadAppFonts);

  _barTests();
  _barOffTests();
  _barSelectionTests();
  _headerTests();
  _rowTests();
  _tickTests();
  _stillListTests();
}

final _bar = find.byType(SelectBar);

Finder _inBar(String label) =>
    find.descendant(of: _bar, matching: buttonNamed(label));

/// What the page sent but for the requests for more tracks.
List<String> _sent(FakeAlbumCommands commands) => [
  for (final call in commands.calls)
    if (call != 'load more') call,
];

void _barTests() {
  for (final (window, secondLine) in [
    (compactWindow, 'Salt and Signal'),
    (wideWindow, 'Tracks on Salt and Signal'),
  ]) {
    testWidgets('the bar says how many tracks of which album are selected, and '
        'each of its buttons sends its own command once, '
        '${window.width} wide', (tester) async {
      final commands = await showAlbum(
        tester,
        selectingAlbum({1, 4, 5}),
        window: window,
      );

      expect([
        for (final line in linesOf(tester, _bar)) line.text,
      ], containsAll(['3 selected', secondLine]));
      for (final (label, sends) in const [
        ('Play', 'play'),
        ('Play next', 'play next'),
        ('Queue', 'add to queue'),
        ('Cancel', 'select'),
      ]) {
        commands.calls.clear();
        await tester.tap(_inBar(label));
        await tester.pump();
        expect(_sent(commands), [sends], reason: label);
      }
    });
  }
}

void _barOffTests() {
  for (final (what, state) in [
    ('nothing is selected', selectingAlbum({})),
    (
      'none of the selected can play',
      selectingAlbum({2}, playOffReason: 'Nothing here plays offline.'),
    ),
    ('an action is under way', selectingAlbum({2}, isBusy: true)),
  ]) {
    testWidgets('while $what only Cancel in the bar takes a press', (
      tester,
    ) async {
      for (final window in [compactWindow, wideWindow]) {
        final commands = await showAlbum(tester, state, window: window);

        for (final label in ['Play', 'Play next', 'Queue']) {
          await tester.tap(_inBar(label), warnIfMissed: false);
        }
        expect(_sent(commands), isEmpty);
        await tester.tap(_inBar('Cancel'));
        expect(_sent(commands), ['select']);
      }
    });
  }
}

void _barSelectionTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('the bar counts what is selected, also where no row shows it, '
        'and says why none of it can play, ${window.width} wide', (
      tester,
    ) async {
      AlbumState withSelection({required bool canPlay}) => albumState(
        rows: rowsWithSelected({}),
        isSelecting: true,
        selection: AlbumSelection(
          count: 7,
          canPlay: canPlay,
          playOffReason: canPlay ? null : 'Nothing here plays offline.',
        ),
      );
      final reason = find.descendant(
        of: _bar,
        matching: find.text('Nothing here plays offline.'),
      );

      await showAlbum(tester, withSelection(canPlay: false), window: window);
      expect(
        find.descendant(of: _bar, matching: find.text('7 selected')),
        findsOneWidget,
      );
      expect(reason, findsOneWidget);

      await changeAlbum(tester, withSelection(canPlay: true));
      expect(reason, findsNothing);
    });
  }
}

/// The names of the buttons of the page outside of the bar, but for Refresh,
/// which does nothing to the tracks.
List<String> _pageButtons(WidgetTester tester) {
  final bar = tester.getRect(_bar);
  return [
    for (final (:name, :rect) in targetsOf(tester, find.byType(AlbumPage)))
      if (name.startsWith('button') &&
          name != 'button Refresh' &&
          !bar.contains(rect.center))
        name.substring('button '.length),
  ];
}

void _headerTests() {
  for (final (window, others) in [
    (compactWindow, <String>[]),
    (wideWindow, ['Go to artist']),
  ]) {
    testWidgets('the header has no button that plays, queues, downloads or '
        'deletes, and its Select is a Cancel, ${window.width} wide', (
      tester,
    ) async {
      final commands = await showAlbum(
        tester,
        selectingAlbum({1}),
        window: window,
      );

      expect(
        _pageButtons(tester),
        unorderedEquals(['Back', ...others, 'Get info', 'Cancel']),
      );
      final cancel = find.byWidgetPredicate(
        (part) =>
            part is Button && part.label == 'Cancel' && part.size == .small,
      );
      await tester.tap(cancel.hitTestable());
      expect(_sent(commands), ['select']);
      expect(find.textContaining('4 of 11'), findsNothing);
    });
  }
}

void _rowTests() {
  for (final window in [compactWindow, wideWindow]) {
    testWidgets('a tap anywhere on a row, also on one that cannot play, only '
        'selects it, and a row has no button, ${window.width} wide', (
      tester,
    ) async {
      final commands = await showAlbum(
        tester,
        albumState(
          rows: [
            albumRow('c', number: 1, title: 'Air', isSelected: true),
            albumRow('b', number: 2, title: 'Birch'),
            albumRow('a', number: 3, title: 'Cedar', canPlay: false),
          ],
          isSelecting: true,
        ),
        window: window,
      );
      // On a compact page the rows begin below the edge of the window.
      if (window == compactWindow) await scrollAlbumToEnd(tester);

      for (final id in ['c', 'b', 'a']) {
        final row = tester.getRect(albumRowOf(id));
        final mouse = await mouseAt(tester, row.center);
        await tester.pump();
        for (final place in [
          row.centerLeft + const Offset(20, 0),
          row.center,
          row.centerRight - const Offset(24, 0),
        ]) {
          commands.calls.clear();
          await tester.tapAt(place);
          expect(_sent(commands), ['tap row $id'], reason: '$place');
        }
        expect(
          find.descendant(of: albumRowOf(id), matching: find.byType(Button)),
          findsNothing,
        );
        for (final words in ['PLAY NEXT', '+ QUEUE']) {
          expect(find.text(words).hitTestable(), findsNothing);
        }
        await mouse.removePointer();
        await tester.pump();
      }
    });
  }
}

/// The look of the box in each row that is there, by the id of its track.
Map<String, TickBoxLook> _ticks(WidgetTester tester, List<String> ids) => {
  for (final id in ids)
    for (final box in tester.widgetList<RowTickBox>(
      find.descendant(of: albumRowOf(id), matching: find.byType(RowTickBox)),
    ))
      id: box.look,
};

void _tickTests() {
  testWidgets('each row has a box, which is ticked on the selected ones, and '
      'none once the mode has ended', (tester) async {
    AlbumState withRows({required bool isSelecting}) => albumState(
      rows: [
        albumRow('c', title: 'Air', isSelected: isSelecting),
        albumRow('b', title: 'Birch', isPlaying: true),
        albumRow('a', title: 'Cedar', canPlay: false, isSelected: isSelecting),
        albumRow('0', title: 'Dune', canPlay: false),
      ],
      isSelecting: isSelecting,
    );
    const ids = ['c', 'b', 'a', '0'];

    for (final window in [compactWindow, wideWindow]) {
      await showAlbum(tester, withRows(isSelecting: true), window: window);
      if (window == compactWindow) await scrollAlbumToEnd(tester);
      expect(_ticks(tester, ids), {
        'c': TickBoxLook.ticked,
        'b': TickBoxLook.empty,
        'a': TickBoxLook.ticked,
        '0': TickBoxLook.empty,
      });

      await changeAlbum(tester, withRows(isSelecting: false));
      expect(_ticks(tester, ids), isEmpty);
      expect(_bar, findsNothing);
    }
  });
}

void _stillListTests() {
  for (final (window, id) in [
    (compactWindow, 'track 19'),
    (wideWindow, 'track 24'),
  ]) {
    testWidgets('the rows stay where they are when the mode ends and begins '
        'while the header is scrolled away, ${window.width} wide', (
      tester,
    ) async {
      AlbumState withSongs({required bool isSelecting}) =>
          albumState(rows: songs(60), isSelecting: isSelecting);
      await showAlbum(tester, withSongs(isSelecting: true), window: window);
      await scrollAlbumTo(tester, 900);
      final place = tester.getRect(albumRowOf(id));
      expect((Offset.zero & window).contains(place.center), isTrue);

      for (final isSelecting in [false, true]) {
        await changeAlbum(tester, withSongs(isSelecting: isSelecting));
        expect(
          tester.getRect(albumRowOf(id)),
          place,
          reason: 'isSelecting: $isSelecting',
        );
      }
    });
  }
}
