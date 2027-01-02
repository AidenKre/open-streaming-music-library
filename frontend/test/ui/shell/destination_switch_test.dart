import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/item_kind.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/destination_switch.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';

import '../../architecture/layering_rules.dart';
import '../../helpers/pump_app.dart';
import 'destination_switch_harness.dart';

void main() {
  _everyDestination();
  _libraryPages();
  _listPages();
  _scopePages();
  _uploadReview();
  _tabDestinations();
  _listOnTop();
  _pageOnTop();
}

void _everyDestination() {
  group('every destination', () {
    test('says what it opens, on which tab, and whether that takes the place '
        'of the screen', () {
      expect(
        {for (final row in destinationRows) '${row.destination.runtimeType}'},
        appSources.subclassesOf('Destination'),
        reason: 'add a new destination to destinationRows',
      );

      for (final row in destinationRows) {
        final answer = answerTo(row.destination);
        final (opensPage, tab, above) = switch (answer) {
          OpensPage(:final tab) => (true, tab, false),
          OpensAboveFrame() => (true, null, true),
          ShowsTabRoot(:final tab) => (false, tab, false),
          RunsAction() => (false, null, false),
        };
        expect(
          (opensPage, tab, above, answer.takesPlaceOfScreen),
          (row.page != null, row.tab, row.above, row.takesPlace),
          reason: '${row.destination.runtimeType}',
        );
      }
    });
  });
}

void _libraryPages() {
  group('old library pages', () {
    test('each library tab opens its browse page', () {
      final pages = {
        MediaKind.albums: isA<AlbumsBrowsePage>(),
        // The old albums grid is where singles are listed.
        MediaKind.singles: isA<AlbumsBrowsePage>(),
        MediaKind.tracks: isA<TracksBrowsePage>(),
      };
      // The artists are the list the tab starts with.
      expect({MediaKind.artists, ...pages.keys}, {...MediaKind.values});
      for (final MapEntry(key: kind, value: page) in pages.entries) {
        final answer = answerTo(OpenLibrary(tab: kind)) as OpensPage;
        expect(answer.page, page, reason: '$kind');
        expect(answer.tab, ShellTab.library, reason: '$kind');
      }
    });

    test('downloaded only opens the old Downloaded page; pick mode '
        'opens the tracks, where the old per-track actions are', () {
      for (final kind in MediaKind.values) {
        final library = OpenLibrary(tab: kind, downloadedOnly: true);
        expect(pageOf(library), isA<DownloadedTracksPage>(), reason: '$kind');
      }
      for (final pick in PickPurpose.values) {
        expect(
          pageOf(OpenLibrary(pick: pick)),
          isA<TracksBrowsePage>(),
          reason: '$pick',
        );
      }
    });
  });
}

void _listPages() {
  group('list pages', () {
    test('recently played and its See all of each kind carry the Downloaded '
        'value', () {
      RecentlyPlayedPagePlace place(Destination destination) =>
          (pageOf(destination) as RecentlyPlayedPage).place;

      for (final isOn in [false, true]) {
        expect(
          place(OpenRecentlyPlayed(downloadedOnly: isOn)),
          RecentlyPlayedOverview(downloadedOnly: isOn),
        );
        for (final kind in MediaKind.values) {
          expect(
            place(OpenSeeAll(RecentlyPlayedSeeAll(kind), downloadedOnly: isOn)),
            RecentlyPlayedFullList(kind, downloadedOnly: isOn),
          );
        }
      }
    });

    test('recently added opens its page, a kind of it at its tab, with the '
        'Downloaded filter as asked', () {
      const albums = RecentlyAddedSeeAll(MediaKind.albums);
      for (final (destination, tab, isDownloadedOnly) in const [
        (OpenRecentlyAdded(), null, false),
        (OpenRecentlyAdded(downloadedOnly: true), null, true),
        (OpenSeeAll(albums), MediaKind.albums, false),
        (OpenSeeAll(albums, downloadedOnly: true), MediaKind.albums, true),
      ]) {
        final answer = answerTo(destination) as OpensPage;
        final page = answer.page as RecentlyAddedPage;
        expect((page.tab, page.downloadedOnly), (tab, isDownloadedOnly));
        // The page has no bar of its own.
        expect(answer.topBar, FrameTopBar.wideOnly);
      }
    });

    test('statistics open their page, and a ranking the page of its kind and '
        'period', () {
      expect(pageOf(const OpenStats()), isA<StatsPage>());
      for (final kind in ItemKind.values) {
        final ranking = OpenRanking(kind, const LocalAllTimeRange());
        expect((pageOf(ranking) as RankingPage).destination, ranking);
      }
    });
  });
}

