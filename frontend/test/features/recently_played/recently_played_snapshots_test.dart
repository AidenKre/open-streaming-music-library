// When a place of recently played takes a new snapshot, and what of its rows
// stays then.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/run_async_until.dart';
import 'recently_played_harness.dart';

const _tracks = MediaKind.tracks;

typedef _Trigger = (
  String name,
  RecentlyPlayedPlace place,
  void Function(RecentlyPlayedHarness h) act,
);

/// What has a place take new snapshots and keep its place in the list.
final _renewals = <_Trigger>[
  ('coming back to the front', overview, (h) => h.openAndCloseSettings()),
  ('coming back to a page that was not drawn', overview, _hideAndShow),
  (
    'opening it on another tab',
    overview,
    (h) => h.navigation.open(overview.destination, tab: ShellTab.search),
  ),
  ('takeSnapshot', overview, (h) => h.commands(overview).takeSnapshot()),
  ('takeSnapshot', home, (h) => h.commands(home).takeSnapshot()),
  ('coming back to the front', allTracks, (h) => h.openAndCloseSettings()),
];

void _hideAndShow(RecentlyPlayedHarness h) {
  h.navigation.selectTab(ShellTab.search);
  h.leave(overview);
  h.navigation.selectTab(ShellTab.home);
  h.listen(overview);
}

void main() {
  _triggerTests();
  _filterChangeTests();
  _refreshTests();
  _syncLineTests();
  _pagingTests();
  _failedPageTests();
  _keptPlaceTests();
  _expiryTests();
  _lateAnswerTests();
  _sessionTests();
}

void _triggerTests() {
  for (final (name, place, act) in _renewals) {
    test('$name takes one new snapshot of every kind of ${place.runtimeType}, '
        'as opening it does, and no sync', () async {
      final h = await RecentlyPlayedHarness.create();
      final before = await h.open(place);
      expect(h.snapshots.asked, unorderedEquals(snapshotOfEach(place)));

      await h.playLastOnes();
      h.snapshots.asked.clear();
      act(h);
      final after = await h.showsLastOnes(place);
      expect(h.snapshots.asked, unorderedEquals(snapshotOfEach(place)));
      expect(after.listValue, before.listValue);
      expect(h.syncsAsked, 0);
    });
  }
}

void _filterChangeTests() {
  for (final (place, change)
      in <(RecentlyPlayedPlace, void Function(RecentlyPlayedCommands))>[
        (overview, (commands) => commands.pressDownloaded()),
        (home, (commands) => commands.setDownloadedOnly(true)),
      ]) {
    test('another filter takes one new snapshot of every kind of '
        '${place.runtimeType}, shows none of the old rows until then, and '
        'sends it to its top', () async {
      final h = await RecentlyPlayedHarness.create();
      final before = await h.open(place);
      h.snapshots.asked.clear();
      final gate = Completer<void>();
      h.snapshots.captureGate = gate.future;
      change(h.commands(place));
      final waiting = await h.shows(place, (state) => state.isDownloadedOnly);
      expect(waiting.status, const LoadingStatus());
      expect(waiting.lists.expand((list) => list.rows), isEmpty);
      expect(waiting.listValue, isNot(before.listValue));

      gate.complete();
      final after = await h.showsRead(place);
      expect(after.allNames, {
        for (final kind in place.kinds) kind: playedOnDevice[kind],
      });
      expect(after.listValue, waiting.listValue);
      expect(
        h.snapshots.asked,
        unorderedEquals(snapshotOfEach(place, downloadedOnly: true)),
      );
      expect(h.syncsAsked, 0);
    });
  }

  test('the filter a section has already takes no snapshot', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(home);
    h.commands(home).setDownloadedOnly(false);
    // Only this one takes one.
    await h.playLastOnes();
    h.commands(home).takeSnapshot();
    await h.showsLastOnes(home);
    expect(h.snapshots.asked, hasLength(2));
  });
}

void _refreshTests() {
  for (final (name, error) in [
    ('well', null),
    ('with an error', StateError('no server')),
  ]) {
    test('pressRefresh syncs once and takes the snapshots when that has ended '
        '$name', () async {
      final h = await RecentlyPlayedHarness.create();
      final before = await h.open(overview);
      h
        ..holdSync()
        ..commands(overview).pressRefresh()
        ..commands(overview).pressRefresh();
      await h.playLastOnes();
      expect(h.syncsAsked, 1);
      expect(h.snapshots.asked, hasLength(4));

      h
        ..snapshots.asked.clear()
        ..endSync(error);
      final after = await h.showsLastOnes(overview);
      expect(h.snapshots.asked, unorderedEquals(snapshotOfEach(overview)));
      expect(after.listValue, before.listValue);
      expect(h.syncsAsked, 1);

      h
        ..holdSync()
        ..commands(overview).pressRefresh();
      expect(h.syncsAsked, 2);
      h.endSync();
    });
  }
}

