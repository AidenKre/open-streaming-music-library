import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/ui/albums_page.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/conversions_page.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/downloading_page.dart';
import 'package:frontend/ui/duplicates/duplicates_page.dart';
import 'package:frontend/ui/feed/see_all_recents_page.dart';
import 'package:frontend/ui/get_info_page.dart';
import 'package:frontend/ui/integrations/integrations_page.dart';
import 'package:frontend/ui/listening_stats_page.dart';
import 'package:frontend/ui/manage_library/manage_library_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/settings/sync_diagnostics_page.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/tracks_page.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';

import '../../architecture/layering_rules.dart';
import '../../helpers/pump_app.dart';
import 'destination_switch_harness.dart';

void main() {
  _everyDestination();
  _libraryPages();
  _listPages();
  _scopePages();
  _sessionPages();
}

void _everyDestination() {
  group('every destination', () {
    testWidgets('is mapped to something that opens', (tester) async {
      expect(
        {for (final d in everyDestination) '${d.runtimeType}'},
        appSources.subclassesOf('Destination'),
        reason: 'add a new destination to everyDestination',
      );

      final h = await SwitchHarness.pump(tester);
      for (final destination in everyDestination) {
        final tabTop = h.top(h.tab);
        final sessionTop = h.top(h.session);
        final effects = h.browser.opened.length + h.conversions.calls.length;
        await h.open(destination);
        final opened =
            !identical(h.top(h.tab), tabTop) ||
            !identical(h.top(h.session), sessionTop) ||
            h.browser.opened.length + h.conversions.calls.length > effects;
        expect(opened, isTrue, reason: '$destination opened nothing');
        h.closeAll();
        await tester.idle();
      }
      await teardownTree(tester);
    });
  });
}

void _libraryPages() {
  group('old library pages', () {
    testWidgets('each library tab opens its browse page', (tester) async {
      final h = await SwitchHarness.pump(tester);
      final pages = {
        MediaKind.artists: isA<ArtistsBrowsePage>(),
        MediaKind.albums: isA<AlbumsBrowsePage>(),
        // The old albums grid is where singles are listed.
        MediaKind.singles: isA<AlbumsBrowsePage>(),
        MediaKind.tracks: isA<TracksBrowsePage>(),
      };
      expect(pages.keys, MediaKind.values);
      for (final MapEntry(key: tab, value: page) in pages.entries) {
        expect(await h.onTab(OpenLibrary(tab: tab)), page, reason: '$tab');
      }
      await teardownTree(tester);
    });

    testWidgets('downloaded only opens the old Downloaded page; pick mode '
        'opens the tracks, where the old per-track actions are', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      expect(
        await h.onTab(const OpenLibrary(downloadedOnly: true)),
        isA<DownloadedTracksPage>(),
      );
      for (final pick in PickPurpose.values) {
        expect(
          await h.onTab(OpenLibrary(pick: pick)),
          isA<TracksBrowsePage>(),
          reason: '$pick',
        );
      }
      await teardownTree(tester);
    });
  });
}

void _listPages() {
  group('old list pages', () {
    testWidgets('recently played and its See all carry the Downloaded value', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      Future<bool> downloaded(Destination d) async =>
          (await h.onTab(d) as SeeAllRecentsPage).initialDownloaded;

      expect(await downloaded(const OpenRecentlyPlayed()), isFalse);
      const kind = RecentlyPlayedSeeAll(MediaKind.tracks);
      expect(await downloaded(const OpenSeeAll(kind)), isFalse);
      expect(
        await downloaded(const OpenSeeAll(kind, downloadedOnly: true)),
        isTrue,
      );
      await teardownTree(tester);
    });

    testWidgets('recently added, which has no old page, opens the tracks', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      for (final destination in const [
        OpenRecentlyAdded(),
        OpenSeeAll(RecentlyAddedSeeAll(MediaKind.albums)),
      ]) {
        expect(await h.onTab(destination), isA<TracksBrowsePage>());
      }
      await teardownTree(tester);
    });

    testWidgets('search and its See all open the old search page with a back '
        'bar', (tester) async {
      final h = await SwitchHarness.pump(tester);
      for (final destination in const [
        OpenSearch(),
        OpenSeeAll(SearchSeeAll(MediaKind.artists, query: 'a')),
      ]) {
        final page = await h.onTab(destination) as Scaffold;
        expect(page.appBar, isA<AppBar>());
        expect(page.body, isA<SearchPage>());
      }
      await teardownTree(tester);
    });

    testWidgets('statistics and a ranking open the old statistics page', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      expect(await h.onTab(const OpenStats()), isA<ListeningStatsPage>());
      for (final kind in RankingKind.values) {
        final ranking = OpenRanking(kind, const LocalAllTimeRange());
        expect(await h.onTab(ranking), isA<ListeningStatsPage>());
      }
      await teardownTree(tester);
    });
  });
}

