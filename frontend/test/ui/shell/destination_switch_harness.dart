import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/listening_stats.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playback_availability.dart';
import 'package:frontend/models/track_selection.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/external_browser.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/conversion_controller.dart';
import 'package:frontend/ui/edit_controller.dart';
import 'package:frontend/ui/manage_library/deletion_review_controller.dart';
import 'package:frontend/ui/selection/track_selection_controller.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

import '../../helpers/fake_external_browser.dart';
import '../../helpers/fake_library_actions.dart';
import '../fake_conversion_controls.dart';
import '../fake_session_controls.dart';
import '../fake_track_selection_controls.dart';

const album = AlbumUI(id: 9, name: 'Air', artist: 'Ann', artistId: 4);
const artist = ArtistUI(id: 4, name: 'Ann');
const albumScope = AlbumScope(artistId: 4, albumId: 9);
const artistScope = ArtistScope(artistId: 4);
final song = TrackUI(
  uuidId: 'u1',
  title: 'Song',
  artist: 'Ann',
  createdAt: 0,
  lastUpdated: 0,
  duration: 180,
  bitrateKbps: 900,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);
final songScope = TrackScope(song);
final songsScope = TracksScope([song]);
final deletion = DeletionRequest(
  const [SelectedTrack(uuid: 'u1', baseRevision: 3)],
  details: const {
    'u1': ['FLAC'],
  },
);

/// At least one of every destination type.
final everyDestination = <Destination>[
  const OpenLibrary(),
  const OpenAlbum(albumScope),
  const OpenArtist(artistScope),
  const OpenRecentlyPlayed(),
  const OpenRecentlyAdded(),
  const OpenSearch(),
  const OpenSeeAll(RecentlyPlayedSeeAll(MediaKind.tracks)),
  const OpenSeeAll(RecentlyAddedSeeAll(MediaKind.albums)),
  const OpenSeeAll(SearchSeeAll(MediaKind.artists, query: 'a')),
  OpenGetInfo(songScope),
  const OpenEditConflict(),
  const OpenPlayer(),
  const OpenQueue(),
  const OpenSettings(),
  const OpenSyncDiagnostics(),
  const OpenIntegrations(),
  const OpenUploads(),
  const OpenUploadChildren(batchUuid: 'b1', itemUuid: 'i1'),
  OpenUploadReview(batchUuid: 'b1'),
  const OpenManageLibrary(),
  OpenDeletionReview(deletion),
  const OpenDeletionJobs(),
  const OpenDuplicates(),
  const OpenDownloads(),
  const OpenConversions(),
  OpenConvert(songScope),
  const OpenStats(),
  const OpenRanking(RankingKind.albums, LocalAllTimeRange()),
  const OpenChangeServer(),
  OpenItemMenu(LibraryItemSubject(songScope), Rect.zero),
  const OpenExternalLink(LastfmTermsLink()),
];

class _FakeBrowse extends Fake implements BrowseRepository {
  @override
  Future<List<AlbumUI>> getAlbumsByIds(
    List<int> ids, {
    bool downloadedArtOnly = false,
  }) async => [if (ids.contains(album.id)) album];

  @override
  Future<List<ArtistUI>> getArtistsByIds(
    List<int> ids, {
    bool downloadedArtOnly = false,
  }) async => [if (ids.contains(artist.id)) artist];
}

class RecordingSelection extends FakeTrackSelectionControls {
  @override
  void dispose() {
    calls.add('dispose');
    super.dispose();
  }
}

/// A review that stays previewing; records what the switch does with it.
class FakeReview extends Fake implements DeletionReviewControls {
  final calls = <String>[];

  @override
  Future<void> requestPreview() async => calls.add('requestPreview');

  @override
  void dispose() => calls.add('dispose');
}

/// A tab navigator under the session host, as the shell mounts them, with
/// every model behind the old pages faked. No page is built unless a test
/// pumps: [pageOf] reads what a pushed route would build.
class SwitchHarness {
  SwitchHarness(this.tester);

  final WidgetTester tester;
  final actions = FakeLibraryActions();
  final browser = FakeExternalBrowser();
  final conversions = FakeConversionControls();
  final selection = RecordingSelection();
  final review = FakeReview();
  TrackSelectionControls? reviewedSelection;

  final _tabKey = GlobalKey<NavigatorState>();
  late BuildContext context;
  late WidgetRef ref;

  NavigatorState get tab => _tabKey.currentState!;

  NavigatorState get session =>
      _tabKey.currentContext!.findAncestorStateOfType<NavigatorState>()!;

  static Future<SwitchHarness> pump(WidgetTester tester) async {
    final h = SwitchHarness(tester);
    await tester.pumpWidget(h._app());
    await tester.pump();
    return h;
  }

  Widget _app() => ProviderScope(
    overrides: [
      sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      browseRepositoryProvider.overrideWithValue(_FakeBrowse()),
      libraryActionsProvider.overrideWithValue(actions),
      externalBrowserProvider.overrideWithValue(browser),
      conversionControlsProvider.overrideWithValue(conversions),
      trackSelectionControllerFactoryProvider.overrideWithValue(
        () => selection,
      ),
      deletionReviewControllerFactoryProvider.overrideWithValue((picked) {
        reviewedSelection = picked;
        return review;
      }),
      playbackAvailabilityProvider.overrideWith(
        (ref, scope) =>
            PlaybackAvailability.of(offline: false, downloaded: 1, total: 1),
      ),
      conflictedEditIssuesProvider.overrideWith((ref) async => <EditIssue>[]),
      rejectedEditIssuesProvider.overrideWith((ref) async => <EditIssue>[]),
    ],
    child: MaterialApp(home: SessionHost(root: _tabRoot())),
  );

  Widget _tabRoot() => Navigator(
    key: _tabKey,
    onGenerateRoute: (_) => MaterialPageRoute<void>(
      builder: (_) => Consumer(
        builder: (context, ref, _) {
          this.context = context;
          this.ref = ref;
          return const Scaffold(body: Text('host'));
        },
      ),
    ),
  );

  Route<dynamic> top(NavigatorState navigator) {
    late Route<dynamic> found;
    navigator.popUntil((route) {
      found = route;
      return true;
    });
    return found;
  }

  /// Runs the switch and requires it to finish with nothing closed.
  Future<void> open(Destination destination) async {
    var done = false;
    unawaited(
      openDestination(context, ref, destination).then((_) => done = true),
    );
    await tester.idle();
    expect(done, isTrue, reason: '$destination completes once it is up');
  }

  static Widget pageOf(Route<dynamic> route) {
    final context = route.navigator!.context;
    return switch (route) {
      MaterialPageRoute(:final builder) => builder(context),
      ModalBottomSheetRoute(:final builder) => builder(context),
      _ => fail('unexpected route $route'),
    };
  }

  /// Opens [destination], which must push on [on] and not on [other].
  Future<Widget> _pushed(
    Destination destination,
    NavigatorState on,
    NavigatorState other,
  ) async {
    final before = top(on);
    final untouched = top(other);
    await open(destination);
    expect(top(on), isNot(same(before)), reason: '$destination pushes');
    expect(top(other), same(untouched), reason: '$destination: one navigator');
    return pageOf(top(on));
  }

  Future<Widget> onTab(Destination destination) =>
      _pushed(destination, tab, session);

  Future<Widget> onSession(Destination destination) =>
      _pushed(destination, session, tab);

  void closeAll() {
    tab.popUntil((route) => route.isFirst);
    session.popUntil((route) => route.isFirst);
  }
}
