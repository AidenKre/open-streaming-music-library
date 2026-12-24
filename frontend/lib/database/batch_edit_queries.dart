part of 'database.dart';

/// A batch taken from the outbox to be sent.
typedef OutgoingBatch = ({
  int entryId,
  BatchEdit batch,

  /// An earlier request for it was sent whose answer is not known.
  bool sentBefore,
});

/// A batch the server accepted and saves in the background.
typedef SentBatch = ({int entryId, String batchId, CollectionScope target});

/// Sending the queued batches, and what each answer does with them and with
/// the edits behind them.
mixin _BatchEditQueries
    on _$AppDatabase, _SearchIndex, _AlbumEditRows, _EditOutboxQueries {
  /// The first batch to send, now marked as sent: a waiting one that is not in
  /// [leavingOut] and shares no track with an earlier edit that is still open.
  /// The rename of an artist also waits for every earlier batch that can change
  /// names: whether it merges two artists depends on them.
  Future<OutgoingBatch?> takeBatchToSend({required Set<int> leavingOut}) =>
      transaction(() async {
        final row = await customSelect(
          'SELECT e.* FROM pending_edits e WHERE e.batch_id IS NOT NULL '
          "AND e.status = '${PendingEditStatus.pending}' "
          'AND e.id NOT IN (${leavingOut.join(', ')}) '
          'AND NOT EXISTS (SELECT 1 FROM pending_batch_tracks own '
          'WHERE own.edit_id = e.id '
          'AND EXISTS (SELECT 1 FROM ($_editedTracks) earlier '
          'WHERE earlier.uuid_id = own.uuid_id AND earlier.id < e.id '
          "AND earlier.status <> '${PendingEditStatus.rejected}')) "
          'AND (NOT ${_isRename('e')} OR NOT EXISTS ('
          'SELECT 1 FROM pending_edits earlier WHERE earlier.id < e.id '
          'AND (earlier.album_id IS NOT NULL OR ${_isRename('earlier')}) '
          "AND earlier.status <> '${PendingEditStatus.rejected}')) "
          'ORDER BY e.id LIMIT 1',
          readsFrom: {pendingEdits, pendingBatchTracks},
        ).getSingleOrNull();
        if (row == null) return null;
        final entry = await pendingEdits.mapFromRow(row);
        await _writeEntry(
          entry.id,
          const PendingEditsCompanion(sent: Value(true)),
        );
        return (
          entryId: entry.id,
          batch: await _batchOf(entry),
          sentBefore: entry.sent,
        );
      });

  /// Whether [entry], a row of `pending_edits`, gives an artist another name.
  static String _isRename(String entry) =>
      "(json_extract($entry.values_json, '\$.$newArtistNameField') "
      'IS NOT NULL)';

  /// How many rows it wrote: 0 when the entry is gone.
  Future<int> _writeEntry(int id, PendingEditsCompanion values) =>
      (update(pendingEdits)..where((t) => t.id.equals(id))).write(values);

  /// The server did not save the batch [entryId] and may do so later: it waits
  /// to be sent again, with [sentence] when the server gave one. Its request
  /// stays fixed only if one that was sent [maybeSaved] it.
  Future<void> keepBatchWaiting(
    int entryId, {
    required bool maybeSaved,
    String? sentence,
  }) => _writeEntry(
    entryId,
    PendingEditsCompanion(
      status: const Value(PendingEditStatus.pending),
      sent: Value(maybeSaved),
      rejectionReason: Value.absentIfNull(sentence),
    ),
  );

  /// The server accepted the batch [entryId] and saves it in the background.
  Future<void> keepBatchSent(int entryId) => _writeEntry(
    entryId,
    const PendingEditsCompanion(
      status: Value(PendingEditStatus.sent),
      rejectionReason: Value(null),
    ),
  );

  /// The batches the server saves in the background, in their order.
  Future<List<SentBatch>> sentBatches() async => [
    for (final entry in await _sentBatches().get())
      (entryId: entry.id, batchId: entry.batchId!, target: _targetOf(entry)),
  ];

  /// Live form of [sentBatches], as the entries of the queue.
  Stream<List<PendingEdit>> watchSentBatches() => _sentBatches().watch();

  Selectable<PendingEdit> _sentBatches() => select(pendingEdits)
    ..where((t) => t.status.equals(PendingEditStatus.sent))
    ..orderBy([(t) => OrderingTerm.asc(t.id)]);

  /// The codecs of those of [uuids] this device has.
  Future<Set<String?>> codecsOf(Set<String> uuids) async {
    final codecs = <String?>{};
    for (final chunk in _chunked(uuids)) {
      final query = selectOnly(trackmetadata, distinct: true)
        ..addColumns([trackmetadata.codec])
        ..where(trackmetadata.uuidId.isIn(chunk));
      for (final row in await query.get()) {
        codecs.add(row.read(trackmetadata.codec));
      }
    }
    return codecs;
  }

  /// The server saved a batch: [revisions] are its tracks' new ones. A track
  /// that a sync has brought in a still newer version since shows that one.
  Future<void> settleSavedBatch(int entryId, Map<String, int> revisions) =>
      transaction(() async {
        final entry = await (select(
          pendingEdits,
        )..where((t) => t.id.equals(entryId))).getSingleOrNull();
        if (entry == null) return;
        final newer = await _newerOnThisDevice(revisions);
        if (newer.isNotEmpty) await takeBackEdit(entry, only: newer);
        final sentAt = {
          for (final track in await _tracksOfBatch(entryId))
            track.uuidId: track.baseRevision,
        };
        for (final MapEntry(key: uuid, value: revision) in revisions.entries) {
          await recordOwnEditRevision(
            uuid,
            revision,
            currentAsOf: sentAt[uuid],
          );
          await _buildLaterEditsOn(uuid, revision, after: entryId);
        }
        await deleteEdit(entryId);
      });

  /// Those of [revisions] this device already has a later revision of.
  Future<Set<String>> _newerOnThisDevice(Map<String, int> revisions) async {
    final newer = <String>{};
    for (final chunk in _chunked(revisions.keys.toSet())) {
      final rows = await (select(
        tracks,
      )..where((t) => t.uuidId.isIn(chunk))).get();
      for (final row in rows) {
        if (row.revision > revisions[row.uuidId]!) newer.add(row.uuidId);
      }
    }
    return newer;
  }

  /// The server saved a track's edit or has its values already. [revision] is
  /// the track's now (null: not told), [currentAsOf] as in
  /// [recordOwnEditRevision].
  Future<void> settleTrackEdit(
    PendingEdit entry, {
    required int? revision,
    required int? currentAsOf,
  }) => transaction(() async {
    final uuid = entry.uuidId!;
    if (revision != null) {
      await recordOwnEditRevision(uuid, revision, currentAsOf: currentAsOf);
      await _buildLaterEditsOn(uuid, revision, after: entry.id);
    }
    await deleteEdit(entry.id);
  });

  /// The edits of a track queued after entry [after] were made on top of it,
  /// so they build on the revision it ended with. One that was made on a still
  /// newer version, which a sync had brought, keeps that.
  Future<void> _buildLaterEditsOn(
    String uuid,
    int revision, {
    required int after,
  }) async {
    await (update(pendingEdits)
          ..where((t) => t.uuidId.equals(uuid) & t.id.isBiggerThanValue(after))
          ..where((t) => _isBefore(t.baseRevision, revision)))
        .write(PendingEditsCompanion(baseRevision: Value(revision)));
    await (update(pendingBatchTracks)
          ..where(
            (t) => t.uuidId.equals(uuid) & t.editId.isBiggerThanValue(after),
          )
          ..where((t) => _isBefore(t.baseRevision, revision)))
        .write(PendingBatchTracksCompanion(baseRevision: Value(revision)));
  }

  static Expression<bool> _isBefore(Expression<int> base, int revision) =>
      base.isNull() | base.isSmallerThanValue(revision);

  /// The server refused entry [id] for good: what it wrote is undone, and it
  /// stays, with [reason], until the person dismisses it.
  Future<void> rejectEdit(int id, String reason) => transaction(() async {
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (entry == null) return;
    await takeBackEdit(entry);
    await _writeEntry(
      id,
      PendingEditsCompanion(
        status: const Value(PendingEditStatus.rejected),
        rejectionReason: Value(reason),
        serverRevision: const Value(null),
        sent: const Value(false),
      ),
    );
  });

  /// The server has newer versions of tracks of the batch: [current] is the
  /// revision of each. A track the batch did not list is one of its album or
  /// artist too, and joins it.
  Future<void> setBatchInConflict(int entryId, Map<String, int> current) =>
      transaction(() async {
        final entries = await _writeEntry(
          entryId,
          const PendingEditsCompanion(
            status: Value(PendingEditStatus.conflicted),
            rejectionReason: Value(null),
            sent: Value(false),
          ),
        );
        if (entries == 0) return;
        await batch((b) {
          for (final MapEntry(key: uuid, value: revision) in current.entries) {
            b.insert(
              pendingBatchTracks,
              PendingBatchTracksCompanion.insert(
                editId: entryId,
                uuidId: uuid,
                serverRevision: Value(revision),
              ),
              onConflict: DoUpdate(
                (_) => PendingBatchTracksCompanion(
                  serverRevision: Value(revision),
                ),
              ),
            );
          }
        });
      });

  /// "Keep mine": the batch in conflict waits to be sent again, now on the
  /// revisions the server named, and shows on every track it has by now.
  /// Returns false when it is not in conflict any more.
  Future<bool> rebaseBatch(int entryId) => transaction(() async {
    final waiting =
        await (update(pendingEdits)..where(
              (t) =>
                  t.id.equals(entryId) &
                  t.batchId.isNotNull() &
                  t.status.equals(PendingEditStatus.conflicted),
            ))
            .write(
              const PendingEditsCompanion(
                status: Value(PendingEditStatus.pending),
              ),
            );
    if (waiting == 0) return false;
    await customUpdate(
      'UPDATE pending_batch_tracks SET server_revision = NULL, '
      'base_revision = COALESCE(server_revision, base_revision) '
      'WHERE edit_id = ?',
      variables: [Variable.withInt(entryId)],
      updates: {pendingBatchTracks},
      updateKind: UpdateKind.update,
    );
    await _renameOnJoinedTracks(entryId);
    final uuids = {
      for (final track in await _tracksOfBatch(entryId)) track.uuidId,
    };
    final before = await readSearchBeforePage(
      trackIds: uuids,
      artistIds: const {},
      albumIds: const {},
    );
    await _showWaitingEdits(uuids, onServerValues: false);
    await applySearchDeltaOfPage(before, parentsPruned: false);
    return true;
  });

  /// Works out what the rename of an artist writes on the tracks that joined
  /// it in a conflict. Does nothing for another edit.
  Future<void> _renameOnJoinedTracks(int entryId) async {
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(entryId))).getSingle();
    final newName = entry.newArtistName;
    if (newName == null) return;
    final joined = {
      for (final track in await _tracksOfBatch(entryId))
        if (track.valuesJson == null) track.uuidId,
    };
    await withRowEditsLifted(() async {
      final values = await _renameValues(
        entry.artistId!,
        newName,
        await readEditableColumnsOf(joined),
      );
      for (final MapEntry(key: uuid, value: own)
          in (values ?? const {}).entries) {
        await (update(pendingBatchTracks)
              ..where((t) => t.editId.equals(entryId) & t.uuidId.equals(uuid)))
            .write(
              PendingBatchTracksCompanion(valuesJson: Value(jsonEncode(own))),
            );
      }
    });
  }

  /// "Take server": the entry in conflict is given up, and goes once
  /// [finishTakeServer] has run for each of its tracks. The rows of its album
  /// or renamed artist stop showing it at once. Returns false when there is
  /// nothing to resolve.
  Future<bool> markTakeServer(int entryId) => withRowEditsLifted(() async {
    final marked =
        await (update(pendingEdits)
              ..where((t) => t.id.equals(entryId))
              ..where(
                (t) => t.status.isIn(const [
                  PendingEditStatus.conflicted,
                  PendingEditStatus.takeServer,
                ]),
              ))
            .write(
              const PendingEditsCompanion(
                status: Value(PendingEditStatus.takeServer),
                serverRevision: Value(null),
              ),
            );
    return marked > 0;
  });

  /// The tracks whose server version is still to be read for the entries that
  /// were given up, or for [entryId] alone.
  Future<List<({int entryId, String uuidId})>> tracksToTakeFromServer({
    int? entryId,
  }) =>
      customSelect(
            'SELECT id, uuid_id FROM ($_editedTracks) '
            "WHERE status = '${PendingEditStatus.takeServer}' "
            'AND (?1 IS NULL OR id = ?1) ORDER BY id',
            variables: [Variable<int>(entryId)],
            readsFrom: {pendingEdits, pendingBatchTracks},
          )
          .map(
            (row) => (
              entryId: row.read<int>('id'),
              uuidId: row.read<String>('uuid_id'),
            ),
          )
          .get();

  /// [uuid] shows what the server has. Does nothing when entry [entryId] is no
  /// longer a "take server": a new edit took its place. Returns whether the
  /// entry is finished, with no track left.
  Future<bool> finishTakeServer(int entryId, String uuid) =>
      transaction(() async {
        final entry =
            await (select(pendingEdits)
                  ..where((t) => t.id.equals(entryId))
                  ..where((t) => t.status.equals(PendingEditStatus.takeServer)))
                .getSingleOrNull();
        if (entry == null) return false;
        await (delete(
          pendingBatchTracks,
        )..where((t) => t.editId.equals(entryId) & t.uuidId.equals(uuid))).go();
        if ((await _tracksOfBatch(entryId)).isNotEmpty) return false;
        await deleteEdit(entryId);
        return true;
      });

  /// The person took the server's version of [uuid], which is [revision]: the
  /// edits of it made after the one they gave up build on that version.
  Future<void> buildOnTakenServerVersion(String uuid, int revision) async {
    final taken = await customSelect(
      'SELECT MAX(id) AS id FROM ($_editedTracks) WHERE uuid_id = ? '
      "AND status = '${PendingEditStatus.takeServer}'",
      variables: [Variable.withString(uuid)],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).getSingle();
    final id = taken.read<int?>('id');
    if (id != null) await _buildLaterEditsOn(uuid, revision, after: id);
  }

  /// A sync has just written the server's version of [uuids]. Those that a
  /// queued batch edits show the edits that wait for them again, and undoing
  /// one goes back to that version. The caller updates the search entries.
  Future<void> showWaitingEditsAgain(Set<String> uuids) =>
      _showWaitingEdits(uuids, onServerValues: true);

  /// With [onServerValues] the rows hold none of the edits; without, whatever
  /// they show of them is lifted first.
  Future<void> _showWaitingEdits(
    Set<String> uuids, {
    required bool onServerValues,
  }) async {
    final edits = await _waitingEditsAroundBatches(uuids);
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
        await _setSnapshot(edit, row!);
        row = {...row, ...edit.values};
      }
      shown[uuid] = {for (final edit in own) ...edit.values};
    }
    for (final (values, tracks) in _EditOutboxQueries._byValues(shown)) {
      await _writeEditableColumns(tracks, values);
    }
  }

  /// The waiting edits, in their order, of each of [uuids] that a batch still
  /// in the queue edits.
  Future<Map<String, List<_TrackEdit>>> _waitingEditsAroundBatches(
    Set<String> uuids,
  ) async {
    final edits = <String, List<_TrackEdit>>{};
    for (final chunk in _chunked(uuids)) {
      final rows = await customSelect(
        'SELECT edit.* FROM ($_editedTracks) edit '
        'WHERE edit.uuid_id IN (${_placeholders(chunk.length)}) '
        "AND edit.status IN ('${PendingEditStatus.unsettled.join("', '")}') "
        'AND EXISTS (SELECT 1 FROM pending_batch_tracks b '
        'JOIN pending_edits e ON e.id = b.edit_id '
        'WHERE b.uuid_id = edit.uuid_id '
        "AND e.status <> '${PendingEditStatus.rejected}') ORDER BY edit.id",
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
