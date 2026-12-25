import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/album/album_viewmodel.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/common/select_bar.dart';
import 'package:frontend/ui/design/refresh_button.dart';
import 'package:frontend/ui/design/sign.dart';

import '../../helpers/fake_library_actions.dart';
import '../../helpers/frame_parts.dart';
import '../../helpers/library_seed.dart' show SeedTrack, seedLibrary;
import '../../helpers/pump_app.dart';
import '../../helpers/reduced_motion.dart';
import '../../helpers/stub_track_sync.dart';
import '../../ui/design/buttons.dart' show buttonNamed;
import '../../ui/shell/signed_in_stage.dart';
import 'album_harness.dart' show AlbumRows;

late SignedInStage _stage;

/// The page with its real view model, in the frame of the signed-in app.
void main() {
  _stage = SignedInStage();

  _placeTests();
  _leavingTests();
  _undoTests();
  _tabTests();
  _sameAlbumTests();
  _refreshTests();
}

/// With the one track 'Kept Song', which is on the device.
const _kept = AlbumScope(artistId: 1, albumId: 10);

/// Has more tracks than are read at first. Their ids sort the other way round.
const _long = AlbumScope(artistId: 1, albumId: 30);
const _longCount = 120;

String _longId(int number) => 'long-${1000 - number}';

final _bar = find.byType(SelectBar);

/// What the frame has at the bottom while no page has a bar for it.
Finder _playerIn(Size window) =>
    find.byType(window == phoneWindow ? MiniPlayerSection : PlayerBarSection);

Finder _inBar(String label) =>
    find.descendant(of: _bar, matching: buttonNamed(label));

/// Opens the page of [album] on the Library tab, while 'Kept Song' is the
/// current track.
Future<FakeLibraryActions> _open(
  WidgetTester tester, {
  Size window = phoneWindow,
  AlbumScope album = _kept,
  RecordingTrackSync? sync,
}) async {
  reduceMotion(tester);
  final actions = FakeLibraryActions();
  await _stage.show(
    tester,
    size: window,
    overrides: [
      libraryActionsProvider.overrideWithValue(actions),
      if (sync != null) trackSyncProvider.overrideWith(() => sync),
    ],
  );
  await _stage.play(tester);
  navigationOf(tester).open(OpenAlbum(album), tab: ShellTab.library);
  await tester.pumpAndSettle();
  if (find.byType(AlbumPage).evaluate().isEmpty) {
    // The library cannot be closed below a page that still reads it.
    await teardownTree(tester);
    fail('$album is shown on another page');
  }
  expect(_playerIn(window), findsOneWidget);
  return actions;
}

Future<void> _press(WidgetTester tester, Finder button) async {
  await tester.tap(button.hitTestable().first);
  await tester.pumpAndSettle();
}

/// Starts select mode with the button of the page, and selects 'Kept Song'.
Future<void> _selectKeptSong(WidgetTester tester) async {
  await _press(tester, buttonNamed('Select'));
  final row = find.byKey(AlbumPage.rowKey('d1'));
  await tester.ensureVisible(row);
  await _press(tester, row);
}

void _placeTests() {
  for (final (window, place) in [
    (phoneWindow, const Rect.fromLTRB(0, 662, 390, 788)),
    (desktopWindow, const Rect.fromLTRB(0, 726, 1280, 800)),
  ]) {
    testWidgets('in select mode the bar of the page stands in the place of the '
        'player, ${window.width} wide', (tester) async {
      final actions = await _open(tester, window: window);
      await _selectKeptSong(tester);

      expect(tester.getRect(_bar), rectMoreOrLessEquals(place, epsilon: 0.1));
      expect(
        find.descendant(of: _bar, matching: find.text('1 selected')),
        findsOneWidget,
      );
      expect(_playerIn(window), findsNothing);
      if (window == phoneWindow) {
        expect(frameTab('Library').hitTestable(), findsOneWidget);
      } else {
        expect(buttonNamed('Now playing'), findsNothing);
      }
      expect(actions.calls, isEmpty);
      await teardownTree(tester);
    });
  }
}

void _leavingTests() {
  for (final (what, leave, calls) in [
    (
      'Cancel',
      (WidgetTester tester) => _press(tester, _inBar('Cancel')),
      <String>[],
    ),
    (
      'an accepted Play',
      (WidgetTester tester) => _press(tester, _inBar('Play')),
      ['play tracks(d1)'],
    ),
    (
      'leaving the page',
      (WidgetTester tester) => _press(tester, buttonNamed('Back')),
      <String>[],
    ),
  ]) {
    testWidgets('$what takes the bar away and brings the player back', (
      tester,
    ) async {
      for (final window in [phoneWindow, desktopWindow]) {
        final actions = await _open(tester, window: window);
        await _selectKeptSong(tester);
        expect(_bar, findsOneWidget);

        await leave(tester);

        expect(_bar, findsNothing);
        expect(_playerIn(window), findsOneWidget);
        expect(actions.calls, calls);
        await teardownTree(tester);
      }
    });
  }
}

