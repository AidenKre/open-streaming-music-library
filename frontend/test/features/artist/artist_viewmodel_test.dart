import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/artist/artist_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/artist_facts.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/browse/library_rows.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'artist_harness.dart';

const _loadFailed = ErrorStatus(
  message: "Couldn't load this artist.",
  canRetry: true,
);
const _gone = EmptyStatus(message: 'This artist is no longer in your library.');

/// Ann's overview: seven albums, five singles and 13 tracks do not
/// all fit.
const _overview = [
  ['Moth', 'Air', 'Bark', 'Fern', 'Elm', 'Dune'],
  ['Kite', 'Ivy', 'Jade', 'Hail'],
  [
    ...['Quill', 'Yarrow', 'Wren', 'Vine', 'Umber', 'Thorn', 'Sand', 'Reed'],
    ...['Kite', 'Ivy', 'Jade', 'Hail'],
  ],
];

/// Every order of every full list of Ann's, the first one first.
const _orders = {
  ArtistSection.albums: {
    LibrarySort.year: ['Moth', 'Air', 'Bark', 'Fern', 'Elm', 'Dune', 'Cove'],
    LibrarySort.title: ['Air', 'Bark', 'Cove', 'Dune', 'Elm', 'Fern', 'Moth'],
    LibrarySort.dateAdded: [
      ...['Elm', 'Moth', 'Cove', 'Air', 'Fern', 'Bark', 'Dune'],
    ],
  },
  ArtistSection.singles: {
    LibrarySort.year: ['Kite', 'Ivy', 'Jade', 'Hail', 'Lark'],
    LibrarySort.title: ['Hail', 'Ivy', 'Jade', 'Kite', 'Lark'],
    LibrarySort.dateAdded: ['Jade', 'Lark', 'Kite', 'Hail', 'Ivy'],
  },
  ArtistSection.tracks: {
    LibrarySort.album: [
      ...['Quill', 'Yarrow', 'Wren', 'Vine', 'Umber', 'Thorn', 'Sand', 'Reed'],
      ...['Kite', 'Ivy', 'Jade', 'Hail', 'Lark'],
    ],
    LibrarySort.title: [
      ...['Hail', 'Ivy', 'Jade', 'Kite', 'Lark', 'Quill', 'Reed', 'Sand'],
      ...['Thorn', 'Umber', 'Vine', 'Wren', 'Yarrow'],
    ],
    LibrarySort.year: [
      ...['Kite', 'Quill', 'Vine', 'Wren', 'Yarrow', 'Ivy', 'Jade', 'Umber'],
      ...['Thorn', 'Sand', 'Hail', 'Lark', 'Reed'],
    ],
    LibrarySort.dateAdded: [
      ...['Jade', 'Thorn', 'Lark', 'Quill', 'Kite', 'Reed', 'Hail', 'Wren'],
      ...['Ivy', 'Umber', 'Vine', 'Sand', 'Yarrow'],
    ],
  },
};

void main() {
  _headerTests();
  _overviewTests();
  _emptyTests();
  _offlineTests();
  _orderTests();
  _backTests();
  _changeTests();
  _goneTests();
  _failureTests();
  _knownEmptyTests();
  _pagingTests();
  _syncTests();
  _pageTests();
}

void _headerTests() {
  test('the header has the numbers of everything of the artist and the length '
      'of all tracks, which is left out when one is not known', () async {
    final h = await ArtistHarness.create();
    final header = (await h.open()).header!;
    expect(
      header,
      ArtistHeader(
        name: 'Ann',
        coverArtId: 71,
        facts: ArtistFacts(
          albumCount: 7,
          singleCount: 5,
          trackCount: 13,
          duration: 2340,
          coverArtIds: const [71],
        ),
      ),
    );
    expect(header.length, const Duration(minutes: 39));
    expect(
      [for (final s in ArtistSection.values) header.countOf(s)],
      [7, 5, 13],
    );

    await h.writeMetadata(
      'b',
      const TrackmetadataCompanion(duration: Value(null)),
    );
    final unknown = await h.shows((state) => state.header!.length == null);
    expect(unknown.header!.facts!.trackCount, 13);
  });

  test('before anything is read the page is loading, and nothing is offered or '
      'explained', () async {
    final h = await ArtistHarness.create(offline: true);
    final state = h.listen();
    expect(state.status, const LoadingStatus());
    expect(state.header, isNull);
    expect(state.content.rows, isEmpty);
    expect((state.canPlay, state.playOffReason), (false, null));
  });
}

