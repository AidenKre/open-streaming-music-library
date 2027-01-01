import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/library_shuffle.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/artist_card.dart';
import 'package:frontend/ui/common/artist_row.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/row_buttons.dart';
import 'package:frontend/ui/design/select_button.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/text_fields.dart' show shownIn;
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import '../fake_library_commands.dart';
import 'library_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _headTests();
  _compactHeadTests();
  _countTests();
  _refreshTests();
  _runningSyncTests();
  _rowTests();
  _hoverTests();
  _playRowTests();
  _statusTests();
  _cardTests();
  _otherTabTests();
  _syncLineTests();
  _listEndTests();
  _moreRowsTests();
  _topTests();
  _lazyTests();
}

/// The two tabs with rows of their own.
const _tabs = [MediaKind.artists, MediaKind.albums];
const _windows = [compactWindow, wideWindow];

Future<void> _press(WidgetTester tester, String label) async {
  await tester.tap(spokenPart(label));
  await tester.pump();
}

/// Presses where a button is that may be off.
Future<void> _pressAnyway(WidgetTester tester, String label) async {
  await tester.tap(find.bySemanticsLabel(label).first, warnIfMissed: false);
  await tester.pump();
}

/// All that a screen reader says on the page.
String _spoken(WidgetTester tester) => spokenLabels(tester).join('\n');

void _headTests() {
  for (final window in _windows) {
    testWidgets('every button of the head sends its own command once, '
        '${window.width} wide', (tester) async {
      final commands = await showLibrary(
        tester,
        libraryState(tab: .albums),
        window: window,
      );

      for (final MapEntry(key: label, value: sends) in const {
        'Artists': 'tab artists',
        'Singles': 'tab singles',
        'Tracks': 'tab tracks',
        'Downloaded': 'downloaded',
        'Play albums': 'play all',
        'Shuffle albums': 'shuffle all',
        'Refresh': 'refresh',
      }.entries) {
        commands.calls.clear();
        await _press(tester, label);
        expect(commands.calls, [sends], reason: label);
      }

      await _press(tester, 'Recently added');
      await tester.pumpAndSettle();
      commands.calls.clear();
      await _press(tester, 'Title');
      await tester.pumpAndSettle();
      expect(commands.calls, ['sort title']);
    });
  }
}

void _compactHeadTests() {
  testWidgets('on compact the head opens the settings and shuffles the whole '
      'library; a wide page leaves both to the frame', (tester) async {
    final commands = await showLibrary(
      tester,
      libraryState(),
      window: compactWindow,
    );
    await _press(tester, 'Settings');
    await _press(tester, 'Shuffle library');
    expect(commands.calls, ['settings', 'shuffle library']);

    await showLibrary(tester, libraryState(), window: wideWindow);
    expect(find.bySemanticsLabel('Settings'), findsNothing);
    expect(find.bySemanticsLabel('Shuffle library'), findsNothing);
  });

  testWidgets('a library without tracks has nothing that shuffles it, and one '
      'that cannot play says why', (tester) async {
    await showLibrary(
      tester,
      libraryState(shuffleLibrary: null),
      window: compactWindow,
    );
    expect(find.bySemanticsLabel('Shuffle library'), findsNothing);
    expect(spokenPart('Settings'), findsOneWidget);

    await changeLibrary(
      tester,
      libraryState(
        shuffleLibrary: const LibraryShuffle(
          label: 'Shuffle downloaded',
          offReason: 'Nothing here plays offline.',
        ),
      ),
    );
    expect(_spoken(tester), contains('Shuffle downloaded'));
    expect(_spoken(tester), contains('Nothing here plays offline.'));
  });

  testWidgets('the word of Shuffle gives way to the bell on a compact page '
      'only, and the bell stands at the right end', (tester) async {
    for (final (window, hasBell, words) in [
      (compactWindow, true, 1),
      (compactWindow, false, 2),
      (const Size(700, 900), true, 2),
    ]) {
      await showLibrary(
        tester,
        libraryState(),
        window: window,
        hasBell: hasBell,
      );

      // One is that of the row above the list.
      final typed = [
        for (final line in linesOf(tester, find.byType(LibraryPage)))
          if (line.text == 'SHUFFLE') line,
      ];
      expect(typed, hasLength(words), reason: '$window, bell: $hasBell');
      final settings = tester.getRect(spokenPart('Settings'));
      if (hasBell) {
        final bell = tester.getRect(
          find.bySemanticsLabel('3 notifications').first,
        );
        expect(bell.left, greaterThanOrEqualTo(settings.right));
      }
      expect(tester.takeException(), isNull);
    }
  });
}

