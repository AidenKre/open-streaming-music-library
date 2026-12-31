import 'package:frontend/features/recently_played/viewmodel/played_time_text.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_place.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_reading.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_state.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/services/browse/library_rows.dart';
import 'package:frontend/services/library_actions.dart';

/// The state of [place] from what the model says ([reading]). [canPlay] is
/// whether anything in its lists can play, as far as that is known, and
/// [isBusy] whether anything is being started.
RecentlyPlayedState buildRecentlyPlayedState(
  RecentlyPlayedPlace place,
  RecentlyPlayedReading reading, {
  required bool? canPlay,
  required bool isBusy,
}) => RecentlyPlayedState(
  isDownloadedOnly: reading.isDownloadedOnly,
  lists: [
    for (final MapEntry(key: kind, value: pages) in reading.pages.entries)
      PlayedList(
        kind: kind,
        status: _statusOf(pages, isDownloadedOnly: reading.isDownloadedOnly),
        rows: [
          for (final played in pages.items ?? <PlayedItem>[])
            _rowOf(played, pages, nowUtcMs: reading.nowUtcMs),
        ],
        moreStatus: _moreStatusOf(place, pages),
      ),
  ],
  canPlay: _isPlayOn(place, reading, canPlay: canPlay),
  playOffReason: _playOffReasonOf(reading, canPlay: canPlay),
  isBusy: isBusy,
  syncLine: reading.syncLine,
  canRefresh: !reading.isOffline,
);

/// Off too where there is no button, and while a list that cannot be read
/// leaves nothing to start.
bool _isPlayOn(
  RecentlyPlayedPlace place,
  RecentlyPlayedReading reading, {
  required bool? canPlay,
}) {
  if (place is RecentlyPlayedSectionPlace) return false;
  final cannotStart =
      reading.playable == null &&
      reading.pages.values.any((pages) => pages.failed);
  return !cannotStart &&
      isPlayOnOfList(
        onlyDownloadsPlay: reading.onlyDownloadsPlay,
        canPlay: canPlay,
      );
}

String? _playOffReasonOf(
  RecentlyPlayedReading reading, {
  required bool? canPlay,
}) {
  final hasNothingOnline =
      !reading.isDownloadedOnly &&
      reading.pages.values.every((pages) => pages.items?.isEmpty ?? false);
  if (hasNothingOnline) return null;
  return playOffReasonOfList(
    isOffline: reading.isOffline,
    onlyDownloadsPlay: reading.onlyDownloadsPlay,
    canPlay: canPlay,
  );
}

LoadStatus _statusOf(PlayedPages pages, {required bool isDownloadedOnly}) {
  final items = pages.items;
  if (items != null && items.isNotEmpty) return const ReadyStatus();
  if (pages.failed) {
    return const ErrorStatus(
      message: recentlyPlayedLoadFailedMessage,
      canRetry: true,
    );
  }
  if (items == null || pages.hasMore) return const LoadingStatus();
  return EmptyStatus(
    message: isDownloadedOnly
        ? noDownloadedRecentsMessage
        : noRecentlyPlayedMessage,
  );
}

LoadStatus _moreStatusOf(RecentlyPlayedPlace place, PlayedPages pages) {
  if (pages.failed) {
    return ErrorStatus(
      message: switch (place) {
        // It never asks for more rows, only for new snapshots.
        RecentlyPlayedOverview() => recentlyPlayedUpdateFailedMessage,
        RecentlyPlayedSectionPlace() ||
        RecentlyPlayedFullList() => recentlyPlayedRowsFailedMessage,
      },
      canRetry: true,
    );
  }
  final mayFollow = switch (place) {
    RecentlyPlayedOverview() => pages.items == null,
    RecentlyPlayedSectionPlace() ||
    RecentlyPlayedFullList() => pages.items == null || pages.hasMore,
  };
  return mayFollow ? const LoadingStatus() : const ReadyStatus();
}

PlayedRow _rowOf(
  PlayedItem played,
  PlayedPages pages, {
  required int nowUtcMs,
}) {
  switch (played.item) {
    case ArtistItem(:final id, :final artist):
      final plays = played.plays ?? 0;
      return PlayedRow(
        libraryArtistRowOf(artist, pages.collections[id]!, facts: null),
        detail: playCountText(plays),
      );
    case AlbumItem(:final id, :final album):
      return PlayedRow(
        libraryAlbumRowOf(album, pages.collections[id]!),
        detail: null,
      );
    case TrackItem(:final id, :final track):
      final row = libraryTrackRowOf(track, pages.tracks[id]!);
      return PlayedRow(
        row,
        detail: row.isPlaying
            ? 'Playing'
            : playedTimeText(played.playedAtUtcMs, nowUtcMs: nowUtcMs),
      );
  }
}
