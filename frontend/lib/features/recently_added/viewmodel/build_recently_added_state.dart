import 'package:frontend/features/recently_added/viewmodel/recently_added_reading.dart';
import 'package:frontend/features/recently_added/viewmodel/recently_added_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/condition_texts.dart';
import 'package:frontend/models/device_time_text.dart';
import 'package:frontend/models/list_query.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/recently_added_item.dart';
import 'package:frontend/models/ui/library_row.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/browse/paged_window.dart';
import 'package:frontend/services/library_actions.dart';

/// The state of a page or section from what the model says ([reading]), with
/// its words as of [nowUtcMs]. [isBusy] is whether anything is being started.
RecentlyAddedState buildRecentlyAddedState(
  RecentlyAddedReading reading, {
  required int nowUtcMs,
  required bool isBusy,
}) => RecentlyAddedState(
  status: _status(reading),
  content: _content(reading, nowUtcMs),
  moreStatus: _moreStatus(reading),
  count: reading.count,
  isDownloadedOnly: reading.isDownloadedOnly,
  canPlay: reading.canPlay ?? false,
  playOffReason: playOffReasonOfList(
    isOffline: reading.isOffline,
    onlyDownloadsPlay: reading.onlyDownloadsPlay,
    canPlay: reading.canPlay,
  ),
  isBusy: isBusy,
  syncLine: reading.syncLine,
  canRefresh: !reading.isOffline,
);

extension on RecentlyAddedReading {
  bool get isDownloadedOnly => shown.filter == LibraryFilter.downloaded;

  Iterable<PagedRows<RecentlyAddedItem>> get rows =>
      lists.values.map((list) => list.rows);
}

LoadStatus _status(RecentlyAddedReading reading) {
  final rows = reading.rows;
  final hasRows = rows.any((list) => list.items.isNotEmpty);
  if (rows.any((list) => hasRows ? list.failedEmpty : list.failed)) {
    return const ErrorStatus(message: libraryLoadFailedMessage, canRetry: true);
  }
  if (hasRows) {
    return rows.every((list) => list.hasFirstRows)
        ? const ReadyStatus()
        : const LoadingStatus();
  }
  return rows.every((list) => list.isSettledEmpty)
      ? _emptyStatus(reading)
      : const LoadingStatus();
}

LoadStatus _emptyStatus(RecentlyAddedReading reading) {
  final hasMusic = reading.hasMusic;
  if (hasMusic == null) return const LoadingStatus();
  if (!hasMusic) return const EmptyStatus();
  final what = switch (reading.shown.tab) {
    null => 'music',
    MediaKind.artists => 'artists',
    MediaKind.albums => 'albums',
    MediaKind.singles => 'singles',
    MediaKind.tracks => 'tracks',
  };
  return EmptyStatus(
    message: reading.isDownloadedOnly ? 'No downloaded $what' : 'No $what yet',
  );
}

LoadStatus _moreStatus(RecentlyAddedReading reading) {
  final (:tab, :hasOnlyFirstRows, sort: _, filter: _) = reading.shown;
  if (tab != null && !hasOnlyFirstRows) {
    return reading.rows.single.moreStatus(failure: libraryRowsFailedMessage);
  }
  return reading.rows.any((list) => list.failed)
      ? const ErrorStatus(message: libraryRowsFailedMessage, canRetry: true)
      : const ReadyStatus();
}

RecentlyAddedContent _content(RecentlyAddedReading reading, int nowUtcMs) {
  final (:tab, :sort, filter: _, hasOnlyFirstRows: _) = reading.shown;
  List<RecentlyAddedRow<R>> rowsOf<R extends LibraryRow>(MediaKind kind) => [
    for (final item in reading.lists[kind]!.rows.items)
      if (_row(item, reading) case final R row)
        RecentlyAddedRow(row, added: _added(item, nowUtcMs)),
  ];
  if (tab != null) {
    return RecentlyAddedList(kind: tab, sort: sort, rows: rowsOf(tab));
  }
  return RecentlyAddedOverview(
    artists: rowsOf(MediaKind.artists),
    albums: rowsOf(MediaKind.albums),
    singles: rowsOf(MediaKind.singles),
    tracks: rowsOf(MediaKind.tracks),
  );
}

/// The library has the times in seconds.
String _added(RecentlyAddedItem item, int nowUtcMs) =>
    'Added ${howLongAgo(item.addedAt * 1000, nowUtcMs: nowUtcMs)}';

LibraryRow _row(RecentlyAddedItem added, RecentlyAddedReading reading) {
  final id = added.item.id;
  return switch (added) {
    RecentlyAddedArtist(:final artist) => libraryArtistRowOf(
      artist,
      reading.lists[MediaKind.artists]!.collections[id]!,
    ),
    RecentlyAddedAlbum(:final album) => libraryAlbumRowOf(
      album,
      reading.lists[MediaKind.albums]!.collections[id]!,
    ),
    RecentlyAddedTrack(:final track) => libraryTrackRowOf(
      track,
      reading.tracks[id]!,
    ),
  };
}
