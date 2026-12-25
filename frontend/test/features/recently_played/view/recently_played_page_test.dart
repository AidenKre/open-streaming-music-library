import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/common/play_shuffle_row.dart';
import 'package:frontend/ui/common/row_buttons.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import 'recently_played_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _headTests();
  _placeTests();
  _rowTests();
  _hoverTests();
  _footTests();
  _menuButtonTests();
  _playRowTests();
  _wordTests();
  _emptyListTests();
  _failedListTests();
  _syncLineTests();
  _topTests();
}

const _windows = [compactWindow, wideWindow];

const _emptyList = EmptyStatus(message: noRecentlyPlayedMessage);
const _failedList = ErrorStatus(
  message: recentlyPlayedLoadFailedMessage,
  canRetry: true,
);

String _spoken(WidgetTester tester) => spokenLabels(tester).join('\n');

/// Where the page says [message].
Rect _placeSaying(WidgetTester tester, String message) =>
    tester.getRect(find.textContaining(message, findRichText: true).first);

/// The lines typed in [part], from its top, without what a cover that has no
/// picture says of itself.
List<String> _linesIn(WidgetTester tester, Finder part) => [
  for (final line in linesOf(tester, part))
    if (line.text != 'No cover') line.text,
];

void _headTests() {
  for (final window in _windows) {
    testWidgets('every button of the page sends its own command once, '
        '${window.width} wide', (tester) async {
      final commands = await showPlayed(
        tester,
        overview,
        playedState(fourLists()),
        window: window,
      );

      for (final MapEntry(key: label, value: sends) in const {
        'Refresh': 'refresh',
        'Downloaded': 'downloaded',
        'Play recently played': 'play',
        'Shuffle recently played': 'shuffle',
        'See all artists': 'see all artists',
        'See all albums': 'see all albums',
        'See all singles': 'see all singles',
        'See all tracks': 'see all tracks',
      }.entries) {
        commands.calls.clear();
        await pressPart(tester, label);
        expect(commands.calls, [sends], reason: label);
      }
    });
  }

  testWidgets('offline Refresh is there and takes no press, and the chip shows '
      'whether the filter is on', (tester) async {
    for (final window in _windows) {
      final commands = await showPlayed(
        tester,
        overview,
        playedState(fourLists(), canRefresh: false, isDownloadedOnly: true),
        window: window,
      );

      await tester.tap(
        find.bySemanticsLabel('Refresh').first,
        warnIfMissed: false,
      );
      await tester.pump();
      expect(commands.calls, isEmpty);
      expect(
        tester.getSemantics(spokenPart('Downloaded')),
        isSemantics(isChecked: true),
      );
    }
  });
}

/// The rectangle around both rows of [kind].
Rect _placeOf(WidgetTester tester, MediaKind kind) {
  final [first, second] = [
    for (final played in twoOfEach[kind]!)
      tester.getRect(playedRowOf(kind, played.item.id)),
  ];
  return first.expandToInclude(second);
}

void _placeTests() {
  testWidgets('the sections stand under each other on compact, and on a wide '
      'page the tracks stand left of the others', (tester) async {
    await showPlayed(
      tester,
      overview,
      playedState(fourLists()),
      window: const Size(390, 1600),
    );
    var above = tester.getRect(find.byType(PlayShuffleRow));
    for (final kind in const [
      MediaKind.artists,
      MediaKind.albums,
      MediaKind.singles,
      MediaKind.tracks,
    ]) {
      final place = _placeOf(tester, kind);
      expect(place.top, greaterThan(above.bottom), reason: kind.name);
      above = place;
    }

    await showPlayed(
      tester,
      overview,
      playedState(fourLists()),
      window: wideWindow,
    );
    final tracks = _placeOf(tester, .tracks);
    above = tester.getRect(find.byType(PlayShuffleRow));
    for (final kind in const [
      MediaKind.artists,
      MediaKind.albums,
      MediaKind.singles,
    ]) {
      final place = _placeOf(tester, kind);
      expect(place.left, greaterThan(tracks.right), reason: kind.name);
      expect(place.top, greaterThan(above.bottom), reason: kind.name);
      above = place;
    }
    expect(tracks.top, lessThan(_placeOf(tester, .albums).top));
  });

  testWidgets('the line under the title is there on compact only', (
    tester,
  ) async {
    for (final (window, times) in [(compactWindow, 1), (wideWindow, 0)]) {
      await showPlayed(
        tester,
        overview,
        playedState(fourLists()),
        window: window,
      );
      final lines = _linesIn(tester, find.byType(RecentlyPlayedPage));
      expect(lines, contains('RECENTLY PLAYED'));
      expect(
        lines.where((line) => line == 'Everything you played, newest first'),
        hasLength(times),
        reason: '$window',
      );
    }
  });
}

