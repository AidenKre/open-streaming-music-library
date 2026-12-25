part of 'database.dart';

/// What the search maintenance of tracks written at once, a catalog page, one
/// track read again or an edit, reads before the write
/// ([AppDatabase.readSearchBeforeWrite]) and hands to
/// [AppDatabase.applySearchDelta] after it, in the same transaction.
final class SearchBeforeWrite {
  const SearchBeforeWrite._({
    required this.trackIds,
    required this.tracks,
    required this.artistIds,
    required this.albumIds,
    required this.parents,
  });

  /// Every track that is upserted or deleted.
  final Set<String> trackIds;

  /// The indexed values of those of [trackIds] that existed, by uuid.
  final Map<String, TrackFtsEntry> tracks;

  /// The artist and album ids that are written.
  final Set<int> artistIds;
  final Set<int> albumIds;

  /// What `fts_artists` and `fts_albums` index for [artistIds] and
  /// [albumIds].
  final Set<Object?> parents;
}

String _placeholders(int n) => List.filled(n, '?').join(', ');

/// SQLITE_CORRUPT_VTAB: what FTS5 raises when it finds its index does not
/// hold what it is told (for example a 'delete' given the values of a row it
/// never indexed).
const _sqliteCorruptVtab = 267;

/// True only for SQLITE_CORRUPT_VTAB raised by a statement on one of the
/// three search tables, whether thrown here or relayed from the background
/// isolate the app's database runs in. Every other error is a real fault.
bool isSearchIndexMismatch(Object error) {
  final cause = error is DriftRemoteException ? error.remoteCause : error;
  if (cause is! SqliteException) return false;
  if (cause.extendedResultCode != _sqliteCorruptVtab) return false;
  final statement = cause.causingStatement ?? '';
  return RegExp(r'\bfts_(tracks|artists|albums)\b').hasMatch(statement);
}

