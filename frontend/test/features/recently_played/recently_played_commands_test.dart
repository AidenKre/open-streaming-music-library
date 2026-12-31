// What the commands of recently played start and open.
import 'dart:async';
import 'dart:ui' show Rect;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/item_menu/item_menu_viewmodel.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/playback/playback_requests.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';

import 'recently_played_harness.dart';

const _pageOrder = [
  MediaKind.artists,
  MediaKind.albums,
  MediaKind.singles,
  MediaKind.tracks,
];

void main() {
  _playTests();
  _expiredPlayTests();
  _playOffTests();
  _keptPlayTests();
  _tapTests();
  _seeAllTests();
  _menuTests();
  _filteredMenuTests();
  _rowActionTests();
  _busyTests();
}

void _playTests() {
  test('Play and Shuffle on the page take the four lists in page order, as the '
      'page shows them, and read no rows', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    await h.shows(overview, (state) => state.canPlay);
    final shown = [for (final kind in _pageOrder) h.lastSnapshot(kind)];
    final reads = h.snapshots.pageLimits.length;
    await h.run(overview, (commands) => commands.pressPlay());
    expect(h.startedSnapshots, shown);
    expect(h.snapshots.pageLimits, hasLength(reads));

    // The next snapshots are not there yet, so the page shows the old ones.
    final gate = Completer<void>();
    h.snapshots.captureGate = gate.future;
    h.commands(overview).takeSnapshot();
    await h.run(overview, (commands) => commands.pressShuffle());
    expect(h.startedSnapshots, shown);
    expect(h.actions.calls, ['playList', 'shuffleList']);

    await h.playLastOnes();
    gate.complete();
    await h.showsLastOnes(overview);
    await h.shows(overview, (state) => state.canPlay);
    await h.run(overview, (commands) => commands.pressPlay());
    expect(h.startedSnapshots, [
      for (final kind in _pageOrder) h.lastSnapshot(kind),
    ]);
    expect(h.startedSnapshots, isNot(shown));
  });

  test('on a full list they take that list alone, with its filter', () async {
    final h = await RecentlyPlayedHarness.create();
    const singles = RecentlyPlayedFullList(
      MediaKind.singles,
      downloadedOnly: true,
    );
    await h.open(singles);
    await h.shows(singles, (state) => state.canPlay);
    await h.run(singles, (commands) => commands.pressPlay());
    await h.run(singles, (commands) => commands.pressShuffle());
    expect(h.startedSnapshots.single.filterKey, (
      downloadedOnly: true,
      kind: MediaKind.singles,
    ));
    expect(h.actions.lists.first, h.actions.lists.last);
    expect(h.actions.calls, ['playList', 'shuffleList']);
  });

  test('a section has neither', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(home);
    await h.showsPlayable(home);
    h.commands(home)
      ..pressPlay()
      ..pressShuffle();
    await h.run(home, (c) => c.pressRowAction(.albums, '3', .playNext));
    expect(h.state(home).canPlay, isFalse);
    expect(h.actions.calls, ['playNext album(3,3)']);
  });
}