void _scopePages() {
  group('pages of one item', () {
    test('an album or artist and its conversion open its page', () {
      for (final destination in <Destination>[
        const OpenAlbum(albumScope),
        const OpenConvert(albumScope),
      ]) {
        expect((pageOf(destination) as AlbumPage).album, albumScope);
      }
      for (final destination in <Destination>[
        const OpenArtist(artistScope),
        const OpenConvert(artistScope),
      ]) {
        expect((pageOf(destination) as ArtistPage).artist, artistScope);
      }
    });

    test('Get info on an album or an artist opens its Get info page', () {
      for (final scope in const <CollectionScope>[albumScope, artistScope]) {
        final info = pageOf(OpenGetInfo(scope)) as GetInfoCollectionPage;
        expect(info.collection, scope);
      }
    });

    test('Get info on a track opens its page; several tracks '
        'open the track list', () {
      final info = pageOf(OpenGetInfo(songScope)) as GetInfoPage;
      expect(info.track, songScope);
      expect(pageOf(OpenGetInfo(songsScope)), isA<TracksBrowsePage>());
      expect(pageOf(OpenConvert(songsScope)), isA<TracksBrowsePage>());
    });
  });
}

void _uploadReview() {
  group('old session pages', () {
    test('upload review keeps its batch, run, start and later batches', () {
      final page =
          pageOf(
                OpenUploadReview(
                  batchUuid: 'b1',
                  runId: 'r1',
                  startAt: 'i2',
                  moreBatches: const ['b2', 'b3'],
                ),
              )
              as UploadReviewPage;
      expect(page.batchUuid, 'b1');
      expect(page.runId, 'r1');
      expect(page.startAt, 'i2');
      expect(page.moreBatches, ['b2', 'b3']);
    });
  });
}

const _album = OpenAlbum(AlbumScope(artistId: 4, albumId: 7));
const _artist = OpenArtist(artistScope);

