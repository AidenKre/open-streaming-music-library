import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/library/library_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_sort.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/services/track_sync.dart';
import 'package:frontend/ui/browse_filter_controller.dart';

import '../../helpers/run_async_until.dart';
import '../../helpers/short_timers.dart';
import 'library_page_harness.dart';

const _loadFailed = ErrorStatus(
  message: "Couldn't load your library.",
  canRetry: true,
);
const _loadFailedWithDownloads = ErrorStatus(
  message: "Couldn't load your library.",
  canRetry: true,
  actions: [PageAction.playOffline, PageAction.shuffleDownloaded],
);
const _emptyLibrary = EmptyStatus(actions: [PageAction.uploadFiles]);
const _rowsFailed = ErrorStatus(
  message: "Couldn't load more of your library.",
  canRetry: true,
);

const _everyArtist = ['Ann', 'Bo', 'Cy', 'Di'];
const _albumsByAdded = ['Zinc', 'Moth', 'Air'];

void main() {
  _tabTests();
  _sortTests();
  _firstPageTests();
  _lateAnswerTests();
  _countTests();
  _searchTests();
  _filterTests();
  _failureTests();
  _syncTests();
  _lifetimeTests();
}

void _tabTests() {
  test(
    'the page opens on the artists, and each tab has the rows of its kind in '
    'its own order: no singles among the albums',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      final artists = await h.open();
      expect(artists.tab, MediaKind.artists);
      expect(artists.names, _everyArtist);
      expect(artists.moreStatus, const ReadyStatus());

      expect((await h.show(MediaKind.albums)).names, _albumsByAdded);
      expect((await h.show(MediaKind.singles)).names, ['Coral', 'Beam']);
      expect((await h.show(MediaKind.tracks)).names, [
        'Dust',
        'Ember',
        'Glow',
        'Beam',
        'Fog',
        'Coral',
      ]);
    }),
  );
}

const _added = (sort: LibrarySort.dateAdded, label: 'Recently added');
const _played = (sort: LibrarySort.recentlyPlayed, label: 'Recently played');
const _titled = [
  _added,
  (sort: LibrarySort.title, label: 'Title'),
  (sort: LibrarySort.artist, label: 'Artist'),
  (sort: LibrarySort.year, label: 'Year'),
  _played,
];

void _sortTests() {
  test('each tab starts with its own order, offers its orders by name and '
      'takes no other', () async {
    final h = await LibraryPageHarness.create();
    h.listen();
    for (final (tab, start, offered) in [
      (
        MediaKind.artists,
        LibrarySort.title,
        const [(sort: LibrarySort.title, label: 'Name A–Z'), _added, _played],
      ),
      (MediaKind.albums, LibrarySort.dateAdded, _titled),
      (MediaKind.singles, LibrarySort.dateAdded, _titled),
      (
        MediaKind.tracks,
        LibrarySort.album,
        const [..._titled, (sort: LibrarySort.album, label: 'Album')],
      ),
    ]) {
      final state = await h.show(tab);
      expect(state.sorts, offered, reason: tab.name);
      expect(state.sort, start, reason: tab.name);
      final sorts = {for (final option in offered) option.sort};
      LibrarySort.values
          .where((sort) => !sorts.contains(sort))
          .forEach(h.commands.chooseSort);
      await h.container.pump();
      expect(h.state.sort, start, reason: tab.name);
    }
  });

  test(
    'each order gives the albums in that order',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open(MediaKind.albums);
      for (final (sort, names) in const [
        (LibrarySort.title, ['Air', 'Moth', 'Zinc']),
        (LibrarySort.artist, ['Moth', 'Zinc', 'Air']),
        (LibrarySort.year, ['Air', 'Zinc', 'Moth']),
        (LibrarySort.recentlyPlayed, ['Moth', 'Air', 'Zinc']),
        (LibrarySort.dateAdded, _albumsByAdded),
      ]) {
        h.commands.chooseSort(sort);
        final state = await h.showsRows(names);
        expect(state.sort, sort);
      }
    }),
  );

  test(
    'an order chosen on one tab stays there while others are shown, and '
    'changes none of them',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open(MediaKind.albums);
      h.commands.chooseSort(LibrarySort.year);
      await h.showsRows(['Air', 'Zinc', 'Moth']);

      expect((await h.show(MediaKind.singles)).sort, LibrarySort.dateAdded);
      final artists = await h.show(MediaKind.artists);
      expect(artists.sort, LibrarySort.title);
      h.commands.chooseSort(LibrarySort.recentlyPlayed);
      await h.showsRows(['Ann', 'Cy', 'Bo', 'Di']);

      final albums = await h.show(MediaKind.albums);
      expect(albums.sort, LibrarySort.year);
      expect(albums.names, ['Air', 'Zinc', 'Moth']);
    }),
  );
}

