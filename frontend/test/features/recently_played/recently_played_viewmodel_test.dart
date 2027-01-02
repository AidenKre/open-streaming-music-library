// What each place of recently played shows, over a small library in a database.
import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/recently_played/viewmodel/played_lists.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/playback/audio_state.dart';
import 'package:frontend/repositories/recents_snapshot_pager.dart';

import '../../helpers/close_top_page.dart';
import '../../helpers/held_timers.dart';
import 'recently_played_harness.dart';

const _loadFailed = ErrorStatus(
  message: "Couldn't load recently played.",
  canRetry: true,
);

/// [played] as far as the short sections have room.
const _sections = {
  MediaKind.artists: ['Delta', 'Foxtrot', 'Bravo', 'Golf', 'Charlie'],
  MediaKind.albums: ['Sand', 'Olive', 'Umber', 'Plum', 'Teal'],
  MediaKind.singles: ['Jade', 'Glow', 'Kite', 'Fern', 'Ivy'],
  MediaKind.tracks: [
    ...['Yarrow', 'Jade', 'Reed', 'Glow', 'Kite', 'Zephyr', 'Fern', 'Wren'],
  ],
};

void main() {
  _listTests();
  _detailTests();
  _playingTests();
  _midnightTests();
  _followTests();
  _emptyTests();
  _emptyOfflineTests();
  _failureTests();
  _filterTests();
  _offlineFilterTests();
  _togetherTests();
  _lifeTests();
}

void _listTests() {
  test('the page has a short section of each kind, the last played first, and '
      'expects nothing after it', () async {
    final h = await RecentlyPlayedHarness.create();
    final state = await h.open(overview);
    expect(state.allNames, _sections);
    expect(state.status, const ReadyStatus());
    for (final list in state.lists) {
      expect(list.moreStatus, const ReadyStatus(), reason: list.kind.name);
    }
  });

  for (final place in const [home, underSearch]) {
    test('the section ${place.runtimeType} has all albums', () async {
      final h = await RecentlyPlayedHarness.create();
      final state = await h.open(place);
      expect(state.allNames, {MediaKind.albums: played[MediaKind.albums]});
    });
  }

  for (final kind in MediaKind.values) {
    test(
      'the full list of ${kind.name} has all of them and no other',
      () async {
        final h = await RecentlyPlayedHarness.create();
        final state = await h.open(RecentlyPlayedFullList(kind));
        expect(state.allNames, {kind: played[kind]});
        expect(state.list(kind).moreStatus, const ReadyStatus());
      },
    );
  }
}

void _detailTests() {
  test('a track says when it was last played, an artist how often, and an '
      'album nothing', () async {
    final h = await RecentlyPlayedHarness.create();
    expect((await h.open(allTracks)).details(MediaKind.tracks), {
      'Yarrow': '2:05 PM',
      'Jade': '12:00 AM',
      'Reed': 'yesterday',
      'Glow': 'Sunday',
      'Kite': 'last week',
      'Zephyr': 'last month',
      'Fern': 'April',
      'Wren': 'December',
      'Ivy': 'April 2025',
      'Hail': 'March 2025',
    });

    final state = await h.open(overview);
    expect(state.details(MediaKind.artists), {
      'Delta': null,
      'Foxtrot': '9 plays',
      'Bravo': '1 play',
      'Golf': null,
      'Charlie': null,
    });
    expect(state.details(MediaKind.singles)['Glow'], 'Sunday');
    expect(state.details(MediaKind.albums).values.nonNulls, isEmpty);
  });
}

void _playingTests() {
  test(
    'the current track says so also while it is paused, its album is marked, '
    'and the next one takes that over',
    () async {
      final h = await RecentlyPlayedHarness.create();
      await h.open(overview);
      Set<String> marked(RecentlyPlayedState state, MediaKind kind) => {
        for (final row in state.list(kind).rows)
          if (row.item.isPlaying) row.item.id,
      };

      await h.makeCurrent('a5', status: PlayerStatus.paused);
      final first = await h.shows(
        overview,
        (state) => state.details(MediaKind.tracks)['Reed'] == 'Playing',
      );
      expect(marked(first, MediaKind.tracks), {'a5'});
      expect(marked(first, MediaKind.albums), {'5'});
      expect(first.details(MediaKind.albums)['Plum'], isNull);

      await h.makeCurrent('s2');
      final next = await h.shows(
        overview,
        (state) => state.details(MediaKind.tracks)['Jade'] == 'Playing',
      );
      expect(next.details(MediaKind.singles)['Jade'], 'Playing');
      expect(next.details(MediaKind.tracks)['Reed'], 'yesterday');
      expect(marked(next, MediaKind.albums), isEmpty);
    },
  );
}

