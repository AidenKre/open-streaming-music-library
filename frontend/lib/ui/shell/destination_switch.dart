import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/external_browser.dart';
import 'package:frontend/ui/convert_flow.dart';
import 'package:frontend/ui/library_actions.dart';
import 'package:frontend/ui/manage_library/deletion_review_controller.dart';
import 'package:frontend/ui/manage_library/deletion_review_sheet.dart';
import 'package:frontend/ui/navigation/library_routes.dart';
import 'package:frontend/ui/selection/track_selection_controller.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/widgets/full_player.dart';
import 'package:frontend/ui/widgets/library_action_menu.dart';
import 'package:frontend/ui/widgets/pending_edits_banner.dart';
import 'package:frontend/ui/widgets/track_tile.dart';

/// Opens [destination]: the one place a destination turns into a route. An
/// unbuilt feature opens its old page; its piece swaps in its own `open...()`.
///
/// [context] is inside a tab's navigator, below the session host, and [ref]
/// outlives the flows started here. Pages go on the navigator of [context];
/// session destinations and sheets go above the shell, on the session's.
///
/// Completes once the page or sheet is up (or the flow is started), never when
/// it closes. A destination naming an album or artist that has left the
/// library opens nothing.
Future<void> openDestination(
  BuildContext context,
  WidgetRef ref,
  Destination destination,
) async {
  void session(SessionDestination page) => openSession(context, page);
  void browse(BrowseDestination page) => openBrowse(context, page);
  BuildContext above() => SessionHost.sheetContext(context);

  switch (destination) {
    case OpenLibrary():
      browse(_libraryPage(destination));
    case OpenAlbum(:final album):
      await _openScope(context, ref, album);
    case OpenArtist(:final artist):
      await _openScope(context, ref, artist);
    case OpenGetInfo(:final subject):
      await _openInfo(context, ref, subject);
    case OpenConvert(:final scope):
      await _openConvert(context, ref, scope);
    case OpenRecentlyPlayed():
      openSeeAllRecents(context, initialDownloaded: false);
    case OpenSeeAll(kind: RecentlyPlayedSeeAll(), :final downloadedOnly):
      openSeeAllRecents(context, initialDownloaded: downloadedOnly);
    case OpenRecentlyAdded() || OpenSeeAll(kind: RecentlyAddedSeeAll()):
      browse(BrowseDestination.tracks);
    case OpenSearch() || OpenSeeAll(kind: SearchSeeAll()):
      openSearchPage(context);
    case OpenStats() || OpenRanking():
      browse(BrowseDestination.listeningStats);
    case OpenPlayer() || OpenQueue():
      showFullPlayer(above());
    case OpenEditConflict():
      showEditIssues(above());
    case OpenSettings() || OpenChangeServer():
      session(SessionDestination.settings);
    case OpenSyncDiagnostics():
      session(SessionDestination.syncDiagnostics);
    case OpenIntegrations():
      session(SessionDestination.integrations);
    case OpenUploads() || OpenUploadChildren():
      session(SessionDestination.uploads);
    case OpenUploadReview():
      openUploadReview(above(), _uploadReview(destination));
    case OpenManageLibrary() || OpenDeletionJobs():
      session(SessionDestination.manageLibrary);
    case OpenDeletionReview(:final request):
      _reviewDeletion(above(), ref, request);
    case OpenDuplicates():
      session(SessionDestination.duplicates);
    case OpenDownloads():
      session(SessionDestination.downloadProgress);
    case OpenConversions():
      session(SessionDestination.conversions);
    case OpenItemMenu(:final subject):
      _openItemMenu(context, ref, subject.scope);
    case OpenExternalLink(:final uri):
      unawaited(ref.read(externalBrowserProvider).open(uri));
  }
}

/// Picking goes to the tracks, where the old per-track actions are.
BrowseDestination _libraryPage(OpenLibrary library) => switch (library) {
  OpenLibrary(pick: PickPurpose()) => BrowseDestination.tracks,
  OpenLibrary(downloadedOnly: true) => BrowseDestination.downloaded,
  OpenLibrary(tab: LibraryTab.artists) => BrowseDestination.artists,
  // The old albums grid is where singles are listed.
  OpenLibrary(tab: LibraryTab.albums || LibraryTab.singles) =>
    BrowseDestination.albums,
  OpenLibrary(tab: LibraryTab.tracks) => BrowseDestination.tracks,
};

