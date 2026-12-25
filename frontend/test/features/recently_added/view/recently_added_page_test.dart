import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/ui/common/downloaded_chip.dart';
import 'package:frontend/ui/design/menu.dart';

import '../../../helpers/app_fonts.dart';
import '../../../ui/design/print_piece.dart' show targetsOf;
import 'recently_added_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _tabTests();
  _orderTests();
  _filterTests();
  _playTests();
  _refreshTests();
  _syncTests();
  _sectionTests();
  _listEndTests();
  _topTests();
}

const _windows = [compactWindow, wideWindow];

void _tabTests() {
  testWidgets('the tabs are All and one for each kind, the shown one chosen, '
      'and a press on another asks for it', (tester) async {
    for (final window in _windows) {
      final commands = await showAdded(
        tester,
        addedState(content: listOf(.albums)),
        window: window,
      );
      expect(
        [
          for (final target in targetsOf(tester, find.byType(WidgetsApp)))
            if (target.name.startsWith('tab ')) target.name,
        ],
        ['tab All', 'tab Artists', 'tab Albums', 'tab Singles', 'tab Tracks'],
      );
      for (final name in ['Albums', 'Tracks', 'All']) {
        await tester.tap(find.bySemanticsLabel(name).first);
        await tester.pump();
      }
      expect(commands.calls, ['tab tracks', 'tab all']);
    }
  });
}

void _orderTests() {
  testWidgets('a tab names its order and offers the others, and All has '
      'none', (tester) async {
    for (final window in _windows) {
      final commands = await showAdded(
        tester,
        addedState(content: listOf(.albums)),
        window: window,
      );
      await pressButton(tester, 'Sort: Date added');
      await tester.pumpAndSettle();
      expect(
        [
          for (final item in tester.widget<Menu>(find.byType(Menu)).items)
            if (item is MenuChoice) (item.label, item.isChosen),
        ],
        [
          ('Date added', true),
          ('Album title', false),
          ('Artist', false),
          ('Year', false),
        ],
      );
      await tester.tap(find.text('Year'));
      await tester.pumpAndSettle();
      expect(commands.calls, ['sort year']);

      await showAdded(tester, addedState(), window: window);
      expect(find.bySemanticsLabel(RegExp('^Sort')), findsNothing);
    }
  });
}

void _filterTests() {
  testWidgets('the Downloaded chip asks for the filter on every tab, also '
      'where that leaves nothing', (tester) async {
    const nothing = EmptyStatus(message: 'No downloaded music');
    for (final window in _windows) {
      for (final state in [
        addedState(),
        addedState(content: listOf(.tracks)),
        withoutRows(nothing, isDownloadedOnly: true),
      ]) {
        final commands = await showAdded(tester, state, window: window);
        await tester.tap(find.byType(DownloadedChip));
        expect(commands.calls, ['downloaded']);
      }
      expect(linesReading(tester, 'No downloaded music'), isNotEmpty);
    }
  });
}

void _playTests() {
  testWidgets('Play and Shuffle name the shown list, on All the tracks, and '
      'are off or away where nothing can play', (tester) async {
    for (final window in _windows) {
      for (final (content, what) in [
        (overviewOf(), 'tracks'),
        (listOf(.artists), 'artists'),
        (listOf(.singles), 'singles'),
      ]) {
        final on = await showAdded(
          tester,
          addedState(content: content),
          window: window,
        );
        await pressButton(tester, 'Play $what');
        await pressButton(tester, 'Shuffle $what');
        expect(on.calls, ['play all', 'shuffle all']);

        const reason = 'Nothing here is downloaded.';
        final off = await showAdded(
          tester,
          addedState(content: content, canPlay: false, playOffReason: reason),
          window: window,
        );
        expect(linesReading(tester, reason), hasLength(1));
        await pressButton(tester, 'Play $what');
        await pressButton(tester, 'Shuffle $what');
        expect(off.calls, isEmpty);
      }
      await showAdded(
        tester,
        withoutRows(const EmptyStatus(message: 'No music yet')),
        window: window,
      );
      expect(find.bySemanticsLabel(RegExp('^(Play|Shuffle)')), findsNothing);
    }
  });
}

