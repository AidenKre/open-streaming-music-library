part of 'database.dart';

/// The artist, or the album of an artist, that the tags of a track name.
/// Singles have no album name, but a year.
typedef _Place = ({String? artist, String? album, Object? singlesOf});

/// A batch behind an edit that is undone, and the tracks of it that are listed
/// under its album or artist.
typedef _LaterBatch = ({PendingEdit entry, Set<String> listed});

/// The tags of a track before an edit of it, and with that edit.
typedef _Retagged = ({Map<String, Object?> before, Map<String, Object?> after});

/// Where tracks are listed after an edit of this device moved them to another
/// artist or album: the device learns that only from a sync. And what the later
/// edits do on a track whose move is undone.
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

  /// The fields that change where the server lists a track; singles are listed
  /// by their year, which a date sets too.
  static const _listingFields = {
    'artist',
    'album_artist',
    'album',
    'year',
    'date',
  };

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

  /// Whether an edit of this device that can have moved its tracks was saved
  /// after [syncedTo], the revision up to which this device has read the
  /// server's changes.
  Future<bool> hasUnreadMove({required int syncedTo}) async {
    final unread = select(localCounters)
      ..where(
        (c) =>
            c.key.equals(_ownMoveCounter) & c.value.isBiggerThanValue(syncedTo),
      );
    return await unread.getSingleOrNull() != null;
  }

  /// Whether [edit] moves a track into the album or artist of a batch queued
  /// before it that is still open, or to the new name such a batch gives an
  /// artist. That batch does not list the track, so the server would refuse it
  /// if the track were there first.
  Future<bool> _movesIntoEarlierBatch(PendingEdit edit) async {
    if (!_canMove(edit)) return false;
    final earlier = [
      for (final batch in await _openBatches())
        if (batch.id < edit.id) batch,
    ];
    if (earlier.isEmpty) return false;
    final edited = await customSelect(
      'SELECT * FROM ($_editedTracks) WHERE id = ?',
      variables: [Variable.withInt(edit.id)],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).map(_trackEditOf).get();
    return _areAboutAny(earlier, [
      for (final track in edited)
        (before: track.before, after: {...track.before, ...track.values}),
    ]);
  }

  /// Whether [edit], joined with the waiting edit [entry] of the same track,
  /// would move the track into the album or artist of a batch queued after
  /// [entry], and so ahead of that batch.
  Future<bool> _wouldOvertakeBatch(PendingEdit entry, MetadataEdit edit) async {
    final values = edit.toPayload();
    if (!values.keys.any(_listingFields.contains)) return false;
    final later = [
      for (final batch in await _openBatches())
        if (batch.id > entry.id) batch,
    ];
    final before = _decodeFields(entry.originalValuesJson ?? '{}');
    return _areAboutAny(later, [
      (
        before: before,
        after: {
          ...before,
          ...withYearAndDate(joinedFields(entry.values, values)),
        },
      ),
    ]);
  }

  /// Whether the album or artist of one of [batches] has one of [tracks] with
  /// its edit, by the name it had when the batch was queued or by the one that
  /// all tracks of the batch got together since; or the edit of one moves it to
  /// the new name of an artist that a batch gives.
  Future<bool> _areAboutAny(
    List<PendingEdit> batches,
    List<_Retagged> tracks,
  ) async {
    for (final batch in batches) {
      if (tracks.any(
        (t) => _isAbout(batch, t.after) || _movesToNewName(batch, t),
      )) {
        return true;
      }
      final ofAlbum = batch.albumId != null;
      final place = await _placeOfAllTracks(batch);
      if (place?.artist != null &&
          tracks.any((t) => _placeOf(t.after, ofAlbum: ofAlbum) == place)) {
        return true;
      }
    }
    return false;
  }

  /// Whether the edit of [track] lists it elsewhere, under the new name that
  /// [batch] gives an artist: sent first, it would make another artist of that
  /// name.
  static bool _movesToNewName(PendingEdit batch, _Retagged track) {
    final name = tagMatchKey(batch.newArtistName);
    if (name == null) return false;
    final place = _placeOf(track.after, ofAlbum: true);
    return place.artist == name &&
        place != _placeOf(track.before, ofAlbum: true);
  }

  /// The one album or artist that the tags of all tracks of [batch] named
  /// before it; null when they name several. A rename is about a name, and not
  /// about where its tracks are listed: null too.
  Future<_Place?> _placeOfAllTracks(PendingEdit batch) async {
    if (batch.newArtistName != null) return null;
    final tags = await customSelect(
      'SELECT DISTINCT '
      "json_extract(original_values_json, '\$.artist') AS artist, "
      "json_extract(original_values_json, '\$.album_artist') AS album_artist, "
      "json_extract(original_values_json, '\$.album') AS album, "
      "json_extract(original_values_json, '\$.year') AS year "
      'FROM pending_batch_tracks '
      'WHERE edit_id = ? AND original_values_json IS NOT NULL',
      variables: [Variable.withInt(batch.id)],
      readsFrom: {pendingBatchTracks},
    ).get();
    final places = {
      for (final row in tags)
        _placeOf(row.data, ofAlbum: batch.albumId != null),
    };
    return places.length == 1 ? places.single : null;
  }

  /// Whether the album or artist of [batch] had a track with [tags] when the
  /// batch was queued.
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

  /// Whether an earlier edit that is still open moved a track away from the
  /// artist that [edit] renames. The rename does not list that track, so the
  /// server would refuse it while the track still has the old name there.
  Future<bool> _mayGetTracksBack(PendingEdit edit) async {
    if (edit.newArtistName == null) return false;
    final before = await customSelect(
      'SELECT original_values_json AS tags FROM ($_editedTracks) '
      'WHERE id < ?1 AND original_values_json IS NOT NULL '
      "AND status <> '${PendingEditStatus.rejected}' AND uuid_id NOT IN "
      '(SELECT uuid_id FROM pending_batch_tracks WHERE edit_id = ?1)',
      variables: [Variable.withInt(edit.id)],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).map((row) => _decodeFields(row.read<String>('tags'))).get();
    return before.any((tags) => _isAbout(edit, tags));
  }

  /// The edit [entry] is given up or refused, and its tracks, or [only] those,
  /// do not show it any more. One that it alone had moved into the album or
  /// artist of a later batch leaves that batch, and loses its values here. A
  /// later rename gets the tracks that have the old name again, and writes the
  /// new one on just the tags with the old one. Without [rebuildParentFts] the
  /// caller rebuilds the search entries of artists and albums.
  Future<void> _alignLaterBatches(
    PendingEdit entry, {
    Set<String>? only,
    bool rebuildParentFts = true,
  }) async {
    if (!_canMove(entry) || !await _mayChangeLaterBatch(entry.id, only)) return;
    await withRowEditsLifted(
      () => _alignLaterBatchesLifted(entry, only: only),
      rebuildParentFts: rebuildParentFts,
    );
  }

  /// Whether a batch after entry [id] has one of its tracks, or [only] of
  /// those, or is a rename, which may get one.
  Future<bool> _mayChangeLaterBatch(int id, Set<String>? only) async {
    final track = await customSelect(
      'SELECT 1 FROM ($_editedTracks) own '
      'WHERE own.id = ?1 AND (?2 IS NULL '
      'OR own.uuid_id IN (SELECT value FROM json_each(?2))) '
      'AND (EXISTS (SELECT 1 FROM pending_batch_tracks later '
      'WHERE later.uuid_id = own.uuid_id AND later.edit_id > ?1) '
      'OR EXISTS (SELECT 1 FROM pending_edits later '
      'WHERE later.id > ?1 AND later.new_artist_name IS NOT NULL)) LIMIT 1',
      variables: [
        Variable.withInt(id),
        Variable<String>(only == null ? null : jsonEncode([...only])),
      ],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).getSingleOrNull();
    return track != null;
  }

  /// [_alignLaterBatches] with the row edits lifted. Each batch meets the rows
  /// with the edits before it, as when it was queued.
  Future<void> _alignLaterBatchesLifted(
    PendingEdit entry, {
    Set<String>? only,
  }) async {
    final (own, later) = await _trackEditsFrom(entry.id, only: only);
    // The tags of each track before the next edit, without [entry] and with it.
    final tags = await readEditableColumnsOf(own.keys.toSet());
    final tagsIfSaved = <String, Map<String, Object?>>{};
    final editsOf = <int, Map<String, _TrackEdit>>{};
    for (final uuid in tags.keys.toList()) {
      final edits = later[uuid] ?? const [];
      tags[uuid] = edits.firstOrNull?.before ?? tags[uuid]!;
      tagsIfSaved[uuid] = {...own[uuid]!.before, ...own[uuid]!.values};
      for (final edit in edits) {
        (editsOf[edit.entryId] ??= {})[uuid] = edit;
      }
    }
    final batches = await _batchesAfter(entry.id);
    await _showRowEditsBefore(entry.id);
    final renamed = <String>{};
    for (final id in {
      ...editsOf.keys,
      ...batches.keys,
    }.sorted((a, b) => a.compareTo(b))) {
      final edits = editsOf[id] ?? const {};
      final batch = batches[id];
      var written = {for (final edit in edits.values) edit.uuidId: edit.values};
      if (batch != null) {
        final before = written;
        written = await _alignBatch(batch, before, tags, tagsIfSaved);
        renamed.addAll(_changedIn(written, from: before));
        if (batch.entry.showsOnRows) await _showOnRows(batch.entry);
      }
      for (final MapEntry(key: uuid, value: values) in written.entries) {
        tags[uuid] = {...tags[uuid]!, ...values};
      }
      for (final MapEntry(key: uuid, value: edit) in edits.entries) {
        tagsIfSaved[uuid] = {...tagsIfSaved[uuid]!, ...edit.values};
      }
    }
    await _liftRowEdits();
    await _showWaitingEditsAnew(renamed);
  }

  /// Brings [batch], which writes [written] on its tracks, in line with the
  /// [tags] they have before it; with the edit that is undone they had
  /// [tagsIfSaved]. Returns what it writes on each track now.
  Future<Map<String, Map<String, Object?>>> _alignBatch(
    _LaterBatch batch,
    Map<String, Map<String, Object?>> written,
    Map<String, Map<String, Object?>> tags,
    Map<String, Map<String, Object?>> tagsIfSaved,
  ) async {
    final id = batch.entry.id;
    if (batch.entry.newArtistName != null) {
      final now = await _writtenBy(batch.entry, tags) ?? written;
      await _changeRename(id, from: written, to: now);
      return now;
    }
    final ofAlbum = batch.entry.albumId != null;
    final present = _placeOf(
      await _rowOf(_targetOf(batch.entry)),
      ofAlbum: ofAlbum,
    );
    final leaving = {
      for (final uuid in written.keys)
        if (_isMovedInto(batch, present, uuid, tags[uuid]!, tagsIfSaved[uuid]!))
          uuid,
    };
    await _takeOutOfBatch(id, leaving);
    return {
      for (final MapEntry(key: uuid, value: values) in written.entries)
        if (!leaving.contains(uuid)) uuid: values,
    };
  }

  /// What [rename] writes on each track that has the old name, when the tracks
  /// have [tags] before it. Null when its artist has no row: they are gone, or
  /// an earlier rename merged them into another one.
  Future<Map<String, Map<String, Object?>>?> _writtenBy(
    PendingEdit rename,
    Map<String, Map<String, Object?>> tags,
  ) async {
    final artistId = rename.artistId!;
    final oldName = tagMatchKey((await _artist(artistId))?.name);
    return _renameValues(artistId, rename.newArtistName!, {
      for (final MapEntry(key: uuid, value: own) in tags.entries)
        if (_namesArtist(own, oldName)) uuid: own,
    }, rename: rename.id);
  }

  /// The tracks that get other values by [to] than by [from], or only by [to].
  static Set<String> _changedIn(
    Map<String, Map<String, Object?>> to, {
    required Map<String, Map<String, Object?>> from,
  }) {
    const same = MapEquality<String, Object?>();
    return {
      for (final MapEntry(key: uuid, value: values) in to.entries)
        if (!same.equals(values, from[uuid])) uuid,
    };
  }

  /// The rename [id] writes [to] on its tracks instead of [from]. The caller
  /// shows it again on those of [_changedIn].
  Future<void> _changeRename(
    int id, {
    required Map<String, Map<String, Object?>> from,
    required Map<String, Map<String, Object?>> to,
  }) async {
    await _takeOutOfBatch(id, {
      for (final uuid in from.keys)
        if (!to.containsKey(uuid)) uuid,
    });
    final changed = _changedIn(to, from: from);
    if (changed.isEmpty) return;
    await _takeBackOnTracks(id, only: changed);
    for (final chunk in changed.slices(idsPerStatement)) {
      final here = await (select(
        tracks,
      )..where((t) => t.uuidId.isIn(chunk))).get();
      await batch((b) {
        for (final track in here) {
          final values = Value(jsonEncode(to[track.uuidId]));
          b.insert(
            pendingBatchTracks,
            PendingBatchTracksCompanion.insert(
              editId: id,
              uuidId: track.uuidId,
              baseRevision: Value(track.revision),
              valuesJson: values,
            ),
            onConflict: DoUpdate(
              (_) => PendingBatchTracksCompanion(
                valuesJson: values,
                originalValuesJson: const Value(null),
              ),
            ),
          );
        }
      });
    }
  }

  /// [uuids] leave batch [id], and lose its values here.
  Future<void> _takeOutOfBatch(int id, Set<String> uuids) async {
    if (uuids.isEmpty) return;
    await _takeBackOnTracks(id, only: uuids);
    await _removeFromBatch(id, uuids);
  }

  /// The open batches queued after entry [id], by their ids.
  Future<Map<int, _LaterBatch>> _batchesAfter(int id) async => {
    for (final batch in await _openBatches())
      if (batch.id > id)
        batch.id: (entry: batch, listed: await _listedUnderTarget(batch)),
  };

  /// Whether the track [uuid] is in [batch], which is no rename, only because
  /// of an edit that is undone: it has [tags] now, and [tagsIfSaved] with that
  /// edit. They can name the album or artist of the batch as it was when that
  /// was queued, or as it is at [present]: it can have been renamed since.
  static bool _isMovedInto(
    _LaterBatch batch,
    _Place present,
    String uuid,
    Map<String, Object?> tags,
    Map<String, Object?> tagsIfSaved,
  ) {
    final ofAlbum = batch.entry.albumId != null;
    bool isThere(Map<String, Object?> tags) =>
        _isAbout(batch.entry, tags) ||
        (present.artist != null && _placeOf(tags, ofAlbum: ofAlbum) == present);
    return !batch.listed.contains(uuid) &&
        isThere(tagsIfSaved) &&
        !isThere(tags);
  }

  /// Whether a track with [tags] has the name with the [tagMatchKey] [artist].
  static bool _namesArtist(Map<String, Object?> tags, String? artist) =>
      artist != null &&
      (tagMatchKey(tags['artist'] as String?) == artist ||
          tagMatchKey(tags['album_artist'] as String?) == artist);

  /// The tracks of [batch] that are listed under its album or artist.
  Future<Set<String>> _listedUnderTarget(PendingEdit batch) async {
    final (column, target) = _listedBy(_targetOf(batch));
    final rows = await customSelect(
      'SELECT b.uuid_id FROM pending_batch_tracks b '
      'JOIN trackmetadata tm ON tm.uuid_id = b.uuid_id '
      'WHERE b.edit_id = ? AND tm.$column = ?',
      variables: [Variable.withInt(batch.id), Variable.withInt(target)],
      readsFrom: {pendingBatchTracks, trackmetadata},
    ).get();
    return {for (final row in rows) row.read<String>('uuid_id')};
  }

  Future<void> _removeFromBatch(int id, Set<String> uuids) async {
    for (final chunk in uuids.slices(idsPerStatement)) {
      await (delete(
        pendingBatchTracks,
      )..where((t) => t.editId.equals(id) & t.uuidId.isIn(chunk))).go();
    }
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

  /// Where a track with [tags] is listed: the artist or, with [ofAlbum], the
  /// album.
  static _Place _placeOf(Map<String, Object?> tags, {required bool ofAlbum}) {
    final album = ofAlbum ? tagMatchKey(tags['album'] as String?) : null;
    return (
      artist: _AlbumEditRows._listedArtistKey(tags),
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

  /// The tracks [uuids] show the edits that wait for them or are in conflict
  /// as those are now, and the search finds them by that.
  Future<void> _showWaitingEditsAnew(Set<String> uuids) async {
    if (uuids.isEmpty) return;
    final before = await readSearchBeforeWrite(
      trackIds: uuids,
      artistIds: const {},
      albumIds: const {},
    );
    await _showWaitingEdits(uuids, onServerValues: false);
    await applySearchDelta(before, parentsPruned: false);
  }

  /// With [onServerValues] the rows hold none of the edits; without, whatever
  /// they show of them is lifted first.
  Future<void> _showWaitingEdits(
    Set<String> uuids, {
    required bool onServerValues,
  }) async {
    final edits = await _waitingEditsOf(uuids);
    if (edits.isEmpty) return;
    final rows = await readEditableColumnsOf(edits.keys.toSet());
    final shown = <String, Map<String, Object?>>{};
    for (final MapEntry(key: uuid, value: own) in edits.entries) {
      var row = rows[uuid];
      if (row == null) continue; // not on this device
      if (!onServerValues) {
        for (final edit in own.reversed) {
          row = {
            ...row!,
            for (final MapEntry(key: field, value: before)
                in edit.before.entries)
              if (edit.values.containsKey(field) &&
                  edit.values[field] == row[field])
                field: before,
          };
        }
      }
      for (final edit in own) {
        await _setSnapshot(
          edit,
          row!,
          hasNewTags:
              onServerValues &&
              edit.before.isNotEmpty &&
              !const MapEquality<String, Object?>().equals(edit.before, row),
        );
        row = {...row, ...edit.values};
      }
      shown[uuid] = {for (final edit in own) ...edit.values};
    }
    for (final (values, tracks) in _EditOutboxQueries._byValues(shown)) {
      await _writeEditableColumns(tracks, values);
    }
  }

  /// The edits of each of [uuids] whose outcome is open, in their order.
  Future<Map<String, List<_TrackEdit>>> _waitingEditsOf(
    Set<String> uuids,
  ) async {
    final edits = <String, List<_TrackEdit>>{};
    for (final chunk in uuids.slices(idsPerStatement)) {
      final rows = await customSelect(
        'SELECT edit.* FROM ($_editedTracks) edit '
        'WHERE edit.uuid_id IN (${_placeholders(chunk.length)}) '
        "AND edit.status IN ('${PendingEditStatus.unsettled.join("', '")}') "
        'ORDER BY edit.id',
        variables: [for (final uuid in chunk) Variable.withString(uuid)],
        readsFrom: {pendingEdits, pendingBatchTracks},
      ).get();
      for (final row in rows) {
        final edit = _trackEditOf(row);
        (edits[edit.uuidId] ??= []).add(edit);
      }
    }
    return edits;
  }
}
