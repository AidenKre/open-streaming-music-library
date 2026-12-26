import 'package:frontend/features/library/viewmodel/library_reading.dart';
import 'package:frontend/features/library/viewmodel/library_sorts.dart';
import 'package:frontend/features/library/viewmodel/library_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/library_actions.dart';

/// The state of the Library page from what the model says ([reading]).
/// [isBusy] is whether anything is being started, [isShufflingLibrary] whether
/// that is the shuffled library.
LibraryState buildLibraryState(
  LibraryReading reading, {
  required bool isBusy,
  required bool isShufflingLibrary,
}) {
  final ListQuery(:kind, :sort, :searchText, :filter) = reading.query;
  return LibraryState(
    tab: kind,
    sorts: kind.sorts,
    sort: sort,
    searchText: searchText,
    isDownloadedOnly: filter == LibraryFilter.downloaded,
    counts: reading.counts,
    status: _status(reading.rows, searchText: searchText),
    rows: [for (final item in reading.rows.items) _row(item, reading)],
    moreStatus: reading.rows.moreStatus(failure: libraryRowsFailedMessage),
    alwaysShowsRowMenu: reading.alwaysShowsRowMenu,
    canPlay: reading.canPlay ?? false,
    playOffReason: playOffReasonOfList(
      isOffline: reading.isOffline,
      onlyDownloadsPlay: reading.onlyDownloadsPlay,
      canPlay: reading.canPlay,
    ),
    isBusy: isBusy,
    shuffleLibrary: reading.shuffle?.withBusy(isShufflingLibrary),
    syncLine: reading.syncLine,
    canRefresh: !reading.isOffline,
  );
}

LoadStatus _status(PagedRows<LibraryItem> rows, {required String searchText}) {
  if (rows.items.isNotEmpty) return const ReadyStatus();
  if (rows.hasOnlyFailed) {
    return const ErrorStatus(message: libraryLoadFailedMessage, canRetry: true);
  }
  if (!rows.isSettledEmpty) return const LoadingStatus();
  return EmptyStatus(
    message: searchText.isEmpty ? null : 'No results for “$searchText”.',
  );
}

LibraryRow _row(LibraryItem item, LibraryReading reading) => switch (item) {
  ArtistItem() => _artistRow(item, reading),
  AlbumItem() => libraryAlbumRowOf(item.album, reading.collections[item.id]!),
  TrackItem(:final id, :final track) => libraryTrackRowOf(
    track,
    reading.tracks[id]!,
  ),
};

LibraryArtistRow _artistRow(ArtistItem item, LibraryReading reading) {
  final artist = item.artist;
  final marks = reading.collections[item.id]!;
  return LibraryArtistRow(
    id: item.id,
    coverArtId: artist.coverArtId,
    canPlay: marks.canPlay,
    isPlaying: marks.isPlaying,
    download: marks.download,
    savedCounts: marks.savedCounts,
    name: artist.name,
    facts: reading.artistFacts[artist.id],
  );
}