void _firstPageTests() {
  for (final (name, change, isChanged)
      in <
        (
          String,
          void Function(LibraryCommands),
          bool Function(LibraryState state),
        )
      >[
        (
          'order',
          (commands) => commands.chooseSort(LibrarySort.dateAdded),
          (state) => state.sort == LibrarySort.dateAdded,
        ),
        (
          'search text',
          (commands) => commands.submitSearchText('many'),
          (state) => state.searchText == 'many',
        ),
        (
          'filter',
          (commands) => commands.pressDownloaded(),
          (state) => state.isDownloadedOnly,
        ),
        (
          'tab',
          (commands) => commands.pressTab(MediaKind.singles),
          (state) => state.tab == MediaKind.singles,
        ),
      ]) {
    test(
      'another $name gives the first rows of the new list, and until they are '
      'there none of the old one',
      withoutShortWaits(() async {
        final h = await LibraryPageHarness.create(hasMany: true);
        final first = await h.open();
        final page = first.rows.length;
        expect(page, lessThan(manyCount ~/ 2));
        expect(first.moreStatus, const LoadingStatus());
        h.commands.loadMore();
        await h.shows((state) => state.rows.length == 2 * page);

        final answer = Completer<void>();
        h.reads.listGate = answer.future;
        change(h.commands);
        final waiting = await h.shows(isChanged);
        expect(waiting.rows, isEmpty);
        expect(waiting.status, const LoadingStatus());

        answer.complete();
        final state = await h.shows((state) => state.rows.isNotEmpty);
        expect(isChanged(state), isTrue);
        expect(state.rows, hasLength(page));
        expect(state.status, const ReadyStatus());
      }),
    );
  }
}

void _lateAnswerTests() {
  for (final (name, first, second, names)
      in <
        (
          String,
          void Function(LibraryCommands),
          void Function(LibraryCommands),
          List<String>,
        )
      >[
        (
          'order',
          (commands) => commands.chooseSort(LibrarySort.year),
          (commands) => commands.chooseSort(LibrarySort.title),
          ['Air', 'Moth', 'Zinc'],
        ),
        (
          'search text',
          (commands) => commands.submitSearchText('zinc'),
          (commands) => commands.submitSearchText('moth'),
          ['Moth'],
        ),
        (
          'filter',
          (commands) => commands.pressDownloaded(),
          (commands) => commands.pressDownloaded(),
          _albumsByAdded,
        ),
        (
          'tab',
          (commands) => commands.pressTab(MediaKind.tracks),
          (commands) => commands.pressTab(MediaKind.singles),
          ['Coral', 'Beam'],
        ),
      ]) {
    test(
      'the answer for the $name before the shown one is dropped when it comes '
      'last',
      withoutShortWaits(() async {
        final h = await LibraryPageHarness.create();
        await h.open(MediaKind.albums);
        final late = Completer<void>();
        h.reads.listGate = late.future;
        final reads = h.reads.listReads;
        first(h.commands);
        await turnsUntil(
          () => h.reads.listReads > reads,
          reason: 'the first read',
        );

        h.reads.listGate = null;
        second(h.commands);
        await h.showsRows(names);
        final tracks = (await h.shows(
          (state) => state.counts.length == 4,
        )).counts[MediaKind.tracks]!;
        h.states.clear();
        late.complete();
        // The number is read after the late rows, so they have come by then.
        await h.addToMoth();
        await h.shows((state) => state.counts[MediaKind.tracks] == tracks + 1);
        for (final state in h.states) {
          expect(state.names, names);
        }
      }),
    );
  }
}

const _wholeLibrary = {
  MediaKind.artists: 4 + manyCount,
  MediaKind.albums: 3,
  MediaKind.singles: 2 + manyCount,
  MediaKind.tracks: 6 + manyCount,
};

