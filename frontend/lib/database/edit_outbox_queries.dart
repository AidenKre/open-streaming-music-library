part of 'database.dart';

/// Every track an entry of the outbox edits, one row per entry and track.
const _editedTracks =
    'SELECT e.id, e.status, e.write_mode, e.values_json, '
    'b.edit_id IS NOT NULL AS in_batch, '
    'COALESCE(b.uuid_id, e.uuid_id) AS uuid_id, '
    'COALESCE(b.original_values_json, e.original_values_json) '
    'AS original_values_json '
    'FROM pending_edits e '
    'LEFT JOIN pending_batch_tracks b ON b.edit_id = e.id';

/// What one entry of the outbox did to one track.
typedef _TrackEdit = ({
  int entryId,
  bool inBatch,
  String uuidId,
  Map<String, Object?> values,
  Map<String, Object?> before,
});

mixin _EditOutboxQueries on _$AppDatabase, _SearchIndex, _AlbumEditRows {
  /// A tombstoned track can never accept its unsent edits: resolve the
  /// `pending`/`conflicted` ones as rejected (visible in the banner), without
  /// sending anything. Rows already rejected keep their own reason;
  /// `take_server` rows are untouched. The track leaves every unsettled batch
  /// that is not being sent; a batch without a track left is rejected too. Run
  /// inside the transaction that deletes the tracks.
  Future<void> rejectUnsentEditsOfDeletedTracks(List<String> uuids) async {
    const gone = PendingEditsCompanion(
      status: Value(PendingEditStatus.rejected),
      rejectionReason: Value(trackGoneRejectionReason),
      serverRevision: Value(null),
    );
    const unsettled = [PendingEditStatus.pending, PendingEditStatus.conflicted];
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
      if ((await _tracksOfBatch(id)).isNotEmpty) continue;
      final batch = await (select(
        pendingEdits,
      )..where((t) => t.id.equals(id))).getSingle();
      await takeBackEdit(batch);
      await (update(pendingEdits)..where((t) => t.id.equals(id))).write(gone);
    }
  }

  // ── Optimistic edit write (outbox) ────────────────────────────────────

  /// Applies the touched fields of a pending edit to the local denormalized
  /// `trackmetadata` text of [uuids] and to their search entries, so the edit
  /// shows immediately. Deliberately does NOT repoint `artist_id`/`album_id`
  /// (that is the server helper's job) — so after an artist rename the tile
  /// shows the new text but the track stays under the old artist node until
  /// flush+sync.
  Future<void> applyOptimisticTrackEdits(
    Set<String> uuids,
    Map<String, Object?> values,
  ) async {
    final cols = values.keys.where(editableMetadataColumns.contains).toList();
    if (cols.isEmpty) return;

    await transaction(() async {
      final before = await readSearchBeforePage(
        trackIds: uuids,
        artistIds: const {},
        albumIds: const {},
      );
      if (before.tracks.isEmpty) return;

      final setSql = cols.map((c) => '"$c" = ?').join(', ');
      for (final chunk in _chunked(uuids)) {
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
      await applySearchDeltaOfPage(before, parentsPruned: false);
    });
  }

  /// [applyOptimisticTrackEdits] for one track.
  Future<void> applyOptimisticTrackEdit(
    String uuidId,
    Map<String, Object?> values,
  ) => applyOptimisticTrackEdits({uuidId}, values);

  /// Queues [batch] after every edit made before it and shows its values on
  /// its tracks and, for an album, on the album's own row. A track this device
  /// no longer has is left out. Returns false, with nothing queued, when no
  /// track is left.
  Future<bool> queueBatchEdit(BatchEdit batch, {required int now}) =>
      throw UnimplementedError();

  /// The batches that wait to be sent, in the order they were made.
  Future<List<BatchEdit>> queuedBatches() => throw UnimplementedError();

  /// Undoes what [entry] wrote on this device: each touched field of its
  /// tracks goes back to its value from before, and so does the album's own
  /// row. The entry itself stays; the caller removes or rejects it.
  ///
  /// A field a later entry of the track also touches keeps the later value,
  /// and the later entry's snapshot takes over the value from before, so
  /// undoing that one too ends at the right value. A field that no longer
  /// holds [entry]'s value keeps what it has: a `/changes` pull wrote server
  /// truth there, which is at/below the watermark and would never be re-sent.
  Future<void> takeBackEdit(PendingEdit entry) => throw UnimplementedError();

  Future<List<PendingBatchTrack>> _tracksOfBatch(int id) =>
      (select(pendingBatchTracks)..where((t) => t.editId.equals(id))).get();

  /// Removes an entry and the tracks of a batch with it.
  Future<void> deleteEdit(int id) async {
    await (delete(pendingBatchTracks)..where((t) => t.editId.equals(id))).go();
    await (delete(pendingEdits)..where((t) => t.id.equals(id))).go();
  }

  /// The entry a new edit of the track joins: its latest one, unless a batch
  /// with the track was queued after it.
  Future<PendingEdit?> trackEditToJoin(String uuidId) =>
      throw UnimplementedError();

  /// The pending track edits in the order they were made. One that follows an
  /// unsettled edit of the same track waits behind it and is left out.
  Future<List<PendingEdit>> trackEditsToSend() => throw UnimplementedError();

  /// Raises a track's stored `revision` to [revision]; never lowers it, so a
  /// concurrently-synced higher revision is not regressed. No app code calls
  /// it: a successful edit records its revision through
  /// [recordOwnEditRevision]. Tests use it to stand in for a server-side
  /// revision change.
  Future<void> updateTrackRevision(String uuidId, int revision) async {
    await customUpdate(
      'UPDATE tracks SET revision = ? '
      'WHERE uuid_id = ? AND (revision IS NULL OR revision < ?)',
      variables: [
        Variable.withInt(revision),
        Variable.withString(uuidId),
        Variable.withInt(revision),
      ],
      updates: {tracks},
      updateKind: UpdateKind.update,
    );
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
    for (final chunk in _chunked(uuids)) {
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

  /// [readEditableColumnsOf] for one track; an empty map if its row is
  /// missing.
  Future<Map<String, Object?>> readEditableColumns(String uuidId) async =>
      (await readEditableColumnsOf({uuidId}))[uuidId] ?? {};

  /// The queued write mode (`db_only`/`db_and_master`) of the edits that wait
  /// for a track, a batch with the track included, or null if none is queued;
  /// `db_and_master` when any of them has it. Lets Get Info reflect a queued
  /// master write when it reopens. Only `pending`/`conflicted` rows are active
  /// edits whose write mode should inform a new save's default — a
  /// `take_server` marker's write mode is a leftover from the batch it's
  /// discarding, and a `rejected` row's edit was already reverted, so neither
  /// should leak into a fresh save.
  Future<String?> pendingWriteMode(String uuidId) => throw UnimplementedError();

  /// Records the revision the user's OWN successful edit produced (raising
  /// `revision` exactly like [updateTrackRevision]) and, when the downloaded
  /// file was current as of [currentAsOf] -- the revision the server held
  /// immediately before the edit -- advances `downloaded_at_revision` to
  /// [newRevision] in the same statement. The app displays metadata from this
  /// DB, not the file's tags, so a self-edit doesn't make the download
  /// meaningfully outdated; server-originated changes (a conversion, another
  /// device's edit, new artwork) never pass through here and still flag.
  /// Likewise, a stale-download warning the user dismissed as of
  /// [currentAsOf] is carried forward to [newRevision], so their own edit
  /// doesn't resurrect a warning they already dismissed.
  /// Pass a null [currentAsOf] to only raise the revision.
  Future<void> recordOwnEditRevision(
    String uuidId,
    int newRevision, {
    required int? currentAsOf,
  }) async {
    // SET expressions all read the pre-update row, so the CASEs see the old
    // downloaded_at_revision / stale_dismissed_at_revision regardless of
    // clause order.
    await customUpdate(
      'UPDATE tracks SET '
      'downloaded_at_revision = CASE '
      'WHEN ?1 IS NOT NULL AND file_path IS NOT NULL '
      'AND downloaded_at_revision = ?1 AND ?2 > ?1 THEN ?2 '
      'ELSE downloaded_at_revision END, '
      'stale_dismissed_at_revision = CASE '
      'WHEN ?1 IS NOT NULL AND stale_dismissed_at_revision = ?1 '
      'AND ?2 > ?1 THEN ?2 '
      'ELSE stale_dismissed_at_revision END, '
      'revision = CASE WHEN revision IS NULL OR revision < ?2 THEN ?2 '
      'ELSE revision END '
      'WHERE uuid_id = ?3',
      variables: [
        currentAsOf == null
            ? const Variable<int>(null)
            : Variable.withInt(currentAsOf),
        Variable.withInt(newRevision),
        Variable.withString(uuidId),
      ],
      updates: {tracks},
      updateKind: UpdateKind.update,
    );
  }

  /// Live counts of outstanding edits for the pending-edits surface.
  /// `take_server` rows are excluded at the source: they are resolution
  /// markers awaiting their refetch, not user-visible outbox rows.
  Stream<({int pending, int conflicted, int rejected})>
  watchPendingEditCounts() =>
      _pendingEditCountsQuery().watch().map(_editCounts);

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
