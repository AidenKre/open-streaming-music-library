import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/recently_added/recently_added_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/services/track_sync.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/held_timers.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'recently_added_harness.dart';

const _loadFailed = ErrorStatus(
  message: "Couldn't load your library.",
  canRetry: true,
);
const _rowsFailed = ErrorStatus(
  message: "Couldn't load more of your library.",
  canRetry: true,
);

/// Every tab in its first order.
const _newest = {
  MediaKind.artists: ['Ann', 'Cy', 'Flo', 'Di', 'Bo', 'Eli'],
  MediaKind.albums: ['Cove', 'Bark', 'Dune', 'Elm', 'Air', 'Fern'],
  MediaKind.singles: ['Fog', 'Breeze', 'Ash', 'Kelp', 'Jade'],
  MediaKind.tracks: [
    ...['Hail', 'Gust', 'Fog', 'Ember', 'Dew', 'Cloud'],
    ...['Breeze', 'Ash', 'Ivy', 'Kelp', 'Jade', 'Loam'],
  ],
};

const _overview = {
  MediaKind.artists: ['Ann', 'Cy', 'Flo', 'Di', 'Bo'],
  MediaKind.albums: ['Cove', 'Bark', 'Dune', 'Elm', 'Air'],
  MediaKind.singles: ['Fog', 'Breeze', 'Ash', 'Kelp'],
  MediaKind.tracks: [
    ...['Hail', 'Gust', 'Fog', 'Ember', 'Dew', 'Cloud'],
    ...['Breeze', 'Ash'],
  ],
};

/// What is on the device: 'Ember', 'Jade' and 'Loam'.
const _downloaded = {
  MediaKind.artists: ['Ann', 'Cy', 'Di'],
  MediaKind.albums: ['Cove', 'Dune'],
  MediaKind.singles: ['Jade'],
  MediaKind.tracks: ['Ember', 'Jade', 'Loam'],
};

void main() {
  _overviewTests();
  _sectionSeeAllTests();
  _rowTests();
  _dayTests();
  _sortTests();
  _countTests();
  _pagingTests();
  _tooEarlyTests();
  _liveTests();
  _filterTests();
  _emptyTests();
  _firstSyncTests();
  _failureTests();
  _lateAnswerTests();
  _syncTests();
}

void _overviewTests() {
  test('All has the first rows of each kind, the newest first, and See all '
      'shows the whole list of that kind', () async {
    final h = await RecentlyAddedHarness.create();
    final all = await h.open();
    expect(all.tab, isNull);
    expect(all.namesByKind, _overview);
    expect(all.namesByKind.keys, MediaKind.values);
    expect(all.moreStatus, const ReadyStatus());

    for (final kind in MediaKind.values) {
      h.commands().pressSeeAll(kind);
      final list = await h.shows((state) => state.tab == kind && state.isRead);
      expect(list.names, _newest[kind], reason: kind.name);
      expect((await h.show(null)).namesByKind, _overview);
    }
    expect(h.destinations, isEmpty);
  });

  test("Home's section has the first tracks and no other tab, order or "
      'page of rows', () async {
    final h = await RecentlyAddedHarness.create();
    final section = await h.open(homeSection);
    expect(section.namesByKind, {
      MediaKind.tracks: _overview[MediaKind.tracks],
    });
    expect(section.moreStatus, const ReadyStatus());
    expect(section.count, 12);
    final reads = h.reads.listReads;
    h.commands(homeSection)
      ..pressTab(MediaKind.albums)
      ..pressSeeAll(MediaKind.artists)
      ..chooseSort(LibrarySort.title)
      ..pressDownloaded()
      ..loadMore();
    await h.container.pump();
    expect(h.state(homeSection), section);
    expect(h.reads.listReads, reads);
  });
}

void _sectionSeeAllTests() {
  for (final isOn in [false, true]) {
    test("See all of Home's section opens Recently added with its Downloaded "
        'filter ${isOn ? 'on' : 'off'}', () async {
      final h = await RecentlyAddedHarness.create();
      await h.open(homeSection);
      h.commands(homeSection).setDownloadedOnly(isOn);
      await h.shows(
        (state) => state.isDownloadedOnly == isOn,
        page: homeSection,
      );
      h.commands(homeSection).pressSeeAll(MediaKind.tracks);
      expect(h.destinations, [OpenRecentlyAdded(downloadedOnly: isOn)]);
    });
  }
}