void _midnightTests() {
  final timers = HeldTimers(RecentlyPlayedHarness.clockAtStart());
  test(
    'at midnight the plays of today become those of yesterday while the page '
    'stays open',
    timers.during(() async {
      final h = await RecentlyPlayedHarness.create(clock: timers.clock);
      await h.open(allTracks);
      await timers.elapse(const Duration(hours: 8, minutes: 31));
      final state = await h.shows(
        allTracks,
        (state) => state.details(MediaKind.tracks)['Yarrow'] == 'yesterday',
      );
      expect(state.details(MediaKind.tracks)['Jade'], 'yesterday');
      expect(state.details(MediaKind.tracks)['Reed'], 'Tuesday');
      expect(h.snapshots.asked, hasLength(1));
    }),
  );
}

void _followTests() {
  test('a loaded row takes a new name where it stands, and a track that left '
      'the library leaves its row', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(allTracks);
    await h.rename('s2', 'Jasper');
    await h.showsNames(allTracks, MediaKind.tracks, [
      ...['Yarrow', 'Jasper', 'Reed', 'Glow', 'Kite', 'Zephyr', 'Fern'],
      ...['Wren', 'Ivy', 'Hail'],
    ]);

    await h.removeFromLibrary(['a5']);
    final state = await h.showsNames(allTracks, MediaKind.tracks, [
      ...['Yarrow', 'Jasper', 'Glow', 'Kite', 'Zephyr', 'Fern', 'Wren'],
      ...['Ivy', 'Hail'],
    ]);
    expect(state.details(MediaKind.tracks)['Glow'], 'Sunday');
    expect(h.snapshots.asked, hasLength(1));
  });

  test('when every loaded row has left the library the next page is read by '
      'itself', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.seedLongHistory();
    final loaded = (await h.open(allTracks)).list(MediaKind.tracks).rows;
    await h.removeFromLibrary([for (final row in loaded) row.item.id]);
    await h.showsNames(allTracks, MediaKind.tracks, [
      ...longNames.skip(loaded.length).take(loaded.length),
    ]);
    expect(h.snapshots.asked, hasLength(1));
  });

  test('a loaded album and a loaded artist take a new name', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    await h.renameAlbum(6, 'Opal');
    await (h.db.update(h.db.artists)..where((artist) => artist.id.equals(6)))
        .write(const ArtistsCompanion(name: Value('Bravado')));
    final state = await h.shows(
      overview,
      (state) =>
          state.names(MediaKind.albums)[1] == 'Opal' &&
          state.names(MediaKind.artists)[2] == 'Bravado',
    );
    expect(state.details(MediaKind.artists)['Bravado'], '1 play');
  });
}

void _emptyTests() {
  for (final place in const [home, overview, allTracks]) {
    test('without a play ${place.runtimeType} says so, in other words with the '
        'filter on', () async {
      final h = await RecentlyPlayedHarness.create(hasHistory: false);
      final state = await h.open(place);
      const none = EmptyStatus(message: 'No recently played items');
      expect({state.status, for (final l in state.lists) l.status}, {none});
      expect((state.canPlay, state.playOffReason), (false, null));

      place is RecentlyPlayedPagePlace
          ? h.commands(place).pressDownloaded()
          : h.commands(place).setDownloadedOnly(true);
      const noDownloads = EmptyStatus(message: 'No downloaded recents');
      final filtered = await h.shows(
        place,
        (state) => state.status == noDownloads,
      );
      expect({for (final l in filtered.lists) l.status}, {noDownloads});
    });
  }
}

void _emptyOfflineTests() {
  test('offline with the filter off a history without a play gives no reason '
      'why Play is off', () async {
    final h = await RecentlyPlayedHarness.create(hasHistory: false);
    await h.open(overview);
    h.goOffline();
    await h.shows(overview, (state) => state.isDownloadedOnly);
    h.commands(overview).pressDownloaded();
    await h.shows(
      overview,
      (state) =>
          state.status ==
          const EmptyStatus(message: 'No recently played items'),
    );
    await h.knowsWhatPlays(overview);
    final state = h.state(overview);
    expect((state.canPlay, state.playOffReason), (false, null));
  });
}