void _undoTests() {
  testWidgets('Undo in the toast of Play next takes out what that has added, '
      'also once the page is closed', (tester) async {
    final actions = await _open(tester);
    actions.scopeOutcome = Accepted(
      3,
      addition: PlaysNext(
        PlayNextReceipt(sessionId: 3, itemIds: const [41]),
        title: 'Kept Song',
      ),
    );
    await _selectKeptSong(tester);
    await tester.tap(_inBar('Play next'));
    await drawMotion(tester);
    expect(find.text('“Kept Song” plays next.'), findsOneWidget);

    await tester.tap(buttonNamed('Back').hitTestable());
    await drawMotion(tester);
    expect(find.byType(AlbumPage), findsNothing);
    await _press(tester, buttonNamed('Undo'));

    expect(actions.calls, ['playNext tracks(d1)', 'undoPlayNext 3 41']);
    await teardownTree(tester);
  });
}

void _tabTests() {
  testWidgets('after another tab and back the page has its selection, its '
      'loaded rows and its place as before, and its bar', (tester) async {
    await _seedLongAlbum(tester);
    await _open(tester, album: _long);
    AlbumState state() => scopeOf(tester).read(albumStateProvider(_long));
    final firstRead = state().rows.length;
    expect(firstRead, lessThan(_longCount));

    await _press(tester, buttonNamed('Select'));
    final row = find.byKey(AlbumPage.rowKey(_longId(firstRead + 10)));
    await tester.scrollUntilVisible(
      row,
      400,
      scrollable: find
          .descendant(
            of: find.byType(AlbumPage),
            matching: find.byType(Scrollable),
          )
          .first,
    );
    await tester.pumpAndSettle();
    await _press(tester, row);
    final shown = state();
    final place = tester.getRect(row);
    expect(shown.selected, [_longId(firstRead + 10)]);

    await tapFrameTab(tester, 'Home');
    expect(_bar, findsNothing);
    expect(_playerIn(phoneWindow), findsOneWidget);
    await tapFrameTab(tester, 'Library');

    expect(state().selected, shown.selected);
    expect(state().rows, hasLength(shown.rows.length));
    expect(tester.getRect(row), place);
    expect(
      find.descendant(of: _bar, matching: find.text('1 selected')),
      findsOneWidget,
    );
    await teardownTree(tester);
  });
}

void _sameAlbumTests() {
  testWidgets('Go to album in the menu of a row leaves the one page of the '
      'album on the tab', (tester) async {
    await _open(tester);
    final row = find.byKey(AlbumPage.rowKey('d1'));
    await tester.ensureVisible(row);
    await tester.longPress(row);
    await tester.pumpAndSettle();
    await _press(tester, find.text('Go to album'));

    expect(find.text('Go to album'), findsNothing);
    expect(scopeOf(tester).read(navigationProvider).pages, [
      const OpenAlbum(_kept),
    ]);
    await teardownTree(tester);
  });
}

/// The sign of the Refresh button that can be seen.
OsmlSign _refreshSign(WidgetTester tester) => tester
    .widget<Sign>(
      find
          .descendant(
            of: find.byType(RefreshButton).hitTestable(),
            matching: find.byType(Sign),
          )
          .first,
    )
    .sign;

void _refreshTests() {
  for (final (how, end) in <(String, void Function(Completer<void>))>[
    ('well', (sync) => sync.complete()),
    ('with an error', (sync) => sync.completeError(StateError('no server'))),
  ]) {
    testWidgets('Refresh is busy until the sync has ended $how, also once the '
        'page is scrolled', (tester) async {
      final sync = RecordingTrackSync();
      await _seedLongAlbum(tester);
      await _open(tester, album: _long, sync: sync);
      await tester.ensureVisible(find.byType(RefreshButton).first);
      await tester.pumpAndSettle();
      expect(_refreshSign(tester), OsmlSign.refresh);

      await tester.tap(find.byType(RefreshButton).hitTestable());
      await tester.pumpAndSettle();
      expect(sync.userSyncs, hasLength(1));
      expect(_refreshSign(tester), OsmlSign.pending);

      await tester.drag(find.byType(AlbumPage), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(_refreshSign(tester), OsmlSign.pending);

      end(sync.userSyncs.single);
      await tester.pumpAndSettle();
      expect(_refreshSign(tester), OsmlSign.refresh);
      await teardownTree(tester);
    });
  }
}

Future<void> _seedLongAlbum(WidgetTester tester) => tester.runAsync(
  () => seedLibrary(_stage.harness.db, [
    for (var number = 1; number <= _longCount; number++)
      SeedTrack(
        uuid: _longId(number),
        title: 'Part $number',
        artistId: 1,
        artist: 'Downloaded Artist',
        albumId: 30,
        album: 'Long Album',
        trackNumber: number,
      ),
  ]),
);