void _countTests() {
  testWidgets('a compact page has the number of the shown list, a wide one all '
      'four, and none where they are not known', (tester) async {
    const all = '6 artists · 23 albums · 7 singles · 219 tracks';
    for (final (window, says) in [
      (compactWindow, '23 albums'),
      (wideWindow, all),
    ]) {
      await showLibrary(tester, libraryState(tab: .albums), window: window);
      List<String> counts() => [
        for (final (:text, rect: _) in linesOf(
          tester,
          find.byType(LibraryPage),
        ))
          if (RegExp(r'^\d+ (artists|albums)').hasMatch(text)) text,
      ];
      expect(counts(), [says]);

      await changeLibrary(tester, libraryState(tab: .albums, counts: const {}));
      expect(counts(), isEmpty);
    }
  });
}

void _refreshTests() {
  testWidgets('offline Refresh is there and takes no press, and neither does '
      'Select', (tester) async {
    for (final window in _windows) {
      final commands = await showLibrary(
        tester,
        libraryState(canRefresh: false),
        window: window,
      );

      await _pressAnyway(tester, 'Refresh');
      await _pressAnyway(tester, 'Select');
      expect(commands.calls, isEmpty);
      final select = tester.widget<SelectButton>(find.byType(SelectButton));
      expect((select.enabled, select.isSelecting), (false, false));
    }
  });
}

void _runningSyncTests() {
  testWidgets('a sync that runs moves no row, and Refresh takes no second '
      'press until the one it asked for is over', (tester) async {
    for (final window in _windows) {
      Future<(FakeLibraryCommands, Rect)> show(SyncLine line) async => (
        await showLibrary(tester, libraryState(syncLine: line), window: window),
        tester.getRect(libraryRowOf('b')),
      );
      final (_, atRest) = await show(const NoSyncLine());
      final (commands, whileRunning) = await show(const SyncingLine());
      expect(whileRunning, atRest);

      final gate = commands.refreshGate = Completer();
      await _pressAnyway(tester, 'Refresh');
      await _pressAnyway(tester, 'Refresh');
      expect(commands.calls, ['refresh']);

      gate.complete();
      await tester.pumpAndSettle();
      await _pressAnyway(tester, 'Refresh');
      expect(commands.calls, ['refresh', 'refresh']);
    }
  });
}

/// In the row or card of the item 'b' of [tab], where it has no button.
Offset _onRow(WidgetTester tester, MediaKind tab) =>
    tester.getTopLeft(libraryRowOf('b')) +
    (tab == .artists ? const Offset(125, 14) : const Offset(60, 60));

void _rowTests() {
  for (final (tab, window) in [
    for (final tab in _tabs)
      for (final window in _windows) (tab, window),
  ]) {
    testWidgets('each way to touch a row of the ${tab.name} sends its own '
        'command with that row, ${window.width} wide', (tester) async {
      final commands = await showLibrary(
        tester,
        libraryState(tab: tab),
        window: window,
      );

      for (final (sends, touch) in <(String, Future<void> Function())>[
        ('tap row b', () => tester.tapAt(_onRow(tester, tab))),
        ('long press row b', () => tester.longPressAt(_onRow(tester, tab))),
        ('right click row b', () => rightClickAt(tester, _onRow(tester, tab))),
        (
          'row more b',
          () => tester.tap(
            inLibraryRow(
              'b',
              find.bySemanticsLabel('More'),
            ).hitTestable().first,
          ),
        ),
      ]) {
        commands.calls.clear();
        commands.anchors.clear();
        await touch();
        await tester.pump();

        expect(sentBy(commands), [sends]);
        expect(commands.anchors, hasLength(sends == 'tap row b' ? 0 : 1));
        for (final anchor in commands.anchors) {
          final pressed = sends == 'row more b'
              ? tester.getCenter(inLibraryRow('b', find.byType(RowMoreButton)))
              : _onRow(tester, tab);
          expect(anchor.center, offsetMoreOrLessEquals(pressed, epsilon: 0.1));
        }
      }
    });
  }
}