void _countTests() {
  test(
    'each number is unknown until it was read, then that of its whole list '
    'with the search text and the filter, never that of the list before',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(hasMany: true);
      for (final (change, text, isDownloadedOnly, counts)
          in <
            (void Function(LibraryCommands)?, String, bool, Map<MediaKind, int>)
          >[
            (null, '', false, _wholeLibrary),
            (
              (commands) => commands.submitSearchText('moth'),
              'moth',
              false,
              const {
                MediaKind.artists: 0,
                MediaKind.albums: 1,
                MediaKind.singles: 0,
                MediaKind.tracks: 2,
              },
            ),
            (
              (commands) => commands
                ..clearSearchText()
                ..pressDownloaded(),
              '',
              true,
              const {
                MediaKind.artists: 1 + manyCount,
                MediaKind.albums: 1,
                MediaKind.singles: manyCount,
                MediaKind.tracks: 1 + manyCount,
              },
            ),
          ]) {
        bool isOfList(LibraryState state) =>
            state.searchText == text &&
            state.isDownloadedOnly == isDownloadedOnly;
        final answer = Completer<void>();
        h.reads.countsGate = answer.future;
        h.listen();
        change?.call(h.commands);
        final waiting = await h.shows(isOfList);
        expect(waiting.counts, isEmpty);
        answer.complete();
        await h.shows((state) => state.counts.length == 4);
        for (final state in h.states.where(isOfList)) {
          for (final MapEntry(:key, :value) in state.counts.entries) {
            expect(value, counts[key], reason: '${key.name} for "$text"');
          }
        }
      }
    }),
  );

  test(
    'the numbers follow what a sync takes away',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      await h.removeFromLibrary(['z1', 's3']);
      final state = await h.shows(
        (state) => state.counts[MediaKind.tracks] == 4,
      );
      expect(state.counts, const {
        MediaKind.artists: 3,
        MediaKind.albums: 2,
        MediaKind.singles: 1,
        MediaKind.tracks: 4,
      });
    }),
  );
}

void _searchTests() {
  test(
    'typed text counts once the typing pauses, without the spaces around it, '
    'on every tab, and ends at once',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open(MediaKind.albums);
      h.commands
        ..changeSearchText('z')
        ..changeSearchText(' moth ');
      expect(h.state.searchText, '');
      await h.showsRows(['Moth']);
      expect({for (final state in h.states) state.searchText}, {'', 'moth'});

      final tracks = await h.show(MediaKind.tracks);
      expect(tracks.searchText, 'moth');
      expect(tracks.names, ['Dust', 'Ember']);

      h.commands.clearSearchText();
      await h.container.pump();
      expect(h.state.searchText, '');
      await h.shows((state) => state.rows.length == 6);
    }),
  );

  test(
    'a search that finds nothing says so, with nothing to play and no '
    'reason',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      h.commands.submitSearchText('nobody');
      final state = await h.shows((state) => state.status is EmptyStatus);
      expect(
        state.status,
        const EmptyStatus(message: 'No results for “nobody”.'),
      );
      expect(state.rows, isEmpty);
      expect(state.moreStatus, const ReadyStatus());
      await h.shows((state) => state.counts.length == 4 && !state.canPlay);
      expect(h.state.playOffReason, isNull);

      h.commands.clearSearchText();
      await h.showsRows(_everyArtist);
    }),
  );
}

typedef _Step = void Function(LibraryPageHarness h);
void _offline(LibraryPageHarness h) => h.goOffline();
void _online(LibraryPageHarness h) => h.goOnline();
void _press(LibraryPageHarness h) => h.commands.pressDownloaded();

void _filterTests() {
  for (final (name, steps) in <(String, List<(_Step, bool)>)>[
    (
      'offline turns it on, and coming back turns it off',
      [(_offline, true), (_online, false)],
    ),
    (
      'one that was on before stays on',
      [(_press, true), (_offline, true), (_online, true)],
    ),
    (
      'it can be turned off offline, and stays off',
      [(_offline, true), (_press, false), (_online, false)],
    ),
    (
      'one turned on again offline stays on',
      [(_offline, true), (_press, false), (_press, true), (_online, true)],
    ),
  ]) {
    test(
      'the Downloaded filter: $name',
      withoutShortWaits(() async {
        final h = await LibraryPageHarness.create();
        await h.open();
        var isOnline = true;
        for (final (index, (step, isOn)) in steps.indexed) {
          step(h);
          if (step == _offline) isOnline = false;
          if (step == _online) isOnline = true;
          await h.shows((state) => state.canRefresh == isOnline);
          await h.container.pump();
          await h.showsRows(isOn ? ['Ann'] : _everyArtist);
          expect(h.state.isDownloadedOnly, isOn, reason: 'step $index');
        }
      }),
    );
  }

  test('the filter is on when the page is opened offline, and is not that of '
      'the search page', () async {
    final h = await LibraryPageHarness.create(offline: true);
    final search = h.container.read(browseFilterControllerFactoryProvider)();
    addTearDown(search.dispose);
    expect((await h.open()).isDownloadedOnly, isTrue);

    h.commands.pressDownloaded();
    await h.shows((state) => !state.isDownloadedOnly);
    expect(search.filters.downloaded, isTrue);
    search.setDownloaded(false);
    h.commands.pressDownloaded();
    await h.shows((state) => state.isDownloadedOnly);
    expect(search.filters.downloaded, isFalse);
  });
}

