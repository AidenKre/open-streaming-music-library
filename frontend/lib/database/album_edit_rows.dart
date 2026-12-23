part of 'database.dart';

/// What the stored JSON of an edit holds.
extension StoredEdit on PendingEdit {
  /// The touched fields and their values (a null value is an explicit clear).
  Map<String, Object?> get values => _decodeFields(valuesJson);

  bool get isUnsettled =>
      status == PendingEditStatus.pending ||
      status == PendingEditStatus.conflicted;
}

Map<String, Object?> _decodeFields(String json) =>
    (jsonDecode(json) as Map).cast<String, Object?>();

/// The album rows a queued album edit shows its new name and year on.
mixin _AlbumEditRows on _$AppDatabase, _SearchIndex {
  /// Runs [body] with every album row as it is without the queued edits, then
  /// shows them again in the order they were made, except [leavingOut]. So
  /// each meets the names as they are now: one that waited for a name may
  /// have it once it is free, and one whose name was taken gives it up. One
  /// transaction.
  Future<T> withAlbumEditsLifted<T>(
    Future<T> Function() body, {
    int? leavingOut,
  }) => transaction(() async {
    var changed = false;
    for (final edit in (await _albumEdits()).reversed) {
      if (await _liftFromAlbumRow(edit)) changed = true;
    }
    final result = await body();
    for (final edit in await _albumEdits()) {
      if (edit.id == leavingOut) continue;
      if (await _showOnAlbumRow(edit)) changed = true;
    }
    if (changed) await rebuildParentFtsIndexes();
    return result;
  });

  Future<List<PendingEdit>> _albumEdits() =>
      (select(pendingEdits)
            ..where((t) => t.albumId.isNotNull())
            ..where((t) => t.status.equals(PendingEditStatus.rejected).not())
            ..orderBy([(t) => OrderingTerm.asc(t.id)]))
          .get();

  /// Gives the album's own row the name and year of [edit], and keeps those it
  /// had with the edit. Returns false, with nothing written, when the row
  /// stays as it is until the next sync, because the server decides which
  /// album the tracks are in: a single grouping, a name that is cleared or
  /// that another album of the artist has, another artist.
  Future<bool> _showOnAlbumRow(PendingEdit edit) async {
    final values = edit.values;
    if (!values.containsKey('album') && !values.containsKey('year')) {
      return false;
    }
    final row = await (select(
      albums,
    )..where((t) => t.id.equals(edit.albumId!))).getSingleOrNull();
    if (row == null || row.isSingleGrouping) return false;
    final name = values.containsKey('album')
        ? _nameIn(values['album'])
        : row.name;
    if (name == null ||
        await _isOtherAlbumsName(name, row) ||
        await _changesArtist(edit)) {
      return false;
    }
    final before = _decodeFields(edit.originalValuesJson!);
    await (update(pendingEdits)..where((t) => t.id.equals(edit.id))).write(
      PendingEditsCompanion(
        onAlbumRow: const Value(true),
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
    if (!edit.onAlbumRow) return false;
    await (update(pendingEdits)..where((t) => t.id.equals(edit.id))).write(
      const PendingEditsCompanion(onAlbumRow: Value(false)),
    );
    final before = _decodeFields(edit.originalValuesJson!);
    await _writeAlbumRow(
      edit.albumId!,
      before['album'] as String?,
      before['year'] as int?,
    );
    return true;
  }

  Future<void> _writeAlbumRow(int id, String? name, int? year) => customUpdate(
    'UPDATE albums SET name = ?, "year" = ? WHERE id = ?',
    variables: [Variable(name), Variable(year), Variable.withInt(id)],
    updates: {albums},
    updateKind: UpdateKind.update,
  );

  Future<bool> _isOtherAlbumsName(String name, Album row) async {
    final other = await customSelect(
      'SELECT 1 FROM albums WHERE artist_id = ? AND id <> ? '
      'AND is_single_grouping = 0 AND name_lower = lower(?)',
      variables: [
        Variable.withInt(row.artistId),
        Variable.withInt(row.id),
        Variable.withString(name),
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
      final before = _decodeFields(track.originalValuesJson);
      return _listedArtist(before) != _listedArtist({...before, ...values});
    });
  }

  /// The artist a track is listed under, as the server picks it.
  static String? _listedArtist(Map<String, Object?> fields) =>
      (_nameIn(fields['album_artist']) ?? _nameIn(fields['artist']))?.trim();

  /// A name in the one Unicode form the server keeps; null when it is blank.
  static String? _nameIn(Object? value) =>
      value is String && value.trim().isNotEmpty ? unorm.nfc(value) : null;
}