void _tabDestinations() {
  group('from another tab and from its own', () {
    testWidgets('Search is shown at its root', (tester) async {
      final h = await SwitchHarness.pump(tester);
      h.navigation
        ..open(_album, tab: .search)
        ..open(_artist, tab: .home);

      await h.open(const OpenSearch());
      expect(h.state.tab, ShellTab.search);
      expect(h.state.pages, isEmpty);
      expect(h.state.stackOf(.home), [_artist]);

      h.navigation.open(_album);
      await h.open(const OpenSearch());
      expect(h.state.tab, ShellTab.search);
      expect(h.state.pages, isEmpty);
      await teardownTree(tester);
    });

    testWidgets('Library with the list it starts with is shown at its root', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      h.navigation
        ..open(_album, tab: .library)
        ..open(_artist, tab: .home);

      await h.open(const OpenLibrary());
      expect(h.state.tab, ShellTab.library);
      expect(h.state.pages, isEmpty);
      expect(h.state.stackOf(.home), [_artist]);

      await h.open(const OpenLibrary());
      expect(h.state.pages, isEmpty, reason: 'it was at its root');
      h.navigation.open(_album);
      await h.open(const OpenLibrary());
      expect(h.state.tab, ShellTab.library);
      expect(h.state.pages, isEmpty);
      await teardownTree(tester);
    });

    testWidgets('Library with another list or a filter is a page on top of '
        'its tab', (tester) async {
      final h = await SwitchHarness.pump(tester);
      h.navigation
        ..open(_album, tab: .library)
        ..open(_artist, tab: .home);
      const tracks = OpenLibrary(tab: MediaKind.tracks);
      const downloaded = OpenLibrary(downloadedOnly: true);

      await h.open(tracks);
      expect(h.state.tab, ShellTab.library);
      expect(h.state.pages, [_album, tracks]);
      expect(h.state.stackOf(.home), [_artist]);

      await h.open(downloaded);
      expect(h.state.pages, [_album, tracks, downloaded]);
      await teardownTree(tester);
    });

    testWidgets('Queue shows its tab at the root and leaves the other tabs as '
        'they are', (tester) async {
      final h = await SwitchHarness.pump(tester);
      h.navigation
        ..open(_album, tab: ShellTab.queue)
        ..open(_artist, tab: ShellTab.home);

      await h.open(const OpenQueue());
      expect(h.state.tab, ShellTab.queue);
      expect(h.state.pages, isEmpty);
      expect(h.state.stackOf(.home), [_artist]);
      await teardownTree(tester);
    });

    testWidgets('any other page opens on the tab that is shown', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      h.navigation.selectTab(.search);
      await h.open(_album);
      await h.open(_artist);
      expect(h.state.tab, ShellTab.search);
      expect(h.state.pages, [_album, _artist]);
      expect(h.top.isFirst, isTrue, reason: 'nothing is above the shell');
      await teardownTree(tester);
    });

    testWidgets('a page above the frame is on no tab, and gives way to a page '
        'of a tab and to the root of one', (tester) async {
      final h = await SwitchHarness.pump(tester);
      h.navigation.open(_album, tab: .search);
      for (final next in const [_artist, OpenLibrary()]) {
        final (tab, pages) = (h.state.tab, h.state.pages);
        await h.open(const OpenSettings());
        await h.open(const OpenConversions());
        expect((h.state.tab, h.state.pages), (tab, pages), reason: '$next');
        expect(h.top.isFirst, isFalse, reason: '$next');

        await h.open(next);
        expect(h.top.isFirst, isTrue, reason: '$next');
      }
      expect(h.state.stackOf(.search), [_album, _artist]);
      expect(h.state.tab, ShellTab.library);
      await teardownTree(tester);
    });
  });
}

void _listOnTop() {
  group('a tab destination', () {
    testWidgets('a list that is on top of the Library already is shown and not '
        'opened a second time', (tester) async {
      for (final list in const [
        OpenLibrary(tab: MediaKind.albums),
        OpenLibrary(tab: MediaKind.tracks),
        OpenLibrary(downloadedOnly: true),
      ]) {
        final h = await SwitchHarness.pump(tester);
        await h.open(list);
        h.navigation.selectTab(.home);
        await h.open(const OpenSettings());

        await h.open(list);
        expect(h.state.tab, ShellTab.library, reason: '$list');
        expect(h.state.pages, [list], reason: '$list');
        expect(h.top.isFirst, isTrue, reason: 'Settings has given way');

        // Below another page it is not on top, and no other page is a list.
        await h.open(_album);
        await h.open(list);
        expect(h.state.pages, [list, _album, list]);
        await teardownTree(tester);
      }
    });
  });
}

void _pageOnTop() {
  testWidgets(
    'an album or artist that is on top of the shown tab is not opened '
    'a second time, also when a track names the album with another artist, '
    'and what lies above the frame gives way',
    (tester) async {
      const sameAlbum = OpenAlbum(AlbumScope(artistId: 5, albumId: 7));
      const otherAlbum = OpenAlbum(AlbumScope(artistId: 4, albumId: 8));
      const otherArtist = OpenArtist(ArtistScope(artistId: 7));
      for (final (page, again, other) in const [
        (_album, _album, otherAlbum),
        (_album, sameAlbum, _artist),
        (_artist, _artist, otherArtist),
      ]) {
        final h = await SwitchHarness.pump(tester);
        h.navigation.open(page, tab: .home);
        h.navigation.selectTab(.search);
        await h.open(page);
        await h.open(const OpenSettings());

        await h.open(again);
        expect(h.state.tab, ShellTab.search, reason: '$again');
        expect(h.state.pages, [page], reason: '$again');
        expect(h.top.isFirst, isTrue, reason: 'Settings has given way');

        await h.open(other);
        await h.open(page);
        expect(h.state.pages, [page, other, page], reason: 'it was below');
        await teardownTree(tester);
      }
    },
  );
}
