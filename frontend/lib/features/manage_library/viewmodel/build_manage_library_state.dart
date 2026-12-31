import 'package:frontend/features/manage_library/viewmodel/manage_library_reading.dart';
import 'package:frontend/features/manage_library/viewmodel/manage_library_state.dart';
import 'package:frontend/features/manage_library/viewmodel/track_picks.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/deletion_text.dart';
import 'package:frontend/services/deletion/server_delete_availability.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/library_tools_pages.dart';

/// The state of the page from the list of [query] and the server ([reading])
/// and from what is picked.
ManageLibraryState buildManageLibraryState(
  ManageLibraryReading reading, {
  required ListQuery query,
  required TrackPicks picks,
}) => ManageLibraryState(
  sort: query.sort,
  searchText: query.searchText,
  status: _status(reading, query.searchText),
  rows: [
    for (final track in tracksAmong(reading.rows.items))
      ManagedTrackRow(
        libraryTrackRowOf(track, reading.marks[track.uuidId]!),
        serverBytes: track.masterSizeBytes,
      ),
  ],
  moreStatus: reading.rows.moreStatus(failure: libraryRowsFailedMessage),
  pickedIds: {for (final entry in picks.selection.entries) entry.uuid},
  pickedLength: picks.length,
  pickedBytes: picks.serverBytes,
  deletionText: _deletionText(reading),
  canCheckAgain: canCheckAgain(reading),
  canReviewDeletion: canReviewDeletion(reading, picks),
);

bool canReviewDeletion(ManageLibraryReading reading, TrackPicks picks) =>
    reading.blocked == ServerBlockedReason.none &&
    reading.availability == ServerDeleteAvailability.enabled &&
    !picks.selection.isEmpty;

/// Not offline: the app asks by itself once it is online again.
bool canCheckAgain(ManageLibraryReading reading) =>
    reading.availability != ServerDeleteAvailability.checking &&
    reading.availability != ServerDeleteAvailability.enabled &&
    !reading.isOffline &&
    libraryToolsRetryHelps(reading.blocked);

String _deletionText(ManageLibraryReading reading) =>
    serverDeletionBlockedText(reading.blocked) ??
    switch (reading.availability) {
      ServerDeleteAvailability.checking => deletionCheckingBannerText(),
      ServerDeleteAvailability.notOffered => unavailableText(
        DeleteJobsUnavailableReason.notAdvertised,
      ),
      ServerDeleteAvailability.switchedOff => unavailableText(
        DeleteJobsUnavailableReason.switchedOff,
      ),
      ServerDeleteAvailability.unreachable => deletionUnreachableBannerText(),
      ServerDeleteAvailability.enabled => deletionEnabledBannerText(),
    };

LoadStatus _status(ManageLibraryReading reading, String searchText) {
  final rows = reading.rows;
  if (rows.items.isNotEmpty) return const ReadyStatus();
  if (rows.hasOnlyFailed) {
    return const ErrorStatus(message: libraryLoadFailedMessage, canRetry: true);
  }
  if (!rows.isSettledEmpty) return const LoadingStatus();
  return searchText.isEmpty || reading.libraryCount == 0
      ? statusOfEmptyLibrary(
          hasSynced: reading.hasSynced,
          syncLine: reading.syncLine,
        )
      : EmptyStatus(message: noResultsMessage(searchText));
}