void _rowTests() {
  test('a row says when it was added; an artist and an album go by their '
      'newest track, and an album has the number of its tracks', () async {
    final h = await RecentlyAddedHarness.create();
    final state = await h.open();
    for (final (kind, name, added) in const [
      (MediaKind.artists, 'Ann', 'Added today'),
      (MediaKind.albums, 'Cove', 'Added today'),
      (MediaKind.albums, 'Bark', 'Added last week'),
      (MediaKind.singles, 'Fog', 'Added 2 weeks ago'),
      (MediaKind.tracks, 'Ember', 'Added 3 weeks ago'),
    ]) {
      expect(state.row(kind, name).added, added, reason: name);
    }
    int? tracksOf(String album) =>
        (state.row(MediaKind.albums, album).row as LibraryAlbumRow)
            .savedCounts
            ?.total;
    expect((tracksOf('Cove'), tracksOf('Bark')), (2, 1));
  });

  test('the current track marks its rows, its artist and its album, and not '
      'the artist or album with the id of the other', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    h.player.report(
      AudioState(
        playback: PlaybackSlice(
          // Of the artist 4 and the album 3; Cove is 4 and Eli is 3.
          currentTrack: (await h.track('w1')).track,
          status: PlayerStatus.paused,
        ),
      ),
    );
    final playing = await h.shows(
      (state) => state.row(MediaKind.tracks, 'Ember').row.isPlaying,
    );
    expect(
      {
        for (final MapEntry(key: kind, value: names)
            in playing.namesByKind.entries)
          kind: [
            for (final name in names)
              if (playing.row(kind, name).row.isPlaying) name,
          ],
      },
      {
        MediaKind.artists: ['Di'],
        MediaKind.albums: ['Dune'],
        MediaKind.singles: isEmpty,
        MediaKind.tracks: ['Ember'],
      },
    );
  });
}

void _dayTests() {
  final timers = HeldTimers(FakeClock());
  test(
    'the words follow the day while the page stays in front, and at once when '
    'the app comes back',
    timers.during(() async {
      final h = await RecentlyAddedHarness.create(clock: timers.clock);
      String added(RecentlyAddedPageKey? page) =>
          h.state(page).row(MediaKind.tracks, 'Hail').added;
      for (final page in [allPage, homeSection]) {
        await h.open(page);
        expect(added(page), 'Added today');
      }

      await timers.elapse(const Duration(days: 1));
      await h.container.pump();
      expect(added(allPage), 'Added yesterday');
      expect(added(homeSection), 'Added yesterday');

      h.clock.advance(const Duration(days: 9));
      h.leaveAppAndReturn();
      await h.container.pump();
      expect(added(allPage), 'Added last week');
      expect(added(homeSection), 'Added last week');
    }),
  );
}

const _added = (sort: LibrarySort.dateAdded, label: 'Date added');
const _titled = [
  (sort: LibrarySort.title, label: 'Title'),
  (sort: LibrarySort.artist, label: 'Artist'),
  (sort: LibrarySort.year, label: 'Year'),
];

