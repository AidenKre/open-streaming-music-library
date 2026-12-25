import 'package:frontend/database/database.dart';
import 'package:frontend/models/artist_merge_preview.dart';
import 'package:frontend/models/edit_issue.dart';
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
      _db.transaction(() async {
        final merge = await _db.artistMergeOf(artist.artistId, newName);
        if (merge == null) return null;
        final into = merge.into.id;
        final counts = await _db.countArtistMerge(artist.artistId, into);
        final changed = await _db.tracksNamingArtist(artist.artistId);
        return ArtistMergePreview(
          into: ArtistScope(artistId: into),
          intoName: savedName(merge.into.name)!,
          changedTracks: changed.length,
          movedAlbums: counts.albums,
          movedSingles: counts.singles,
          tracksAfterwards: counts.tracksOfBoth,
          renamedAlbums: merge.renamedAlbums,
        );
      });

  /// What the rename that asks [question] does now, on the library without it:
  /// its rows show the merge already. Null when no other artist has the name
  /// any more.
  Future<ArtistMergePreview?> readQueued(MergeQuestion question) =>
      throw UnimplementedError();
}

final artistMergePreviewsProvider = Provider<ArtistMergePreviews>(
  (ref) => ArtistMergePreviews(ref.watch(databaseProvider)),
);

final queuedMergeProvider = FutureProvider.autoDispose
    .family<ArtistMergePreview?, MergeQuestion>(
      (ref, question) =>
          ref.watch(artistMergePreviewsProvider).readQueued(question),
    );
