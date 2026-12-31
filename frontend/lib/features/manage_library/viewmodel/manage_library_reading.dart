import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/deletion/server_delete_availability.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/search_text.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the list and of the server.
typedef ManageLibraryReading = ({
  PagedRows<LibraryItem> rows,

  /// Those of the tracks in [rows], by their uuid.
  Map<String, TrackMarks> marks,

  /// How many tracks the library has. Null while that is not known.
  int? libraryCount,

  /// Whether a complete library sync has ended on this device. Null while that
  /// is not known.
  bool? hasSynced,
  SyncLine syncLine,
  ServerDeleteAvailability availability,
  ServerBlockedReason blocked,
  bool isOffline,
});

/// The view model watches this, [manageLibrarySearchTextProvider] and the picks
/// only, so that no change reaches it while its page is not drawn (see
/// `keepWhileOpen`).
final manageLibraryReadingProvider = Provider.autoDispose
    .family<ManageLibraryReading, ListQuery>((ref, query) {
      final rows = ref.watch(libraryRowsProvider(query)).rows;
      final isOffline = ref.watch(offlineModeProvider);
      return (
        rows: rows,
        marks: watchTrackMarks(ref, tracksAmong(rows.items)),
        libraryCount: ref.watch(libraryTrackCountProvider).value,
        hasSynced: ref.watch(libraryCatalogSyncedProvider).value,
        syncLine: ref.watch(syncLineProvider),
        availability: _availability(
          ref.watch(libraryToolsFeatureProvider),
          isOffline: isOffline,
        ),
        blocked: ref.watch(serverBlockedProvider),
        isOffline: isOffline,
      );
    });

/// Being asked again counts as checking, unless deletion is possible already.
ServerDeleteAvailability _availability(
  AsyncValue<AdvertisedFeature<LibraryToolsFeature>?> feature, {
  required bool isOffline,
}) {
  final known = serverDeleteAvailabilityOf(feature, offline: isOffline);
  final isAskedAgain = feature.isLoading && !isOffline;
  return isAskedAgain && known != ServerDeleteAvailability.enabled
      ? ServerDeleteAvailability.checking
      : known;
}

final manageLibrarySearchTextProvider = Provider.autoDispose<SearchText>(
  startSearchText,
);
