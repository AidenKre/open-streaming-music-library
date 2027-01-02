import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/card.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/common/track_row.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import 'recently_played_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _headTests();
  _rowTests();
  _gridTests();
  _statusTests();
  _failedUpdateTests();
  _listEndTests();
  _moreRowsTests();
  _lazyTests();
}

const _windows = [compactWindow, wideWindow];

const _titles = {
  MediaKind.artists: 'ARTISTS',
  MediaKind.albums: 'ALBUMS',
  MediaKind.singles: 'SINGLES',
  MediaKind.tracks: 'TRACKS',
};

/// The page of all of [kind], with [count] rows.
RecentlyPlayedState _holding(
  MediaKind kind,
  int count, [
  LoadStatus more = const ReadyStatus(),
]) => playedState([
  playedList(kind, rows: manyRows(kind, count), moreStatus: more),
]);

void _headTests() {
  for (final MapEntry(key: kind, value: title) in _titles.entries) {
    testWidgets('all ${kind.name} are titled by their kind, and every button '
        'of the page sends its own command once', (tester) async {
      for (final window in _windows) {
        final place = fullListOf(kind);
        final commands = await showPlayed(
          tester,
          place,
          playedState([playedList(kind)]),
          window: window,
        );
        final lines = [
          for (final line in linesOf(tester, find.byType(RecentlyPlayedPage)))
            line.text,
        ];
        expect(lines, contains(title));
        expect(lines, contains('Recently played, newest first'));

        for (final MapEntry(key: label, value: sends) in {
          'Refresh': 'refresh',
          'Downloaded': 'downloaded',
          'Play ${kind.name}': 'play',
          'Shuffle ${kind.name}': 'shuffle',
        }.entries) {
          commands.calls.clear();
          await pressPart(tester, label);
          expect(commands.calls, [sends], reason: '$label at $window');
        }

        await changePlayed(
          tester,
          place,
          playedState([playedList(kind)], canRefresh: false),
        );
        commands.calls.clear();
        await tester.tap(
          find.bySemanticsLabel('Refresh').first,
          warnIfMissed: false,
        );
        expect(commands.calls, isEmpty);
      }
    });
  }
}

void _rowTests() {
  for (final kind in MediaKind.values) {
    testWidgets('one of all ${kind.name} sends its own commands with that kind '
        'and row, and a pointer brings it Play next and + Queue', (
      tester,
    ) async {
      final id = twoOfEach[kind]!.last.item.id;
      final commands = await showPlayed(
        tester,
        fullListOf(kind),
        playedState([playedList(kind)]),
        window: wideWindow,
      );
      Future<void> sends(String call, Future<void> Function() touch) async {
        commands.calls.clear();
        await touch();
        await tester.pump();
        expect(sentBy(commands), [call]);
      }

      final row = onPlayedRow(tester, kind, id);
      await sends('tap row ${kind.name} $id', () => tester.tapAt(row));
      await sends(
        'long press row ${kind.name} $id',
        () => tester.longPressAt(row),
      );
      final mouse = await mouseAt(tester, row);
      addTearDown(mouse.removePointer);
      await tester.pump();
      for (final (label, call) in [
        ('Play next', 'row action ${kind.name} $id playNext'),
        ('+ Queue', 'row action ${kind.name} $id addToQueue'),
        ('More', 'row more ${kind.name} $id'),
      ]) {
        final button = inPlayedRow(
          kind,
          id,
          find.bySemanticsLabel(label),
        ).hitTestable();
        await sends(call, () => tester.tap(button.first));
      }
    });
  }
}

void _gridTests() {
  for (final kind in [MediaKind.artists, MediaKind.albums, MediaKind.singles]) {
    testWidgets('all ${kind.name} stand in a grid, on a wide page with covers '
        'of 140 pixels', (tester) async {
      for (final (window, columns) in [(compactWindow, 2), (wideWindow, 7)]) {
        await showPlayed(
          tester,
          fullListOf(kind),
          _holding(kind, 30),
          window: window,
        );
        final covers = [
          for (var number = 1; number <= columns + 1; number++)
            tester.getRect(
              inPlayedRow(kind, 'row $number', find.byType(ItemCover)),
            ),
        ];
        final first = covers.first;
        expect(
          covers.where((cover) => cover.top == first.top),
          hasLength(columns),
        );
        if (window == wideWindow && kind != .artists) {
          expect(first.width, closeTo(140, 0.1));
          expect(first.left, closeTo(46, 0.1));
        }
      }
    });
  }
}

void _statusTests() {
  for (final place in <RecentlyPlayedPagePlace>[
    overview,
    fullListOf(.albums),
    fullListOf(.tracks),
  ]) {
    final name = place is RecentlyPlayedFullList
        ? 'all ${place.kind.name}'
        : 'the short sections';
    testWidgets('$name say that they load, that nothing was played, or that '
        'they could not be read, and are then read again on a press', (
      tester,
    ) async {
      String spoken() => spokenLabels(tester).join('\n');
      for (final window in _windows) {
        final commands = await showPlayed(
          tester,
          place,
          withoutRows(place, const LoadingStatus()),
          window: window,
        );
        expect(spoken(), contains('Loading'));
        expect(spoken(), isNot(contains(noRecentlyPlayedMessage)));

        await changePlayed(
          tester,
          place,
          withoutRows(
            place,
            const EmptyStatus(message: noDownloadedRecentsMessage),
            isDownloadedOnly: true,
          ),
        );
        expect(noDownloadedRecentsMessage.allMatches(spoken()), hasLength(1));
        // The way back to everything.
        await pressPart(tester, 'Downloaded');
        expect(commands.calls, ['downloaded']);

        await changePlayed(
          tester,
          place,
          withoutRows(
            place,
            const ErrorStatus(
              message: recentlyPlayedLoadFailedMessage,
              canRetry: true,
            ),
          ),
        );
        commands.calls.clear();
        await pressPart(tester, 'Try again');
        expect(commands.calls, ['retry']);
      }
    });
  }
}

