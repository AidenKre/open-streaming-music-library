import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/album/album.dart';
import 'package:frontend/features/artist/artist.dart';
import 'package:frontend/features/deletion_review/deletion_review.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/get_info/get_info.dart';
import 'package:frontend/features/get_info/get_info_viewmodel.dart';
import 'package:frontend/features/item_menu/item_menu.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/recently_added/recently_added.dart';
import 'package:frontend/features/recently_played/recently_played.dart';
import 'package:frontend/features/recently_played/recently_played_viewmodel.dart';
import 'package:frontend/features/settings/settings.dart' show SyncStoragePage;
import 'package:frontend/features/stats/stats.dart';
import 'package:frontend/features/uploads/uploads.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/app/toast_message.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/services/lastfm/lastfm_links.dart';
import 'package:frontend/ui/browse/browse_pages.dart';
import 'package:frontend/ui/conversions_page.dart';
import 'package:frontend/ui/convert_flow.dart';
import 'package:frontend/ui/downloaded_tracks_page.dart';
import 'package:frontend/ui/duplicates/duplicates_page.dart';
import 'package:frontend/ui/integrations/integrations_page.dart';
import 'package:frontend/ui/manage_library/manage_library_page.dart';
import 'package:frontend/ui/search_page.dart';
import 'package:frontend/ui/session/session_host.dart';
import 'package:frontend/ui/settings_page.dart';
import 'package:frontend/ui/shell/app_root.dart';
import 'package:frontend/ui/shell/blocked_server_page.dart';
import 'package:frontend/ui/shell/destination_answer.dart';
import 'package:frontend/ui/shell/frame_top_bar.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/widgets/pending_edits_banner.dart';

/// Answers every [Destination]: the one place that knows its page. Where there
/// is no new page yet, the answer is the old one.
typedef DestinationSwitch = DestinationAnswer Function(Destination destination);

/// The app's [DestinationSwitch]. It only answers: it opens nothing and looks
/// nothing up.
DestinationAnswer answerTo(Destination destination) => switch (destination) {
  OpenLibrary() => _answerToLibrary(destination),
  OpenAlbum(:final album) => _scopePage(album),
  OpenArtist(:final artist) => _scopePage(artist),
  OpenGetInfo(subject: final TrackScope track) => OpensPage(
    GetInfoPage(track: track),
  ),
  OpenGetInfo(subject: final CollectionScope collection) => OpensPage(
    GetInfoCollectionPage(collection: collection),
  ),
  OpenGetInfo(:final subject) => _scopePage(subject),
  OpenConvert(scope: TrackScope(:final track)) => _above(
    (above, ref) => unawaited(startConversion(above, ref, track.uuidId)),
  ),
  OpenConvert(:final scope) => _scopePage(scope),
  OpenRecentlyPlayed(:final downloadedOnly) => _playedPage(
    RecentlyPlayedOverview(downloadedOnly: downloadedOnly),
  ),
  OpenRecentlyAdded(:final downloadedOnly) => OpensPage(
    RecentlyAddedPage(downloadedOnly: downloadedOnly),
  ),
  OpenSearch() => const ShowsTabRoot(ShellTab.search),
  OpenSeeAll() => _seeAllPage(destination),
  OpenStats() => const OpensPage(StatsPage()),
  OpenRanking() => OpensPage(RankingPage(destination)),
  OpenQueue() => const ShowsTabRoot(ShellTab.queue),
  OpenPlayer() => const OpensPage(PlayerPage()),
  OpenEditConflict() => _above((above, _) => showEditIssues(above)),
  OpenSettings() => const OpensAboveFrame(SettingsPage()),
  OpenChangeServer() => const OpensAboveFrame(BlockedServerPage()),
  OpenSyncDiagnostics() => const OpensPage(SyncStoragePage()),
  OpenLicences() => const OpensAboveFrame(LicensePage()),
  OpenIntegrations() => const OpensAboveFrame(IntegrationsPage()),
  OpenUploads() => const OpensPage(UploadsPage()),
  OpenUploadChildren() => OpensPage(UploadChildrenPage(destination)),
  OpenUploadReview() => OpensAboveFrame(_uploadReview(destination)),
  OpenManageLibrary() ||
  OpenDeletionJobs() => const OpensAboveFrame(ManageLibraryPage()),
  OpenDeletionReview(:final request) => RunsAction(openDeletionReview(request)),
  OpenDuplicates() => const OpensAboveFrame(DuplicatesPage()),
  OpenDownloads() => const OpensPage(DownloadsPage()),
  OpenConversions() => const OpensAboveFrame(ConversionsPage()),
  OpenItemMenu(:final subject, :final anchor) => RunsAction(
    openItemMenu(subject, anchor),
  ),
  OpenExternalLink(:final link) => RunsAction(
    (_, ref) => unawaited(_openLink(ref, link)),
  ),
};