void _syncLineTests() {
  test('the rows stay under what is said of the sync', () async {
    final h = await RecentlyPlayedHarness.create();
    final names = (await h.open(home)).allNames;
    for (final line in const [SyncingLine(), SyncFailedLine()]) {
      h.sync.set(TrackSyncState(library: line));
      final state = await h.shows(home, (state) => state.syncLine == line);
      expect(state.allNames, names);
      expect(state.status, const ReadyStatus());
    }
  });

  test('offline no sync can be asked for', () async {
    final h = await RecentlyPlayedHarness.create();
    expect((await h.open(home)).canRefresh, isTrue);
    h.goOffline();
    await h.shows(home, (state) => !state.canRefresh);
    h.commands(home).pressRefresh();
    expect(h.syncsAsked, 0);
  });
}

void _pagingTests() {
  test('a play that arrives while paging moves nothing, and two presses read '
      'one page', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.seedLongHistory();
    final first = await h.open(allTracks);
    final page = first.names(_tracks).length;
    expect(page, lessThan(longNames.length ~/ 2));
    expect(first.names(_tracks), longNames.take(page));
    expect(first.list(_tracks).moreStatus, const LoadingStatus());

    // One that has been read, one that has not, and one never played before.
    for (final uuid in ['s1', RecentlyPlayedHarness.longId(100), 'a4']) {
      await h.playTrack(uuid);
    }
    h.commands(allTracks)
      ..loadMore()
      ..loadMore();
    final second = await h.shows(
      allTracks,
      (state) => state.names(_tracks).length > page,
    );
    expect(second.names(_tracks), longNames.take(2 * page));
    expect(h.snapshots.pageLimits, hasLength(2));

    h.commands(allTracks).loadMore();
    final whole = await h.showsNames(allTracks, _tracks, longNames);
    expect(whole.list(_tracks).moreStatus, const ReadyStatus());
    expect(whole.listValue, first.listValue);
    expect(h.snapshots.asked, hasLength(1));
  });

  test('the page of short sections loads no more rows', () async {
    final h = await RecentlyPlayedHarness.create();
    final state = await h.open(overview);
    final reads = h.snapshots.pageLimits.length;
    h.commands(overview).loadMore();
    await h.rename('a2', 'Yucca');
    final after = await h.shows(
      overview,
      (state) => state.names(_tracks).first == 'Yucca',
    );
    expect(after.names(_tracks).skip(1), state.names(_tracks).skip(1));
    expect(h.snapshots.pageLimits, hasLength(reads));
  });
}

void _failedPageTests() {
  test('a page that cannot be read keeps the rows, and a retry reads that '
      'page', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.seedLongHistory();
    final page = (await h.open(allTracks)).names(_tracks).length;
    h.snapshots.isFailing = (_) => true;
    h.commands(allTracks).loadMore();
    final failed = await h.shows(
      allTracks,
      (state) => state.list(_tracks).moreStatus is ErrorStatus,
    );
    expect(
      failed.list(_tracks).moreStatus,
      const ErrorStatus(
        message: "Couldn't load more of recently played.",
        canRetry: true,
      ),
    );
    expect(failed.list(_tracks).failedUpdate, isNull);
    expect(failed.names(_tracks), longNames.take(page));
    expect(failed.status, const ReadyStatus());

    h.snapshots.isFailing = (_) => false;
    final reads = h.snapshots.pageLimits.length;
    h.commands(allTracks)
      ..loadMore()
      ..retry();
    final read = await h.shows(
      allTracks,
      (state) => state.names(_tracks).length > page,
    );
    expect(read.names(_tracks), longNames.take(2 * page));
    expect(read.list(_tracks).moreStatus, const LoadingStatus());
    expect(h.snapshots.pageLimits, hasLength(reads + 1));
    expect(h.snapshots.asked, hasLength(1));
  });

  test('rows that cannot be renewed say so above them, and also below while '
      'more would follow', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.seedLongHistory();
    await h.open(allTracks);
    h.snapshots.isFailing = (_) => true;
    h.commands(allTracks).takeSnapshot();
    final failed = await h.shows(
      allTracks,
      (state) => state.list(_tracks).failedUpdate != null,
    );
    const update = ErrorStatus(
      message: "Couldn't update recently played.",
      canRetry: true,
    );
    expect(failed.list(_tracks).failedUpdate, update);
    expect(failed.list(_tracks).moreStatus, update);

    h.snapshots.isFailing = (_) => false;
    h.commands(allTracks).retry();
    final read = await h.shows(
      allTracks,
      (state) => state.list(_tracks).failedUpdate == null,
    );
    expect(read.list(_tracks).moreStatus, const LoadingStatus());
  });
}

