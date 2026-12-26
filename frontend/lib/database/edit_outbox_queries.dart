part of 'database.dart';

/// What a stored edit says.
extension StoredEdit on PendingEdit {
  /// The touched fields and their values (a null value is an explicit clear).
  Map<String, Object?> get values => _decodeFields(valuesJson);

  /// Whether it changes rows of artists and albums too, not only the tags of
  /// its tracks.
  bool get showsOnRows => albumId != null || newArtistName != null;
}

Map<String, Object?> _decodeFields(String json) =>
    (jsonDecode(json) as Map).cast<String, Object?>();

/// Every track an entry of the outbox edits, one row per entry and track. Two
/// selects, so that a lookup of one track uses the index of each table. SQLite
/// does that only while each column has one type in both, hence the cast.
const _editedTracks =
    'SELECT id, status, write_mode, values_json, 0 AS in_batch, uuid_id, '
    'original_values_json, tags_changed FROM pending_edits '
    'WHERE uuid_id IS NOT NULL '
    'UNION ALL '
    'SELECT e.id, e.status, e.write_mode, '
    'CAST(COALESCE(b.values_json, e.values_json) AS TEXT), 1, b.uuid_id, '
    'b.original_values_json, b.tags_changed FROM pending_batch_tracks b '
    'JOIN pending_edits e ON e.id = b.edit_id';

/// What one entry of the outbox did to one track, the year or date that goes
/// with an edited one included; [before] is empty when it is not shown on it.
typedef _TrackEdit = ({
  int entryId,
  bool inBatch,
  String uuidId,
  Map<String, Object?> values,
  Map<String, Object?> before,
  bool tagsChanged,
});

/// One row of [_editedTracks].
_TrackEdit _trackEditOf(QueryRow row) => (
  entryId: row.read<int>('id'),
  inBatch: row.read<bool>('in_batch'),
  uuidId: row.read<String>('uuid_id'),
  values: withYearAndDate(_decodeFields(row.read<String>('values_json'))),
  before: _decodeFields(row.read<String?>('original_values_json') ?? '{}'),
  tagsChanged: row.read<bool>('tags_changed'),
);

/// An edit of the person that led the track [uuid] on the server from one
/// version (null: not known) to the next.
typedef _OwnEdit = ({String uuid, int? from, int to});

/// A row of `edited`, `made_on` and `made` per step of [_ownEditsOf].
const _ownEditSteps =
    "SELECT json_extract(value, '\$.uuid') AS edited, "
    "json_extract(value, '\$.from') AS made_on, "
    "json_extract(value, '\$.to') AS made FROM json_each(?)";

Variable<String> _ownEditsOf(List<_OwnEdit> steps) => Variable.withString(
  jsonEncode([
    for (final (:uuid, :from, :to) in steps)
      {'uuid': uuid, 'from': from, 'to': to},
  ]),
);

/// The `tags_changed` of a row once the person has answered about [revision]
/// of the track [uuid], both SQL: the tags are those of that version when this
/// device has it.
String _tagsChangedAfterAnswer(String uuid, String revision) =>
    'tags_changed AND NOT EXISTS (SELECT 1 FROM tracks t '
    'WHERE t.uuid_id = $uuid AND t.revision = $revision)';

/// Which entries are the edits of one track that wait with a sentence of the
/// server.
extension WaitingTrackEdit on $PendingEditsTable {
  Expression<bool> get isWaitingTrackEdit =>
      status.equals(PendingEditStatus.pending) &
      uuidId.isNotNull() &
      rejectionReason.isNotNull();
}

