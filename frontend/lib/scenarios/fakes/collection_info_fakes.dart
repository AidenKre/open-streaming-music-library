import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/duration_text.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/order_text.dart';
import 'package:frontend/models/ui/album_ui.dart';
import 'package:frontend/models/ui/collection_facts.dart';
import 'package:frontend/models/ui/collection_info.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/repositories/collection_info_repository.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/artist_merge_preview.dart';
import 'package:frontend/services/edit_outbox.dart';

/// The albums and artists of the sample library as their Get info pages read
/// them, and what a rename of one of the artists would merge. The server saves
/// nothing in the background.
class ScenarioCollections implements ArtistMergePreviews {
  List<Override> get overrides => [
    collectionInfoProvider.overrideWith(
      (ref, scope) => Stream.value(_infoOf(scope)),
    ),
    sentBatchEditsProvider.overrideWith((ref) => Stream.value(const [])),
    artistMergePreviewsProvider.overrideWithValue(this),
  ];

  @override
  Future<ArtistMergePreview?> read(ArtistScope artist, String newName) async {
    for (final other in sampleLibrary.artists) {
      if (other.id == artist.artistId ||
          orderText(other.name) != orderText(newName)) {
        continue;
      }
      final moved = _tracksOfArtist(artist.artistId);
      return ArtistMergePreview(
        into: ArtistScope(artistId: other.id),
        intoName: other.name,
        changedTracks: moved.length,
        movedAlbums: _albumIdsOf(moved).length,
        movedSingles: moved.where((track) => track.albumId == null).length,
        tracksAfterwards: moved.length + _tracksOfArtist(other.id).length,
        renamedAlbums: const [],
      );
    }
    return null;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);

  static CollectionInfo _infoOf(CollectionScope scope) => switch (scope) {
    AlbumScope(:final albumId) => _albumInfo(albumId),
    ArtistScope(:final artistId) => _artistInfo(artistId),
  };

  static AlbumInfo _albumInfo(int albumId) {
    final album = sampleLibrary.albums.firstWhere((it) => it.id == albumId);
    final tracks = sampleLibrary.tracksOf(album);
    return AlbumInfo(
      album: album,
      editedTracks: tracks,
      facts: AlbumInfoFacts(
        trackCount: tracks.length,
        length: _lengthOf(tracks),
        serverBytes: null,
        downloadedCount: _downloadedOf(tracks),
        addedAt: tracks.first.createdAt,
        format: 'FLAC · 16 bit · 44.1 kHz (all ${tracks.length})',
        discCount: 1,
        downloadedQuality: '192 kbps',
      ),
    );
  }

  static ArtistInfo _artistInfo(int artistId) {
    final tracks = _tracksOfArtist(artistId);
    final singles = tracks.where((track) => track.albumId == null).length;
    final albums = [
      for (final album in sampleLibrary.albums)
        if (album.artistId == artistId)
          NamedAlbum(
            albumId: album.id,
            title: albumDetailTitle(album),
            year: album.year,
            coverArtId: album.coverArtId,
            trackCount: sampleLibrary.tracksOf(album).length,
          ),
    ];
    return ArtistInfo(
      scope: ArtistScope(artistId: artistId),
      name: sampleLibrary.artists.firstWhere((it) => it.id == artistId).name,
      editedTracks: tracks,
      facts: ArtistInfoFacts(
        trackCount: tracks.length,
        length: _lengthOf(tracks),
        serverBytes: null,
        downloadedCount: _downloadedOf(tracks),
        addedAt: tracks.first.createdAt,
        albumCount: albums.length,
        singleCount: singles,
      ),
      namePlaces: NamePlaces(albums: albums, singleCount: singles),
    );
  }

  static List<TrackUI> _tracksOfArtist(int artistId) => [
    for (final track in sampleLibrary.tracks)
      if (track.artistId == artistId) track,
  ];

  static Set<int> _albumIdsOf(List<TrackUI> tracks) => {
    for (final track in tracks) ?track.albumId,
  };

  static int _downloadedOf(List<TrackUI> tracks) =>
      tracks.where((track) => track.isDownloaded).length;

  static Duration _lengthOf(List<TrackUI> tracks) => tracks.fold(
    Duration.zero,
    (sum, track) => sum + durationOfSeconds(track.duration)!,
  );
}