void _refreshTests() {
  testWidgets('Refresh asks for a sync, and is off when the state says so', (
    tester,
  ) async {
    for (final window in _windows) {
      final on = await showAdded(tester, addedState(), window: window);
      await pressButton(tester, 'Refresh');
      expect(on.calls, ['refresh']);

      final off = await showAdded(
        tester,
        addedState(canRefresh: false),
        window: window,
      );
      await pressButton(tester, 'Refresh');
      expect(off.calls, isEmpty);
    }
  });
}

void _syncTests() {
  testWidgets('what a sync has to say stands above the rows, with the button '
      'that helps', (tester) async {
    for (final window in _windows) {
      for (final content in [overviewOf(), listOf(.artists)]) {
        for (final (line, button, call) in const [
          (SyncFailedLine(), 'Try again', 'refresh'),
          (ServerRestoredLine(), 'Settings', 'settings'),
        ]) {
          final commands = await showAdded(
            tester,
            addedState(content: content, syncLine: line),
            window: window,
          );
          final [place] = buttonsReading(tester, button);
          final row = tester.getRect(addedRowOf(.artists, 'b'));
          expect(place.bottom, lessThanOrEqualTo(row.top));
          await pressButton(tester, button);
          expect(commands.calls, [call]);
        }
      }
    }
  });
}

void _sectionTests() {
  testWidgets('See all of a section of All asks for the list of its kind, and '
      'a kind without a row has no section', (tester) async {
    final window = Size(compactWindow.width, 1600);
    final commands = await showAdded(tester, addedState(), window: window);
    for (final kind in ['artists', 'albums', 'singles', 'tracks']) {
      await pressButton(tester, 'See all $kind');
    }
    expect(commands.calls, [
      ...['see all artists', 'see all albums'],
      ...['see all singles', 'see all tracks'],
    ]);

    await showAdded(
      tester,
      addedState(content: overviewOf(singles: [])),
      window: window,
    );
    expect(buttonsReading(tester, 'See all singles'), isEmpty);
    expect(buttonsReading(tester, 'See all tracks'), hasLength(1));
  });
}

void _listEndTests() {
  final many = [for (var id = 60; id > 0; id--) albumRow('$id', 'Album $id')];

  testWidgets('more rows are asked for near the end of a tab, and only while '
      'more may follow', (tester) async {
    for (final (status, calls) in <(LoadStatus, List<String>)>[
      (const LoadingStatus(), ['load more']),
      (const ReadyStatus(), []),
    ]) {
      final commands = await showAdded(
        tester,
        addedState(
          content: listOf(.albums, rows: many),
          moreStatus: status,
        ),
        window: compactWindow,
      );
      expect(commands.calls, isEmpty, reason: 'at the top');
      await scrollAddedTo(tester, 60 * 52);
      expect(commands.calls, calls);
    }
  });

  testWidgets('rows that could not be read can be read again, after a tab and '
      'after All', (tester) async {
    for (final content in [listOf(.tracks), overviewOf()]) {
      final commands = await showAdded(
        tester,
        addedState(
          content: content,
          moreStatus: const ErrorStatus(
            message: libraryRowsFailedMessage,
            canRetry: true,
          ),
        ),
        window: Size(compactWindow.width, 1600),
      );
      await pressButton(tester, 'Try again');
      expect(commands.calls, ['retry']);
    }
  });
}

void _topTests() {
  testWidgets('another tab, order or filter shows the page from its top', (
    tester,
  ) async {
    const ids = 60;
    final albums = [for (var id = ids; id > 0; id--) albumRow('$id', 'A$id')];
    final tracks = [for (var id = ids; id > 0; id--) trackRow('$id', 'T$id')];
    final first = addedState(content: listOf(.albums, rows: albums));
    for (final next in [
      addedState(content: listOf(.tracks, rows: tracks)),
      addedState(
        content: listOf(.albums, sort: .year, rows: albums),
      ),
      addedState(
        content: listOf(.albums, rows: albums),
        isDownloadedOnly: true,
      ),
    ]) {
      await showAdded(tester, first, window: compactWindow);
      await scrollAddedTo(tester, 800);
      expect(linesReading(tester, 'RECENTLY ADDED'), isEmpty);
      await changeAdded(tester, next);
      expect(linesReading(tester, 'RECENTLY ADDED'), isNotEmpty);
    }
  });
}
