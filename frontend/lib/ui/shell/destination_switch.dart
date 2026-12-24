import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/lastfm/lastfm_links.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/conversions_page.dart';
import 'package:frontend/ui/convert_flow.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/downloading_page.dart';
import 'package:frontend/ui/duplicates/duplicates_page.dart';
import 'package:frontend/ui/feed/see_all_recents_page.dart';
import 'package:frontend/ui/get_info_page.dart';
import 'package:frontend/ui/integrations/integrations_page.dart';
import 'package:frontend/ui/listening_stats_page.dart';
import 'package:frontend/ui/manage_library/manage_library_page.dart';
import 'package:frontend/ui/manage_library/open_deletion_review.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/settings/sync_diagnostics_page.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/detail_pages.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';
import 'package:frontend/ui/widgets/full_player.dart';
import 'package:frontend/ui/widgets/library_action_menu.dart';
import 'package:frontend/ui/widgets/pending_edits_banner.dart';
import 'package:frontend/ui/widgets/track_tile.dart';

/// Answers every [Destination]: the one place that knows its page. Where there
/// is no new page yet, the answer is the old one.
typedef DestinationSwitch = DestinationAnswer Function(Destination destination);

/// The app's [DestinationSwitch]. It only answers: it opens nothing and looks
/// nothing up.
DestinationAnswer answerTo(Destination destination) => switch (destination) {
  OpenLibrary() => _answerToLibrary(destination),
  OpenAlbum(:final album) => _oldPage(AlbumDetailPage(album)),
  OpenArtist(:final artist) => _oldPage(ArtistDetailPage(artist)),
  OpenGetInfo(subject: TrackScope(:final track)) => _oldPage(
    GetInfoPage(track: track),
  ),
  OpenGetInfo(:final subject) => _oldPage(_scopePage(subject)),
  OpenConvert(scope: TrackScope(:final track)) => _above(
    (above, ref) => unawaited(startConversion(above, ref, track.uuidId)),
  ),
  OpenConvert(:final scope) => _oldPage(_scopePage(scope)),
  OpenRecentlyPlayed(:final downloadedOnly) => _oldPage(
    SeeAllRecentsPage(initialDownloaded: downloadedOnly),
  ),
  OpenRecentlyAdded() => _oldPage(const TracksBrowsePage()),
  OpenSearch() => const ShowsTabRoot(ShellTab.search),
  OpenSeeAll() => _oldPage(_seeAllPage(destination)),
  OpenStats() || OpenRanking() => _oldPage(const ListeningStatsPage()),
  OpenPlayer() || OpenQueue() => _above(
    (above, _) => showFullPlayer(above),
    takesPlaceOfScreen: true,
  ),
  OpenEditConflict() => _above((above, _) => showEditIssues(above)),
  OpenSettings() || OpenChangeServer() => const OpensAboveFrame(SettingsPage()),
  OpenSyncDiagnostics() => const OpensAboveFrame(SyncDiagnosticsPage()),
  OpenIntegrations() => const OpensAboveFrame(IntegrationsPage()),
  OpenUploads() || OpenUploadChildren() => const OpensAboveFrame(UploadsPage()),
  OpenUploadReview() => OpensAboveFrame(_uploadReview(destination)),
  OpenManageLibrary() ||
  OpenDeletionJobs() => const OpensAboveFrame(ManageLibraryPage()),
  OpenDeletionReview(:final request) => _above(
    (above, ref) => openDeletionReview(above, ref, request),
  ),
  OpenDuplicates() => const OpensAboveFrame(DuplicatesPage()),
  OpenDownloads() => const OpensAboveFrame(DownloadingPage()),
  OpenConversions() => const OpensAboveFrame(ConversionsPage()),
  OpenItemMenu(:final subject) => RunsAction(
    (context, ref) => _openItemMenu(context, ref, subject.scope),
    takesPlaceOfScreen: false,
  ),
  OpenExternalLink(:final link) => RunsAction(
    (_, ref) => unawaited(ref.read(lastfmLinksProvider).open(link)),
    takesPlaceOfScreen: false,
  ),
};

/// The switch that opens destinations and builds the pages of the tabs.
final destinationSwitchProvider = Provider<DestinationSwitch>(
  (ref) => answerTo,
);

