// What a sync of the listening history, or of the library, brings to the lists
// of recently played.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/last_syncs.dart';

import 'recently_played_harness.dart';

const _albums = MediaKind.albums;
const _tracks = MediaKind.tracks;
const _unsynced = EmptyStatus(
  message: 'Your listening history has not synced to this device yet.',
);

void main() {
  _firstHistoryTests();
  _unsyncedTests();
  _unreadSnapshotTests();
  _unknownSyncTests();
  _laterSyncTests();
  _homeSyncTests();
  _refreshTests();
}

void _firstHistoryTests() {
  for (final (place, kind, count) in const [
    (home, _albums, 6),
    (overview, _tracks, 8),
    (allTracks, _tracks, 10),
  ]) {
    test('the first history shows in ${place.runtimeType} without a '
        'press', () async {
      final h = await RecentlyPlayedHarness.create(hasHistory: false);
      expect((await h.open(place)).status, isA<EmptyStatus>());
      await h.seedHistory();
      await h.endsWell(SyncJob.history);
      final state = await h.shows(
        place,
        (state) => state.lists.every((list) => list.rows.isNotEmpty),
      );
      expect(state.names(kind), played[kind]!.take(count));
    });
  }

  test('a list that was opened amid the first history has the newest plays '
      'once that has ended', () async {
    final h = await RecentlyPlayedHarness.create(hasHistory: false);
    // That no sync has ended is known before the list is opened.
    await h.container.read(lastSyncsProvider.future);
    // The server sends the oldest first.
    await h.seedLongHistory();
    final early = await h.open(allTracks);
    expect(early.names(_tracks).first, 'Part 0');
    await h.seedHistory();
    await h.endsWell(SyncJob.history);
    final state = await h.shows(
      allTracks,
      (state) => state.names(_tracks).first == 'Yarrow',
    );
    expect(state.listValue, early.listValue);
  });

  test('albums that were played show once the first library sync has ended, '
      'also after the history', () async {
    final h = await RecentlyPlayedHarness.create(hasSyncedLibrary: false);
    expect((await h.open(home)).status, isA<EmptyStatus>());
    await h.endsWell(SyncJob.history);
    expect((await h.showsRead(home)).status, isA<EmptyStatus>());
    await h.endsWell(SyncJob.library);
    await h.showsNames(home, _albums, played[_albums]!);
  });

  test('a section that was not drawn at the first end of the history has it '
      'when it is drawn again, also after the second end', () async {
    final h = await RecentlyPlayedHarness.create(hasHistory: false);
    await h.playLastOnes();
    await h.open(home);
    await h.showsNames(home, _albums, ['Rust']);
    // The answer that no sync is known to have ended.
    await h.container.read(lastSyncsProvider.future);
    await h.container.pump();
    h.leave(home);
    await h.seedHistory();
    await h.endsWell(SyncJob.history);
    await h.endsWell(SyncJob.history);
    h.listen(home);
    await h.showsNames(home, _albums, [
      'Rust',
      ...played[_albums]!.where((name) => name != 'Rust'),
    ]);
  });
}

void _unsyncedTests() {
  for (final (first, second) in const [
    (SyncJob.history, SyncJob.library),
    (SyncJob.library, SyncJob.history),
  ]) {
    test('lists without rows say that the history has not synced, with the '
        'filter too, until the ${second.name} sync has ended after the '
        '${first.name} sync', () async {
      final h = await RecentlyPlayedHarness.create(hasHistory: false);
      final opened = await h.open(overview);
      expect(
        {opened.status, for (final list in opened.lists) list.status},
        {_unsynced},
      );
      h.commands(overview).pressDownloaded();
      await h.shows(
        overview,
        (state) => state.isDownloadedOnly && state.status == _unsynced,
      );

      await h.endsWell(first);
      expect((await h.showsRead(overview)).status, _unsynced);
      await h.endsWell(second);
      const none = EmptyStatus(message: 'No downloaded recents');
      await h.shows(overview, (state) => state.status == none);
    });
  }
}