void _failureTests() {
  test(
    'a kind that cannot be read says so beside the others, and a retry reads '
    'only that one',
    () async {
      final h = await RecentlyPlayedHarness.create();
      h.snapshots.isFailing = (key) =>
          (key as RecentsFilterKey).kind == MediaKind.albums;
      final state = await h.open(overview);
      expect(state.list(MediaKind.albums).status, _loadFailed);
      expect(state.names(MediaKind.singles), _sections[MediaKind.singles]);
      expect(state.status, const ReadyStatus());

      h.snapshots
        ..isFailing = ((_) => false)
        ..asked.clear();
      h.commands(overview).retry();
      final whole = await h.showsNames(
        overview,
        MediaKind.albums,
        _sections[MediaKind.albums]!,
      );
      expect(whole.allNames, _sections);
      expect({
        for (final key in h.snapshots.asked) (key as RecentsFilterKey).kind,
      }, everyElement(MediaKind.albums));
    },
  );

  test('a list that could not be renewed keeps its rows and says that they are '
      'not up to date', () async {
    final h = await RecentlyPlayedHarness.create();
    for (final place in const <RecentlyPlayedPlace>[
      overview,
      home,
      RecentlyPlayedFullList(.albums),
    ]) {
      h.snapshots.isFailing = (_) => false;
      final before = (await h.open(place)).names(MediaKind.albums);
      expect(before, containsAllInOrder(_sections[MediaKind.albums]!));
      h.snapshots.isFailing = (key) =>
          (key as RecentsFilterKey).kind == MediaKind.albums;
      h.commands(place).takeSnapshot();
      final state = await h.shows(
        place,
        (state) => state.list(MediaKind.albums).failedUpdate != null,
      );
      expect(state.names(MediaKind.albums), before);
      expect(
        state.list(MediaKind.albums).failedUpdate,
        const ErrorStatus(
          message: "Couldn't update recently played.",
          canRetry: true,
        ),
      );
      expect(state.list(MediaKind.albums).moreStatus, const ReadyStatus());
    }
  });
}

void _filterTests() {
  for (final kind in MediaKind.values) {
    test('the filter that the full list of ${kind.name} is opened with is on '
        'from its first snapshot', () async {
      final h = await RecentlyPlayedHarness.create();
      final place = RecentlyPlayedFullList(kind, downloadedOnly: true);
      final state = await h.open(place);
      expect(state.isDownloadedOnly, isTrue);
      expect(state.names(kind), playedOnDevice[kind]);
      expect(h.snapshots.asked, [(downloadedOnly: true, kind: kind)]);
    });
  }

  test('a section takes the filter it is handed, and a page only that of its '
      'own button', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(home);
    await h.open(overview);
    h.commands(overview)
      ..setDownloadedOnly(true)
      ..takeSnapshot();
    h.commands(home)
      ..pressDownloaded()
      ..setDownloadedOnly(false);
    await h.container.pump();
    expect(h.state(overview).isDownloadedOnly, isFalse);
    expect(h.state(home).isDownloadedOnly, isFalse);

    h.commands(home).setDownloadedOnly(true);
    await h.showsNames(home, MediaKind.albums, ['Sand', 'Olive']);
    h.commands(overview).pressDownloaded();
    final page = await h.showsNames(overview, MediaKind.tracks, [
      ...['Glow', 'Wren'],
    ]);
    expect(page.isDownloadedOnly, isTrue);
  });
}