/// The buttons that come to a hovered row, with what each sends.
const _hoverButtons = {
  'Play next': 'row action b playNext',
  '+ Queue': 'row action b addToQueue',
};

/// The part of the row 'b' that a screen reader calls [label].
Finder _inHovered(String label) =>
    inLibraryRow('b', find.bySemanticsLabel(label)).hitTestable();

void _hoverTests() {
  for (final tab in _tabs) {
    testWidgets('Play next and + Queue come to a hovered row of the '
        '${tab.name} on a wide page, and queue that row', (tester) async {
      final commands = await showLibrary(
        tester,
        libraryState(tab: tab),
        window: wideWindow,
      );
      for (final label in _hoverButtons.keys) {
        expect(_inHovered(label), findsNothing);
      }

      final mouse = await mouseAt(tester, _onRow(tester, tab));
      addTearDown(mouse.removePointer);
      await tester.pump();
      for (final MapEntry(key: label, value: sends) in _hoverButtons.entries) {
        commands.calls.clear();
        await tester.tap(_inHovered(label).first);
        await tester.pump();
        expect(commands.calls, [sends]);
      }

      // Another action is under way.
      await changeLibrary(tester, libraryState(tab: tab, isBusy: true));
      commands.calls.clear();
      for (final label in _hoverButtons.keys) {
        expect(_inHovered(label), findsWidgets);
        await tester.tap(_inHovered(label).first, warnIfMissed: false);
        await tester.pump();
      }
      expect(commands.calls, isNot(contains(contains('row action'))));

      await changeLibrary(
        tester,
        libraryState(
          tab: tab,
          rows: tab == .artists
              ? [artistRow('c', 'Ann'), artistRow('b', 'Bo', canPlay: false)]
              : [albumRow('c', 'Air'), albumRow('b', 'Birch', canPlay: false)],
        ),
      );
      for (final label in _hoverButtons.keys) {
        expect(_inHovered(label), findsNothing);
      }
    });
  }
}

void _playRowTests() {
  for (final tab in _tabs) {
    testWidgets('Play and Shuffle stand above the ${tab.name}, off with the '
        'reason while nothing can play, and take no press while busy', (
      tester,
    ) async {
      const reason = 'Nothing here plays offline.';
      for (final window in _windows) {
        final commands = await showLibrary(
          tester,
          libraryState(tab: tab),
          window: window,
        );
        final row = tester.getRect(pagePlayRow);
        expect(
          row.top,
          greaterThanOrEqualTo(
            tester.getRect(find.byType(SelectButton)).bottom,
          ),
        );
        expect(
          row.bottom,
          lessThanOrEqualTo(tester.getRect(libraryRowOf('c')).top),
        );

        for (final state in [
          libraryState(tab: tab, canPlay: false, playOffReason: reason),
          libraryState(tab: tab, canPlay: false),
          libraryState(tab: tab, isBusy: true),
        ]) {
          await changeLibrary(tester, state);
          await _pressAnyway(tester, 'Play ${tab.name}');
          await _pressAnyway(tester, 'Shuffle ${tab.name}');
          expect(commands.calls, isEmpty);
          expect(_spoken(tester).contains(reason), state.playOffReason != null);
        }
      }
    });
  }
}

void _statusTests() {
  for (final (what, status, says, hasPlay) in const [
    ('that loads', LoadingStatus(), 'Loading', true),
    (
      'without a match',
      EmptyStatus(message: 'No results for “quasar”.'),
      'No results for “quasar”.',
      false,
    ),
    (
      'that could not be read',
      ErrorStatus(message: "Couldn't load your library.", canRetry: true),
      "Couldn't load your library.",
      false,
    ),
  ]) {
    testWidgets('a list $what says so below its whole head, '
        '${hasPlay ? 'with' : 'without'} Play and Shuffle', (tester) async {
      for (final window in _windows) {
        final commands = await showLibrary(
          tester,
          withoutRows(status, tab: .albums, searchText: 'quasar'),
          window: window,
        );

        expect(_spoken(tester), contains(says));
        expect(pagePlayRow, hasPlay ? findsOneWidget : findsNothing);
        expect(shownIn(tester, find.byType(LibraryPage)), 'quasar');
        await _press(tester, 'Artists');
        if (status is ErrorStatus) await _press(tester, 'Try again');
        expect(commands.calls, [
          'tab artists',
          if (status is ErrorStatus) 'retry',
        ]);
      }
    });
  }
}

