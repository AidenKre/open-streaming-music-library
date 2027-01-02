part of 'database.dart';

/// Ends a transaction that only reads, so nothing it wrote stays.
class _RollBack implements Exception {}

/// The rows of artists and albums that the queued edits show on: an album's
/// edit its new name and year, an artist's rename as [_ArtistRenameQueries]
/// says. Under those edits a named album has the highest year of its tracks.
mixin _AlbumEditRows on _$AppDatabase, _SearchIndex, _ArtistRenameQueries {
  /// Runs [body] with every such row as it is without the queued edits, then
  /// shows them again in the order they were made, except [leavingOut]. So
  /// each meets the names as they are now: one that waited for a name may
  /// have it once it is free, and one whose name was taken gives it up. One
  /// transaction. Without [rebuildParentFts] the caller rebuilds the search
  /// entries of artists and albums.
  Future<T> withRowEditsLifted<T>(
    Future<T> Function() body, {
    int? leavingOut,
    bool rebuildParentFts = true,
  }) => transaction(() async {
    var changed = await _liftRowEdits();
    final result = await body();
    for (final edit in await _rowEdits()) {
      if (edit.id == leavingOut) continue;
      final shown = await _showOnRows(edit);
      changed = changed || shown;
    }
    if (changed && rebuildParentFts) await rebuildParentFtsIndexes();
    return result;
  });

  /// What [read] finds with every such row as it is without the queued edits.
  /// The rows are lifted in a transaction that is rolled back, so nothing is
  /// kept and no search entry is rebuilt. Drift still tells the watchers of
  /// the tables.
  Future<T> readWithRowEditsLifted<T>(Future<T> Function() read) async {
    late final T result;
    try {
      await transaction<void>(() async {
        await _liftRowEdits();
        result = await read();
        throw _RollBack();
      });
    } on _RollBack {
      // Thrown only to undo the lifting.
    }
    return result;
  }

  /// Returns whether a row showed one.
  Future<bool> _liftRowEdits() async {
    var changed = false;
    for (final edit in (await _rowEdits()).reversed) {
      final lifted = edit.newArtistName == null
          ? await _liftFromAlbumRow(edit)
          : await _liftRename(edit);
      changed = changed || lifted;
    }
    return changed;
  }

  Future<void> _showRowEditsBefore(int id) async {
    for (final edit in await _rowEdits()) {
      if (edit.id < id) await _showOnRows(edit);
    }
  }

  /// Returns whether a row shows [edit] now.
  Future<bool> _showOnRows(PendingEdit edit) =>
      edit.newArtistName == null ? _showOnAlbumRow(edit) : _showRename(edit);

  /// The batches whose outcome is open, in their order.
  Future<List<PendingEdit>> _openBatches() =>
      (select(pendingEdits)
            ..where(
              (t) =>
                  t.batchId.isNotNull() &
                  t.status.isIn(PendingEditStatus.unsettled),
            )
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();

  Future<List<PendingEdit>> _rowEdits() async => [
    for (final edit in await _openBatches())
      if (edit.showsOnRows) edit,
  ];

  /// Gives the album's own row the name and year of [edit], and keeps those it
  /// had with the edit. Returns false, with nothing written, when the row
  /// stays as it is until the next sync, because the server decides which
  /// album the tracks are in: a single grouping, a name that is cleared or
  /// that another album of the artist has, another artist.
  Future<bool> _showOnAlbumRow(PendingEdit edit) async {
    final values = withYearAndDate(edit.values);
    if (!values.containsKey('album') && !values.containsKey('year')) {
      return false;
    }
    final row = await (select(
      albums,
    )..where((t) => t.id.equals(edit.albumId!))).getSingleOrNull();
    if (row == null || row.isSingleGrouping) return false;
    final name = values.containsKey('album')
        ? savedName(values['album'] as String?)
        : row.name;
    if (name == null ||
        await _isOtherAlbumsName(name, row) ||
        await _changesArtist(edit)) {
      return false;
    }
    final before = _decodeFields(edit.originalValuesJson!);
    await (update(pendingEdits)..where((t) => t.id.equals(edit.id))).write(
      PendingEditsCompanion(
        onOwnRow: const Value(true),
        originalValuesJson: Value(
          jsonEncode({...before, 'album': row.name, 'year': row.year}),
        ),
      ),
    );
    final year = values.containsKey('year') ? values['year'] as int? : row.year;
    await _writeAlbumRow(row.id, name, year);
    return true;
  }

  Future<bool> _liftFromAlbumRow(PendingEdit edit) async {
    if (!edit.onOwnRow) return false;
    await (update(pendingEdits)..where((t) => t.id.equals(edit.id))).write(
      const PendingEditsCompanion(onOwnRow: Value(false)),
    );
    final before = _decodeFields(edit.originalValuesJson!);
    await _writeAlbumRow(
      edit.albumId!,
      before['album'] as String?,
      before['year'] as int?,
    );
    return true;
  }

  /// The albums that list one of [uuids].
  Future<Set<int>> albumsListing(Iterable<String> uuids) async {
    final rows = await customSelect(
      'SELECT DISTINCT album_id FROM trackmetadata WHERE album_id IS NOT NULL '
      'AND uuid_id IN (SELECT value FROM json_each(?))',
      variables: [
        Variable.withString(jsonEncode([...uuids])),
      ],
      readsFrom: {trackmetadata},
    ).get();
    return {for (final row in rows) row.read<int>('album_id')};
  }

  /// Gives each named album of [albumIds] the highest year that the server has
  /// among its tracks, as the server does; null when none is known. The rows of
  /// the tracks [justSynced] hold the server's years; any other can show the
  /// year of a queued edit. With the row edits lifted.
  Future<void> writeHighestYears(
    Set<int> albumIds, {
    required Set<String> justSynced,
  }) async {
    if (albumIds.isEmpty) return;
    final ids = jsonEncode([...albumIds]);
    final underEdits = await _yearsUnderEdits(ids, leavingOut: justSynced);
    final changed = await customSelect(
      'SELECT * FROM (SELECT a.id, a.name, a."year", '
      '(SELECT MAX("year") FROM ('
      'SELECT tm."year" FROM trackmetadata tm WHERE tm.album_id = a.id '
      'AND tm.uuid_id NOT IN '
      "(SELECT json_extract(value, '\$.uuid') FROM json_each(?1)) "
      "UNION ALL SELECT json_extract(value, '\$.year') FROM json_each(?1) "
      "WHERE json_extract(value, '\$.album') = a.id)) AS highest "
      'FROM albums a WHERE a.is_single_grouping = 0 '
      'AND a.id IN (SELECT value FROM json_each(?2))) '
      'WHERE highest IS NOT "year"',
      variables: [
        Variable.withString(jsonEncode(underEdits)),
        Variable.withString(ids),
      ],
      readsFrom: {albums, trackmetadata},
    ).get();
    for (final row in changed) {
      await _writeAlbumRow(
        row.read<int>('id'),
        row.read<String?>('name'),
        row.read<int?>('highest'),
      );
    }
  }

  /// The tracks of [albumIds], a JSON list, that show the year of a queued
  /// edit, each with its album and the year it had before.
  Future<List<Map<String, Object?>>> _yearsUnderEdits(
    String albumIds, {
    required Set<String> leavingOut,
  }) async {
    final rows = await customSelect(
      'SELECT edit.*, tm.album_id, tm."year" AS shown '
      'FROM ($_editedTracks) edit '
      'JOIN trackmetadata tm ON tm.uuid_id = edit.uuid_id '
      "WHERE edit.status <> '${PendingEditStatus.rejected}' "
      'AND edit.original_values_json IS NOT NULL '
      'AND tm.album_id IN (SELECT value FROM json_each(?)) '
      'ORDER BY edit.id DESC',
      variables: [Variable.withString(albumIds)],
      readsFrom: {pendingEdits, pendingBatchTracks, trackmetadata},
    ).get();
    final before = <String, Map<String, Object?>>{};
    for (final row in rows) {
      final edit = _trackEditOf(row);
      final uuid = edit.uuidId;
      if (leavingOut.contains(uuid) || !edit.values.containsKey('year')) {
        continue;
      }
      final known = before[uuid];
      final year = known == null ? row.data['shown'] : known['year'];
      if (edit.values['year'] != year) continue;
      before[uuid] = {
        'uuid': uuid,
        'album': row.read<int>('album_id'),
        'year': edit.before['year'],
      };
    }
    return [...before.values];
  }

  Future<void> _writeAlbumRow(int id, String? name, int? year) => customUpdate(
    'UPDATE albums SET name = ?, "year" = ? WHERE id = ?',
    variables: [Variable(name), Variable(year), Variable.withInt(id)],
    updates: {albums},
    updateKind: UpdateKind.update,
  );

  /// Whether [name] would be new to the album of [row] and another album of its
  /// artist has it.
  Future<bool> _isOtherAlbumsName(String name, Album row) async {
    final other = await customSelect(
      'SELECT 1 FROM albums WHERE artist_id = ? AND id <> ? '
      'AND is_single_grouping = 0 AND name_lower = lower(?) '
      'AND name_lower IS NOT ? LIMIT 1',
      variables: [
        Variable.withInt(row.artistId),
        Variable.withInt(row.id),
        Variable.withString(name),
        Variable(row.nameLower),
      ],
      readsFrom: {albums},
    ).getSingleOrNull();
    return other != null;
  }

  /// Whether the edit lists one of its tracks under another artist.
  Future<bool> _changesArtist(PendingEdit edit) async {
    final values = edit.values;
    if (!values.containsKey('album_artist') && !values.containsKey('artist')) {
      return false;
    }
    final tracks = await (select(
      pendingBatchTracks,
    )..where((t) => t.editId.equals(edit.id))).get();
    return tracks.any((track) {
      final original = track.originalValuesJson;
      if (original == null) return false;
      final before = _decodeFields(original);
      return _listedArtist(before) != _listedArtist({...before, ...values});
    });
  }

  /// The artist a track is listed under, as the server picks it.
  static String? _listedArtist(Map<String, Object?> fields) => listedArtistName(
    albumArtist: fields['album_artist'] as String?,
    artist: fields['artist'] as String?,
  );
}
