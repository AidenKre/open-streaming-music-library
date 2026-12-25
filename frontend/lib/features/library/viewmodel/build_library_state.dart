import 'package:frontend/features/library/viewmodel/library_reading.dart';
import 'package:frontend/features/library/viewmodel/library_sorts.dart';
import 'package:frontend/features/library/viewmodel/library_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/track_marks.dart';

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
    status: _status(reading.rows),
    rows: [for (final item in reading.rows.items) _row(item, reading)],
    moreStatus: reading.rows.moreStatus(failure: libraryRowsFailedMessage),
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

LoadStatus _status(PagedRows<LibraryItem> rows) {
  if (rows.items.isNotEmpty) return const ReadyStatus();
  if (rows.failedEmpty) {
    return const ErrorStatus(message: libraryLoadFailedMessage, canRetry: true);
  }
  return rows.loadedEmpty ? const EmptyStatus() : const LoadingStatus();
}

LibraryRow _row(LibraryItem item, LibraryReading reading) => switch (item) {
  ArtistItem() => _artistRow(item, reading),
  AlbumItem() => _albumRow(item, reading.collections[item.id]!),
  TrackItem(:final id, :final track) => _trackRow(track, reading.tracks[id]!),
};

LibraryArtistRow _artistRow(ArtistItem item, LibraryReading reading) {
  final artist = item.artist;
  final marks = reading.collections[item.id]!;
  return LibraryArtistRow(
    id: item.id,
    coverArtId: artist.coverArtId,
    canPlay: marks.canPlay,
    isPlaying: marks.isPlaying,
    download: _downloadOf(marks),
    savedCounts: marks.savedCounts,
    name: artist.name,
    facts: reading.artistFacts[artist.id],
  );
}

LibraryAlbumRow _albumRow(AlbumItem item, CollectionMarks marks) {
  final album = item.album;
  return LibraryAlbumRow(
    id: item.id,
    coverArtId: album.coverArtId,
    canPlay: marks.canPlay,
    isPlaying: marks.isPlaying,
    download: _downloadOf(marks),
    savedCounts: marks.savedCounts,
    title: albumDetailTitle(album),
    artist: album.artist,
    year: album.year,
  );
}

CollectionDownload? _downloadOf(CollectionMarks marks) {
  final counts = marks.savedCounts;
  if (marks.isDownloading) return CollectionDownloading(counts: counts);
  if (counts == null) return null;
  return counts.total > 0 && counts.saved == counts.total
      ? const CollectionDownloaded()
      : const CollectionNotDownloaded();
}

LibraryTrackRow _trackRow(TrackUI track, TrackMarks marks) => LibraryTrackRow(
  id: track.uuidId,
  coverArtId: track.coverArtId,
  canPlay: marks.canPlay,
  isPlaying: marks.isPlaying,
  title: trackTitleOrUnknown(track.title),
  artist: track.artist,
  album: track.album,
  year: track.year,
  length: durationOfSeconds(track.duration),
  download: marks.download,
  offersDownload: marks.offersDownload,
  unsupportedCodec: marks.unsupportedCodec,
  isConverting: marks.isConverting,
);