void _cardTests() {
  testWidgets('each button of the card in place of the rows sends its own '
      'action', (tester) async {
    for (final (status, buttons) in const [
      (
        EmptyStatus(actions: [PageAction.uploadFiles]),
        {'Upload files': PageAction.uploadFiles},
      ),
      (
        EmptyStatus(actions: [PageAction.browseServer]),
        {'Browse server': PageAction.browseServer},
      ),
      (
        ErrorStatus(
          message: "Couldn't load your library.",
          canRetry: true,
          actions: [PageAction.playOffline, PageAction.shuffleDownloaded],
        ),
        {
          'Play offline': PageAction.playOffline,
          'Shuffle downloaded': PageAction.shuffleDownloaded,
        },
      ),
    ]) {
      for (final window in _windows) {
        final commands = await showLibrary(
          tester,
          withoutRows(status),
          window: window,
        );
        for (final label in buttons.keys) {
          await tester.ensureVisible(find.bySemanticsLabel(label).first);
          await tester.pump();
          await _press(tester, label);
        }
        expect(commands.calls, [
          for (final action in buttons.values) 'action ${action.name}',
        ]);
      }
    }
  });
}

void _otherTabTests() {
  testWidgets('the tabs without rows here have their head, and lead back', (
    tester,
  ) async {
    for (final (tab, count, hint) in const [
      (MediaKind.singles, '7 singles', 'Search singles'),
      (MediaKind.tracks, '219 tracks', 'Search tracks'),
    ]) {
      final commands = await showLibrary(
        tester,
        libraryState(tab: tab),
        window: compactWindow,
      );
      expect(_spoken(tester), contains(count));
      expect(find.bySemanticsLabel(hint), findsWidgets);
      await _press(tester, 'Albums');
      expect(commands.calls, ['tab albums']);
    }
  });
}

void _syncLineTests() {
  testWidgets('the line about the sync stands between Play and the first row, '
      'and its button tries again or opens the settings', (tester) async {
    for (final (tab, window) in [
      for (final tab in _tabs)
        for (final window in _windows) (tab, window),
    ]) {
      for (final (line, says, button, sends) in const [
        (
          SyncFailedLine(),
          "Couldn't sync your library.",
          'Try again',
          'refresh',
        ),
        (
          ServerRestoredLine(),
          ServerRestoredLine.sentence,
          'Settings',
          'settings',
        ),
      ]) {
        final commands = await showLibrary(
          tester,
          libraryState(tab: tab, syncLine: line),
          window: window,
        );

        expect(_spoken(tester), contains(says));
        // The head has a button for the settings too, before this one.
        final shown = find.bySemanticsLabel(button).hitTestable().last;
        final place = tester.getRect(shown);
        expect(
          place.top,
          greaterThanOrEqualTo(tester.getRect(pagePlayRow).bottom),
        );
        expect(
          place.bottom,
          lessThanOrEqualTo(tester.getRect(libraryRowOf('c')).top),
        );
        await tester.tap(shown);
        expect(commands.calls, [sends]);
      }
    }
  });
}

const _rowsFailed = ErrorStatus(
  message: libraryRowsFailedMessage,
  canRetry: true,
);

void _listEndTests() {
  for (final tab in _tabs) {
    testWidgets('at the end of the ${tab.name} read so far the page says that '
        'more are read and, after a failed read, offers to try again below the '
        'rows', (tester) async {
      LibraryState reading(LoadStatus more) =>
          libraryState(tab: tab, rows: manyRows(tab, 20), moreStatus: more);

      for (final window in _windows) {
        final commands = await showLibrary(
          tester,
          reading(const LoadingStatus()),
          window: window,
        );
        await scrollLibraryToEnd(tester);
        final loading = find.text('Loading more…').hitTestable();
        expect(loading, findsOneWidget);
        final last = libraryRowOf('row 20');
        expect(
          tester.getRect(loading).top,
          greaterThanOrEqualTo(tester.getRect(last).bottom),
        );

        await changeLibrary(tester, reading(_rowsFailed));
        await scrollLibraryToEnd(tester);
        expect(last, findsOneWidget);
        expect(_spoken(tester), contains(libraryRowsFailedMessage));
        expect(loading, findsNothing);
        await _press(tester, 'Try again');
        expect(sentBy(commands), ['retry']);

        await changeLibrary(tester, reading(const ReadyStatus()));
        expect(find.bySemanticsLabel('Try again'), findsNothing);
      }
    });
  }
}

