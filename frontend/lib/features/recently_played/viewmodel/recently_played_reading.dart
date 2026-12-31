import 'package:frontend/features/recently_played/viewmodel/played_lists.dart';
import 'package:frontend/features/recently_played/viewmodel/recently_played_place.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/media_kind.dart';
import 'package:frontend/models/playable_list.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/playback/media_token_binding.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/collection_marks.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/last_syncs.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/today.dart';
import 'package:frontend/services/track_marks.dart';
import 'package:riverpod/riverpod.dart';

/// An item that was played. [plays] is null for all but an artist.
typedef PlayedItem = ({LibraryItem item, int playedAtUtcMs, int? plays});

/// What has been read of the snapshot of one kind.
typedef PlayedPages = ({
  /// Null until the first ones are there.
  List<PlayedItem>? items,
  bool hasMore,
  bool failed,

  /// Whether every one of [playedSyncJobs] had ended on this device when these
  /// were taken. Null while that is not known.
  bool? hasSynced,

  /// The marks of [items], by their id. An artist and an album can have the
  /// same one, so each kind has its own.
  Map<String, CollectionMarks> collections,
  Map<String, TrackMarks> tracks,
});

/// What the app knows now of the lists of a place and of what stands beside
/// them.
typedef RecentlyPlayedReading = ({
  /// What the commands act on. It can be ahead of the rest.
  PlayedLists lists,
  bool isDownloadedOnly,
  Map<MediaKind, PlayedPages> pages,

  /// Everything the lists of a page stand for. Null until every one of them has
  /// its snapshot, and for a section.
  RecentlyPlayedList? playable,

  /// Whether anything in [playable] can play. Null while that is not known, as
  /// it is for a moment after every new snapshot.
  bool? canPlay,

  /// Whether the device has no connection.
  bool isOffline,

  /// Offline, or the server gives this device nothing.
  bool onlyDownloadsPlay,
  SyncLine syncLine,
  int nowUtcMs,
});

/// The one provider the view model of a place watches, so that no change
/// reaches it while the place is not drawn (see `keepWhileOpen`).
final recentlyPlayedReadingProvider = Provider.autoDispose
    .family<RecentlyPlayedReading, RecentlyPlayedPlace>((ref, place) {
      final lists = ref.watch(playedListsProvider(place));
      final playable = _playableOf(place, lists);
      // The words for a time change with the day.
      ref.watch(todayProvider);
      final endedAt = ref.watch(lastSyncsProvider).value?.endedAt;
      return (
        lists: lists,
        isDownloadedOnly: lists.isDownloadedOnly,
        pages: {
          for (final kind in place.kinds)
            kind: _readPages(
              ref,
              lists,
              kind,
              hasEnded: endedAt == null
                  ? null
                  : playedSyncJobs.every(endedAt.containsKey),
            ),
        },
        playable: playable,
        canPlay: playable == null
            ? null
            : ref.watch(canPlayListProvider(playable)),
        isOffline: ref.watch(offlineModeProvider),
        onlyDownloadsPlay: ref.watch(streamsUnavailableNowProvider),
        syncLine: ref.watch(syncLineProvider),
        nowUtcMs: ref.watch(clockProvider).nowUtcMs(),
      );
    });

RecentlyPlayedList? _playableOf(RecentlyPlayedPlace place, PlayedLists lists) {
  if (place is RecentlyPlayedSectionPlace) return null;
  final snapshots = [for (final kind in place.kinds) ?lists[kind].token];
  return snapshots.length == place.kinds.length
      ? RecentlyPlayedList(snapshots)
      : null;
}

PlayedPages _readPages(
  Ref ref,
  PlayedLists lists,
  MediaKind kind, {
  required bool? hasEnded,
}) {
  final pages = lists[kind];
  final items = pages.rows
      ?.map(
        (row) => (
          item: _itemOf(row.entity),
          playedAtUtcMs: row.ref.occurredAt,
          plays: row.plays,
        ),
      )
      .toList(growable: false);
  final shown = [for (final played in items ?? <PlayedItem>[]) played.item];
  return (
    items: items,
    hasMore: pages.hasMore,
    failed: pages.failed,
    hasSynced: hasEnded == null ? null : hasEnded && !lists.isEarly(kind),
    collections: watchCollectionMarks(ref, shown),
    tracks: watchTrackMarks(ref, tracksAmong(shown)),
  );
}

LibraryItem _itemOf(Object entity) => switch (entity) {
  final ArtistUI artist => ArtistItem(artist),
  final AlbumUI album => AlbumItem(album),
  final TrackUI track => TrackItem(track),
  _ => throw ArgumentError.value(entity, 'entity', 'not a library item'),
};