void _expiredPlayTests() {
  test('when a snapshot has expired by then Play starts nothing, says so once '
      'however often it is pressed, and takes new ones', () async {
    final h = await RecentlyPlayedHarness.create();
    final before = await h.open(overview);
    await h.shows(overview, (state) => state.canPlay);
    await h.playLastOnes();
    h.snapshots.asked.clear();
    final gate = Completer<void>();
    h.actions
      ..startGate = gate.future
      ..scopeOutcome = const RejectedExpiredSnapshot();
    h.commands(overview)
      ..pressPlay()
      ..pressPlay()
      ..pressShuffle();
    gate.complete();
    final after = await h.showsLastOnes(overview);
    expect(h.actions.calls, ['playList']);
    expect(h.toasts, ['This list was out of date. Try again.']);
    expect(h.snapshots.asked, unorderedEquals(snapshotOfEach(overview)));
    expect(after.listValue, before.listValue);
  });

  test('Play and Shuffle do nothing more until the new snapshots of all kinds '
      'are shown', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    await h.shows(overview, (state) => state.canPlay);
    await h.playLastOnes();
    h.snapshots.asked.clear();
    final gate = Completer<void>();
    h.snapshots
      ..captureGate = gate.future
      ..isFailing = (key) => (key as RecentsFilterKey).kind == .albums;
    h.actions.scopeOutcome = const RejectedExpiredSnapshot();
    await h.run(overview, (commands) => commands.pressPlay());
    void pressBoth() => h.commands(overview)
      ..pressPlay()
      ..pressShuffle();
    pressBoth();

    // All but the albums are new.
    gate.complete();
    await h.shows(
      overview,
      (state) =>
          state.list(.albums).moreStatus is ErrorStatus &&
          state.names(.artists).first == 'Echo' &&
          state.names(.singles).first == 'Hail' &&
          state.names(.tracks).first == 'Hail',
    );
    expect(h.state(overview).canPlay, isTrue);
    pressBoth();
    expect(h.actions.calls, ['playList']);
    expect(h.toasts, ['This list was out of date. Try again.']);
    expect(h.snapshots.asked, unorderedEquals(snapshotOfEach(overview)));

    h.snapshots.isFailing = (_) => false;
    h.commands(overview).retry();
    await h.showsLastOnes(overview);
    h.actions.scopeOutcome = const RejectedEmpty();
    await h.run(overview, (commands) => commands.pressShuffle());
    expect(h.startedSnapshots, [
      for (final kind in _pageOrder) h.lastSnapshot(kind),
    ]);
  });

  test('another refusal is told and takes no new snapshot', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(allTracks);
    await h.shows(allTracks, (state) => state.canPlay);
    h.actions.scopeOutcome = const RejectedEmpty();
    await h.run(allTracks, (commands) => commands.pressPlay());
    expect(h.toasts, ['Nothing to play here right now.']);
    expect(h.snapshots.asked, hasLength(1));
  });
}

void _playOffTests() {
  test('offline with nothing on the device both are off with the reason, until '
      'something of the list is there', () async {
    final h = await RecentlyPlayedHarness.create(onDevice: const {});
    await h.open(overview);
    await h.shows(overview, (state) => state.canPlay);
    h.goOffline();
    final off = await h.shows(overview, (state) => state.playOffReason != null);
    expect(
      (off.canPlay, off.playOffReason),
      (false, 'Nothing here plays offline.'),
    );
    h.commands(overview)
      ..pressPlay()
      ..pressShuffle();
    expect(h.actions.calls, isEmpty);

    await h.finishDownload('a2');
    h.commands(overview).takeSnapshot();
    final on = await h.shows(overview, (state) => state.canPlay);
    expect(on.playOffReason, isNull);
  });

  test('while the server gives nothing the reason is another one', () async {
    final h = await RecentlyPlayedHarness.create(onDevice: const {});
    await h.open(allTracks);
    h.isServerBlocked = true;
    final off = await h.shows(allTracks, (s) => s.playOffReason != null);
    expect(off.canPlay, isFalse);
    expect(off.playOffReason, isNot('Nothing here plays offline.'));
    expect(off.isDownloadedOnly, isFalse);
  });
}