Future<void> _scrollUntil(WidgetTester tester, bool Function() isThere) async {
  while (!isThere() && libraryScroll(tester).extentAfter > 0) {
    await scrollLibraryTo(tester, libraryScroll(tester).pixels + 100);
  }
}

void _moreRowsTests() {
  for (final (tab, window) in [
    for (final tab in _tabs)
      for (final window in _windows) (tab, window),
  ]) {
    testWidgets('more ${tab.name} are asked for before the last one is '
        'reached, again once those are there and after a retry, but not when '
        'the page opens, ${window.width} wide', (tester) async {
      LibraryState holding(int count, LoadStatus more) =>
          libraryState(tab: tab, rows: manyRows(tab, count), moreStatus: more);

      final commands = await showLibrary(
        tester,
        holding(100, const LoadingStatus()),
        window: window,
      );
      expect(commands.calls, isEmpty);

      for (final count in [100, 200]) {
        await changeLibrary(tester, holding(count, const LoadingStatus()));
        commands.calls.clear();
        final last = libraryRowOf('row $count').hitTestable();
        await _scrollUntil(
          tester,
          () => last.evaluate().isNotEmpty || commands.calls.isNotEmpty,
        );
        expect(last, findsNothing, reason: 'of $count');
        expect(commands.calls, ['load more'], reason: 'of $count');
      }

      await changeLibrary(tester, holding(200, _rowsFailed));
      await scrollLibraryToEnd(tester);
      commands.calls.clear();
      await changeLibrary(tester, holding(200, const LoadingStatus()));
      expect(commands.calls, ['load more'], reason: 'after a retry');
    });
  }
}

void _topTests() {
  final long = manyRows(.albums, 100);
  final start = libraryState(tab: .albums, rows: long);

  for (final (what, state) in [
    ('tab', libraryState(rows: manyRows(.artists, 100))),
    ('order', libraryState(tab: .albums, rows: long, sort: .year)),
    ('search text', libraryState(tab: .albums, rows: long, searchText: 'na')),
    ('filter', libraryState(tab: .albums, rows: long, isDownloadedOnly: true)),
  ]) {
    testWidgets('another $what shows the page from its top, there and back', (
      tester,
    ) async {
      for (final window in _windows) {
        await showLibrary(tester, start, window: window);
        await scrollLibraryTo(tester, 900);

        await changeLibrary(tester, state);
        expect(libraryScroll(tester).pixels, 0, reason: 'there');
        await scrollLibraryTo(tester, 700);
        await changeLibrary(tester, start);
        expect(libraryScroll(tester).pixels, 0, reason: 'back');
      }
    });
  }

  testWidgets('the page stays where it is when more rows, another number or a '
      'line about the sync come', (tester) async {
    await showLibrary(tester, start, window: compactWindow);
    await scrollLibraryTo(tester, 900);
    final row = libraryRowOf('row 9');
    final place = tester.getRect(row);

    for (final state in [
      libraryState(tab: .albums, rows: manyRows(.albums, 200)),
      libraryState(tab: .albums, rows: long, counts: const {}),
      libraryState(tab: .albums, rows: long, syncLine: const SyncFailedLine()),
    ]) {
      await changeLibrary(tester, state);
      expect(tester.getRect(row), rectMoreOrLessEquals(place, epsilon: 0.1));
    }
  });
}

void _lazyTests() {
  testWidgets('of 5,000 artists or albums only those near the window are '
      'built', (tester) async {
    for (final (tab, window) in [
      for (final tab in _tabs)
        for (final window in _windows) (tab, window),
    ]) {
      await showLibrary(
        tester,
        libraryState(tab: tab, rows: manyRows(tab, 5000)),
        window: window,
      );

      final row = switch (tab) {
        .artists => window == compactWindow ? ArtistRow : ArtistCard,
        _ => Card,
      };
      final built = find.byType(row, skipOffstage: false);
      expect(built.evaluate().length, inInclusiveRange(4, 200));
    }
  });
}