/// Opens the full list of the tracks, reads two pages of it, and records every
/// state from then on. [renew] then has a new snapshot taken that starts with
/// 'Part 120', and the list then shows [pages] pages of that one.
Future<void> _expectKeepsPlace(
  RecentlyPlayedHarness h,
  void Function() renew, {
  required int pages,
}) async {
  await h.seedLongHistory();
  final page = (await h.open(allTracks)).names(_tracks).length;
  h.commands(allTracks).loadMore();
  final before = await h.showsNames(allTracks, _tracks, [
    ...longNames.take(2 * page),
  ]);
  final states = h.recordStates(allTracks);
  await h.correctPlayOf(RecentlyPlayedHarness.longId(120));
  h.snapshots.asked.clear();
  renew();

  final renewed = ['Part 120', ...longNames.where((n) => n != 'Part 120')];
  await h.showsNames(allTracks, _tracks, [...renewed.take(pages * page)]);
  expect(h.snapshots.asked, snapshotOfEach(allTracks));
  for (final state in states) {
    expect(state.listValue, before.listValue);
    expect(state.status, const ReadyStatus());
    expect(state.names(_tracks).length, greaterThanOrEqualTo(2 * page));
  }
  h.commands(allTracks).loadMore();
  await h.showsNames(allTracks, _tracks, renewed);
}

void _keptPlaceTests() {
  for (final (name, renew) in <(String, void Function(RecentlyPlayedHarness))>[
    ('coming back', (h) => h.openAndCloseSettings()),
    ('takeSnapshot', (h) => h.commands(allTracks).takeSnapshot()),
  ]) {
    test('after $name as many rows are there as before, without a moment of '
        'fewer', () async {
      final h = await RecentlyPlayedHarness.create();
      await _expectKeepsPlace(h, () => renew(h), pages: 2);
    });
  }
}

void _expiryTests() {
  test('when a page has expired a new snapshot is taken with as many rows and '
      'the page asked for, and the list stays where it is', () async {
    final h = await RecentlyPlayedHarness.create();
    await _expectKeepsPlace(
      h,
      () => h.commands(allTracks).loadMore(),
      pages: 3,
    );
    expect(h.syncsAsked, 0);
    expect(h.toasts, isEmpty);
  });
}

void _lateAnswerTests() {
  test('a page of the snapshot before another filter is dropped', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.seedLongHistory();
    await h.open(allTracks);
    final late = Completer<void>();
    h.snapshots.pageGate = late.future;
    h.commands(allTracks).loadMore();
    h.snapshots.pageGate = null;
    h.commands(allTracks).pressDownloaded();
    await h.showsNames(allTracks, _tracks, ['Glow', 'Wren']);

    late.complete();
    await h.rename('s5', 'Glade');
    await h.showsNames(allTracks, _tracks, ['Glade', 'Wren']);
  });

  test('a snapshot with the filter before the shown one is dropped', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(home);
    final late = Completer<void>();
    h.snapshots.captureGate = late.future;
    h.commands(home).setDownloadedOnly(true);
    h.snapshots.captureGate = null;
    h.commands(home).setDownloadedOnly(false);
    await h.showsNames(home, MediaKind.albums, played[MediaKind.albums]!);

    late.complete();
    await turnsUntil(
      () => h.snapshots.taken.length == 3,
      reason: 'the late snapshot',
    );
    // Its rows would be read before the second name is.
    for (final name in ['Opal', 'Onyx']) {
      await h.renameAlbum(6, name);
      await h.showsNames(home, MediaKind.albums, [
        ...['Sand', name, 'Umber', 'Plum', 'Teal', 'Rust'],
      ]);
    }
    expect(h.state(home).isDownloadedOnly, isFalse);
  });
}

void _sessionTests() {
  test('a session that ends while snapshots, a page and a sync are out ends '
      'every list, and their answers go nowhere', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.seedLongHistory();
    await h.open(home);
    await h.open(allTracks);
    final states = <RecentlyPlayedState>[];
    for (final place in const [home, allTracks]) {
      h.container.listen(
        recentlyPlayedStateProvider(place),
        (_, state) => states.add(state),
      );
    }
    final late = Completer<void>();
    h.snapshots
      ..captureGate = late.future
      ..pageGate = late.future;
    h
      ..holdSync()
      ..commands(allTracks).loadMore()
      ..commands(home).takeSnapshot()
      ..commands(home).pressRefresh();
    await h.container.pump();
    states.clear();

    h.container.dispose();
    late.complete();
    h.endSync();
    await h.rename('a2', 'Yucca');
    expect(states, isEmpty);
    expect(h.snapshots.asked, hasLength(3));
  });
}