void _keptPlayTests() {
  test(
    'Play stays on when the page comes back and takes new snapshots',
    () async {
      final h = await RecentlyPlayedHarness.create();
      await h.open(overview);
      await h.shows(overview, (state) => state.canPlay);
      final states = h.recordStates(overview);
      await h.playLastOnes();
      h.openAndCloseSettings();
      await h.showsLastOnes(overview);
      await h.knowsWhatPlays(overview);
      expect(states, isNotEmpty);
      expect([for (final state in states) state.canPlay], everyElement(isTrue));
    },
  );

  test(
    'with another filter Play is off until it is known what plays',
    () async {
      final h = await RecentlyPlayedHarness.create(onDevice: const {});
      await h.open(overview);
      await h.shows(overview, (state) => state.canPlay);
      final states = h.recordStates(overview);
      h.commands(overview).pressDownloaded();
      await h.shows(overview, (state) => state.isDownloadedOnly);
      await h.showsRead(overview);
      await h.knowsWhatPlays(overview);
      final filtered = states.where((state) => state.isDownloadedOnly);
      expect([for (final s in filtered) s.canPlay], everyElement(isFalse));

      states.clear();
      h.commands(overview).pressDownloaded();
      await h.shows(overview, (state) => state.canPlay);
      expect(states.last.isDownloadedOnly, isFalse);
    },
  );
}

void _tapTests() {
  test('a tap opens the artist or album, or plays the one track or single; one '
      'on a row that is not shown does nothing', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    await h.showsPlayable(overview);
    // The last three are played too, but have no room in their section.
    h.commands(overview)
      ..tapRow(.artists, '2')
      ..tapRow(.albums, '2')
      ..tapRow(.artists, '3')
      ..tapRow(.albums, '4')
      ..tapRow(.singles, 's4');
    await h.run(overview, (commands) => commands.tapRow(.tracks, 'a2'));
    await h.run(overview, (commands) => commands.tapRow(.singles, 's5'));
    expect(h.destinations, const [
      OpenArtist(ArtistScope(artistId: 2)),
      OpenAlbum(AlbumScope(artistId: 2, albumId: 2)),
    ]);
    expect(h.actions.calls, [
      'playFromList a2 @0 recents',
      'playFromList s5 @0 recents',
    ]);
  });

  test('offline a track that is not on the device does not play', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(allTracks);
    h.goOffline();
    await h.shows(allTracks, (state) => state.isDownloadedOnly);
    h.commands(allTracks).pressDownloaded();
    await h.showsNames(allTracks, .tracks, played[MediaKind.tracks]!);
    h.commands(allTracks)
      ..tapRow(.tracks, 'a2')
      ..pressRowAction(.tracks, 'a2', .playNext);
    await h.run(allTracks, (commands) => commands.tapRow(.tracks, 's5'));
    expect(h.actions.calls, ['playFromList s5 @0 recents']);
  });
}

void _seeAllTests() {
  for (final isOn in [false, true]) {
    test('See all carries the filter of its place when that is '
        '${isOn ? 'on' : 'off'}', () async {
      final h = await RecentlyPlayedHarness.create();
      final page = RecentlyPlayedOverview(downloadedOnly: isOn);
      await h.open(page);
      await h.open(home);
      h.commands(home).setDownloadedOnly(isOn);
      await h.shows(home, (state) => state.isDownloadedOnly == isOn);
      _pageOrder.forEach(h.commands(page).pressSeeAll);
      _pageOrder.forEach(h.commands(home).pressSeeAll);
      expect(h.destinations, [
        for (final kind in _pageOrder)
          OpenSeeAll(RecentlyPlayedSeeAll(kind), downloadedOnly: isOn),
        OpenRecentlyPlayed(downloadedOnly: isOn),
      ]);
    });
  }

  test(
    'a filter that only being offline turned on does not go along',
    () async {
      final h = await RecentlyPlayedHarness.create();
      await h.open(overview);
      h.goOffline();
      await h.shows(overview, (state) => state.isDownloadedOnly);
      h.commands(overview).pressSeeAll(.albums);
      expect(h.destinations, const [OpenSeeAll(RecentlyPlayedSeeAll(.albums))]);
    },
  );

  test('a filter that was changed since goes along, and a full list has no See '
      'all', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(allTracks);
    await h.open(overview);
    h.commands(allTracks).pressSeeAll(.tracks);
    h.commands(overview)
      ..pressDownloaded()
      ..pressSeeAll(.singles);
    expect(h.destinations, const [
      OpenSeeAll(RecentlyPlayedSeeAll(.singles), downloadedOnly: true),
    ]);
  });
}