void _sortTests() {
  for (final (kind, offered, orders) in const [
    (
      MediaKind.artists,
      [_added, (sort: LibrarySort.title, label: 'Name A–Z')],
      {
        LibrarySort.title: ['Ann', 'Bo', 'Cy', 'Di', 'Eli', 'Flo'],
      },
    ),
    (
      MediaKind.albums,
      [
        _added,
        (sort: LibrarySort.title, label: 'Album title'),
        (sort: LibrarySort.artist, label: 'Artist'),
        (sort: LibrarySort.year, label: 'Year'),
      ],
      {
        LibrarySort.title: ['Air', 'Bark', 'Cove', 'Dune', 'Elm', 'Fern'],
        LibrarySort.artist: ['Cove', 'Fern', 'Elm', 'Bark', 'Dune', 'Air'],
        LibrarySort.year: ['Fern', 'Bark', 'Elm', 'Dune', 'Air', 'Cove'],
      },
    ),
    (
      MediaKind.singles,
      [_added, ..._titled],
      {
        LibrarySort.title: ['Ash', 'Breeze', 'Fog', 'Jade', 'Kelp'],
        LibrarySort.artist: ['Breeze', 'Jade', 'Ash', 'Fog', 'Kelp'],
        LibrarySort.year: ['Kelp', 'Jade', 'Ash', 'Breeze', 'Fog'],
      },
    ),
    (
      MediaKind.tracks,
      [_added, ..._titled],
      {
        LibrarySort.title: [
          ...['Ash', 'Breeze', 'Cloud', 'Dew', 'Ember', 'Fog'],
          ...['Gust', 'Hail', 'Ivy', 'Jade', 'Kelp', 'Loam'],
        ],
        LibrarySort.artist: [
          ...['Hail', 'Ivy', 'Loam', 'Breeze', 'Dew', 'Gust'],
          ...['Jade', 'Ember', 'Cloud', 'Ash', 'Fog', 'Kelp'],
        ],
        LibrarySort.year: [
          ...['Kelp', 'Jade', 'Ivy', 'Gust', 'Dew', 'Ember'],
          ...['Ash', 'Cloud', 'Breeze', 'Fog', 'Hail', 'Loam'],
        ],
      },
    ),
  ]) {
    test('the ${kind.name} start with the newest, have each order they offer '
        'and take no other', () async {
      final h = await RecentlyAddedHarness.create();
      final page = pageOn(kind);
      final first = await h.open(page);
      expect(first.list.sorts, offered);
      expect(first.list.sort, LibrarySort.dateAdded);
      expect(first.names, _newest[kind]);

      for (final MapEntry(key: sort, value: names) in orders.entries) {
        h.commands(page).chooseSort(sort);
        final state = await h.showsRows(names, page: page);
        expect(state.list.sort, sort);
      }
      final last = h.state(page).list.sort;
      final sorts = {for (final option in offered) option.sort};
      LibrarySort.values
          .where((sort) => !sorts.contains(sort))
          .forEach(h.commands(page).chooseSort);
      await h.container.pump();
      expect(h.state(page).list.sort, last);
    });
  }

  test('an order stays with its tab, and All is always the newest '
      'first', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    h.commands().chooseSort(LibrarySort.title);
    await h.show(MediaKind.albums);
    h.commands().chooseSort(LibrarySort.title);
    await h.showsRows(['Air', 'Bark', 'Cove', 'Dune', 'Elm', 'Fern']);

    final tracks = await h.show(MediaKind.tracks);
    expect(tracks.names, _newest[MediaKind.tracks]);
    expect((await h.show(null)).namesByKind, _overview);
    final albums = await h.show(MediaKind.albums);
    expect(albums.list.sort, LibrarySort.title);
  });
}

void _countTests() {
  test('the number is that of the whole list, on All that of the albums, and '
      'unknown until it was read', () async {
    final h = await RecentlyAddedHarness.create(hasMany: true);
    final answer = Completer<void>();
    h.reads.countsGate = answer.future;
    h.listen();
    final waiting = await h.shows((state) => state.names.isNotEmpty);
    expect(waiting.count, isNull);
    answer.complete();
    expect((await h.open()).count, 7);

    for (final (tab, count) in [
      (MediaKind.artists, 7),
      (MediaKind.albums, 7),
      (MediaKind.singles, 5),
      (MediaKind.tracks, 12 + manyCount),
    ]) {
      expect((await h.show(tab)).count, count, reason: tab.name);
    }
    expect(h.state().names.length, lessThan(manyCount));
  });
}

void _pagingTests() {
  test(
    'a track that comes while the page is open stands first by itself, and '
    'with more rows none is repeated or missing',
    withoutShortWaits(() async {
      final h = await RecentlyAddedHarness.create(hasMany: true);
      final page = pageOn(MediaKind.tracks);
      final first = await h.open(page);
      final size = first.names.length;
      expect(first.moreStatus, const LoadingStatus());
      final whole = [
        ..._newest[MediaKind.tracks]!,
        for (var n = 1; n <= manyCount; n++) 'Take ${'$n'.padLeft(3, '0')}',
      ];
      expect(first.names, whole.take(size));

      for (var added = 1; h.state(page).moreStatus is! ReadyStatus; added++) {
        final before = h.state(page).names.length;
        // One comes while the longer list is asked for.
        h.commands(page).loadMore();
        await h.add(
          'new-$added',
          // Of one time and album, so the later one goes first by its title.
          title: 'Added ${9 - added}',
          artistId: 7,
          albumId: 4,
        );
        whole.insert(0, 'Added ${9 - added}');
        await h.shows(
          (state) =>
              state.names.first == whole.first && state.names.length > before,
          page: page,
        );
        final names = h.state(page).names;
        expect(names, whole.take(names.length));
      }
      expect(h.state(page).names, whole);
      expect(h.session.syncs, 0);
    }),
  );
}

void _tooEarlyTests() {
  test('All never asks for more rows, nor does a tab before its first rows '
      'are there', () async {
    final h = await RecentlyAddedHarness.create();
    final all = await h.open();
    final reads = h.reads.listReads;
    h.commands().loadMore();
    await h.container.pump();
    expect(h.state(), all);
    expect(h.reads.listReads, reads);

    h.commands()
      ..pressTab(MediaKind.tracks)
      ..loadMore();
    final tracks = await h.shows(
      (state) => state.tab == MediaKind.tracks && state.isRead,
    );
    expect(tracks.names, _newest[MediaKind.tracks]);
    expect(h.reads.listReads, reads + 1);
  });
}

