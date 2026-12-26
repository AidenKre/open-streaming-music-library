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
      _read(artist, newName);

  Future<ArtistMergePreview?> _read(
    ArtistScope artist,
    String newName, {
    int? changedTracks,
  }) => _db.transaction(() async {
    final merge = await _db.artistMergeOf(artist.artistId, newName);
    if (merge == null) return null;
    final into = merge.into.id;
    final counts = await _db.countArtistMerge(artist.artistId, into);
    final changed =
        changedTracks ?? (await _db.tracksNamingArtist(artist.artistId)).length;
    return ArtistMergePreview(
      into: ArtistScope(artistId: into),
      intoName: savedName(merge.into.name)!,
      changedTracks: changed,
      movedAlbums: counts.albums,
      movedSingles: counts.singles,
      tracksAfterwards: counts.tracksOfBoth,
      renamedAlbums: merge.renamedAlbums,
    );
  });

  /// What the rename that asks [question] does now. The rows of the library
  /// show the merge already, so it is read with the queued edits lifted off
  /// them; the tags stay renamed. Null when no other artist has the name any
  /// more.
  Future<ArtistMergePreview?> readQueued(MergeQuestion question) =>
      _db.readWithRowEditsLifted(
        () => _read(
          question.renamed,
          question.newName,
          changedTracks: question.trackCount,
        ),
      );
}

final artistMergePreviewsProvider = Provider<ArtistMergePreviews>(
  (ref) => ArtistMergePreviews(ref.watch(databaseProvider)),
);

/// Reading it wakes what watches the tables of the library and the unsent
/// edits, so those must not start it again.
final queuedMergeProvider = FutureProvider.autoDispose
    .family<ArtistMergePreview?, MergeQuestion>(
      (ref, question) =>
          ref.watch(artistMergePreviewsProvider).readQueued(question),
      // The person is told, and asks again.
      retry: (_, _) => null,
    );