void _menuTests() {
  test('a long press, a right click and More open the menu of the row of that '
      'list where it was pressed, and Settings its page', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    Rect at(double top) => Rect.fromLTWH(8, top, 300, 44);
    h.commands(overview)
      ..longPressRow(.artists, '2', at(100))
      ..rightClickRow(.albums, '2', at(200))
      ..pressRowMore(.singles, 's5', at(300))
      ..pressRowMore(.artists, '3', at(350))
      ..pressSettings();
    expect(h.destinations, [
      OpenItemMenu(const LibraryItemSubject(ArtistScope(artistId: 2)), at(100)),
      OpenItemMenu(
        const LibraryItemSubject(AlbumScope(artistId: 2, albumId: 2)),
        at(200),
      ),
      OpenItemMenu(LibraryItemSubject(await h.track('s5')), at(300)),
      const OpenSettings(),
    ]);
    expect(h.actions.calls, isEmpty);
  });
}

void _rowActionTests() {
  test(
    'a row can be played next or added to the queue, with the filter on only '
    'what is on the device; every other action does nothing',
    () async {
      final h = await RecentlyPlayedHarness.create();
      await h.open(overview);
      await h.showsPlayable(overview);
      final offered = [for (final action in hoverActions) action.kind];
      for (final kind in ItemActionKind.values) {
        if (offered.contains(kind)) continue;
        h.commands(overview).pressRowAction(.tracks, 'a2', kind);
      }
      await h.run(overview, (c) => c.pressRowAction(.artists, '2', .playNext));
      await h.run(overview, (c) => c.pressRowAction(.albums, '2', .addToQueue));
      await h.run(overview, (c) => c.pressRowAction(.tracks, 'a2', .playNext));

      h.commands(overview).pressDownloaded();
      await h.showsNames(
        overview,
        .artists,
        playedOnDevice[MediaKind.artists]!,
      );
      await h.run(
        overview,
        (c) => c.pressRowAction(.artists, '6', .addToQueue),
      );
      expect(h.actions.calls, [
        'playNext artist(2)',
        'addToQueue album(2,2)',
        'playNext track(a2)',
        'addToQueue artist(6) downloaded',
      ]);
    },
  );
}

void _busyTests() {
  test('while a start is out the page is busy and only a tap starts another, '
      'also after new rows, and a failed one is told', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    await h.shows(overview, (state) => state.canPlay);
    final gate = Completer<void>();
    h.actions.startGate = gate.future;
    h.commands(overview).tapRow(.tracks, 'a2');
    await h.shows(overview, (state) => state.isBusy);

    await h.playLastOnes();
    h.commands(overview).takeSnapshot();
    expect((await h.showsLastOnes(overview)).isBusy, isTrue);
    await h.shows(overview, (state) => state.canPlay);
    h.commands(overview)
      ..pressPlay()
      ..pressRowAction(.albums, '3', .playNext)
      ..tapRow(.singles, 's2');
    expect(h.actions.calls, [
      'playFromList a2 @0 recents',
      'playFromList s2 @0 recents',
    ]);

    gate.completeError(StateError('no queue'));
    await h.shows(overview, (state) => !state.isBusy);
    expect(h.toasts, List.filled(2, "Couldn't start playback."));
  });
}

void _filteredMenuTests() {
  test('the menu of a row takes only what is on the device while the filter is '
      'on', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    h.commands(overview).pressDownloaded();
    await h.showsNames(overview, .artists, playedOnDevice[MediaKind.artists]!);
    h.commands(overview).pressRowMore(.artists, '6', .zero);
    const artist = ArtistScope(artistId: 6);
    expect(h.destinations, const [
      OpenItemMenu(LibraryItemSubject(artist, downloadedOnly: true), .zero),
    ]);
  });
}