void _rowTests() {
  for (final (kind, window) in [
    for (final kind in MediaKind.values)
      for (final window in _windows) (kind, window),
  ]) {
    testWidgets('each way to touch one of the ${kind.name} sends its own '
        'command with that kind and row, ${window.width} wide', (tester) async {
      final commands = await showPlayed(
        tester,
        overview,
        playedState(fourLists()),
        window: Size(window.width, 1600),
      );
      final id = twoOfEach[kind]!.last.item.id;

      for (final (sends, touch) in <(String, Future<void> Function(Offset))>[
        ('tap row', tester.tapAt),
        ('long press row', tester.longPressAt),
        ('right click row', (place) => rightClickAt(tester, place)),
      ]) {
        commands.calls.clear();
        await touch(onPlayedRow(tester, kind, id));
        await tester.pump();
        expect(sentBy(commands), ['$sends ${kind.name} $id']);
      }
    });
  }
}

const _hoverButtons = {'Play next': 'playNext', '+ Queue': 'addToQueue'};

void _hoverTests() {
  for (final kind in MediaKind.values) {
    testWidgets('Play next, + Queue and More come to a hovered one of the '
        '${kind.name} on a wide page, and act on that one', (tester) async {
      final id = twoOfEach[kind]!.first.item.id;
      Finder shown(String label) =>
          inPlayedRow(kind, id, find.bySemanticsLabel(label)).hitTestable();
      final commands = await showPlayed(
        tester,
        overview,
        playedState(fourLists()),
        window: wideWindow,
      );
      for (final label in [..._hoverButtons.keys, 'More']) {
        expect(shown(label), findsNothing, reason: label);
      }

      final mouse = await mouseAt(tester, onPlayedRow(tester, kind, id));
      addTearDown(mouse.removePointer);
      await tester.pump();
      for (final MapEntry(key: label, value: action) in _hoverButtons.entries) {
        commands.calls.clear();
        await tester.tap(shown(label).first);
        await tester.pump();
        expect(commands.calls, ['row action ${kind.name} $id $action']);
      }
      commands.calls.clear();
      await tester.tap(shown('More').first);
      await tester.pump();
      expect(sentBy(commands), ['row more ${kind.name} $id']);

      // Another action is under way.
      await changePlayed(
        tester,
        overview,
        playedState(fourLists(), isBusy: true),
      );
      commands.calls.clear();
      for (final label in _hoverButtons.keys) {
        await tester.tap(shown(label).first, warnIfMissed: false);
        await tester.pump();
      }
      expect(commands.calls, isNot(contains(contains('row action'))));
    });
  }
}

void _footTests() {
  testWidgets('the foot of an album takes the pointer and presses down to its '
      'edge on a wide page, also where the next section begins', (
    tester,
  ) async {
    final commands = await showPlayed(
      tester,
      overview,
      playedState(fourLists([playedList(.albums, rows: manyRows(.albums, 5))])),
      window: wideWindow,
    );
    final mouse = await mouseAt(tester, Offset.zero);
    addTearDown(mouse.removePointer);
    Future<void> pressAt(Offset place) async {
      commands.calls.clear();
      await mouse.moveTo(place);
      await tester.pump();
      await mouse.down(place);
      await mouse.up();
      await tester.pump();
    }

    for (final id in ['row 1', 'row 5']) {
      await mouse.moveTo(onPlayedRow(tester, .albums, id));
      await tester.pump();
      final more = tester.getRect(
        inPlayedRow(.albums, id, find.byType(RowMoreButton)),
      );
      await pressAt(more.bottomCenter - const Offset(0, 4));
      expect(sentBy(commands), ['row more albums $id']);

      final artist = tester.getRect(
        inPlayedRow(.albums, id, find.text('Mira Velde')),
      );
      await pressAt(artist.centerLeft + const Offset(8, 0));
      expect(sentBy(commands), ['tap row albums $id']);
    }
  });
}