/// The switch that opens destinations and builds the pages of the tabs.
final destinationSwitchProvider = Provider<DestinationSwitch>(
  (ref) => answerTo,
);

/// Does at once what the switch answers to [destination]: opens a page through
/// the shared navigation, shows a tab by [showTabRoot], puts an old page on top
/// of all that is on the session host, or runs an action. A page that is on top
/// of the tab it belongs to, or else of the shown one, already is shown there
/// and not opened once more.
/// Before a page or the root of a tab is shown, all that lies above the frame
/// is closed.
///
/// [context] is below the session host and below the frame's `PageFrameScope`,
/// whose panel area the item menu and the deletion review open in. [ref]
/// outlives the actions started here.
void openDestination(
  BuildContext context,
  WidgetRef ref,
  Destination destination,
) {
  final navigation = ref.read(navigationCommandsProvider);
  switch (ref.read(destinationSwitchProvider)(destination)) {
    case OpensPage(:final tab):
      SessionHost.closeAboveRoot(context);
      final shown = ref.read(navigationProvider);
      final target = tab ?? shown.tab;
      final onTop = shown.stackOf(target).lastOrNull;
      if (onTop != null && _isSamePage(onTop, destination)) {
        navigation.selectTab(target);
      } else {
        navigation.open(destination, tab: tab);
      }
    case OpensAboveFrame(:final page):
      SessionHost.push(context, page);
    case ShowsTabRoot(:final tab):
      SessionHost.closeAboveRoot(context);
      showTabRoot(ref, tab);
    case RunsAction(:final run):
      run(context, ref);
  }
}

/// Shows [tab] at its root and answers true, unless one of its pages holds
/// changes that are not saved. Then the pages above that one are closed, and
/// [tab] is shown there. Where that page was on top already, it asks what is to
/// become of the changes, as Back does.
bool showTabRoot(WidgetRef ref, ShellTab tab) {
  final navigation = ref.read(navigationCommandsProvider);
  final pages = ref.read(navigationProvider).openPagesOf(tab);
  for (final page in pages.reversed) {
    final unsaved = _unsavedPageOf(ref, page.destination);
    if (unsaved == null) continue;
    navigation
      ..closeAbove(page)
      ..selectTab(tab);
    if (page == pages.last) unsaved.pressBack();
    return false;
  }
  navigation
    ..popToRoot(tab)
    ..selectTab(tab);
  return true;
}

/// The commands of [page] where its tags were changed and not saved; null for
/// none.
GetInfoCommands? _unsavedPageOf(WidgetRef ref, Destination page) =>
    switch (page) {
      OpenGetInfo(:final subject) => switch (subject) {
        final TrackScope track =>
          ref.read(getInfoStateProvider(track)).hasUnsavedChanges
              ? ref.read(getInfoCommandsProvider(track))
              : null,
        final CollectionScope collection =>
          ref.read(getInfoCollectionStateProvider(collection)).hasUnsavedChanges
              ? ref.read(getInfoCollectionCommandsProvider(collection))
              : null,
        TracksScope() => null,
      },
      _ => null,
    };