mixin _SearchIndex on _$AppDatabase {
  /// Empties the three search tables and fills them again from the catalog
  /// tables. A sync runs it only when a write finds the index does not hold
  /// what the tables say (see [isSearchIndexMismatch]); otherwise each write
  /// updates its own entries ([applySearchDelta]). It is also for a
  /// migration step that renumbers trackmetadata's rowids (see
  /// [AppDatabase.schemaVersion]).
  ///
  /// One transaction (a savepoint inside a caller's): a failure leaves the
  /// index as it was, never empty.
  Future<void> rebuildFtsIndexes() => transaction(() async {
    await rebuildParentFtsIndexes();

    await customStatement(
      "INSERT INTO fts_tracks(fts_tracks) VALUES('delete-all')",
    );
    await customStatement(
      "INSERT INTO fts_tracks(rowid, title, artist_name, album_name) "
      "SELECT rowid, COALESCE(title, ''), COALESCE(artist, ''), "
      "COALESCE(album, '') "
      "FROM trackmetadata",
    );
  });

  /// Rebuild only the artist/album FTS indexes — small tables, cheap to
  /// re-derive.
  /// One transaction, like [rebuildFtsIndexes].
  Future<void> rebuildParentFtsIndexes() => transaction(() async {
    await customStatement(
      "INSERT INTO fts_artists(fts_artists) VALUES('delete-all')",
    );
    await customStatement(
      "INSERT INTO fts_artists(rowid, name) "
      "SELECT id, name FROM artists",
    );

    await customStatement(
      "INSERT INTO fts_albums(fts_albums) VALUES('delete-all')",
    );
    await customStatement(
      "INSERT INTO fts_albums(rowid, name, artist_name) "
      "SELECT a.id, COALESCE(a.name, ''), ar.name "
      "FROM albums a JOIN artists ar ON a.artist_id = ar.id",
    );
  });

  /// Run inside the transaction of a write, before it: the indexed values of
  /// the tracks it writes (a contentless index must be given the exact old
  /// values to delete them) and what the parent indexes hold for the artist
  /// and album ids it writes. Without ids it reads nothing.
  Future<SearchBeforeWrite> readSearchBeforeWrite({
    required Set<String> trackIds,
    required Set<int> artistIds,
    required Set<int> albumIds,
  }) async {
    final tracks = <String, TrackFtsEntry>{};
    for (final chunk in trackIds.slices(idsPerStatement)) {
      final rows = await customSelect(
        "SELECT uuid_id, rowid AS rid, COALESCE(title, '') AS t, "
        "COALESCE(artist, '') AS a, COALESCE(album, '') AS al "
        'FROM trackmetadata WHERE uuid_id IN (${_placeholders(chunk.length)})',
        variables: [for (final id in chunk) Variable.withString(id)],
        readsFrom: {trackmetadata},
      ).get();
      for (final row in rows) {
        tracks[row.read<String>('uuid_id')] = (
          rowid: row.read<int>('rid'),
          title: row.read<String>('t'),
          artist: row.read<String>('a'),
          album: row.read<String>('al'),
        );
      }
    }
    return SearchBeforeWrite._(
      trackIds: trackIds,
      tracks: tracks,
      artistIds: artistIds,
      albumIds: albumIds,
      parents: await _readParentFtsSources(artistIds, albumIds),
    );
  }

  /// Run inside the same transaction, after the write: deletes the old terms of
  /// every track in [before] (one batch), indexes the current row of every one
  /// that still exists, and rebuilds the small artist and album indexes only
  /// when what they hold changed: a row of [before]'s artist and album ids is
  /// new, renamed, moved or gone, or the orphan prune removed a row
  /// ([parentsPruned]).
  Future<void> applySearchDelta(
    SearchBeforeWrite before, {
    required bool parentsPruned,
  }) async {
    if (before.trackIds.isEmpty) return;
    // Every old entry goes before any new one: a rowid freed by a deleted
    // track can be taken by one the same write inserted.
    if (before.tracks.isNotEmpty) {
      await batch((b) {
        for (final e in before.tracks.values) {
          b.customStatement(
            'INSERT INTO fts_tracks(fts_tracks, rowid, title, artist_name, '
            "album_name) VALUES('delete', ?, ?, ?, ?)",
            [e.rowid, e.title, e.artist, e.album],
          );
        }
      });
    }
    for (final chunk in before.trackIds.slices(idsPerStatement)) {
      await customStatement(
        'INSERT INTO fts_tracks(rowid, title, artist_name, album_name) '
        "SELECT rowid, COALESCE(title, ''), COALESCE(artist, ''), "
        "COALESCE(album, '') FROM trackmetadata "
        'WHERE uuid_id IN (${_placeholders(chunk.length)})',
        chunk,
      );
    }
    final parentsNow = await _readParentFtsSources(
      before.artistIds,
      before.albumIds,
    );
    final parentsSame =
        parentsNow.length == before.parents.length &&
        parentsNow.containsAll(before.parents);
    if (parentsPruned || !parentsSame) await rebuildParentFtsIndexes();
  }

  /// The values [rebuildParentFtsIndexes] would index for these ids.
  Future<Set<Object?>> _readParentFtsSources(
    Set<int> artistIds,
    Set<int> albumIds,
  ) async {
    final sources = <Object?>{};
    for (final chunk in artistIds.slices(idsPerStatement)) {
      final rows = await customSelect(
        'SELECT id, name FROM artists '
        'WHERE id IN (${_placeholders(chunk.length)})',
        variables: [for (final id in chunk) Variable.withInt(id)],
        readsFrom: {artists},
      ).get();
      for (final r in rows) {
        sources.add(('artist', r.read<int>('id'), r.read<String>('name')));
      }
    }
    for (final chunk in albumIds.slices(idsPerStatement)) {
      final rows = await customSelect(
        "SELECT a.id, COALESCE(a.name, '') AS name, ar.name AS artist_name "
        'FROM albums a JOIN artists ar ON a.artist_id = ar.id '
        'WHERE a.id IN (${_placeholders(chunk.length)})',
        variables: [for (final id in chunk) Variable.withInt(id)],
        readsFrom: {albums, artists},
      ).get();
      for (final r in rows) {
        sources.add((
          'album',
          r.read<int>('id'),
          r.read<String>('name'),
          r.read<String>('artist_name'),
        ));
      }
    }
    return sources;
  }
}
