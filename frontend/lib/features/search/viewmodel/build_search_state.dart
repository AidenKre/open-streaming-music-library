import 'package:frontend/features/search/viewmodel/search_reading.dart';
import 'package:frontend/features/search/viewmodel/search_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/search_match.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/library_actions.dart';

/// The state of the Search page from what the model says ([reading]). [isBusy]
/// is whether anything is being started.
SearchState buildSearchState(SearchReading reading, {required bool isBusy}) =>
    SearchState(
      searchText: reading.text,
      isDownloadedOnly: reading.isDownloadedOnly,
      status: searchStatus(reading),
      sections: [
        for (final MapEntry(key: kind, value: list) in reading.lists.entries)
          SearchSection(
            kind: kind,
            rows: _rows(list, reading),
            count: list.count,
            offersSeeAll: (list.count ?? 0) > kind.sectionRows,
          ),
      ],
      moreStatus: reading.lists.values.any((list) => list.rows.failed)
          ? const ErrorStatus(message: libraryRowsFailedMessage, canRetry: true)
          : const ReadyStatus(),
      alwaysShowsRowMenu: reading.alwaysShowsRowMenu,
      isBusy: isBusy,
      syncLine: reading.syncLine,
      canRefresh: !reading.isOffline,
    );

/// The state of a See all page, as [buildSearchState].
SearchSeeAllState buildSearchSeeAllState(
  SearchSeeAllReading reading, {
  required bool isBusy,
}) {
  final (:found, :canPlay, :onlyDownloadsPlay) = reading;
  final MapEntry(key: kind, value: list) = found.lists.entries.single;
  return SearchSeeAllState(
    kind: kind,
    searchText: found.text,
    isDownloadedOnly: found.isDownloadedOnly,
    count: list.count,
    status: searchStatus(found),
    rows: _rows(list, found),
    moreStatus: list.rows.moreStatus(failure: libraryRowsFailedMessage),
    alwaysShowsRowMenu: found.alwaysShowsRowMenu,
    canPlay: canPlay ?? false,
    playOffReason: playOffReasonOfList(
      isOffline: found.isOffline,
      onlyDownloadsPlay: onlyDownloadsPlay,
      canPlay: canPlay,
    ),
    isBusy: isBusy,
    syncLine: found.syncLine,
    canRefresh: !found.isOffline,
  );
}

/// What stands in place of the rows, with the actions it offers.
LoadStatus searchStatus(SearchReading reading) {
  final lists = [for (final list in reading.lists.values) list.rows];
  if (lists.any((rows) => rows.items.isNotEmpty)) return const ReadyStatus();
  if (lists.any((rows) => rows.failed)) return _failedStatus(reading);
  if (reading.libraryCount == 0) return _statusWithoutTracks(reading);
  if (lists.isEmpty) return _statusWithoutSearch(reading);
  if (!lists.every((rows) => rows.isSettledEmpty)) return const LoadingStatus();
  return EmptyStatus(
    message: noResultsMessage(reading.text),
    actions: [if (reading.isHiddenByFilter) PageAction.browseServer],
  );
}

LoadStatus _statusWithoutTracks(SearchReading reading) =>
    switch (reading.hasSynced) {
      true => const EmptyStatus(actions: [PageAction.uploadFiles]),
      false when reading.syncLine is! SyncingLine => const EmptyStatus(
        message: libraryNotSyncedMessage,
      ),
      _ => const LoadingStatus(),
    };

LoadStatus _failedStatus(SearchReading reading) {
  final hasDownloads = (reading.downloadedCount ?? 0) > 0;
  return ErrorStatus(
    message: libraryLoadFailedMessage,
    canRetry: true,
    actions: [
      if (hasDownloads && !reading.isDownloadedOnly) PageAction.playOffline,
      if (hasDownloads) PageAction.shuffleDownloaded,
    ],
  );
}

LoadStatus _statusWithoutSearch(SearchReading reading) {
  final isAllHidden =
      reading.isDownloadedOnly &&
      reading.downloadedCount == 0 &&
      reading.libraryCount != null;
  return isAllHidden
      ? const EmptyStatus(actions: [PageAction.browseServer])
      : const ReadyStatus();
}

List<SearchRow> _rows(SearchListReading list, SearchReading reading) => [
  for (final item in list.rows.items) _row(item, list, reading),
];

SearchRow _row(
  LibraryItem item,
  SearchListReading list,
  SearchReading reading,
) {
  // What stands in place of a missing name was not searched.
  List<LetterRange> matchesIn(String? name) =>
      name == null ? const [] : reading.letters.matchesIn(name);
  return switch (item) {
    ArtistItem(:final id, :final artist) => SearchRow(
      libraryArtistRowOf(
        artist,
        list.collections[id]!,
        facts: list.artistFacts[artist.id],
      ),
      nameMatches: matchesIn(artist.name),
    ),
    AlbumItem(:final id, :final album) => SearchRow(
      libraryAlbumRowOf(album, list.collections[id]!),
      nameMatches: matchesIn(album.name),
      artistMatches: matchesIn(album.artist),
    ),
    TrackItem(:final id, :final track) => SearchRow(
      libraryTrackRowOf(track, reading.tracks[id]!),
      nameMatches: matchesIn(track.title),
      artistMatches: matchesIn(track.artist),
    ),
  };
}