/// Whether [page] shows what [destination] opens. An album is one page whatever
/// artist it is named with: a track names it with its own.
bool _isSamePage(Destination page, Destination destination) =>
    switch ((page, destination)) {
      (OpenAlbum(album: final shown), OpenAlbum(:final album)) =>
        shown.albumId == album.albumId,
      _ => page == destination,
    };

/// Opens destinations as the app's [DestinationSwitch] answers them. Its
/// [context] and [ref] are passed on to [openDestination]: the context is below
/// the session host and below the frame's `PageFrameScope`.
class SwitchOpener implements DestinationOpener {
  const SwitchOpener(this.context, this.ref);

  final BuildContext context;
  final WidgetRef ref;

  @override
  bool takesPlaceOfScreen(Destination destination) =>
      ref.read(destinationSwitchProvider)(destination).takesPlaceOfScreen;

  @override
  void open(Destination destination) =>
      openDestination(context, ref, destination);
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

/// An action whose sheets and dialogs open above the frame, on the session's
/// navigator.
RunsAction _above(void Function(BuildContext above, WidgetRef ref) run) =>
    RunsAction((context, ref) => run(SessionHost.sheetContext(context), ref));

/// Opens [link] in the browser of the system, or says that none has opened.
Future<void> _openLink(WidgetRef ref, LastfmLink link) async {
  final effects = ref.read(effectsCommandsProvider);
  if (await ref.read(lastfmLinksProvider).open(link)) return;
  effects.showToast(const ToastMessage(lastfmLinkNotOpenedText));
}

/// Picking goes to the tracks, where the old per-track actions are.
DestinationAnswer _answerToLibrary(OpenLibrary library) => switch (library) {
  OpenLibrary(pick: PickPurpose()) => _inLibrary(const TracksBrowsePage()),
  OpenLibrary(downloadedOnly: true) => _inLibrary(const DownloadedTracksPage()),
  // The tab starts with this list, so it stacks no page.
  OpenLibrary(tab: null || MediaKind.artists) => const ShowsTabRoot(
    ShellTab.library,
  ),
  // The old albums grid is where singles are listed.
  OpenLibrary(tab: MediaKind.albums || MediaKind.singles) => _inLibrary(
    const AlbumsBrowsePage(),
  ),
  OpenLibrary(tab: MediaKind.tracks) => _inLibrary(const TracksBrowsePage()),
};

OpensPage _inLibrary(Widget page) => _oldPage(page, tab: ShellTab.library);

OpensPage _playedPage(RecentlyPlayedPagePlace place) =>
    OpensPage(RecentlyPlayedPage(place: place));

OpensPage _seeAllPage(OpenSeeAll seeAll) => switch (seeAll.kind) {
  RecentlyPlayedSeeAll(:final media) => _playedPage(
    RecentlyPlayedFullList(media, downloadedOnly: seeAll.downloadedOnly),
  ),
  RecentlyAddedSeeAll(:final media) => OpensPage(
    RecentlyAddedPage(tab: media, downloadedOnly: seeAll.downloadedOnly),
  ),
  SearchSeeAll() => _oldPage(
    Scaffold(
      appBar: AppBar(title: const Text('Search')),
      body: const SearchPage(underAppBar: true),
    ),
  ),
};

/// The page showing [scope]; loose tracks are in the old track list.
OpensPage _scopePage(LibraryScope scope) => switch (scope) {
  AlbumScope() => OpensPage(AlbumPage(album: scope)),
  ArtistScope() => OpensPage(ArtistPage(artist: scope)),
  TrackScope() || TracksScope() => _oldPage(const TracksBrowsePage()),
};

UploadReviewPage _uploadReview(OpenUploadReview review) => UploadReviewPage(
  batchUuid: review.batchUuid,
  runId: review.runId,
  startAt: review.startAt,
  moreBatches: review.moreBatches,
);
