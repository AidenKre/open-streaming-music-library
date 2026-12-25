import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/design/rule.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show targetsOf;
import 'recently_added_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _tapTests();
  _wordTests();
  _unknownTests();
  _countTests();
  _menuButtonTests();
  _hoverTests();
  _busyTests();
  _menuTests();
  _downloadTests();
  _ruleTests();
}

const _windows = [compactWindow, wideWindow];

/// High enough for all of All.
Size _high(Size window) => Size(window.width, 1600);

/// The id of the second row of each kind.
const _ids = {
  MediaKind.artists: 'a',
  MediaKind.albums: 'c',
  MediaKind.singles: 's2',
  MediaKind.tracks: 's2',
};

/// All, and the tab of each kind with only that kind.
Iterable<(RecentlyAddedContent, Map<MediaKind, String>)> get _contents sync* {
  yield (overviewOf(), _ids);
  for (final MapEntry(key: kind, value: id) in _ids.entries) {
    yield (listOf(kind), {kind: id});
  }
}

void _tapTests() {
  testWidgets('a press on a row, card or tile names its list and its item, '
      'and none has a play button', (tester) async {
    for (final window in _windows) {
      for (final (content, ids) in _contents) {
        final commands = await showAdded(
          tester,
          addedState(content: content),
          window: _high(window),
        );
        for (final MapEntry(key: kind, value: id) in ids.entries) {
          final row = addedRowOf(kind, id);
          commands.calls.clear();
          await tester.tapAt(tester.getTopLeft(row) + const Offset(30, 24));
          await tester.pump();
          expect(commands.calls, ['tap ${kind.name} $id']);
          expect(
            targetsOf(tester, row).map((target) => target.name),
            isNot(contains(matches('^button (Play|Shuffle)'))),
          );
        }
      }
    }
  });
}

void _wordTests() {
  testWidgets('an item says who made it and when it came, a wide one with '
      "'Added'", (tester) async {
    final album = albumRow('d', 'Air', artist: 'Bo', year: 1999, tracks: 11);
    for (final (window, content, kind, id, words)
        in <(Size, RecentlyAddedContent, MediaKind, String, List<String>)>[
          (compactWindow, overviewOf(), .artists, 'b', ['Bo', 'last month']),
          (wideWindow, overviewOf(), .artists, 'b', ['Bo', 'Added last month']),
          (
            compactWindow,
            listOf(.artists),
            .artists,
            'b',
            ['Bo', 'last month'],
          ),
          (
            wideWindow,
            listOf(.artists),
            .artists,
            'b',
            ['Bo', 'Added last month'],
          ),
          (
            compactWindow,
            overviewOf(albums: [album]),
            .albums,
            'd',
            ['Air', 'Bo', 'yesterday'],
          ),
          (
            wideWindow,
            overviewOf(albums: [album]),
            .albums,
            'd',
            ['Air', 'Bo', 'Added yesterday'],
          ),
          (
            compactWindow,
            listOf(.albums, rows: [album]),
            .albums,
            'd',
            ['Air', 'Bo · yesterday'],
          ),
          (
            wideWindow,
            listOf(.albums, rows: [album]),
            .albums,
            'd',
            ['Air', 'Bo · 1999 · 11 tracks', 'Added yesterday'],
          ),
          (compactWindow, overviewOf(), .singles, 's1', ['Ivy', 'Ann · today']),
          (wideWindow, overviewOf(), .singles, 's1', ['Ivy', 'Ann · today']),
          (compactWindow, overviewOf(), .tracks, 't1', ['Moss', 'Ann · today']),
          (
            wideWindow,
            overviewOf(),
            .tracks,
            't1',
            ['Moss', 'Ann · Air', 'Added today'],
          ),
          (
            wideWindow,
            listOf(.tracks),
            .tracks,
            's2',
            ['Hail', 'Ann · Single', 'Added today'],
          ),
        ]) {
      await showAdded(
        tester,
        addedState(content: content),
        window: _high(window),
      );
      expect(
        [
          for (final line in wordsIn(tester, addedRowOf(kind, id)))
            if (line != '...' && line != 'No cover')
              line.replaceAll(RegExp(' +'), ' '),
        ],
        unorderedEquals(words),
        reason: '${kind.name} at ${window.width} px',
      );
    }
  });
}

void _unknownTests() {
  testWidgets('what is not known of an item is left out', (tester) async {
    await showAdded(
      tester,
      addedState(
        content: listOf(
          .albums,
          rows: [albumRow('d', 'Air', artist: null, year: null, tracks: null)],
        ),
      ),
      window: wideWindow,
    );
    expect(spokenLabels(tester), contains('Album, Air, Added yesterday'));

    await showAdded(
      tester,
      addedState(
        content: overviewOf(singles: [trackRow('s1', 'Ivy', artist: null)]),
      ),
      window: _high(wideWindow),
    );
    expect(wordsIn(tester, addedRowOf(.singles, 's1')), ['Ivy', 'today']);
  });
}

void _countTests() {
  testWidgets('a wide row of an album counts its tracks, with the Downloaded '
      'filter those on the device', (tester) async {
    final album = albumRow('d', 'Air', year: 1999, tracks: 11, saved: 3);
    for (final (isDownloadedOnly, count) in [
      (false, '11 tracks'),
      (true, '3 tracks'),
    ]) {
      await showAdded(
        tester,
        addedState(
          content: listOf(.albums, rows: [album]),
          isDownloadedOnly: isDownloadedOnly,
        ),
        window: wideWindow,
      );
      expect(
        spokenLabels(tester),
        contains('Album, Air, Ann, 1999, $count, Added yesterday'),
      );
    }
  });
}