/// Does at once what the switch answers to [destination]: opens a page through
/// the shared navigation, shows a tab at its root, puts an old page on top of
/// all that is on the session host, or runs an action. Before a page or the
/// root of a tab is shown, all that lies above the frame is closed.
///
/// [context] is below the session host, and [ref] outlives the actions started
/// here.
void openDestination(
  BuildContext context,
  WidgetRef ref,
  Destination destination,
) {
  final navigation = ref.read(navigationCommandsProvider);
  switch (ref.read(destinationSwitchProvider)(destination)) {
    case OpensPage(:final tab):
      SessionHost.closeAboveRoot(context);
      navigation.open(destination, tab: tab);
    case OpensAboveFrame(:final page):
      SessionHost.push(context, page);
    case ShowsTabRoot(:final tab):
      SessionHost.closeAboveRoot(context);
      navigation
        ..popToRoot(tab)
        ..selectTab(tab);
    case RunsAction(:final run):
      run(context, ref);
  }
}

/// The page of [destination], for a caller above the frame that puts it on top
/// of itself: whether the switch names a tab does not matter. An answer that is
/// no page throws a [StateError].
Widget pageToPush(BuildContext context, Destination destination) {
  final answerOf = ProviderScope.containerOf(
    context,
    listen: false,
  ).read(destinationSwitchProvider);
  return switch (answerOf(destination)) {
    OpensPage(:final page) || OpensAboveFrame(:final page) => page,
    ShowsTabRoot() || RunsAction() => throw StateError(
      '${destination.runtimeType} is no page and cannot be pushed.',
    ),
  };
}

/// A page with an `AppBar` of its own, in a tab.
OpensPage _oldPage(Widget page, {ShellTab? tab}) =>
    OpensPage(page, tab: tab, topBar: FrameTopBar.never);

/// An action whose sheets and dialogs open above the shell, on the session's
/// navigator.
RunsAction _above(
  void Function(BuildContext above, WidgetRef ref) run, {
  bool takesPlaceOfScreen = false,
}) => RunsAction(
  (context, ref) => run(SessionHost.sheetContext(context), ref),
  takesPlaceOfScreen: takesPlaceOfScreen,
);

/// The list that the Library tab starts with is the tab's root, so it stacks no
/// page.
DestinationAnswer _answerToLibrary(OpenLibrary library) =>
    library == const OpenLibrary()
    ? const ShowsTabRoot(ShellTab.library)
    : _oldPage(_libraryPage(library), tab: ShellTab.library);

/// Picking goes to the tracks, where the old per-track actions are.
Widget _libraryPage(OpenLibrary library) => switch (library) {
  OpenLibrary(pick: PickPurpose()) => const TracksBrowsePage(),
  OpenLibrary(downloadedOnly: true) => const DownloadedTracksPage(),
  OpenLibrary(tab: MediaKind.artists) => const ArtistsBrowsePage(),
  // The old albums grid is where singles are listed.
  OpenLibrary(tab: MediaKind.albums || MediaKind.singles) =>
    const AlbumsBrowsePage(),
  OpenLibrary(tab: MediaKind.tracks) => const TracksBrowsePage(),
};

Widget _seeAllPage(OpenSeeAll seeAll) => switch (seeAll.kind) {
  RecentlyPlayedSeeAll() => SeeAllRecentsPage(
    initialDownloaded: seeAll.downloadedOnly,
  ),
  RecentlyAddedSeeAll() => const TracksBrowsePage(),
  SearchSeeAll() => Scaffold(
    appBar: AppBar(title: const Text('Search')),
    body: const SearchPage(underAppBar: true),
  ),
};

/// The old page showing [scope]; loose tracks are in the track list.
Widget _scopePage(LibraryScope scope) => switch (scope) {
  AlbumScope() => AlbumDetailPage(scope),
  ArtistScope() => ArtistDetailPage(scope),
  TrackScope() || TracksScope() => const TracksBrowsePage(),
};

UploadReviewPage _uploadReview(OpenUploadReview review) => UploadReviewPage(
  batchUuid: review.batchUuid,
  runId: review.runId,
  startAt: review.startAt,
  moreBatches: review.moreBatches,
);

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
            : () => openDestination(context, ref, detail),
        onGetInfo: scope is TrackScope
            ? () => openDestination(context, ref, OpenGetInfo(scope))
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
  final convertible = menu.watch(conversionAvailableProvider(track.codec));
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