void _overviewTests() {
  test('the overview has the first albums, singles and tracks, from the oldest '
      'album and with the singles last', () async {
    final h = await ArtistHarness.create();
    expect((await h.open()).overviewNames, _overview);
  });

  test('an album has its year and the number of its tracks, and is marked '
      'while one of them is the current track', () async {
    final h = await ArtistHarness.create();
    final state = await h.open();
    expect(
      [
        for (final album in state.overview.albums)
          (album.year, state.trackCountOf(album)),
      ],
      [(1990, 1), (1995, 2), (1995, 1), (2001, 1), (2004, 1), (2010, 1)],
    );
    expect(state.content.rows.where((row) => row.isPlaying), isEmpty);

    h.player.report(
      AudioState(
        playback: PlaybackSlice(
          currentTrack: (await h.track('f2')).track,
          status: PlayerStatus.paused,
        ),
      ),
    );
    final playing = await h.shows(
      (state) => state.content.rows.any((row) => row.isPlaying),
    );
    expect(
      namesOf([
        for (final row in playing.content.rows)
          if (row.isPlaying) row,
      ]),
      ['Air', 'Wren'],
    );
  });
}

void _emptyTests() {
  for (final (name, artist, overview, counts) in const [
    (
      'no albums',
      cy,
      [
        <String>[],
        ['Beam', 'Arch'],
        ['Arch', 'Beam'],
      ],
      (0, 2),
    ),
    (
      'no singles',
      bo,
      [
        ['Xylo'],
        <String>[],
        ['Glow'],
      ],
      (1, 0),
    ),
    ('nothing at all', di, [<String>[], <String>[], <String>[]], (0, 0)),
  ]) {
    test('an artist with $name is read, and shows what there is', () async {
      final h = await ArtistHarness.create();
      final state = await h.open(artist);
      expect(state.status, const ReadyStatus());
      expect(state.overviewNames, overview);
      final header = state.header!;
      expect((
        header.countOf(ArtistSection.albums),
        header.countOf(ArtistSection.singles),
      ), counts);
    });
  }
}

void _offlineTests() {
  test('offline the sections, the full lists and all numbers are of what is on '
      'the device, and online of everything again', () async {
    final h = await ArtistHarness.create();
    expect((await h.open()).isOffline, isFalse);

    h.goOffline();
    await h.shows((state) => state.isOffline);
    final offline = await h.showsRead();
    expect(offline.overviewNames, [
      ['Air', 'Elm'],
      ['Jade'],
      ['Wren', 'Thorn', 'Jade'],
    ]);
    expect(
      [for (final s in ArtistSection.values) offline.header!.countOf(s)],
      [2, 1, 3],
    );
    expect(offline.header!.length, const Duration(minutes: 9));
    expect(offline.trackCountOf(offline.album('Air')), 1);
    final list = await h.openList(ArtistSection.tracks);
    expect(list.content.names, ['Wren', 'Thorn', 'Jade']);

    h.goOnline();
    await h.shows((state) => !state.isOffline);
    expect((await h.showsRead()).content.names, hasLength(13));
    h.commands().pressBack();
    final online = await h.showsRead();
    expect(online.overviewNames, _overview);
    expect(online.trackCountOf(online.album('Air')), 2);
  });
}

void _orderTests() {
  for (final MapEntry(key: section, value: orders) in _orders.entries) {
    test('the full list of ${section.name} starts in its own order and takes '
        'each other one, and the overview keeps its own', () async {
      final h = await ArtistHarness.create();
      await h.open();
      final first = (await h.openList(section)).list;
      expect(first.section, section);
      expect(first.sort, orders.keys.first);
      expect(first.names, orders.values.first);
      expect({
        for (final option in section.sorts) option.sort,
      }, orders.keys.toSet());

      for (final MapEntry(key: sort, value: names) in orders.entries) {
        h.commands().setSort(sort);
        final list = (await h.showsRead()).list;
        expect(list.sort, sort);
        expect(list.names, names);
      }

      h.commands()
        ..setSort(LibrarySort.title)
        ..pressBack();
      expect((await h.showsRead()).overviewNames, _overview);
    });
  }

  test('an order is only taken by the full list that offers it, which has it '
      'when it is opened again', () async {
    final h = await ArtistHarness.create();
    await h.open();
    h.commands().setSort(LibrarySort.title);
    expect((await h.showsRead()).overviewNames, _overview);
    expect(
      (await h.openList(ArtistSection.singles)).list.sort,
      LibrarySort.year,
    );
    h.commands()
      ..setSort(LibrarySort.album)
      ..setSort(LibrarySort.artist);
    expect((await h.showsRead()).list.sort, LibrarySort.year);

    h.commands().setSort(LibrarySort.title);
    expect(
      (await h.openList(ArtistSection.albums)).list.sort,
      LibrarySort.year,
    );
    expect(
      (await h.openList(ArtistSection.singles)).list.sort,
      LibrarySort.title,
    );
  });
}

