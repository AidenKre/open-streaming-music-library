import 'package:frontend/features/item_menu/viewmodel/item_actions.dart';
import 'package:frontend/features/item_menu/viewmodel/item_menu_state.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/models/ui/album_summary.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/providers/conversion_available_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:riverpod/riverpod.dart';

/// What the app knows now of the item of a menu.
typedef ItemMenuReading = ({
  /// The item as the library holds it now.
  LibraryScope scope,
  ItemMenuHead? head,
  ItemMenuFacts facts,

  /// Whether the item was looked up and the library does not have it.
  bool isGone,
});

/// Reads the item of [scope], and has the caller of [ref] built again when any
/// of it changes.
ItemMenuReading watchItemMenuReading(Ref ref, LibraryScope scope) =>
    switch (scope) {
      TrackScope() => _watchTrack(ref, scope),
      AlbumScope() => _watchAlbum(ref, scope),
      ArtistScope() => _watchArtist(ref, scope),
      TracksScope() => throw ArgumentError.value(
        scope,
        'scope',
        'a picked list has no menu',
      ),
    };

ItemMenuReading _watchTrack(Ref ref, TrackScope opened) {
  final uuid = opened.track.uuidId;
  final read = ref.watch(libraryTrackProvider(uuid));
  final track = read.value ?? opened.track;
  final scope = TrackScope(track);
  return (
    scope: scope,
    head: ItemMenuHead(
      title: trackTitleOrUnknown(track.title),
      subtitle: _factLine([track.artist, track.album]),
      coverArtId: track.coverArtId,
    ),
    facts: ItemMenuFacts(
      availability: ref.watch(playbackAvailabilityProvider(scope)),
      downloadedCount: track.isDownloaded ? 1 : 0,
      offersConvert: ref.watch(conversionAvailableProvider(track.codec)),
      conversion: ref.watch(
        conversionJobsProvider.select(
          (jobs) => jobs
              .where((job) => job.uuidId == uuid && job.isActive)
              .firstOrNull,
        ),
      ),
      isDamaged: track.isDownloadDamaged,
    ),
    isGone: _isGone(read),
  );
}

ItemMenuReading _watchAlbum(Ref ref, AlbumScope scope) {
  final read = ref.watch(_albumProvider(scope));
  final counts = ref.watch(albumDownloadCountsProvider(scope.albumId)).value;
  return (
    scope: scope,
    head: switch (read.value) {
      AlbumSummary(:final album, :final trackCount) => ItemMenuHead(
        title: albumDetailTitle(album),
        subtitle: _factLine([
          album.artist,
          album.year?.toString(),
          countText(trackCount, '1 track', 'tracks'),
        ]),
        coverArtId: album.coverArtId,
      ),
      null => null,
    },
    facts: _collectionFacts(ref, scope, counts?.downloaded),
    isGone: _isGone(read),
  );
}

ItemMenuReading _watchArtist(Ref ref, ArtistScope scope) {
  final read = ref.watch(_artistProvider(scope.artistId));
  final counts = ref.watch(artistDownloadCountsProvider(scope.artistId)).value;
  return (
    scope: scope,
    head: switch (read.value) {
      (:final artist, :final albums, :final singles) => ItemMenuHead(
        title: artist.name,
        subtitle: _factLine([
          'Artist',
          if (albums > 0) countText(albums, '1 album', 'albums'),
          if (singles > 0) countText(singles, '1 single', 'singles'),
          if (counts != null) countText(counts.total, '1 track', 'tracks'),
        ]),
        coverArtId: artist.coverArtId,
      ),
      null => null,
    },
    facts: _collectionFacts(ref, scope, counts?.downloaded),
    isGone: _isGone(read),
  );
}

ItemMenuFacts _collectionFacts(Ref ref, LibraryScope scope, int? downloaded) =>
    ItemMenuFacts(
      availability: ref.watch(playbackAvailabilityProvider(scope)),
      downloadedCount: downloaded,
      offersConvert: false,
    );

bool _isGone(AsyncValue<Object?> read) => read.hasValue && read.value == null;

String? _factLine(List<String?> facts) {
  final known = [
    for (final fact in facts)
      if (fact != null && fact.trim().isNotEmpty) fact,
  ];
  return known.isEmpty ? null : known.join(' · ');
}

final _albumProvider = StreamProvider.autoDispose
    .family<AlbumSummary?, AlbumScope>(
      (ref, album) =>
          ref.watch(browseRepositoryProvider).watchAlbumSummary(album),
    );

/// An artist with the numbers of their albums, without the single groupings,
/// and of their singles; null while the library does not have the artist.
final _artistProvider = StreamProvider.autoDispose
    .family<({ArtistUI artist, int albums, int singles})?, int>((ref, id) {
      final library = ref.watch(browseRepositoryProvider);
      // The albums are sent again after every write to the catalog, also one
      // that changes only the artist or the singles.
      return library.watchAlbums(artistId: id).asyncMap((albums) async {
        final artist = (await library.getArtistsByIds([id])).firstOrNull;
        if (artist == null) return null;
        final singles = await library.watchSingles(artistId: id).first;
        return (
          artist: artist,
          albums: albums.where((album) => !album.isSingleGrouping).length,
          singles: singles.length,
        );
      });
    });
