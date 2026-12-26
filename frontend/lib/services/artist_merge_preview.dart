import 'package:frontend/database/database.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:frontend/providers/providers.dart';
import 'package:riverpod/riverpod.dart';

/// Says before an artist is renamed whether that merges two artists.
class ArtistMergePreviews {
  const ArtistMergePreviews(this._db);

  final AppDatabase _db;

  /// What the name [newName] does to [artist] when another artist has it; null
  /// when none has, so the edit is a plain rename.
  Future<ArtistMergePreview?> read(ArtistScope artist, String newName) =>
      _db.transaction(() => _read(artist.artistId, newName));

  /// [read] for the rename [entryId] that asks whether to merge two artists.
  /// Its own tracks count as changed, though their tags have the new name
  /// already. Null when it asks no more, and also when this device has no
  /// other artist of that name, any more or yet.
  Future<ArtistMergePreview?> readWaiting(int entryId) =>
      _db.transaction(() async {
        final rename = await _db.renameThatAsks(entryId);
        if (rename == null) return null;
        return _read(
          rename.target.artistId,
          rename.newName,
          ownTracks: rename.tracks,
        );
      });

  Future<ArtistMergePreview?> _read(
    int artistId,
    String newName, {
    List<BatchEditTrack> ownTracks = const [],
  }) async {
    final merge = await _db.artistMergeOf(artistId, newName);
    if (merge == null) return null;
    final into = merge.into.id;
    final counts = await _db.countArtistMerge(artistId, into);
    final changed = {
      for (final track in ownTracks) track.uuidId,
      for (final track in await _db.tracksNamingArtist(artistId)) track.uuidId,
    };
    return ArtistMergePreview(
      into: ArtistScope(artistId: into),
      intoName: savedName(merge.into.name)!,
      changedTracks: changed.length,
      movedAlbums: counts.albums,
      movedSingles: counts.singles,
      tracksAfterwards: counts.tracksOfBoth,
      renamedAlbums: merge.renamedAlbums,
    );
  }
}

final artistMergePreviewsProvider = Provider<ArtistMergePreviews>(
  (ref) => ArtistMergePreviews(ref.watch(databaseProvider)),
);