const _failed = ErrorStatus(
  message: recentlyPlayedRowsFailedMessage,
  canRetry: true,
);

void _failedUpdateTests() {
  testWidgets('a long list that could not be renewed says so above its first '
      'row, where Refresh was pressed', (tester) async {
    const failed = ErrorStatus(
      message: recentlyPlayedUpdateFailedMessage,
      canRetry: true,
    );
    for (final (kind, window) in [
      for (final kind in [MediaKind.albums, MediaKind.tracks])
        for (final window in _windows) (kind, window),
    ]) {
      final commands = await showPlayed(
        tester,
        fullListOf(kind),
        playedState([
          playedList(
            kind,
            rows: manyRows(kind, 100),
            failedUpdate: failed,
            moreStatus: failed,
          ),
        ]),
        window: window,
      );
      final line = tester.getRect(
        find.textContaining(failed.message, findRichText: true).first,
      );
      final row = find.byKey(RecentlyPlayedPage.rowKey(kind, 'row 1'));
      expect(line.bottom, lessThanOrEqualTo(tester.getRect(row).top));
      await tester.tap(spokenPart('Try again'));
      await tester.pump();
      expect(commands.calls, ['retry']);
    }
  });
}

void _listEndTests() {
  for (final kind in [MediaKind.albums, MediaKind.tracks]) {
    testWidgets('after the ${kind.name} read so far the page says that more '
        'are read or, after a failed read, offers to try again, and nothing '
        'after the last one', (tester) async {
      for (final window in _windows) {
        final place = fullListOf(kind);
        final commands = await showPlayed(
          tester,
          place,
          _holding(kind, 20, const LoadingStatus()),
          window: window,
        );
        final last = playedRowOf(kind, 'row 20');
        Rect saying(String words) =>
            tester.getRect(find.textContaining(words).first);

        await scrollPlayedToEnd(tester);
        expect(
          saying('Loading more').top,
          greaterThanOrEqualTo(tester.getRect(last).bottom),
        );

        await changePlayed(tester, place, _holding(kind, 20, _failed));
        await scrollPlayedToEnd(tester);
        expect(
          saying(recentlyPlayedRowsFailedMessage).top,
          greaterThanOrEqualTo(tester.getRect(last).bottom),
        );
        commands.calls.clear();
        await tester.tap(spokenPart('Try again'));
        expect(commands.calls, ['retry']);

        await changePlayed(tester, place, _holding(kind, 20));
        await scrollPlayedToEnd(tester);
        expect(find.textContaining('Loading more'), findsNothing);
        expect(tester.getRect(last).bottom, lessThanOrEqualTo(window.height));
      }
    });
  }
}

/// Scrolls down in steps until [isReached].
Future<void> _scrollUntil(
  WidgetTester tester,
  bool Function() isReached,
) async {
  while (!isReached()) {
    final scroll = playedScroll(tester);
    expect(scroll.extentAfter, greaterThan(0), reason: 'the end of the page');
    await scrollPlayedTo(tester, scroll.pixels + 200);
  }
}

void _moreRowsTests() {
  for (final kind in [MediaKind.albums, MediaKind.tracks]) {
    testWidgets('more ${kind.name} are asked for before the last one is '
        'built, again once those are there and after a retry, but not when '
        'the page opens', (tester) async {
      const more = LoadingStatus();
      for (final window in _windows) {
        final place = fullListOf(kind);
        final commands = await showPlayed(
          tester,
          place,
          _holding(kind, 100, more),
          window: window,
        );
        expect(commands.calls, isEmpty);

        for (final count in [100, 200]) {
          await changePlayed(tester, place, _holding(kind, count, more));
          commands.calls.clear();
          final last = find.byKey(
            RecentlyPlayedPage.rowKey(kind, 'row $count'),
            skipOffstage: false,
          );
          await _scrollUntil(
            tester,
            () => last.evaluate().isNotEmpty || commands.calls.isNotEmpty,
          );
          expect(last, findsNothing, reason: 'of $count');
          expect(commands.calls, ['load more'], reason: 'of $count');
        }

        await changePlayed(tester, place, _holding(kind, 200, _failed));
        await scrollPlayedToEnd(tester);
        commands.calls.clear();
        await changePlayed(tester, place, _holding(kind, 200, more));
        expect(commands.calls, ['load more'], reason: 'after a retry');
      }
    });

    testWidgets('a few ${kind.name} that do not fill the page ask for more at '
        'once', (tester) async {
      final commands = await showPlayed(
        tester,
        fullListOf(kind),
        _holding(kind, 2, const LoadingStatus()),
        window: compactWindow,
      );
      expect(commands.calls, ['load more']);
    });
  }
}

void _lazyTests() {
  testWidgets('of 5,000 items only those near the window are built', (
    tester,
  ) async {
    for (final (kind, window) in [
      for (final kind in MediaKind.values)
        for (final window in _windows) (kind, window),
    ]) {
      await showPlayed(
        tester,
        fullListOf(kind),
        _holding(kind, 5000),
        window: window,
      );
      final built = find.byType(
        kind == .tracks ? TrackRow : Card,
        skipOffstage: false,
      );
      expect(built.evaluate().length, inInclusiveRange(4, 200));
    }
  });
}
