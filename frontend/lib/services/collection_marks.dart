import 'package:frontend/models/library_item.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/collection_download.dart';
import 'package:frontend/playback/audio_providers.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

/// How an artist or album stands now.
typedef CollectionMarks = ({
  bool canPlay,
  bool isDownloading,

  /// Null while that is not known.
  ({int saved, int total})? savedCounts,
  bool isPlaying,
});

extension CollectionMarksDownload on CollectionMarks {
  /// Null while it is not known what is saved and none is on its way.
  CollectionDownload? get download {
    final counts = savedCounts;
    if (isDownloading) return CollectionDownloading(counts: counts);
    if (counts == null) return null;
    return counts.total > 0 && counts.saved == counts.total
        ? const CollectionDownloaded()
        : const CollectionNotDownloaded();
  }
}

/// The marks of the artists or albums in [items], by their id. An artist and an
/// album can have the same one, so [items] does not hold both.
/// Has the caller of [ref] built again when any of them changes.
Map<String, CollectionMarks> watchCollectionMarks(
  Ref ref,
  Iterable<LibraryItem> items,
) {
  final playing = ref.watch(
    currentTrackProvider.select(
      (track) => (artistId: track?.artistId, albumId: track?.albumId),
    ),
  );
  CollectionMarks marksOf(
    CollectionScope scope, {
    required bool isDownloading,
    required ({int downloaded, int total})? counts,
    required bool isPlaying,
  }) => (
    canPlay: ref.watch(playbackAvailabilityProvider(scope)).canPlay,
    isDownloading: isDownloading,
    savedCounts: counts == null
        ? null
        : (saved: counts.downloaded, total: counts.total),
    isPlaying: isPlaying,
  );

  return {
    for (final item in items)
      item.id: ?switch (item) {
        ArtistItem(:final scope, artist: ArtistUI(:final id)) => marksOf(
          scope,
          isDownloading: ref.watch(artistIsDownloadingProvider(id)),
          counts: ref.watch(artistDownloadCountsProvider(id)).value,
          isPlaying: playing.artistId == id,
        ),
        AlbumItem(:final scope, album: AlbumUI(:final id)) => marksOf(
          scope,
          isDownloading: ref.watch(albumIsDownloadingProvider(id)),
          counts: ref.watch(albumDownloadCountsProvider(id)).value,
          isPlaying: playing.albumId == id,
        ),
        TrackItem() => null,
      },
  };
}