/// The buttons in sight in [row], with the places where they take a press.
Map<String, Offset> _buttonsIn(WidgetTester tester, Finder row) => {
  for (final (:name, :rect) in targetsOf(tester, row))
    if (name.startsWith('button '))
      name.substring('button '.length): tester.getTopLeft(row) + rect.center,
};

void _menuButtonTests() {
  for (final always in [true, false]) {
    testWidgets(
      "on wide the '...' of an item "
      "${always ? 'always stands there' : 'comes to the hovered item only'}",
      (tester) async {
        for (final (content, ids) in _contents) {
          await showAdded(
            tester,
            addedState(content: content, alwaysShowsRowMenu: always),
            window: _high(wideWindow),
          );
          for (final MapEntry(key: kind, value: id) in ids.entries) {
            final row = addedRowOf(kind, id);
            bool hasMore() => _buttonsIn(tester, row).containsKey('More');
            expect(hasMore(), always, reason: '${kind.name} at rest');
            final mouse = await mouseAt(tester, tester.getCenter(row));
            await tester.pump();
            expect(hasMore(), isTrue, reason: '${kind.name} hovered');
            await mouse.removePointer();
            await tester.pump();
          }
        }
      },
    );
  }
}

void _hoverTests() {
  testWidgets('on wide a hovered item has Play next, + Queue and the menu, '
      'and each reports its action and not the tap', (tester) async {
    for (final (content, ids) in _contents) {
      final commands = await showAdded(
        tester,
        addedState(content: content),
        window: _high(wideWindow),
      );
      for (final MapEntry(key: kind, value: id) in ids.entries) {
        final row = addedRowOf(kind, id);
        expect(_buttonsIn(tester, row).keys, isNot(contains('Play next')));
        final mouse = await mouseAt(tester, tester.getCenter(row));
        await tester.pump();
        for (final (button, call) in [
          ('Play next', 'row action ${kind.name} $id playNext'),
          ('+ Queue', 'row action ${kind.name} $id addToQueue'),
          ('More', 'row more ${kind.name} $id'),
        ]) {
          commands.calls.clear();
          final place = _buttonsIn(tester, row)[button];
          expect(place, isNotNull, reason: '$button of ${kind.name}');
          await tester.tapAt(place!);
          await tester.pump();
          expect(commands.calls, [call]);
        }
        await mouse.removePointer();
        await tester.pump();
      }
    }
  });
}

void _busyTests() {
  testWidgets('while something starts the buttons of a hovered item are off, '
      'and one that cannot play has none', (tester) async {
    for (final (state, isThere) in [
      (addedState(isBusy: true), true),
      (
        addedState(
          content: overviewOf(albums: [albumRow('c', 'Oak', canPlay: false)]),
        ),
        false,
      ),
    ]) {
      final commands = await showAdded(tester, state, window: wideWindow);
      final row = addedRowOf(.albums, 'c');
      final mouse = await mouseAt(tester, tester.getCenter(row));
      await tester.pump();
      final place = _buttonsIn(tester, row)['Play next'];
      expect(place != null, isThere);
      if (place != null) await tester.tapAt(place);
      expect(commands.calls, isEmpty);
      await mouse.removePointer();
    }
  });
}

void _menuTests() {
  testWidgets('a long press and a right click ask for the menu of an item, '
      'at the place of all of it', (tester) async {
    for (final window in _windows) {
      for (final (content, ids) in _contents) {
        final commands = await showAdded(
          tester,
          addedState(content: content),
          window: _high(window),
        );
        for (final MapEntry(key: kind, value: id) in ids.entries) {
          final row = addedRowOf(kind, id);
          final place = tester.getRect(row);
          final spot = place.topLeft + const Offset(30, 24);
          commands
            ..calls.clear()
            ..anchors.clear();
          await tester.longPressAt(spot);
          await rightClickAt(tester, spot);
          expect(commands.calls, [
            'long press ${kind.name} $id',
            'right click ${kind.name} $id',
          ]);
          expect(commands.anchors, [place, place]);
        }
      }
    }
  });
}

void _downloadTests() {
  testWidgets('a wide row of a track that is not on the device offers its '
      'download', (tester) async {
    final commands = await showAdded(
      tester,
      addedState(
        content: listOf(
          .singles,
          rows: [trackRow('s1', 'Ivy', offersDownload: true)],
        ),
      ),
      window: wideWindow,
    );
    await pressButton(tester, 'Download');
    expect(commands.calls, ['row download singles s1']);
  });
}

void _ruleTests() {
  testWidgets('every row of a wide list has a rule below it, the last one '
      'too', (tester) async {
    for (final (content, kind, ids) in [
      (listOf(.artists), MediaKind.artists, ['b', 'a']),
      (listOf(.albums), MediaKind.albums, ['d', 'c']),
      (listOf(.singles), MediaKind.singles, ['s2', 's1']),
      (overviewOf(), MediaKind.tracks, ['t1', 's2']),
    ]) {
      await showAdded(
        tester,
        addedState(content: content),
        window: _high(wideWindow),
      );
      for (final id in ids) {
        expect(
          find.descendant(
            of: addedRowOf(kind, id),
            matching: find.byType(Rule),
          ),
          findsOneWidget,
          reason: '${kind.name} $id',
        );
      }
    }
  });
}