mixin _EditOutboxQueries on _$AppDatabase, _SearchIndex, _AlbumEditRows {
  /// A tombstoned track can never accept its unsent edits: resolve the
  /// `pending`/`conflicted` ones as rejected (visible in the banner), without
  /// sending anything. Rows already rejected keep their own reason;
  /// `take_server` rows are untouched. The track leaves every unsettled batch
  /// of which no request may have been saved; a batch without a track left is
  /// rejected too. Run inside the transaction that deletes the tracks.
  Future<void> rejectUnsentEditsOfDeletedTracks(List<String> uuids) async {
    const gone = PendingEditsCompanion(
      status: Value(PendingEditStatus.rejected),
      rejectionReason: Value(trackGoneRejectionReason),
      serverRevision: Value(null),
    );
    const unsettled = PendingEditStatus.unsettled;
    await (update(pendingEdits)
          ..where((t) => t.uuidId.isIn(uuids) & t.status.isIn(unsettled)))
        .write(gone);

    final open = selectOnly(pendingEdits)
      ..addColumns([pendingEdits.id])
      ..where(
        pendingEdits.sent.equals(false) & pendingEdits.status.isIn(unsettled),
      );
    final left =
        await (delete(pendingBatchTracks)
              ..where((t) => t.uuidId.isIn(uuids) & t.editId.isInQuery(open)))
            .goAndReturn();
    for (final id in {for (final track in left) track.editId}) {
      if (await _hasTracks(id)) continue;
      final batch = await (select(
        pendingEdits,
      )..where((t) => t.id.equals(id))).getSingle();
      await takeBackEdit(batch);
      final reason = collectionGoneRejectionReason(_targetOf(batch));
      await (update(pendingEdits)..where((t) => t.id.equals(id))).write(
        gone.copyWith(rejectionReason: Value(reason)),
      );
    }
  }

  // ── Optimistic edit write (outbox) ────────────────────────────────────

  /// Applies the touched fields of a pending edit to the local denormalized
  /// `trackmetadata` text of [uuids] and to their search entries, so the edit
  /// shows immediately. Deliberately does NOT repoint `artist_id`/`album_id`
  /// (that is the server helper's job) — so with another artist tag the tile
  /// shows the new text but the track stays under the old artist node until
  /// flush+sync. Only the rename of an artist moves tracks here.
  Future<void> applyOptimisticTrackEdits(
    Set<String> uuids,
    Map<String, Object?> values,
  ) async {
    if (!values.keys.any(editableMetadataColumns.contains)) return;

    await transaction(() async {
      final before = await readSearchBeforeWrite(
        trackIds: uuids,
        artistIds: const {},
        albumIds: const {},
      );
      if (before.tracks.isEmpty) return;

      await _writeEditableColumns(uuids, values);
      await applySearchDelta(before, parentsPruned: false);
    });
  }

  /// Writes the editable ones of [values] to every one of [uuids]. The caller
  /// updates the search entries, in the same transaction.
  Future<void> _writeEditableColumns(
    Set<String> uuids,
    Map<String, Object?> values,
  ) async {
    final cols = values.keys.where(editableMetadataColumns.contains).toList();
    if (cols.isEmpty) return;
    final setSql = cols.map((c) => '"$c" = ?').join(', ');
    for (final chunk in uuids.slices(idsPerStatement)) {
      // customUpdate (not customStatement) so drift notifies `trackmetadata`
      // stream watchers — the reactive browse lists must re-render on the
      // edit.
      await customUpdate(
        'UPDATE trackmetadata SET $setSql '
        'WHERE uuid_id IN (${_placeholders(chunk.length)})',
        variables: [
          ...cols.map((c) => Variable(values[c])),
          for (final uuid in chunk) Variable.withString(uuid),
        ],
        updates: {trackmetadata},
        updateKind: UpdateKind.update,
      );
    }
  }

  /// [applyOptimisticTrackEdits] for one track.
  Future<void> applyOptimisticTrackEdit(
    String uuidId,
    Map<String, Object?> values,
  ) => applyOptimisticTrackEdits({uuidId}, values);

  /// Queues [batch] after every edit made before it and shows its values on
  /// its tracks and, for an album or a new name of an artist, on the rows of
  /// the library. A base revision that the person's own edits have replaced
  /// becomes the newest of theirs. A track this device no longer has is left
  /// out. Returns false, with nothing queued, when no track is left or the
  /// artist to rename is gone.
  Future<bool> queueBatchEdit(
    BatchEdit batch, {
    required int now,
    Map<String, Map<String, Object?>> seenTags = const {},
  }) => transaction(() async {
    final before = await readEditableColumnsOf({
      for (final track in batch.tracks) track.uuidId,
    });
    if (before.isEmpty) return false;
    final target = batch.target;
    final (rename, values) = switch (batch) {
      ArtistRename() => (batch, const <String, Object?>{}),
      BatchFieldsEdit(:final values) => (null, values),
    };
    final renamed = rename == null
        ? null
        : await _renameValues(target.artistId, rename.newName, before);
    if (rename != null && renamed == null) return false;
    final id = await into(pendingEdits).insert(
      PendingEditsCompanion.insert(
        batchId: Value(batch.batchId),
        albumId: Value(target is AlbumScope ? target.albumId : null),
        artistId: Value(target.artistId),
        newArtistName: Value(rename?.newName),
        agreedMergeArtistId: Value(rename?.mergeWith?.artistId),
        valuesJson: jsonEncode(values),
        writeMode: batch.writeMode.wire,
        originalValuesJson: Value(jsonEncode(await _rowOf(target))),
        updatedAt: now,
      ),
    );
    await this.batch((b) {
      b.insertAll(pendingBatchTracks, [
        for (final track in batch.tracks)
          if (before[track.uuidId] case final original?)
            PendingBatchTracksCompanion.insert(
              editId: id,
              uuidId: track.uuidId,
              baseRevision: Value(track.baseRevision),
              originalValuesJson: Value(jsonEncode(original)),
              valuesJson: Value.absentIfNull(
                renamed == null ? null : jsonEncode(renamed[track.uuidId]),
              ),
            ),
      ]);
    });
    await _buildOnOwnEdits(pendingBatchTracks, pendingBatchTracks.editId, id);
    await _buildOnSeenTags(
      pendingBatchTracks,
      pendingBatchTracks.editId,
      id,
      seen: seenTags,
      now: before,
    );
    for (final (shown, uuids) in _byValues({
      for (final uuid in before.keys)
        uuid: renamed?[uuid] ?? withYearAndDate(values),
    })) {
      await applyOptimisticTrackEdits(uuids, shown);
    }
    if (target is AlbumScope || renamed != null) {
      await withRowEditsLifted(() async {});
    }
    return true;
  });

  /// The tracks that get the same values together, so that they are written by
  /// one statement.
  static Iterable<(Map<String, Object?>, Set<String>)> _byValues(
    Map<String, Map<String, Object?>> valuesOf,
  ) {
    final groups = <String, (Map<String, Object?>, Set<String>)>{};
    for (final MapEntry(key: uuid, value: values) in valuesOf.entries) {
      (groups[jsonEncode(values)] ??= (values, {})).$2.add(uuid);
    }
    return groups.values;
  }

  /// What an album's or artist's own row says now, by the names of the
  /// editable fields. An album's artist is the one its row has now; an album
  /// without a row names nothing.
  Future<Map<String, Object?>> _rowOf(CollectionScope target) async {
    final album = target is AlbumScope
        ? await (select(
            albums,
          )..where((t) => t.id.equals(target.albumId))).getSingleOrNull()
        : null;
    if (target is AlbumScope && album == null) return const {};
    final artistId = album?.artistId ?? target.artistId;
    final artist = await (select(
      artists,
    )..where((t) => t.id.equals(artistId))).getSingleOrNull();
    if (target is! AlbumScope) return {'artist': artist?.name};
    return {'album': album?.name, 'artist': artist?.name, 'year': album?.year};
  }

  Future<BatchEdit> _batchOf(PendingEdit entry) async {
    final tracks = [
      for (final track in await _tracksOfBatch(entry.id))
        BatchEditTrack(uuidId: track.uuidId, baseRevision: track.baseRevision),
    ];
    final writeMode = EditWriteMode.fromWire(entry.writeMode);
    final newName = entry.newArtistName;
    if (newName == null) {
      return BatchFieldsEdit(
        batchId: entry.batchId!,
        target: _targetOf(entry),
        tracks: tracks,
        values: entry.values,
        writeMode: writeMode,
      );
    }
    final agreed = entry.agreedMergeArtistId;
    return ArtistRename(
      batchId: entry.batchId!,
      target: ArtistScope(artistId: entry.artistId!),
      newName: newName,
      mergeWith: agreed == null ? null : ArtistScope(artistId: agreed),
      tracks: tracks,
      writeMode: writeMode,
    );
  }

  CollectionScope _targetOf(PendingEdit batch) => switch (batch.albumId) {
    null => ArtistScope(artistId: batch.artistId!),
    final albumId => AlbumScope(artistId: batch.artistId!, albumId: albumId),
  };

  /// Undoes what [entry] wrote on this device: each touched field of its
  /// tracks goes back to its value from before, and so do the rows of the
  /// album or the renamed artist. The entry itself stays; the caller removes or
  /// rejects it.
  ///
  /// A field a later entry of the track also touches keeps the later value,
  /// and the later entry's snapshot takes over the value from before, so
  /// undoing that one too ends at the right value. A field that no longer
  /// holds [entry]'s value keeps what it has: a `/changes` pull wrote server
  /// truth there, which is at/below the watermark and would never be re-sent.
  /// A later entry takes over [PendingEdits.tagsChanged] too: the values this
  /// one wrote over another tag hid that from it.
  ///
  /// With [only], the entry's other tracks keep it.
  Future<void> takeBackEdit(PendingEdit entry, {Set<String>? only}) =>
      transaction(() async {
        await _takeBackOnTracks(entry.id, only: only);
        if (entry.showsOnRows) {
          await withRowEditsLifted(() async {}, leavingOut: entry.id);
        }
      });

  /// The part of [takeBackEdit] for the tracks of entry [id]: the rows of
  /// albums and artists stay as they are.
  Future<void> _takeBackOnTracks(int id, {Set<String>? only}) =>
      transaction(() async {
        final (own, later) = await _trackEditsFrom(id, only: only);
        final now = await readEditableColumnsOf(own.keys.toSet());
        final restored = <String, Map<String, Object?>>{};
        for (final edit in own.values) {
          final open = {...edit.values.keys};
          for (final next in later[edit.uuidId] ?? const <_TrackEdit>[]) {
            final handedOver = {
              for (final field in open)
                if (next.before[field] == edit.values[field])
                  field: edit.before[field],
            };
            if (handedOver.isNotEmpty || edit.tagsChanged) {
              await _setSnapshot(next, {
                ...next.before,
                ...handedOver,
              }, hasNewTags: edit.tagsChanged);
            }
            open.removeAll(next.values.keys);
          }
          final shown = now[edit.uuidId];
          if (shown == null) continue; // track row already gone locally
          restored[edit.uuidId] = {
            for (final field in open)
              if (shown[field] == edit.values[field]) field: edit.before[field],
          };
        }
        for (final (values, uuids) in _byValues(restored)) {
          await applyOptimisticTrackEdits(uuids, values);
        }
      });

  /// What entry [id] did to each of its tracks, and what the entries after it
  /// that are not rejected did to the same tracks, in order; both by track. A
  /// rejected one was undone already. With [only], of those tracks alone.
  Future<(Map<String, _TrackEdit>, Map<String, List<_TrackEdit>>)>
  _trackEditsFrom(int id, {Set<String>? only}) async {
    final rows = await customSelect(
      'SELECT * FROM ($_editedTracks) WHERE original_values_json IS NOT NULL '
      'AND uuid_id IN (SELECT uuid_id FROM pending_edits WHERE id = ?1 '
      'UNION ALL SELECT uuid_id FROM pending_batch_tracks WHERE edit_id = ?1) '
      'AND (?2 IS NULL OR uuid_id IN (SELECT value FROM json_each(?2))) '
      "AND (id = ?1 OR (id > ?1 AND status <> '${PendingEditStatus.rejected}'))"
      ' ORDER BY id',
      variables: [
        Variable.withInt(id),
        Variable<String>(only == null ? null : jsonEncode([...only])),
      ],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).get();
    final own = <String, _TrackEdit>{};
    final later = <String, List<_TrackEdit>>{};
    for (final row in rows) {
      final edit = _trackEditOf(row);
      if (edit.entryId == id) {
        own[edit.uuidId] = edit;
      } else {
        (later[edit.uuidId] ??= []).add(edit);
      }
    }
    return (own, later);
  }

  /// Replaces what undoing [edit] goes back to. [hasNewTags]: another tag
  /// than before is on the server now ([PendingEdits.tagsChanged]).
  Future<void> _setSnapshot(
    _TrackEdit edit,
    Map<String, Object?> before, {
    bool hasNewTags = false,
  }) async {
    final json = jsonEncode(before);
    final changed = hasNewTags ? const Value(true) : const Value<bool>.absent();
    if (edit.inBatch) {
      await (update(pendingBatchTracks)..where(
            (t) => t.editId.equals(edit.entryId) & t.uuidId.equals(edit.uuidId),
          ))
          .write(
            PendingBatchTracksCompanion(
              originalValuesJson: Value(json),
              tagsChanged: changed,
            ),
          );
    } else {
      await (update(
        pendingEdits,
      )..where((t) => t.id.equals(edit.entryId))).write(
        PendingEditsCompanion(
          originalValuesJson: Value(json),
          tagsChanged: changed,
        ),
      );
    }
  }

  /// In the order they were given.
  Future<List<PendingBatchTrack>> _tracksOfBatch(int id) =>
      (select(pendingBatchTracks)
            ..where((t) => t.editId.equals(id))
            ..orderBy([(t) => OrderingTerm.asc(t.rowId)]))
          .get();

  /// Whether a batch has a track left.
  Future<bool> _hasTracks(int id) async {
    final track = await customSelect(
      'SELECT 1 FROM pending_batch_tracks WHERE edit_id = ? LIMIT 1',
      variables: [Variable.withInt(id)],
      readsFrom: {pendingBatchTracks},
    ).getSingleOrNull();
    return track != null;
  }

  /// Removes an entry and the tracks of a batch with it.
  Future<void> deleteEdit(int id) async {
    await (delete(pendingBatchTracks)..where((t) => t.editId.equals(id))).go();
    await (delete(pendingEdits)..where((t) => t.id.equals(id))).go();
  }

  /// [deleteEdit] only while the entry is still rejected: a sheet can stay open
  /// while its entry goes.
  Future<void> deleteRejectedEdit(int id) async {
    final row = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (row?.status == PendingEditStatus.rejected) await deleteEdit(id);
  }

  /// Snapshot of the editable column values (the pre-edit state) of each of
  /// [uuids] this device has, used to revert an optimistic edit locally on
  /// take-server/discard.
  Future<Map<String, Map<String, Object?>>> readEditableColumnsOf(
    Set<String> uuids,
  ) async {
    final cols = editableMetadataColumns.toList();
    final select = cols.map((c) => '"$c"').join(', ');
    final read = <String, Map<String, Object?>>{};
    for (final chunk in uuids.slices(idsPerStatement)) {
      final rows = await customSelect(
        'SELECT uuid_id, $select FROM trackmetadata '
        'WHERE uuid_id IN (${_placeholders(chunk.length)})',
        variables: [for (final uuid in chunk) Variable.withString(uuid)],
        readsFrom: {trackmetadata},
      ).get();
      for (final row in rows) {
        read[row.read<String>('uuid_id')] = {
          for (final c in cols) c: row.data[c],
        };
      }
    }
    return read;
  }

  /// The revision of [uuidId] on this device; null when it is not here.
  Future<int?> revisionOf(String uuidId) async => (await (select(
    tracks,
  )..where((t) => t.uuidId.equals(uuidId))).getSingleOrNull())?.revision;

  /// Whether this device's row of the track has the audio fields and the
  /// artwork of [dto]: nothing a downloaded file holds besides tags differs.
  Future<bool> hasAudioAndArtOf(ClientTrackDto dto) async {
    final local = await (select(
      trackmetadata,
    )..where((t) => t.uuidId.equals(dto.uuidId))).getSingleOrNull();
    if (local == null) return false;
    final m = dto.metadata;
    return local.codec == m.codec &&
        local.bitrateKbps == m.bitrateKbps &&
        local.sampleRateHz == m.sampleRateHz &&
        local.channels == m.channels &&
        local.hasAlbumArt == m.hasAlbumArt &&
        local.coverArtId == m.coverArtId;
  }

  /// [readEditableColumnsOf] for one track; an empty map if its row is
  /// missing.
  Future<Map<String, Object?>> readEditableColumns(String uuidId) async =>
      (await readEditableColumnsOf({uuidId}))[uuidId] ?? {};

  /// The queued write mode (`db_only`/`db_and_master`) of the edits that wait
  /// for a track, a batch with the track included, or null if none is queued;
  /// `db_and_master` when any of them has it. Lets Get Info reflect a queued
  /// master write when it reopens. Only unsettled rows are active edits whose
  /// write mode should inform a new save's default — a `take_server` marker's
  /// write mode is a leftover from the edit it discards, and a `rejected` row's
  /// edit was already reverted, so neither should leak into a fresh save.
  Future<String?> pendingWriteMode(String uuidId) async {
    final modes = {
      for (final edit in await _openEditsOf(uuidId)) edit.writeMode,
    };
    final master = EditWriteMode.dbAndMaster.wire;
    return modes.contains(master) ? master : modes.firstOrNull;
  }

  /// The statuses of the edits of a track whose outcome is open, a batch with
  /// the track included; empty when there is none.
  Future<Set<String>> openEditStatusesOf(String uuidId) async => {
    for (final edit in await _openEditsOf(uuidId)) edit.status,
  };

  Future<List<({String status, String writeMode})>> _openEditsOf(
    String uuidId,
  ) =>
      customSelect(
            'SELECT DISTINCT status, write_mode FROM ($_editedTracks) '
            'WHERE uuid_id = ? '
            "AND status IN ('${PendingEditStatus.unsettled.join("', '")}')",
            variables: [Variable.withString(uuidId)],
            readsFrom: {pendingEdits, pendingBatchTracks},
          )
          .map(
            (row) => (
              status: row.read<String>('status'),
              writeMode: row.read<String>('write_mode'),
            ),
          )
          .get();

  /// Records the revision the user's OWN successful edit produced (raising
  /// `revision`, never lowering it) and, when the downloaded file was current
  /// as of [currentAsOf] -- the revision the server held immediately before the
  /// edit -- advances `downloaded_at_revision` to
  /// [newRevision] in the same statement. The app displays metadata from this
  /// DB, not the file's tags, so a self-edit doesn't make the download
  /// meaningfully outdated; server-originated changes (a conversion, another
  /// device's edit, new artwork) never pass through here and still flag.
  /// Likewise, a stale-download warning the user dismissed as of
  /// [currentAsOf] is carried forward to [newRevision], so their own edit
  /// doesn't resurrect a warning they already dismissed.
  /// The step from [currentAsOf] to [newRevision] is noted as the person's own
  /// ([Tracks.ownEditsFrom]). Pass a null [currentAsOf] to only raise the
  /// revision.
  Future<void> recordOwnEditRevision(
    String uuidId,
    int newRevision, {
    required int? currentAsOf,
  }) => _recordOwnEdits([(uuid: uuidId, from: currentAsOf, to: newRevision)]);

  /// [recordOwnEditRevision] for the tracks of [steps], in one statement.
  Future<void> _recordOwnEdits(List<_OwnEdit> steps) =>
      // SET expressions all read the pre-update row, so the CASEs see the old
      // downloaded_at_revision / stale_dismissed_at_revision regardless of
      // clause order.
      _updateOwnEdited(
        steps,
        '$_extendOwnEdits, '
        'downloaded_at_revision = CASE '
        'WHEN file_path IS NOT NULL AND downloaded_at_revision = made_on '
        'AND made > made_on THEN made '
        'ELSE downloaded_at_revision END, '
        'stale_dismissed_at_revision = CASE '
        'WHEN stale_dismissed_at_revision = made_on AND made > made_on '
        'THEN made ELSE stale_dismissed_at_revision END, '
        'revision = MAX(revision, made)',
      );

  /// Sets the range of own versions of a track after an edit of the person that
  /// led from the version `made_on` to `made`. It stays when the first is null.
  static const _extendOwnEdits =
      'own_edits_from = CASE WHEN made_on IS NULL '
      'OR made_on BETWEEN own_edits_from AND own_edits_to '
      'THEN own_edits_from ELSE made_on END, '
      'own_edits_to = CASE WHEN made_on IS NULL THEN own_edits_to '
      'ELSE made END';

  /// An edit of the person led the track on the server from one version to the
  /// next.
  Future<void> _noteOwnEdit(_OwnEdit step) =>
      _updateOwnEdited([step], _extendOwnEdits);

  /// Writes [assignments] to the track of each of [steps], where `made_on` and
  /// `made` are the versions the step leads from and to.
  Future<void> _updateOwnEdited(List<_OwnEdit> steps, String assignments) =>
      customUpdate(
        'UPDATE tracks SET $assignments FROM ($_ownEditSteps) '
        'WHERE uuid_id = edited',
        variables: [_ownEditsOf(steps)],
        updates: {tracks},
        updateKind: UpdateKind.update,
      );

  /// The rows of [edits] with [id] in [key], made on a version of their track
  /// that the person's own edits have replaced, build on the newest of those.
  Future<void> _buildOnOwnEdits(
    TableInfo<Table, Object?> edits,
    GeneratedColumn<int> key,
    int id,
  ) async {
    final table = edits.actualTableName;
    final own =
        'FROM tracks t WHERE t.uuid_id = $table.uuid_id '
        'AND $table.base_revision >= t.own_edits_from '
        'AND $table.base_revision < t.own_edits_to';
    await customUpdate(
      'UPDATE $table SET base_revision = (SELECT t.own_edits_to $own) '
      'WHERE ${key.name} = ? AND EXISTS (SELECT 1 $own)',
      variables: [Variable.withInt(id)],
      updates: {edits},
      updateKind: UpdateKind.update,
    );
  }

  /// The rows of [edits] with [id] in [key] that build on an older version of
  /// their track than this device has were made on a form. Where the tags
  /// [seen] there are those the track has [now], they build on this device's
  /// version. Else a tag may have changed since.
  Future<void> _buildOnSeenTags(
    TableInfo<Table, Object?> edits,
    GeneratedColumn<int> key,
    int id, {
    required Map<String, Map<String, Object?>> seen,
    required Map<String, Map<String, Object?>> now,
  }) async {
    final table = edits.actualTableName;
    final older = await customSelect(
      'SELECT e.uuid_id FROM $table e '
      'JOIN tracks t ON t.uuid_id = e.uuid_id '
      'WHERE e.${key.name} = ? AND e.base_revision < t.revision',
      variables: [Variable.withInt(id)],
      readsFrom: {edits, tracks},
    ).map((row) => row.read<String>('uuid_id')).get();
    const same = MapEquality<String, Object?>();
    final unchanged = <String>[];
    final changed = <String>[];
    for (final uuid in older) {
      (same.equals(seen[uuid], now[uuid]) ? unchanged : changed).add(uuid);
    }
    for (final (uuids, assignment) in [
      (
        unchanged,
        'base_revision = (SELECT t.revision FROM tracks t '
            'WHERE t.uuid_id = $table.uuid_id)',
      ),
      (changed, 'tags_changed = 1'),
    ]) {
      if (uuids.isEmpty) continue;
      await customUpdate(
        'UPDATE $table SET $assignment WHERE ${key.name} = ? '
        'AND uuid_id IN (SELECT value FROM json_each(?))',
        variables: [
          Variable.withInt(id),
          Variable.withString(jsonEncode(uuids)),
        ],
        updates: {edits},
        updateKind: UpdateKind.update,
      );
    }
  }

  /// Live counts of outstanding edits for the pending-edits surface.
  /// `take_server` and `sent` rows are excluded at the source: the first are
  /// resolution markers awaiting their refetch, not user-visible outbox rows,
  /// and the server has the others already.
  Stream<({int pending, int conflicted, int rejected})>
  watchPendingEditCounts() =>
      _pendingEditCountsQuery().watch().map(_editCounts);

  /// The sentences kept with the edits in [status], each once, in the order the
  /// edits were last changed.
  Stream<List<String>> watchEditSentences(String status) {
    final sentence = pendingEdits.rejectionReason;
    final query = selectOnly(pendingEdits)
      ..addColumns([sentence])
      ..where(pendingEdits.status.equals(status) & sentence.isNotNull())
      ..orderBy([OrderingTerm.asc(pendingEdits.updatedAt)]);
    return query.map((row) => row.read(sentence)).watch().map(editSentences);
  }

  /// One-shot form of [watchPendingEditCounts] (same definition).
  Future<({int pending, int conflicted, int rejected})> pendingEditCounts() =>
      _pendingEditCountsQuery().get().then(_editCounts);

  Selectable<QueryRow> _pendingEditCountsQuery() => customSelect(
    "SELECT "
    "SUM(CASE WHEN status = '${PendingEditStatus.conflicted}' "
    "THEN 1 ELSE 0 END) AS conflicted, "
    "SUM(CASE WHEN status = '${PendingEditStatus.rejected}' "
    "THEN 1 ELSE 0 END) AS rejected, "
    "COUNT(*) AS total FROM pending_edits "
    "WHERE status IN ('${PendingEditStatus.pending}', "
    "'${PendingEditStatus.conflicted}', '${PendingEditStatus.rejected}')",
    readsFrom: {pendingEdits},
  );

  static ({int pending, int conflicted, int rejected}) _editCounts(
    List<QueryRow> rows,
  ) {
    final row = rows.first;
    final conflicted = row.readNullable<int>('conflicted') ?? 0;
    final rejected = row.readNullable<int>('rejected') ?? 0;
    final total = row.read<int>('total');
    return (
      pending: total - conflicted - rejected,
      conflicted: conflicted,
      rejected: rejected,
    );
  }
}