void _unreadSnapshotTests() {
  test('a list without rows says that the history has not synced until the '
      'snapshot taken after the syncs is read', () async {
    final h = await RecentlyPlayedHarness.create(hasHistory: false);
    await h.open(overview);
    await h.endsWell(SyncJob.library);
    await h.seedHistory();
    final capture = Completer<void>();
    h.snapshots.captureGate = capture.future;
    await h.endsWell(SyncJob.history);
    await pumpEventQueue();
    expect(h.state(overview).status, _unsynced);
    capture.complete();
    await h.showsNames(overview, _albums, [...played[_albums]!.take(5)]);
  });
}

void _unknownSyncTests() {
  test('a list without rows is loading while it is not known which syncs have '
      'ended', () async {
    final gate = Completer<void>();
    final h = await RecentlyPlayedHarness.create(
      hasHistory: false,
      syncTimesGate: gate.future,
    );
    h.listen(home);
    final read = await h.shows(
      home,
      (state) => state.list(_albums).moreStatus == const ReadyStatus(),
    );
    expect(read.status, const LoadingStatus());
    gate.complete();
    await h.shows(home, (state) => state.status == _unsynced);
  });
}

void _homeSyncTests() {
  test("Home's section with rows takes the newer listens of a later history "
      'sync, and an open page keeps its rows', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.endsBothSyncs();
    const page = RecentlyPlayedFullList(_albums);
    await h.open(home);
    await h.open(page);
    await h.showsNames(home, _albums, played[_albums]!);
    await h.playLastOnes();
    final asked = h.snapshots.asked.length;
    await h.endsWell(SyncJob.history);
    await h.showsNames(home, _albums, const [
      ...['Rust', 'Sand', 'Olive', 'Umber', 'Plum', 'Teal'],
    ]);
    expect(h.snapshots.asked, hasLength(asked + 1));
    expect(h.state(page).names(_albums), played[_albums]);
  });
}

void _laterSyncTests() {
  test('after the first syncs a later one fills a place without any rows, and '
      'moves none of one that has some', () async {
    final h = await RecentlyPlayedHarness.create(hasHistory: false);
    await h.open(overview);
    await h.endsWell(SyncJob.history);
    await h.endsWell(SyncJob.library);
    await h.playTrack('a4');
    await h.endsWell(SyncJob.history);
    final state = await h.showsNames(overview, _tracks, ['Vine']);
    expect(state.names(_albums), isEmpty);

    final asked = h.snapshots.asked.length;
    await h.playTrack('a1');
    await h.endsWell(SyncJob.history);
    await h.endsWell(SyncJob.library);
    expect(h.snapshots.asked, hasLength(asked));
    expect(h.state(overview).names(_tracks), ['Vine']);
  });
}

void _refreshTests() {
  for (final (name, error) in [
    ('well', null),
    ('with an error', StateError('no server')),
  ]) {
    test('Refresh after a library sync that ended $name waits for the history '
        'too, and shows what that brought', () async {
      final h = await RecentlyPlayedHarness.create();
      await h.open(overview);
      final history = Completer<void>();
      h
        ..historyGate = history.future
        ..commands(overview).pressRefresh()
        ..endSync(error);
      await pumpEventQueue();
      h.commands(overview).pressRefresh();
      await h.playLastOnes();
      expect((h.syncsAsked, h.historyPasses), (1, 1));
      expect(h.snapshots.asked, hasLength(4));

      history.complete();
      await h.showsLastOnes(overview);
      expect((h.syncsAsked, h.historyPasses), (1, 1));
    });
  }

  test('Refresh asks for the history at once, also while a sync of it that '
      'failed waits for its next try', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(home);
    h.historyEnd = const PassFailed(BackoffReason.transient);
    h
      ..commands(home).pressRefresh()
      ..endSync();
    await h.playLastOnes();
    await pumpEventQueue();
    expect((h.syncsAsked, h.historyPasses), (1, 1));

    h.commands(home).pressRefresh();
    await pumpEventQueue();
    expect((h.syncsAsked, h.historyPasses), (2, 2));
    h.endSync();
    await h.showsLastOnes(home);
  });
}
