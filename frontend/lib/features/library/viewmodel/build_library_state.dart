import 'package:frontend/features/library/viewmodel/library_mode.dart';
import 'package:frontend/features/library/viewmodel/library_reading.dart';
import 'package:frontend/features/library/viewmodel/library_sorts.dart';
import 'package:frontend/features/library/viewmodel/library_state.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/byte_text.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/facts_text.dart';
import 'package:frontend/models/known_total.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/ui/album_file_facts.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/codec_support.dart' show AudioCodecFamily;
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/library_selection.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/library_actions.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/quality_presets.dart';

/// The state of the Library page from what the model says ([reading]).
/// [isBusy] is whether anything is being started, [isShufflingLibrary] whether
/// that is the shuffled library. [selection] is empty while a tap picks no row.
LibraryState buildLibraryState(
  LibraryReading reading, {
  required bool isBusy,
  required bool isShufflingLibrary,
  required LibrarySelection selection,
  required int openings,
}) {
  final ListQuery(:kind, :sort, :searchText, :filter) = reading.query;
  final picked = selection.summary(filter: filter);
  return LibraryState(
    tab: kind,
    sorts: kind.sorts,
    sort: sort,
    searchText: searchText,
    filter: filter,
    counts: reading.counts,
    status: _status(reading),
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
    mode: reading.mode,
    selectedIds: selection.idsOf(kind),
    picked: picked,
    deleteDownloadsLabel: filter == LibraryFilter.downloaded
        ? deleteDownloadsLabel(picked.downloadedCount)
        : null,
    offersPickAction: reading.pick.isOffered,
    pickedSize: _pickedSize(
      selection.tracks(filter: filter),
      reading.mode,
      downloadQuality: reading.pick.downloadQuality,
    ),
    badges: {
      for (final item in reading.rows.items)
        if (item is AlbumItem) item.id: ?_badge(item, reading),
    },
    onDeviceIds: {
      for (final item in reading.rows.items)
        if (!selection.takes(item)) item.id,
    },
    openings: openings,
  );
}

LoadStatus _status(LibraryReading reading) {
  final LibraryReading(:rows, :query, :isHiddenByFilter) = reading;
  if (rows.items.isNotEmpty) return const ReadyStatus();
  if (rows.hasOnlyFailed) {
    return statusOfFailedLibrary(
      downloadedCount: reading.downloadedCount,
      offersFilter:
          reading.mode is! PickMode && query.filter != LibraryFilter.downloaded,
    );
  }
  final isLibraryEmpty = reading.isLibraryEmpty;
  if (!rows.isSettledEmpty ||
      isLibraryEmpty == null ||
      isHiddenByFilter == null) {
    return const LoadingStatus();
  }
  if (isLibraryEmpty) {
    return statusOfEmptyLibrary(
      hasSynced: reading.hasSynced,
      syncLine: reading.syncLine,
      actions: const [PageAction.uploadFiles],
    );
  }
  return EmptyStatus(
    message: query.searchText.isEmpty
        ? _nothingPassesMessage(query.filter)
        : noResultsMessage(query.searchText),
    actions: [if (isHiddenByFilter) PageAction.browseServer],
  );
}

/// What an empty list says of a library with music, without a search text.
String? _nothingPassesMessage(LibraryFilter filter) => switch (filter) {
  LibraryFilter.all || LibraryFilter.downloaded => null,
  LibraryFilter.notOnDevice => 'Everything here is already on this device.',
  LibraryFilter.flacOnly => 'There are no FLAC files here.',
};

String? _pickedSize(
  List<TrackUI>? tracks,
  LibraryMode mode, {
  required String? downloadQuality,
}) {
  if (mode is! PickMode || tracks == null) return null;
  // A download leaves out the tracks that are on this device.
  final counted = mode.takesDownloaded
      ? tracks
      : [
          for (final track in tracks)
            if (!track.isDownloaded) track,
        ];
  if (counted.isEmpty) return null;
  if (downloadQuality == null || downloadQuality == originalQuality) {
    return _sizeText(totalMasterSizeBytes(counted));
  }
  final size = _sizeText(
    knownTotal(
      counted.map(
        (track) => expectedTrackDownloadBytes(track, quality: downloadQuality),
      ),
    ),
  );
  return size == null ? null : 'about $size';
}

String? _sizeText(int? bytes) =>
    bytes == null ? null : formatBytesBriefly(bytes);

String? _badge(AlbumItem item, LibraryReading reading) =>
    switch (reading.mode) {
      BrowseMode() || SelectMode() => null,
      PickMode(purpose: PickPurpose.download) => _savedText(
        reading.collections[item.id]!.savedCounts,
      ),
      PickMode(purpose: PickPurpose.convert) => _filesText(
        reading.pick.albumFiles[item.album.id],
      ),
    };

String? _savedText(({int saved, int total})? counts) => switch (counts) {
  null || (saved: 0, total: _) => null,
  (:final saved, :final total) when saved == total => 'On device',
  (:final saved, :final total) =>
    '${formatCount(saved)} of ${formatCount(total)}',
};

String? _filesText(AlbumFileFacts? files) => joinKnownFacts([
  AudioCodecFamily.labelOf(files?.codec),
  _sizeText(files?.masterSizeBytes),
]);

LibraryRow _row(LibraryItem item, LibraryReading reading) => switch (item) {
  ArtistItem(:final id, :final artist) => libraryArtistRowOf(
    artist,
    reading.collections[id]!,
    facts: reading.artistFacts[artist.id],
  ),
  AlbumItem() => libraryAlbumRowOf(item.album, reading.collections[item.id]!),
  TrackItem(:final id, :final track) => libraryTrackRowOf(
    track,
    reading.tracks[id]!,
  ),
};