void _offlineFilterTests() {
  test('a page opened offline starts with the filter on until the device is '
      'online again, and a section with it off', () async {
    final h = await RecentlyPlayedHarness.create(offline: true);
    await h.open(home);
    final state = await h.open(overview);
    expect(state.isDownloadedOnly, isTrue);
    expect(state.allNames, playedOnDevice);
    expect(
      h.snapshots.asked,
      unorderedEquals([
        ...snapshotOfEach(home),
        ...snapshotOfEach(overview, downloadedOnly: true),
      ]),
    );
    expect(h.state(home).isDownloadedOnly, isFalse);

    h.goOnline();
    await h.shows(overview, (state) => !state.isDownloadedOnly);
  });

  test('going offline turns the filter of a page on and not that of a section; '
      'switched off again it stays off', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(home);
    await h.open(overview);
    h.goOffline();
    await h.showsNames(overview, MediaKind.tracks, ['Glow', 'Wren']);
    expect(h.state(overview).isDownloadedOnly, isTrue);
    expect(h.state(home).isDownloadedOnly, isFalse);

    h.commands(overview).pressDownloaded();
    await h.showsNames(
      overview,
      MediaKind.tracks,
      _sections[MediaKind.tracks]!,
    );
    expect(h.state(overview).isDownloadedOnly, isFalse);
    h.goOnline();
    await h.shows(overview, (state) => state.canRefresh);
    expect(h.state(overview).isDownloadedOnly, isFalse);
  });

  test(
    'a filter that offline turned on goes off online again, and one the user '
    'turned on stays',
    () async {
      final h = await RecentlyPlayedHarness.create();
      const chosen = RecentlyPlayedOverview(downloadedOnly: true);
      await h.open(overview);
      await h.open(chosen);
      h.goOffline();
      await h.shows(overview, (state) => state.isDownloadedOnly);
      h.goOnline();
      await h.shows(overview, (state) => !state.isDownloadedOnly);
      expect((await h.showsRead(overview)).allNames, _sections);
      expect(h.state(chosen).isDownloadedOnly, isTrue);
    },
  );
}

void _togetherTests() {
  test('Home, the page and a full list that are open together keep their own '
      'rows and filter', () async {
    final h = await RecentlyPlayedHarness.create();
    const albums = RecentlyPlayedFullList(MediaKind.albums);
    await h.open(home);
    await h.open(overview);
    await h.open(albums);

    h.commands(albums).pressDownloaded();
    await h.showsNames(albums, MediaKind.albums, ['Sand', 'Olive']);
    expect(h.state(home).names(MediaKind.albums), played[MediaKind.albums]);
    expect(h.state(overview).allNames, _sections);

    await h.playLastOnes();
    h.commands(home).takeSnapshot();
    await h.showsLastOnes(home);
    expect(h.state(overview).allNames, _sections);
    expect(h.state(albums).names(MediaKind.albums), ['Sand', 'Olive']);
    expect(
      [
        for (final p in [home, overview, albums]) h.state(p).isDownloadedOnly,
      ],
      [false, false, true],
    );
  });
}

void _lifeTests() {
  test('a page keeps its rows while it is open and not drawn, and ends when it '
      'is closed', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    h.leave(overview);
    await h.container.pump();
    expect(h.isKept(overview), isTrue);
    expect(h.listen(overview).allNames, _sections);
    expect(h.snapshots.asked, hasLength(4));

    h.leave(overview);
    closeTopPage(h.container);
    await h.container.pump();
    expect(h.isKept(overview), isFalse);
  });

  test('while a page is not drawn its lists do not follow the library, and '
      'they catch up when it is drawn again', () async {
    final h = await RecentlyPlayedHarness.create();
    await h.open(overview);
    final lists = h.container.read(playedListsProvider(overview));
    h.leave(overview);
    await h.container.pump();
    final before = lists[MediaKind.tracks].rows;
    await h.rename('a2', 'Yarrow II');
    // A read set off by the write would be over once this one is.
    await pumpEventQueue();
    await h.db.customSelect('SELECT 1').get();
    await pumpEventQueue();
    expect(lists[MediaKind.tracks].rows, same(before));

    h.listen(overview);
    await h.showsNames(overview, MediaKind.tracks, [
      for (final name in _sections[MediaKind.tracks]!)
        name == 'Yarrow' ? 'Yarrow II' : name,
    ]);
  });

  test(
    'the section of Home stays when it is not drawn, and that under a search '
    'ends',
    () async {
      final h = await RecentlyPlayedHarness.create();
      for (final (place, isKept) in [(home, true), (underSearch, false)]) {
        await h.open(place);
        h.leave(place);
        await h.container.pump();
        expect(h.isKept(place), isKept, reason: '${place.runtimeType}');
      }
      h.navigation.selectTab(ShellTab.search);
      expect(h.listen(home).names(MediaKind.albums), played[MediaKind.albums]);
    },
  );
}