void _backTests() {
  test('a second section takes the place of the first, one Back returns to the '
      'overview at once, and the next one leaves', () async {
    final h = await ArtistHarness.create();
    await h.open();
    expect(h.commands().pressBack(), isFalse);

    h.commands()
      ..setSection(ArtistSection.albums)
      ..setSection(ArtistSection.singles);
    final second = await h.showsRead();
    expect(second.list.section, ArtistSection.singles);

    expect(h.commands().pressBack(), isTrue);
    expect(h.state().status, const ReadyStatus());
    expect(h.state().overviewNames, _overview);
    expect(h.commands().pressBack(), isFalse);
  });
}

void _changeTests() {
  test(
    'a new name and a new track show without a refresh',
    withoutShortWaits(() async {
      final h = await ArtistHarness.create();
      await h.open();
      await h.rename(4, 'Anna');
      final renamed = await h.shows((state) => state.header!.name == 'Anna');
      expect(renamed.overviewNames, _overview);

      await h.db.transaction(h.seedOldest);
      final grown = await h.shows(
        (state) => state.overview.tracks.first.id == 'h',
      );
      expect(namesOf(grown.overview.albums).first, 'Oak');
      await h.shows((state) => state.header!.facts!.trackCount == 14);
      expect(h.session.syncs, 0);
    }),
  );
}

void _goneTests() {
  test(
    'an artist who leaves the library leaves the sentence, and one who comes '
    'back is shown again',
    withoutShortWaits(() async {
      final h = await ArtistHarness.create();
      await h.open(cy);
      await h.removeFromLibrary(['z1', 'z2']);
      final gone = await h.shows(
        (state) => state.status is EmptyStatus,
        artist: cy,
      );
      expect(gone.status, _gone);
      expect(gone.header, isNull);
      expect(gone.content.rows, isEmpty);
      expect((gone.canPlay, gone.playOffReason), (false, null));

      await h.db.transaction(h.seedCyAgain);
      final back = await h.shows(
        (state) => state.content.rows.length == 2,
        artist: cy,
      );
      expect(back.header!.name, 'Cy');
      expect(back.overviewNames, [
        <String>[],
        ['Beam'],
        ['Beam'],
      ]);
    }),
  );

  test(
    'a full list closes when its artist leaves the library',
    withoutShortWaits(() async {
      final h = await ArtistHarness.create(onDevice: const {'c'});
      await h.open();
      h.isServerBlocked = true;
      final open = await h.openList(ArtistSection.singles);
      expect(open.playOffReason, isNotNull);
      await h.removeFromLibrary(annTracks);
      final gone = await h.shows((state) => state.status is EmptyStatus);
      expect(gone.status, _gone);
      expect(gone.content, isA<ArtistOverview>());
      expect(gone.content.rows, isEmpty);
      expect((gone.canPlay, gone.playOffReason), (false, null));

      h.commands().setSection(ArtistSection.albums);
      await h.container.pump();
      expect(h.state().content, isA<ArtistOverview>());
      expect(h.commands().pressBack(), isFalse);
    }),
  );
}

void _failureTests() {
  for (final (name, setFailing)
      in <(String, void Function(ArtistHarness, bool))>[
        ('artist', (h, isFailing) => h.reads.isArtistFailing = isFailing),
        ('rows', (h, isFailing) => h.reads.areListsFailing = isFailing),
      ]) {
    test(
      'when the $name cannot be read the page says so, and a retry '
      'brings them',
      withoutShortWaits(() async {
        final h = await ArtistHarness.create();
        setFailing(h, true);
        h.listen();
        await h.shows((state) => state.status == _loadFailed);

        setFailing(h, false);
        h.commands().retry();
        final state = await h.showsRead();
        expect(state.header!.name, 'Ann');
        expect(state.overviewNames, _overview);
      }),
    );
  }
}

void _knownEmptyTests() {
  test(
    'a page whose artist has no singles stays as it is when a later read of '
    'them fails and is repeated',
    withoutShortWaits(() async {
      final h = await ArtistHarness.create();
      await h.open(bo);
      final singles = h.container.read(
        libraryRowsProvider(
          ListQuery(
            kind: MediaKind.singles,
            artistId: 3,
            sort: ArtistSection.singles.firstSort,
          ),
        ),
      );
      void expectWhole() {
        expect(h.state(bo).status, const ReadyStatus());
        expect(h.state(bo).overviewNames, [
          ['Xylo'],
          <String>[],
          ['Glow'],
        ]);
      }

      h.reads.areListsFailing = true;
      await h.writeMetadata(
        'x',
        const TrackmetadataCompanion(duration: Value(90)),
      );
      await turnsUntil(() => singles.failed, reason: 'the failed read');
      expectWhole();

      h.reads.areListsFailing = false;
      h.commands(bo).retry();
      expect(singles.failed, isFalse);
      expectWhole();
    }),
  );
}