void _menuButtonTests() {
  testWidgets("where '...' does not wait for a pointer a track has it, and a "
      'cover of the short sections still has none', (tester) async {
    await showPlayed(
      tester,
      overview,
      playedState(fourLists(), alwaysShowsRowMenu: true),
      window: const Size(390, 1600),
    );
    for (final kind in MediaKind.values) {
      final more = inPlayedRow(
        kind,
        twoOfEach[kind]!.first.item.id,
        find.bySemanticsLabel('More'),
      ).hitTestable();
      expect(
        more,
        kind == .tracks ? findsWidgets : findsNothing,
        reason: kind.name,
      );
    }
  });
}

void _playRowTests() {
  testWidgets('Play and Shuffle are off with the reason while nothing can '
      'play, and take no press while busy', (tester) async {
    const reason = 'Nothing here plays offline.';
    for (final window in _windows) {
      final off = playedState(
        fourLists(),
        canPlay: false,
        playOffReason: reason,
      );
      final commands = await showPlayed(tester, overview, off, window: window);
      expect(_spoken(tester), contains(reason));
      for (final state in [
        off,
        playedState(fourLists(), canPlay: false),
        playedState(fourLists(), isBusy: true),
      ]) {
        await changePlayed(tester, overview, state);
        for (final label in ['Play', 'Shuffle']) {
          await tester.tap(
            find.bySemanticsLabel('$label recently played').first,
            warnIfMissed: false,
          );
          await tester.pump();
        }
      }
      expect(commands.calls, isEmpty);
    }
  });
}

/// The page with a track that plays and an artist whose plays are not known.
RecentlyPlayedState _withPlaying() => playedState(
  fourLists([
    playedList(
      .tracks,
      rows: [
        PlayedRow(
          trackRow('t3', 'Moss', album: 'Air', isPlaying: true),
          detail: 'Playing',
        ),
        ...twoOfEach[MediaKind.tracks]!.skip(1),
      ],
    ),
    playedList(
      .artists,
      rows: [
        ...twoOfEach[MediaKind.artists]!,
        PlayedRow(artistRow('z', 'Zed'), detail: null),
      ],
    ),
  ]),
);

void _wordTests() {
  testWidgets('a track says when it was played or once that it plays, and not '
      'how long it is; an artist says how often they were played', (
    tester,
  ) async {
    for (final window in _windows) {
      await showPlayed(
        tester,
        overview,
        _withPlaying(),
        window: Size(window.width, 1600),
      );
      String wordsOf(MediaKind kind, String id) =>
          _linesIn(tester, playedRowOf(kind, id)).join(' | ');

      final playing = wordsOf(.tracks, 't3');
      expect('Playing'.allMatches(playing), hasLength(1), reason: playing);
      final played = wordsOf(.tracks, 't2');
      expect(played, contains('5:59 PM'));
      expect(played, contains('Mira Velde'));
      expect('$playing$played', isNot(contains('3:07')));

      expect(_linesIn(tester, playedRowOf(.artists, 'b')), ['Ann', '9 plays']);
      expect(_linesIn(tester, playedRowOf(.artists, 'z')), ['Zed']);
      expect(_linesIn(tester, playedRowOf(.albums, 'b')), ['Air', 'Cy']);
      expect(_linesIn(tester, playedRowOf(.singles, 't2')), [
        'Hail',
        'Mira Velde',
      ]);
    }
  });
}

void _emptyListTests() {
  testWidgets('a list without rows says so under its heading and has nothing '
      'to see all of, while the others stand as they are', (tester) async {
    for (final window in _windows) {
      await showPlayed(
        tester,
        overview,
        playedState(fourLists([playedList(.singles, status: _emptyList)])),
        window: Size(window.width, 1600),
      );
      final message = _placeSaying(tester, noRecentlyPlayedMessage);
      expect(message.top, greaterThan(_placeOf(tester, .albums).bottom));
      if (window == compactWindow) {
        expect(message.bottom, lessThan(_placeOf(tester, .tracks).top));
      }
      expect(_spoken(tester), contains('Singles'));
      expect(find.bySemanticsLabel('See all singles'), findsNothing);
      expect(spokenPart('See all albums'), findsOneWidget);
    }
  });
}

