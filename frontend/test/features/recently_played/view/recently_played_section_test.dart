import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/ui/common/item_cover.dart';
import 'package:frontend/ui/design/layout.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/mouse.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/print_piece.dart' show linesOf;
import '../fake_recently_played_commands.dart';
import 'recently_played_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _pressTests();
  _roomTests();
  _statusTests();
  _failedUpdateTests();
}

const _home = RecentlyPlayedOnHome();
const _underSearch = RecentlyPlayedUnderSearch();

/// Shows the section of [place], [room] pixels wide, in [window].
Future<FakeRecentlyPlayedCommands> _show(
  WidgetTester tester,
  RecentlyPlayedState state, {
  RecentlyPlayedSectionPlace place = _home,
  required Size window,
  double? room,
}) async {
  final commands = FakeRecentlyPlayedCommands();
  await showOnPlayedStage(
    tester,
    OsmlLayoutBuilder(
      builder: (_, _) => Align(
        alignment: .topLeft,
        child: SizedBox(
          width: room ?? window.width,
          child: RecentlyPlayedSection(place: place),
        ),
      ),
    ),
    window: window,
    overrides: playedFakes(place, state, commands: commands),
  );
  return commands;
}

void _pressTests() {
  testWidgets('the section has nothing that plays: See all opens the page, and '
      'a cover opens its album or its menu', (tester) async {
    for (final (place, window) in [
      for (final place in const [_home, _underSearch])
        for (final window in [compactWindow, wideWindow]) (place, window),
    ]) {
      final commands = await _show(
        tester,
        playedState([playedList(.albums)], canPlay: false),
        place: place,
        window: window,
      );
      final spoken = spokenLabels(tester);
      expect(spoken, contains('Recently played'));
      expect(spoken.where(RegExp('^(Play|Shuffle)').hasMatch), isEmpty);

      await tester.tap(spokenPart('See all recently played'));
      expect(commands.calls, ['see all albums']);
      commands.calls.clear();
      await tester.tapAt(onPlayedRow(tester, .albums, 'a'));
      await tester.longPressAt(onPlayedRow(tester, .albums, 'a'));
      expect(sentBy(commands), ['tap row albums a', 'long press row albums a']);
    }
  });

  testWidgets('a pointer brings Play next and + Queue to an album on a wide '
      'page', (tester) async {
    final commands = await _show(
      tester,
      playedState([playedList(.albums)]),
      window: wideWindow,
    );
    final mouse = await mouseAt(tester, onPlayedRow(tester, .albums, 'a'));
    addTearDown(mouse.removePointer);
    await tester.pump();
    for (final (label, action) in const [
      ('Play next', 'playNext'),
      ('+ Queue', 'addToQueue'),
    ]) {
      commands.calls.clear();
      await tester.tap(spokenPart(label));
      await tester.pump();
      expect(commands.calls, ['row action albums a $action']);
    }
  });
}

void _roomTests() {
  for (final (place, window, room, count, size, step) in [
    // The room on the approved Home and under a search.
    (_home, compactWindow, 354.0, 2, 166.0, 180.0),
    (_home, wideWindow, 788.0, 5, 118.0, 164.0),
    (_underSearch, wideWindow, 1152.0, 8, 100.0, 144.0),
    (_underSearch, compactWindow, 354.0, 2, 166.0, 180.0),
  ]) {
    testWidgets('$count of 20 albums stand on one line in ${room.toInt()} '
        'pixels, for ${place.runtimeType}', (tester) async {
      await _show(
        tester,
        playedState([playedList(.albums, rows: manyRows(.albums, 20))]),
        place: place,
        window: window,
        room: room,
      );
      final covers = [
        for (final cover in find.byType(ItemCover).evaluate())
          tester.getRect(find.byWidget(cover.widget)),
      ];
      expect(covers, hasLength(count));
      expect({for (final cover in covers) cover.top}, hasLength(1));
      expect(covers.first.width, closeTo(size, 3));
      expect(covers[1].left - covers.first.left, closeTo(step, 3));
      expect(covers.last.right, lessThanOrEqualTo(room));
      expect(playedRowOf(.albums, 'row 1'), findsOneWidget);
    });
  }

  testWidgets('under a search a long title has 12 letters before it is cut', (
    tester,
  ) async {
    const title = 'Abcdefghijklmnopqrstuvwxyz';
    await _show(
      tester,
      playedState([
        playedList(
          .albums,
          rows: [PlayedRow(albumRow('long', title), detail: null)],
        ),
      ]),
      place: _underSearch,
      window: wideWindow,
      room: 1152,
    );
    final lines = [
      for (final line in linesOf(tester, playedRowOf(.albums, 'long')))
        line.text,
    ];
    expect(lines, contains(startsWith(title.substring(0, 12))));
    expect(lines, isNot(contains(startsWith(title.substring(0, 14)))));
  });

  testWidgets("the last album of a line has its '...' where a press meets it", (
    tester,
  ) async {
    final commands = await _show(
      tester,
      playedState([playedList(.albums, rows: manyRows(.albums, 20))]),
      window: wideWindow,
      room: 788,
    );
    final mouse = await mouseAt(tester, onPlayedRow(tester, .albums, 'row 5'));
    addTearDown(mouse.removePointer);
    await tester.pump();
    await tester.tapAt(tester.getCenter(find.bySemanticsLabel('More')));
    expect(sentBy(commands), ['row more albums row 5']);
  });
}

void _statusTests() {
  testWidgets('without an album the section says why and has nothing to see '
      'all of, and one that could not be read is read again on a press', (
    tester,
  ) async {
    for (final (status, says) in const [
      (LoadingStatus(), 'Loading'),
      (EmptyStatus(message: noRecentlyPlayedMessage), noRecentlyPlayedMessage),
      (
        ErrorStatus(message: recentlyPlayedLoadFailedMessage, canRetry: true),
        recentlyPlayedLoadFailedMessage,
      ),
    ]) {
      final commands = await _show(
        tester,
        withoutRows(_home, status),
        window: compactWindow,
      );
      final spoken = spokenLabels(tester).join('\n');
      expect(spoken, contains('Recently played'));
      expect(spoken, contains(says));
      expect(find.bySemanticsLabel('See all recently played'), findsNothing);
      if (status is ErrorStatus) {
        await tester.tap(spokenPart('Try again'));
        expect(commands.calls, ['retry']);
      }
    }
  });
}

void _failedUpdateTests() {
  testWidgets('where the albums could not be renewed a line below the heading '
      'says so and tries again, and the covers stay', (tester) async {
    for (final (place, window) in [
      for (final place in const [_home, _underSearch])
        for (final window in [compactWindow, wideWindow]) (place, window),
    ]) {
      final commands = await _show(
        tester,
        playedState([
          playedList(
            .albums,
            failedUpdate: const ErrorStatus(
              message: recentlyPlayedUpdateFailedMessage,
              canRetry: true,
            ),
          ),
        ]),
        place: place,
        window: window,
      );
      final line = tester.getRect(find.text(recentlyPlayedUpdateFailedMessage));
      final seeAll = tester.getRect(spokenPart('See all recently played'));
      expect(line.top, greaterThanOrEqualTo(seeAll.bottom));
      for (final id in ['b', 'a']) {
        final cover = inPlayedRow(.albums, id, find.byType(ItemCover));
        expect(line.bottom, lessThan(tester.getRect(cover).top));
      }

      await tester.tap(spokenPart('Try again'));
      await tester.tapAt(onPlayedRow(tester, .albums, 'a'));
      expect(commands.calls, ['retry', 'tap row albums a']);
    }
  });
}