Future<void> _openInfo(
  BuildContext context,
  WidgetRef ref,
  LibraryScope scope,
) async {
  if (scope case TrackScope(:final track)) {
    openTrackInfo(context, track);
  } else {
    await _openScope(context, ref, scope);
  }
}

Future<void> _openConvert(
  BuildContext context,
  WidgetRef ref,
  LibraryScope scope,
) async {
  if (scope case TrackScope(:final track)) {
    final above = SessionHost.sheetContext(context);
    unawaited(startConversion(above, ref, track.uuidId));
  } else {
    await _openScope(context, ref, scope);
  }
}

/// The old page showing [scope]; loose tracks are in the track list.
Future<void> _openScope(
  BuildContext context,
  WidgetRef ref,
  LibraryScope scope,
) async {
  final library = ref.read(browseRepositoryProvider);
  switch (scope) {
    case AlbumScope(:final albumId):
      final found = await library.getAlbumsByIds([albumId]);
      if (context.mounted && found.isNotEmpty) {
        openAlbumDetail(context, found.first);
      }
    case ArtistScope(:final artistId):
      final found = await library.getArtistsByIds([artistId]);
      if (context.mounted && found.isNotEmpty) {
        openArtistDetail(context, found.first);
      }
    case TrackScope() || TracksScope():
      openBrowse(context, BrowseDestination.tracks);
  }
}

UploadReviewPage _uploadReview(OpenUploadReview review) => UploadReviewPage(
  batchUuid: review.batchUuid,
  runId: review.runId,
  startAt: review.startAt,
  moreBatches: review.moreBatches,
);

/// A review of just [request]'s tracks, alive as long as its sheet.
void _reviewDeletion(
  BuildContext context,
  WidgetRef ref,
  DeletionRequest request,
) {
  final selection = ref.read(trackSelectionControllerFactoryProvider)();
  for (final track in request.tracks) {
    selection.select(track.uuid, baseRevision: track.baseRevision);
  }
  final review = ref.read(deletionReviewControllerFactoryProvider)(selection);
  unawaited(review.requestPreview());
  unawaited(
    showDeletionReview(context, review, details: request.details).whenComplete(
      () {
        review.dispose();
        selection.dispose();
      },
    ),
  );
}

void _openItemMenu(BuildContext context, WidgetRef ref, LibraryScope scope) {
  final detail = switch (scope) {
    AlbumScope() => OpenAlbum(scope),
    ArtistScope() => OpenArtist(scope),
    TrackScope() || TracksScope() => null,
  };
  // Live: an album's or artist's download counts may still be loading.
  unawaited(
    showLiveLibraryActionMenu(
      context,
      (menu) => buildLibraryActionMenu(
        scope,
        menu.watch(playbackAvailabilityProvider(scope)),
        actions: ref.read(libraryActionsProvider),
        onOpenDetail: detail == null
            ? null
            : () => unawaited(openDestination(context, ref, detail)),
        onGetInfo: scope is TrackScope
            ? () => openTrackInfo(context, scope.track)
            : null,
        extraActions: scope is TrackScope
            ? _conversionEntries(context, ref, menu, scope.track)
            : const [],
      ),
    ),
  );
}

/// The track list's conversion rows, by its rules. [menu] is the sheet's ref;
/// the flows run on [ref] and above the shell, which outlive it.
List<LibraryMenuEntry> _conversionEntries(
  BuildContext context,
  WidgetRef ref,
  WidgetRef menu,
  TrackUI track,
) {
  final job = menu
      .watch(conversionJobsProvider)
      .where((j) => j.uuidId == track.uuidId && j.isActive)
      .firstOrNull;
  final convertible = canConvertTrack(
    isOffline: menu.watch(offlineModeProvider),
    appInfo: menu.watch(appInfoProvider).value,
    codec: track.codec,
  );
  BuildContext above() => SessionHost.sheetContext(context);
  return conversionMenuEntries(
    conversionJob: job,
    onConvert: convertible
        ? () => unawaited(startConversion(above(), ref, track.uuidId))
        : null,
    onCancelConvert: job == null
        ? null
        : () => unawaited(cancelConversion(above(), ref, job.jobId)),
  );
}