void _failedListTests() {
  testWidgets('a list that could not be read says so in its place and is read '
      'again on a press', (tester) async {
    for (final window in _windows) {
      final commands = await showPlayed(
        tester,
        overview,
        playedState(fourLists([playedList(.albums, status: _failedList)])),
        window: Size(window.width, 1600),
      );
      final message = _placeSaying(tester, recentlyPlayedLoadFailedMessage);
      expect(message.top, greaterThan(_placeOf(tester, .artists).bottom));
      expect(message.bottom, lessThan(_placeOf(tester, .singles).top));
      await pressPart(tester, 'Try again');
      expect(commands.calls, ['retry']);
    }
  });

  testWidgets('where no list could be renewed one line above the rows says so, '
      'and the rows stay', (tester) async {
    const failed = ErrorStatus(
      message: recentlyPlayedUpdateFailedMessage,
      canRetry: true,
    );
    for (final window in _windows) {
      final commands = await showPlayed(
        tester,
        overview,
        playedState([
          for (final kind in MediaKind.values)
            playedList(kind, failedUpdate: failed),
        ]),
        window: Size(window.width, 1600),
      );
      expect(
        recentlyPlayedUpdateFailedMessage.allMatches(_spoken(tester)),
        hasLength(1),
      );
      final line = _placeSaying(tester, recentlyPlayedUpdateFailedMessage);
      expect(line.bottom, lessThan(_placeOf(tester, .artists).top));
      await pressPart(tester, 'Try again');
      expect(commands.calls, ['retry']);
    }
  });
}

void _syncLineTests() {
  testWidgets('the line about the sync stands between Play and the first row, '
      'and its button tries again or opens the settings', (tester) async {
    for (final (place, window) in [
      for (final place in <RecentlyPlayedPagePlace>[
        overview,
        fullListOf(.albums),
      ])
        for (final window in _windows) (place, window),
    ]) {
      for (final (line, says, button, sends) in const [
        (SyncFailedLine(), SyncFailedLine.sentence, 'Try again', 'refresh'),
        (
          ServerRestoredLine(),
          ServerRestoredLine.sentence,
          'Settings',
          'settings',
        ),
      ]) {
        final commands = await showPlayed(
          tester,
          place,
          playedState([
            for (final kind in place.kinds) playedList(kind),
          ], syncLine: line),
          window: window,
        );

        expect(_spoken(tester), contains(says));
        final shown = tester.getRect(spokenPart(button));
        final play = tester.getRect(find.byType(PlayShuffleRow));
        final first = _placeOf(tester, place.kinds.first);
        expect(shown.top, greaterThanOrEqualTo(play.bottom));
        expect(shown.bottom, lessThanOrEqualTo(first.top));
        await tester.tap(spokenPart(button));
        expect(commands.calls, [sends]);
      }
    }
  });
}

/// The rows of [kind] in a snapshot named [prefix].
List<PlayedRow> _snapshot(MediaKind kind, String prefix) =>
    manyRows(kind, RecentlyPlayedOverview.sectionLength(kind), prefix: prefix);

RecentlyPlayedState _snapshotState(
  RecentlyPlayedPagePlace place,
  String prefix, {
  bool isDownloadedOnly = false,
}) => playedState([
  for (final kind in place.kinds)
    playedList(
      kind,
      rows: place is RecentlyPlayedFullList
          ? manyRows(kind, 100, prefix: prefix)
          : _snapshot(kind, prefix),
    ),
], isDownloadedOnly: isDownloadedOnly);

void _topTests() {
  for (final place in <RecentlyPlayedPagePlace>[
    overview,
    fullListOf(.albums),
    fullListOf(.tracks),
  ]) {
    final name = switch (place) {
      RecentlyPlayedOverview() => 'the short sections',
      RecentlyPlayedFullList(:final kind) => 'all ${kind.name}',
    };
    testWidgets('$name stay where they are with a new snapshot, and go to '
        'their top with another filter, there and back', (tester) async {
      for (final window in _windows) {
        await showPlayed(
          tester,
          place,
          _snapshotState(place, 'Old'),
          window: Size(window.width, 420),
        );
        await scrollPlayedTo(tester, 260);
        await changePlayed(tester, place, _snapshotState(place, 'New'));
        expect(_spoken(tester), contains('New'));
        expect(playedScroll(tester).pixels, 260);

        for (final isDownloadedOnly in [true, false]) {
          await changePlayed(
            tester,
            place,
            withoutRows(
              place,
              const LoadingStatus(),
              isDownloadedOnly: isDownloadedOnly,
            ),
          );
          await changePlayed(
            tester,
            place,
            _snapshotState(place, 'New', isDownloadedOnly: isDownloadedOnly),
          );
          expect(playedScroll(tester).pixels, 0, reason: '$isDownloadedOnly');
          await scrollPlayedTo(tester, 200);
        }
      }
    });
  }
}