void _liveTests() {
  test(
    'a track that is added to an old album takes the album and its artist to '
    'the top, with the new day',
    withoutShortWaits(() async {
      final h = await RecentlyAddedHarness.create();
      final before = await h.open();
      expect(before.namesByKind[MediaKind.albums], isNot(contains('Fern')));
      h.clock.advance(const Duration(days: 10));
      // Eli's album Air was last, 50 days old.
      await h.add('n1', title: 'New', artistId: 3, albumId: 6);
      await h.shows((state) => state.names.contains('New'));
      final after = await h.shows(
        (state) => state.namesByKind[MediaKind.albums]!.first == 'Air',
      );
      expect(after.namesByKind[MediaKind.albums], [
        ...['Air', 'Cove', 'Bark', 'Dune', 'Elm'],
      ]);
      expect(after.namesByKind[MediaKind.artists]!.first, 'Eli');
      expect(after.row(MediaKind.albums, 'Air').added, 'Added today');
      expect(after.row(MediaKind.artists, 'Eli').added, 'Added today');
      expect(after.row(MediaKind.tracks, 'New').added, 'Added today');
      expect(after.row(MediaKind.albums, 'Cove').added, 'Added last week');
    }),
  );
}

void _filterTests() {
  test('the Downloaded filter narrows every section, every tab and their '
      'numbers', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    h.commands().pressDownloaded();
    final all = await h.shows(
      (state) => state.isDownloadedOnly && state.isRead,
    );
    expect(all.namesByKind, _downloaded);
    expect(all.count, 2);
    for (final kind in MediaKind.values) {
      final state = await h.show(kind);
      expect(state.isDownloadedOnly, isTrue);
      expect(state.names, _downloaded[kind], reason: kind.name);
      expect(state.count, _downloaded[kind]!.length, reason: kind.name);
    }
  });

  test('going offline turns the filter of a page on, it can be turned off '
      'there, and coming back undoes only what going offline did', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    Future<void> isOn(bool isOn) async {
      final state = await h.shows(
        (state) => state.isDownloadedOnly == isOn && state.isRead,
      );
      expect(state.namesByKind, isOn ? _downloaded : _overview);
    }

    h.goOffline();
    await isOn(true);
    h.goOnline();
    await isOn(false);
    h.goOffline();
    await isOn(true);
    h.commands().pressDownloaded();
    await isOn(false);
    h.commands().pressDownloaded();
    await isOn(true);
    h.goOnline();
    await h.shows((state) => state.canRefresh);
    await isOn(true);
  });

  test('a page opens with the filter it is given, and offline with it '
      'on', () async {
    final h = await RecentlyAddedHarness.create();
    const filtered = (tab: null, downloadedOnly: true);
    expect((await h.open(filtered)).namesByKind, _downloaded);
    final albums = pageOn(MediaKind.albums, downloadedOnly: true);
    expect((await h.open(albums)).names, _downloaded[MediaKind.albums]);
    h.goOffline();
    expect((await h.open()).isDownloadedOnly, isTrue);
    h.goOnline();
    await h.shows((state) => !state.isDownloadedOnly);
    expect(h.state(filtered).isDownloadedOnly, isTrue);
  });

  test("Home's section has the filter Home gives it, whatever the connection, "
      'and no page takes it', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    await h.open(homeSection);
    h.goOffline();
    await h.shows((state) => !state.canRefresh, page: homeSection);
    expect(h.state(homeSection).isDownloadedOnly, isFalse);

    h.commands(homeSection).setDownloadedOnly(true);
    await h.showsRows(_downloaded[MediaKind.tracks]!, page: homeSection);
    h.goOnline();
    await h.shows((state) => state.canRefresh, page: homeSection);
    expect(h.state(homeSection).isDownloadedOnly, isTrue);

    h.commands().setDownloadedOnly(true);
    await h.container.pump();
    expect(h.state().isDownloadedOnly, isFalse);
  });
}

