part of 'database.dart';

/// Where tracks are listed after an edit of this device moved them to another
/// artist or album: the device learns that only from a sync.
mixin _MovedTrackQueries
    on _$AppDatabase, _SearchIndex, _AlbumEditRows, _EditOutboxQueries {
  /// Whether the server may list a track of batch [id] elsewhere than this
  /// device does: the device does not know the track, or not the version the
  /// edit builds on, or edits it saved after [syncedTo] can have moved it.
  Future<bool> _isOutdated(int id, int syncedTo) async {
    final track = await customSelect(
      'SELECT 1 FROM pending_batch_tracks b '
      'LEFT JOIN tracks t ON t.uuid_id = b.uuid_id WHERE b.edit_id = ?1 '
      // With a snapshot it was here when the edit was made: it was deleted.
      'AND ((t.uuid_id IS NULL AND b.original_values_json IS NULL) '
      'OR t.revision < b.base_revision '
      'OR (t.revision > ?2 AND ?2 < '
      '(SELECT value FROM local_counters WHERE key = ?3))) LIMIT 1',
      variables: [
        Variable.withInt(id),
        Variable.withInt(syncedTo),
        Variable.withString(_ownMoveCounter),
      ],
      readsFrom: {pendingBatchTracks, tracks, localCounters},
    ).getSingleOrNull();
    return track != null;
  }

  /// The counter with the last revision of an edit of this device that can have
  /// moved its tracks to another artist or album.
  static const _ownMoveCounter = 'own_move';

  /// The fields the server lists a track by; singles by their year.
  static const _listingFields = {'artist', 'album_artist', 'album', 'year'};

  /// Whether [entry] can move its tracks to another artist or album.
  static bool _canMove(PendingEdit entry) =>
      entry.newArtistName != null ||
      entry.values.keys.any(_listingFields.contains);

  /// The server saved [entry], and its tracks have [revisions] now.
  Future<void> _noteOwnMove(PendingEdit entry, Iterable<int> revisions) async {
    if (revisions.isEmpty || !_canMove(entry)) return;
    await customStatement(
      'INSERT INTO local_counters (key, value) VALUES (?, ?) '
      'ON CONFLICT(key) DO UPDATE SET value = MAX(value, excluded.value)',
      [_ownMoveCounter, revisions.reduce(max)],
    );
  }

  /// Whether [edit] moves a track into the album or artist of a batch queued
  /// before it that is still open. That batch does not list the track, so the
  /// server would refuse it if the track were there first.
  Future<bool> _movesIntoEarlierBatch(PendingEdit edit) async {
    if (!_canMove(edit)) return false;
    final earlier =
        await (select(pendingEdits)..where(
              (t) =>
                  t.batchId.isNotNull() &
                  t.id.isSmallerThanValue(edit.id) &
                  t.status.isIn(PendingEditStatus.unsettled),
            ))
            .get();
    if (earlier.isEmpty) return false;
    final edited = await customSelect(
      'SELECT * FROM ($_editedTracks) WHERE id = ?',
      variables: [Variable.withInt(edit.id)],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).map(_trackEditOf).get();
    final tagsAfter = [
      for (final track in edited) {...track.before, ...track.values},
    ];
    return earlier.any((batch) => tagsAfter.any((t) => _isAbout(batch, t)));
  }

  /// Whether the album or artist of [batch] has a track with [tags].
  static bool _isAbout(PendingEdit batch, Map<String, Object?> tags) {
    final ofAlbum = batch.albumId != null;
    final place = _placeOf(
      _decodeFields(batch.originalValuesJson!),
      ofAlbum: ofAlbum,
    );
    if (place.artist == null) return false;
    return _placeOf(tags, ofAlbum: ofAlbum) == place ||
        // A new name goes to every track that has the old one.
        (batch.newArtistName != null &&
            tagMatchKey(tags['artist'] as String?) == place.artist);
  }

  /// The tracks that edits of this device moved to [target] and that it lists
  /// elsewhere, since only a sync lists them anew: their tags name [target].
  /// This device has read the server's changes up to [syncedTo].
  Future<List<BatchEditTrack>> tracksMovedInto(
    CollectionScope target, {
    required int syncedTo,
  }) async {
    final ofAlbum = target is AlbumScope;
    final place = _placeOf(await _rowOf(target), ofAlbum: ofAlbum);
    if (place.artist == null) return const [];
    final (column, id) = _listedBy(target);
    final edited = await customSelect(
      // The ids first: only while a saved move is not synced does the second
      // part read the tracks of the library.
      'WITH edited AS (SELECT uuid_id FROM ($_editedTracks) '
      "WHERE status IN ('${PendingEditStatus.unsettled.join("', '")}') "
      'UNION SELECT uuid_id FROM tracks WHERE revision > ?2 AND ?2 < '
      '(SELECT value FROM local_counters WHERE key = ?3)) '
      'SELECT t.uuid_id, t.revision, tm.artist, tm.album_artist, tm.album, '
      'tm.year, ar.name AS row_artist, al.name AS row_album, '
      'al.year AS row_year FROM edited '
      'CROSS JOIN tracks t ON t.uuid_id = edited.uuid_id '
      'JOIN trackmetadata tm ON tm.uuid_id = t.uuid_id '
      'LEFT JOIN artists ar ON ar.id = tm.artist_id '
      'LEFT JOIN albums al ON al.id = tm.album_id '
      'WHERE tm.$column IS NOT ?1 '
      'ORDER BY t.uuid_id',
      variables: [
        Variable.withInt(id),
        Variable.withInt(syncedTo),
        Variable.withString(_ownMoveCounter),
      ],
      readsFrom: {
        tracks,
        trackmetadata,
        artists,
        albums,
        pendingEdits,
        pendingBatchTracks,
        localCounters,
      },
    ).get();
    return [
      for (final QueryRow(:data) in edited)
        if (_placeOf(data, ofAlbum: ofAlbum) == place &&
            // Listed under another one of the same name, it was not moved.
            _placeOf({
                  'artist': data['row_artist'],
                  'album': data['row_album'],
                  'year': data['row_year'],
                }, ofAlbum: ofAlbum) !=
                place)
          BatchEditTrack(
            uuidId: data['uuid_id']! as String,
            baseRevision: data['revision'] as int?,
          ),
    ];
  }

  /// What tells an artist from others or, with [ofAlbum], an album: singles
  /// have no name, but a year.
  static ({String? artist, String? album, Object? singlesOf}) _placeOf(
    Map<String, Object?> tags, {
    required bool ofAlbum,
  }) {
    final album = ofAlbum ? tagMatchKey(tags['album'] as String?) : null;
    return (
      artist: tagMatchKey(_AlbumEditRows._listedArtist(tags)),
      album: album,
      singlesOf: ofAlbum && album == null ? tags['year'] : null,
    );
  }

  /// The column of `trackmetadata` that lists tracks under [target], and its
  /// value there.
  static (String, int) _listedBy(CollectionScope target) => switch (target) {
    AlbumScope(:final albumId) => ('album_id', albumId),
    ArtistScope(:final artistId) => ('artist_id', artistId),
  };

  /// The album or artist that lists exactly the tracks of the batch [entry]
  /// now, [count] on this device; null when there is none.
  Future<CollectionScope?> _whereAllWent(PendingEdit entry, int count) async {
    final (column, _) = _listedBy(_targetOf(entry));
    final places = await customSelect(
      'SELECT tm.$column AS id, MAX(tm.artist_id) AS artist_id, '
      'COUNT(*) AS listed, COUNT(b.uuid_id) AS own FROM trackmetadata tm '
      'LEFT JOIN pending_batch_tracks b '
      'ON b.uuid_id = tm.uuid_id AND b.edit_id = ?1 '
      'WHERE tm.$column IN (SELECT now.$column FROM pending_batch_tracks own '
      'JOIN trackmetadata now ON now.uuid_id = own.uuid_id '
      'WHERE own.edit_id = ?1) GROUP BY tm.$column',
      variables: [Variable.withInt(entry.id)],
      readsFrom: {trackmetadata, pendingBatchTracks},
    ).get();
    if (places.length != 1) return null;
    final place = places.single;
    if (place.read<int>('listed') != count || place.read<int>('own') != count) {
      return null;
    }
    final artistId = place.read<int?>('artist_id');
    if (artistId == null) return null;
    return entry.albumId == null
        ? ArtistScope(artistId: artistId)
        : AlbumScope(artistId: artistId, albumId: place.read<int>('id'));
  }
}
