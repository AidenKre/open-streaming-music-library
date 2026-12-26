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

  /// The indexed values of those of [trackIds] that existed.
  final List<TrackFtsEntry> tracks;

  /// The artist and album ids that are written.
  final Set<int> artistIds;
  final Set<int> albumIds;

  /// What `fts_artists` and `fts_albums` index for [artistIds] and
  /// [albumIds].
  final Set<Object?> parents;
}

/// The search tables, each with the rows it holds.
enum _SearchTable {
  tracks(
    'fts_tracks',
    trackColumn: 'rowid',
    columns: ['title', 'artist_name', 'album_name'],
    rows:
        "SELECT rowid AS id, COALESCE(title, '') AS title, "
        "COALESCE(artist, '') AS artist_name, "
        "COALESCE(album, '') AS album_name FROM trackmetadata",
  ),
  artists(
    'fts_artists',
    trackColumn: 'artist_id',
    columns: ['name'],
    rows: 'SELECT id, name FROM artists',
  ),
  albums(
    'fts_albums',
    trackColumn: 'album_id',
    columns: ['name', 'artist_name'],
    rows:
        "SELECT a.id, COALESCE(a.name, '') AS name, ar.name AS artist_name "
        'FROM albums a JOIN artists ar ON a.artist_id = ar.id',
  );

  const _SearchTable(
    this.sqlName, {
    required this.trackColumn,
    required this.columns,
    required this.rows,
  });

  final String sqlName;

  /// The column of `trackmetadata` that names a track's row in this table.
  final String trackColumn;

  final List<String> columns;

  /// SELECT of the library's rows, each with the `id` that is its rowid here
  /// and its [columns] as people read them.
  final String rows;

  /// Statement that indexes the library's rows, or those of them that [where],
  /// a clause on [rows], keeps.
  String insertRows({String where = ''}) =>
      'INSERT INTO $sqlName(rowid, ${columns.join(', ')}) '
      'SELECT id, ${columns.map(_indexed).join(', ')} FROM ($rows$where)';

  /// Statement that removes one row. Its variables are the rowid and the
  /// [columns] as they were in the library when the row was indexed.
  String get deleteRow =>
      'INSERT INTO $sqlName($sqlName, rowid, ${columns.join(', ')}) '
      "VALUES('delete', ?, ${columns.map((_) => _indexed('?')).join(', ')})";

  static String _indexed(String value) => 'indexed_text($value)';

  /// SELECT of the `match_id` and `match_rank` of the rows that [text] finds,
  /// with its one variable; the lower the rank, the better the match. Null for
  /// a blank text. This table holds no signs, so a text of nothing else is
  /// looked for in the names themselves, where the shortest matches best.
  (String, Variable)? matches(String text) {
    final asked = savedName(text);
    if (asked == null) return null;
    if (holdsLetterOrDigit(asked)) {
      return (
        'SELECT rowid AS match_id, rank AS match_rank '
            'FROM $sqlName WHERE $sqlName MATCH ?',
        Variable.withString(prepareFtsQuery(asked)),
      );
    }
    final names = columns.join(' || char(10) || ');
    return (
      'SELECT id AS match_id, length($names) AS match_rank '
          'FROM ($rows) WHERE instr($names, ?) > 0',
      Variable.withString(asked),
    );
  }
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
  /// tables. A write runs it only when it finds the index does not hold what
  /// the tables say (see [isSearchIndexMismatch]); otherwise each write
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
    await customStatement(_SearchTable.tracks.insertRows());
  });

  /// Rebuild only the artist/album FTS indexes — small tables, cheap to
  /// re-derive.
  /// One transaction, like [rebuildFtsIndexes].
  Future<void> rebuildParentFtsIndexes() => transaction(() async {
    await customStatement(
      "INSERT INTO fts_artists(fts_artists) VALUES('delete-all')",
    );
    await customStatement(_SearchTable.artists.insertRows());

    await customStatement(
      "INSERT INTO fts_albums(fts_albums) VALUES('delete-all')",
    );
    await customStatement(_SearchTable.albums.insertRows());
    // The statements above tell no watcher, and an open search reads them.
    notifyUpdates({TableUpdate.onTable(artists), TableUpdate.onTable(albums)});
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
    final tracks = <TrackFtsEntry>[];
    for (final chunk in trackIds.slices(idsPerStatement)) {
      final rows = await customSelect(
        '${_SearchTable.tracks.rows} '
        'WHERE uuid_id IN (${_placeholders(chunk.length)})',
        variables: [for (final id in chunk) Variable.withString(id)],
        readsFrom: {trackmetadata},
      ).get();
      for (final row in rows) {
        tracks.add((
          rowid: row.read<int>('id'),
          title: row.read<String>('title'),
          artist: row.read<String>('artist_name'),
          album: row.read<String>('album_name'),
        ));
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
  ///
  /// If the index turns out not to hold what the tables say, the partial
  /// update is undone (it ran in a savepoint) and the three search tables are
  /// rebuilt in full from the rows just written, so the write is saved. Any
  /// other error fails it.
  Future<void> applySearchDelta(
    SearchBeforeWrite before, {
    required bool parentsPruned,
  }) async {
    if (before.trackIds.isEmpty) return;
    try {
      await transaction(
        () => writeSearchDelta(before, parentsPruned: parentsPruned),
      );
    } on Object catch (e) {
      if (!isSearchIndexMismatch(e)) rethrow;
      developer.log(
        'The search index did not match the library; rebuilt it in full',
        name: 'SearchIndex',
      );
      await rebuildFtsIndexes();
    }
  }

  /// The update of [applySearchDelta], without its repair.
  @protected
  Future<void> writeSearchDelta(
    SearchBeforeWrite before, {
    required bool parentsPruned,
  }) async {
    // Every old entry goes before any new one: a rowid freed by a deleted
    // track can be taken by one the same write inserted.
    if (before.tracks.isNotEmpty) {
      await batch((b) {
        for (final e in before.tracks) {
          b.customStatement(_SearchTable.tracks.deleteRow, [
            e.rowid,
            e.title,
            e.artist,
            e.album,
          ]);
        }
      });
    }
    for (final chunk in before.trackIds.slices(idsPerStatement)) {
      await customStatement(
        _SearchTable.tracks.insertRows(
          where: ' WHERE uuid_id IN (${_placeholders(chunk.length)})',
        ),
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
        '${_SearchTable.artists.rows} '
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
        '${_SearchTable.albums.rows} '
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