void _scopePages() {
  group('old pages of one item', () {
    testWidgets('an album opens its old track list under its name', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      for (final destination in <Destination>[
        const OpenAlbum(albumScope),
        const OpenGetInfo(albumScope),
        const OpenConvert(albumScope),
      ]) {
        final page = await h.onTab(destination) as Scaffold;
        expect(((page.appBar! as AppBar).title! as Text).data, 'Air');
        expect((page.body! as TracksPage).album, albumScope);
      }
      await teardownTree(tester);
    });

    testWidgets('an artist opens their old album grid under their name', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      for (final destination in <Destination>[
        const OpenArtist(artistScope),
        const OpenGetInfo(artistScope),
        const OpenConvert(artistScope),
      ]) {
        final page = await h.onTab(destination) as Scaffold;
        expect(((page.appBar! as AppBar).title! as Text).data, 'Ann');
        expect((page.body! as AlbumsPage).artistId, 4);
      }
      await teardownTree(tester);
    });

    testWidgets('an album or artist gone from the library opens nothing', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      final before = h.top(h.tab);
      await h.open(const OpenAlbum(AlbumScope(artistId: 4, albumId: 77)));
      await h.open(const OpenArtist(ArtistScope(artistId: 77)));
      expect(h.top(h.tab), same(before));
      expect(h.top(h.session).isFirst, isTrue);
      await teardownTree(tester);
    });

    testWidgets('Get info on a track opens the old inspector; several tracks '
        'open the track list', (tester) async {
      final h = await SwitchHarness.pump(tester);
      final info = await h.onTab(OpenGetInfo(songScope)) as GetInfoPage;
      expect(info.track, same(song));
      expect(await h.onTab(OpenGetInfo(songsScope)), isA<TracksBrowsePage>());
      expect(await h.onTab(OpenConvert(songsScope)), isA<TracksBrowsePage>());
      await teardownTree(tester);
    });
  });
}

void _sessionPages() {
  group('old session pages', () {
    testWidgets('open above the shell', (tester) async {
      final h = await SwitchHarness.pump(tester);
      final pages = <Destination, Matcher>{
        const OpenSettings(): isA<SettingsPage>(),
        const OpenChangeServer(): isA<SettingsPage>(),
        const OpenSyncDiagnostics(): isA<SyncDiagnosticsPage>(),
        const OpenIntegrations(): isA<IntegrationsPage>(),
        const OpenUploads(): isA<UploadsPage>(),
        // A file list needs the Uploads page it is opened from.
        const OpenUploadChildren(batchUuid: 'b1', itemUuid: 'i1'):
            isA<UploadsPage>(),
        const OpenManageLibrary(): isA<ManageLibraryPage>(),
        const OpenDeletionJobs(): isA<ManageLibraryPage>(),
        const OpenDuplicates(): isA<DuplicatesPage>(),
        const OpenDownloads(): isA<DownloadingPage>(),
        const OpenConversions(): isA<ConversionsPage>(),
      };
      for (final MapEntry(key: destination, value: page) in pages.entries) {
        expect(await h.onSession(destination), page, reason: '$destination');
      }
      await teardownTree(tester);
    });

    testWidgets('upload review keeps its batch, run, start and later batches', (
      tester,
    ) async {
      final h = await SwitchHarness.pump(tester);
      final page = await h.onSession(
        OpenUploadReview(
          batchUuid: 'b1',
          runId: 'r1',
          startAt: 'i2',
          moreBatches: const ['b2', 'b3'],
        ),
      );
      page as UploadReviewPage;
      expect(page.batchUuid, 'b1');
      expect(page.runId, 'r1');
      expect(page.startAt, 'i2');
      expect(page.moreBatches, ['b2', 'b3']);
      await teardownTree(tester);
    });
  });
}