void _emptyTests() {
  test('a library without music, a tab without rows and a filter that keeps '
      'nothing are told apart', () async {
    final h = await RecentlyAddedHarness.create(isEmpty: true);
    h.listen();
    Future<void> saysEmpty(String? message) async {
      final state = await h.shows((state) => state.status is EmptyStatus);
      expect(state.status, EmptyStatus(message: message));
      expect(state.names, isEmpty);
    }

    await saysEmpty(null);
    h.commands().pressTab(MediaKind.singles);
    await saysEmpty(null);
    h.commands().pressDownloaded();
    await saysEmpty(null);

    // One album with one track, which is not on the device.
    await h.seedOneAlbum();
    await h.shows(
      (state) =>
          state.status == const EmptyStatus(message: 'No downloaded singles'),
    );
    h.commands().pressTab(null);
    await saysEmpty('No downloaded music');
    h.commands().pressDownloaded();
    final all = await h.shows((state) => state.status == const ReadyStatus());
    expect(all.namesByKind[MediaKind.singles], isEmpty);
    h.commands().pressTab(MediaKind.singles);
    await saysEmpty('No singles yet');
  });
}

void _firstSyncTests() {
  test('a library that has not synced yet says so, and is without music only '
      'after a whole sync', () async {
    const notSynced = EmptyStatus(
      message: 'Your library has not synced to this device yet.',
    );
    final h = await RecentlyAddedHarness.create(
      isEmpty: true,
      hasSynced: false,
    );
    h.listen();
    await h.shows((state) => state.status == notSynced);
    h.sync.set(const TrackSyncState(library: SyncingLine()));
    await h.shows((state) => state.status is LoadingStatus);
    expect([
      for (final state in h.states) state.status,
    ], isNot(contains(const EmptyStatus())));

    await h.endFirstSync();
    await h.shows((state) => state.status == const EmptyStatus());
  });
}

void _failureTests() {
  test('lists that cannot be read say so, and a retry brings them', () async {
    final h = await RecentlyAddedHarness.create();
    h.reads.areListsFailing = true;
    h.listen();
    final failed = await h.shows((state) => state.status == _loadFailed);
    expect(failed.names, isEmpty);

    h.reads.areListsFailing = false;
    h.commands().retry();
    expect((await h.open()).namesByKind, _overview);
  });

  test(
    'a failed read keeps the rows there are, and a retry reads on',
    withoutShortWaits(() async {
      final h = await RecentlyAddedHarness.create(hasMany: true);
      await h.open();
      final first = await h.show(MediaKind.tracks);
      h.reads.areListsFailing = true;
      h.commands().loadMore();
      final failed = await h.shows((state) => state.moreStatus == _rowsFailed);
      expect(failed.names, first.names);
      expect(failed.status, const ReadyStatus());

      h.reads.areListsFailing = false;
      h.commands().retry();
      final rest = await h.shows(
        (state) => state.names.length > first.names.length,
      );
      expect(rest.names.toSet(), hasLength(rest.names.length));
      expect(rest.moreStatus, const LoadingStatus());
    }),
  );
}

void _lateAnswerTests() {
  test('the answer for the tab before the shown one is dropped when it comes '
      'last', () async {
    final h = await RecentlyAddedHarness.create();
    await h.open();
    final late = Completer<void>();
    h.reads.listGate = late.future;
    final reads = h.reads.listReads;
    h.commands().pressTab(MediaKind.artists);
    await turnsUntil(() => h.reads.listReads > reads, reason: 'the first read');

    h.reads.listGate = null;
    await h.show(MediaKind.singles);
    h.states.clear();
    late.complete();
    // It is read after the late rows, so they have come by then.
    await h.add('n1', title: 'New', artistId: 7, albumId: 27);
    await h.shows((state) => state.names.first == 'New');
    for (final state in h.states) {
      expect(state.tab, MediaKind.singles);
      expect(state.names, containsAll(_newest[MediaKind.singles]!));
    }
  });
}

void _syncTests() {
  test('Refresh syncs the library once, and not offline', () async {
    final h = await RecentlyAddedHarness.create();
    expect((await h.open()).canRefresh, isTrue);
    expect(h.session.syncs, 0);
    h.commands().pressRefresh();
    await turnsUntil(() => h.session.syncs > 0, reason: 'the sync');

    h.goOffline();
    await h.shows((state) => !state.canRefresh);
    h.commands().pressRefresh();
    await h.container.pump();
    expect(h.session.syncs, 1);
  });

  test('each line about the sync stands beside the rows, which stay', () async {
    final h = await RecentlyAddedHarness.create();
    final before = await h.open();
    expect(before.syncLine, const NoSyncLine());
    h.states.clear();
    for (final line in const [
      SyncingLine(),
      SyncFailedLine(),
      SyncRefusedLine('Ask the owner.'),
      ServerRestoredLine(),
    ]) {
      h.sync.set(TrackSyncState(library: line));
      await h.shows((state) => state.syncLine == line);
    }
    for (final state in h.states) {
      expect(state.content, before.content, reason: '${state.syncLine}');
      expect(state.status, const ReadyStatus(), reason: '${state.syncLine}');
    }
  });
}