void _pagingTests() {
  test(
    'a full list reads more rows when asked, keeps them after a failed read '
    'and goes on after a retry',
    withoutShortWaits(() async {
      final h = await ArtistHarness.create();
      await h.seedLongAlbum();
      await h.open();
      final first = (await h.openList(ArtistSection.tracks)).list;
      final page = first.rows.length;
      expect(page, lessThan(longTrackCount ~/ 2));
      expect(first.moreStatus, const LoadingStatus());

      h.reads.areListsFailing = true;
      h.commands().loadMore();
      final failed = await h.shows(
        (state) => state.list.moreStatus is ErrorStatus,
      );
      expect(
        failed.list.moreStatus,
        const ErrorStatus(
          message: "Couldn't load more of this artist.",
          canRetry: true,
        ),
      );
      expect(failed.list.rows, first.rows);
      expect(failed.status, const ReadyStatus());

      h.reads.areListsFailing = false;
      h.commands().retry();
      await h.shows((state) => state.list.rows.length == 2 * page);
      h.commands().loadMore();
      final all = await h.shows(
        (state) => state.list.moreStatus == const ReadyStatus(),
      );
      expect(all.list.rows, hasLength(longTrackCount + annTracks.length));
      expect(all.list.rows.last.id, 's1');
    }),
  );
}

void _syncTests() {
  test('Refresh syncs the library once, and is off offline', () async {
    final h = await ArtistHarness.create();
    expect((await h.open()).canRefresh, isTrue);
    await h.commands().pressRefresh();

    h.goOffline();
    await h.shows((state) => !state.canRefresh);
    await h.commands().pressRefresh();
    expect(h.session.syncs, 1);
  });

  test('Refresh is over when the sync it asked for is', () async {
    final h = await ArtistHarness.create();
    await h.open();
    final gate = h.session.syncGate = Completer();
    var isOver = false;
    final refresh = h.commands().pressRefresh().then((_) => isOver = true);
    await turnsUntil(() => h.session.syncs > 0, reason: 'the sync');
    await h.container.pump();
    expect(isOver, isFalse);

    gate.complete();
    await refresh;
    expect(isOver, isTrue);
  });

  test('each line about the sync stands beside the rows and changes nothing '
      'else', () async {
    final h = await ArtistHarness.create();
    final before = await h.open();
    expect(before.syncLine, const NoSyncLine());
    for (final (sync, line) in const [
      (TrackSyncState(library: SyncingLine()), SyncingLine()),
      (TrackSyncState(library: SyncFailedLine()), SyncFailedLine()),
      (
        TrackSyncState(library: SyncRefusedLine('Ask the owner.')),
        SyncRefusedLine('Ask the owner.'),
      ),
      (TrackSyncState(library: ServerRestoredLine()), ServerRestoredLine()),
    ]) {
      h.sync.set(sync);
      final state = await h.shows((state) => state.syncLine == line);
      expect(state.content, before.content, reason: '$line');
      expect(state.header, before.header, reason: '$line');
      expect(state.status, const ReadyStatus(), reason: '$line');
    }
  });
}

void _pageTests() {
  test('the name of the tab is that of the one shown, also for an artist who '
      'is open on two', () async {
    final h = await ArtistHarness.create();
    final navigation = h.container.read(navigationCommandsProvider)
      ..open(const OpenArtist(ann))
      ..open(const OpenArtist(ann), tab: ShellTab.library);
    h.listen();
    for (final (tab, name) in [
      (ShellTab.library, 'Library'),
      (ShellTab.home, 'Home'),
      (ShellTab.search, 'Search'),
      (ShellTab.library, 'Library'),
    ]) {
      navigation.selectTab(tab);
      await h.container.pump();
      expect(h.state().tabName, name);
    }
  });

  test('a page keeps its full list and order while it is open and not drawn, '
      'and ends when it is closed', () async {
    final h = await ArtistHarness.create();
    final navigation = h.container.read(navigationCommandsProvider)
      ..open(const OpenArtist(ann));
    await h.open();
    await h.openList(ArtistSection.albums);
    h.commands().setSort(LibrarySort.title);
    await h.showsRead();

    navigation.selectTab(ShellTab.search);
    h.leave();
    await h.container.pump();
    final kept = h.listen().list;
    expect(
      (kept.section, kept.sort),
      (ArtistSection.albums, LibrarySort.title),
    );

    h.leave();
    navigation.selectTab(ShellTab.home);
    closeTopPage(h.container);
    await h.container.pump();
    expect(h.container.exists(artistStateProvider(ann)), isFalse);
  });

  test('two artists that are open at once have a page each', () async {
    final h = await ArtistHarness.create();
    await h.open();
    await h.open(cy);
    await h.openList(ArtistSection.singles, artist: cy);
    expect(h.state().overviewNames, _overview);
    expect(h.state(cy).content.names, ['Beam', 'Arch']);
  });
}