void _failureTests() {
  test(
    'a list that cannot be read says so, and a retry brings it',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      h.reads.areListsFailing = true;
      h.listen();
      final failed = await h.shows(
        (state) => state.status == _loadFailedWithDownloads,
      );
      expect(failed.rows, isEmpty);

      h.reads.areListsFailing = false;
      h.commands.retry();
      await h.showsRows(_everyArtist);
    }),
  );

  test(
    'a list that was read as empty and then cannot be read says so, and is '
    'loading until a retry brings its rows',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(isEmpty: true);
      h.listen();
      await h.shows((state) => state.status == _emptyLibrary);
      h.reads.areListsFailing = true;
      await h.addEve();
      await h.shows((state) => state.status == _loadFailed);

      h.reads.areListsFailing = false;
      h.states.clear();
      h.commands.retry();
      await h.showsRows(['Eve']);
      expect([
        for (final state in h.states) state.status,
      ], everyElement(isNot(isA<EmptyStatus>())));
    }),
  );

  test(
    'a failed read of more rows keeps those there are, and only a retry reads '
    'again',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(hasMany: true);
      final first = await h.open();
      final page = first.rows.length;

      h.reads.areListsFailing = true;
      h.commands.loadMore();
      final failed = await h.shows((state) => state.moreStatus == _rowsFailed);
      expect(failed.names, first.names);
      expect(failed.status, const ReadyStatus());
      final reads = h.reads.listReads;
      h.commands.loadMore();
      await h.container.pump();
      expect(h.reads.listReads, reads);

      h.reads.areListsFailing = false;
      h.states.clear();
      h.commands.retry();
      final rest = await h.shows((state) => state.rows.length > page);
      expect(rest.rows, hasLength(2 * page));
      expect(rest.moreStatus, const LoadingStatus());
      expect(h.states.every((state) => state.rows.length >= page), isTrue);
    }),
  );
}

void _syncTests() {
  test('Refresh syncs the library once, and not offline; opening the page '
      'syncs nothing', () async {
    final h = await LibraryPageHarness.create();
    expect((await h.open()).canRefresh, isTrue);
    expect(h.session.syncs, 0);
    await h.commands.pressRefresh();

    h.goOffline();
    await h.shows((state) => !state.canRefresh);
    await h.commands.pressRefresh();
    expect(h.session.syncs, 1);
    expect((h.sync.syncs, h.sync.freshSyncs), (0, 0));
  });

  test('Refresh is over when the sync it asked for is', () async {
    final h = await LibraryPageHarness.create();
    await h.open();
    final gate = h.session.syncGate = Completer();
    var isOver = false;
    final refresh = h.commands.pressRefresh().then((_) => isOver = true);
    await turnsUntil(() => h.session.syncs > 0, reason: 'the sync');
    await h.container.pump();
    expect(isOver, isFalse);

    gate.complete();
    await refresh;
    expect(isOver, isTrue);
  });

  test('each line about the sync stands beside the rows, which stay', () async {
    final h = await LibraryPageHarness.create();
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
      expect(state.rows, before.rows, reason: '${state.syncLine}');
      expect(state.status, const ReadyStatus(), reason: '${state.syncLine}');
    }
  });
}

void _lifetimeTests() {
  test(
    'after another tab of the app the list, its order, the text, the filter '
    'and the rows are as they were',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create(hasMany: true);
      await h.open(MediaKind.tracks);
      h.commands
        ..chooseSort(LibrarySort.title)
        ..submitSearchText('many')
        ..pressDownloaded();
      final page = (await h.shows(
        (state) => state.isDownloadedOnly && state.isRead,
      )).rows.length;
      h.commands.loadMore();
      final before = await h.shows(
        (state) => state.rows.length == 2 * page && state.isRead,
      );

      final navigation = h.container.read(navigationCommandsProvider)
        ..selectTab(ShellTab.home);
      h.leave();
      await h.container.pump();
      navigation.selectTab(ShellTab.library);
      expect(h.listen(), before);
      await h.container.pump();
      expect(h.state, before);
      expect(
        (before.tab, before.sort, before.searchText, before.isDownloadedOnly),
        (MediaKind.tracks, LibrarySort.title, 'many', true),
      );
    }),
  );

  test(
    'going offline while another tab of the app is shown turns the filter on '
    'too',
    withoutShortWaits(() async {
      final h = await LibraryPageHarness.create();
      await h.open();
      h.leave();
      await h.container.pump();
      h.goOffline();
      await h.container.pump();
      h.listen();
      final state = await h.showsRows(['Ann']);
      expect(state.isDownloadedOnly, isTrue);
    }),
  );
}
