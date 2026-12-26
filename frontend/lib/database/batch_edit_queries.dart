part of 'database.dart';

/// The first batch that waits to be sent, and what is to be done about it.
sealed class NextBatch {
  const NextBatch(this.entryId);

  final int entryId;
}

/// It is marked as sent, and goes now.
final class ReadyBatch extends NextBatch {
  const ReadyBatch(super.entryId, this.batch, {required this.sentBefore});

  final BatchEdit batch;

  /// An earlier request for it was sent whose answer is not known.
  final bool sentBefore;
}

/// The server has versions of its tracks that this device has not read, and
/// may list them elsewhere: a sync comes first.
final class OutdatedBatch extends NextBatch {
  const OutdatedBatch(super.entryId);
}

/// It had no track left and does not wait any more: each has the values as an
/// edit of its own, or the batch is rejected.
final class EmptiedBatch extends NextBatch {
  const EmptiedBatch(super.entryId);
}

/// It would merge two artists who the person has not agreed to merge, and asks
/// them now.
final class UnagreedMerge extends NextBatch {
  const UnagreedMerge(super.entryId);
}

/// A batch the server accepted and saves in the background.
typedef SentBatch = ({
  int entryId,
  String batchId,
  CollectionScope target,
  EditWriteMode writeMode,
});

/// Which queued edit is sent next, and what each answer to a batch does with it
/// and with the edits behind it.
mixin _BatchEditQueries
    on
        _$AppDatabase,
        _SearchIndex,
        _AlbumEditRows,
        _EditOutboxQueries,
        _MovedTrackQueries {
  /// The first waiting batch that is not in [leavingOut] and shares no track
  /// with an earlier edit that is still open. The rename of an artist also
  /// waits for every earlier batch that can change names: whether it merges two
  /// artists depends on them.
  ///
  /// A rename whose new name belongs to another artist than the one the person
  /// agreed to merge with is not taken, and asks them.
  ///
  /// One that no earlier request may have saved is brought in line with its
  /// album or artist first; any other stays as it was sent. [syncedTo] is the
  /// revision up to which this device has read the server's changes, and
  /// [syncedFor] the entries for which it has just done so.
  Future<NextBatch?> takeBatchToSend({
    required Set<int> leavingOut,
    required int syncedTo,
    required Set<int> syncedFor,
  }) => transaction(() async {
    final first = await _firstBatchToSend(leavingOut);
    if (first == null) return null;
    final id = first.id;
    if (!first.sent && !syncedFor.contains(id)) {
      if (await _isOutdated(id, syncedTo)) return OutdatedBatch(id);
    }
    if (!first.sent) {
      // The rows show merges that are not saved yet, this batch's own among
      // them.
      final merge = await withRowEditsLifted(() async {
        await _alignTracks(first);
        return _unagreedMerge(first);
      });
      if (await _endIfEmptied(id)) return EmptiedBatch(id);
      if (merge != null) {
        await askAboutMerge(id, merge);
        return UnagreedMerge(id);
      }
    }
    await _writeEntry(id, const PendingEditsCompanion(sent: Value(true)));
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(id))).getSingle();
    return ReadyBatch(id, await _batchOf(entry), sentBefore: first.sent);
  });

  /// The artist who has the new name that [entry] gives its artist, unless the
  /// person agreed to merge with that one. With the row edits lifted.
  Future<UnexpectedMerge?> _unagreedMerge(PendingEdit entry) async {
    final newName = entry.newArtistName;
    if (newName == null) return null;
    final merge = await artistMergeOf(
      entry.artistId!,
      newName,
      rename: entry.id,
    );
    if (merge == null || merge.into.id == entry.agreedMergeArtistId) {
      return null;
    }
    return (artistId: merge.into.id, artistName: merge.name);
  }

  Future<PendingEdit?> _firstBatchToSend(Set<int> leavingOut) => _firstToSend(
    leavingOut,
    where:
        'e.batch_id IS NOT NULL '
        'AND NOT EXISTS (SELECT 1 FROM pending_batch_tracks own '
        'WHERE own.edit_id = e.id '
        'AND EXISTS (SELECT 1 FROM ($_editedTracks) earlier '
        'WHERE earlier.uuid_id = own.uuid_id AND earlier.id < e.id '
        "AND earlier.status <> '${PendingEditStatus.rejected}')) "
        'AND (e.new_artist_name IS NULL OR NOT EXISTS ('
        'SELECT 1 FROM pending_edits earlier WHERE earlier.id < e.id '
        'AND (earlier.new_artist_name IS NOT NULL '
        'OR (earlier.album_id IS NOT NULL AND EXISTS ('
        'SELECT 1 FROM json_each(earlier.values_json) field '
        "WHERE field.key IN ('${_trackNameColumns.join("', '")}')))) "
        "AND earlier.status <> '${PendingEditStatus.rejected}'))",
  );

  /// The rename [entryId] while it asks whether to merge two artists, else
  /// null.
  Future<ArtistRename?> renameThatAsks(int entryId) async {
    final entry =
        await (select(pendingEdits)..where(
              (t) =>
                  t.id.equals(entryId) &
                  t.status.equals(PendingEditStatus.conflicted) &
                  t.askedMergeArtistId.isNotNull(),
            ))
            .getSingleOrNull();
    return entry == null ? null : await _batchOf(entry) as ArtistRename;
  }

  /// The first pending track edit that is not in [leavingOut] and does not
  /// follow another open edit of its track.
  Future<PendingEdit?> nextTrackEditToSend(Set<int> leavingOut) => _firstToSend(
    leavingOut,
    where:
        'e.uuid_id IS NOT NULL '
        'AND NOT EXISTS (SELECT 1 FROM ($_editedTracks) earlier '
        'WHERE earlier.uuid_id = e.uuid_id AND earlier.id < e.id '
        "AND earlier.status <> '${PendingEditStatus.rejected}')",
  );

  /// The first pending edit `e` for which [where] holds and that is not in
  /// [leavingOut]. One that moves a track into the album or artist of an
  /// earlier batch waits behind that one, and the rename of an artist behind
  /// the edits that moved a track away from them; a rejected edit holds nothing
  /// up.
  Future<PendingEdit?> _firstToSend(
    Set<int> leavingOut, {
    required String where,
  }) async {
    final passedOver = {...leavingOut};
    while (true) {
      final row = await customSelect(
        'SELECT e.* FROM pending_edits e '
        "WHERE e.status = '${PendingEditStatus.pending}' "
        'AND e.id NOT IN (${passedOver.join(', ')}) '
        'AND $where ORDER BY e.id LIMIT 1',
        readsFrom: {pendingEdits, pendingBatchTracks},
      ).getSingleOrNull();
      if (row == null) return null;
      final edit = await pendingEdits.mapFromRow(row);
      if (!await _movesIntoEarlierBatch(edit) &&
          !await _mayGetTracksBack(edit)) {
        return edit;
      }
      passedOver.add(edit.id);
    }
  }

  /// Brings the tracks of the batch [entry] in line with the album or artist it
  /// names. When all of them went to another one together, the batch is for
  /// that one now. Else one that is listed elsewhere gets the values as an edit
  /// of its own; one without the name of the artist to rename, or no longer on
  /// this device, just leaves. The entry goes when every track it had left got
  /// an edit of its own. With the row edits lifted.
  Future<void> _alignTracks(PendingEdit entry) async {
    final id = entry.id;
    final listed = await _tracksOfBatch(id);
    final inPlace = await _tracksInPlace(entry, listed);
    final left = {
      for (final track in listed)
        if (!inPlace.contains(track.uuidId)) track.uuidId: track,
    };
    if (left.isEmpty) return;
    final here = (await readEditableColumnsOf(left.keys.toSet())).keys;
    final moved = [for (final uuid in here) left[uuid]!];
    final isRename = entry.newArtistName != null;
    final newTarget = isRename || inPlace.isNotEmpty
        ? null
        : await _whereAllWent(entry, moved.length);
    if (newTarget != null) {
      await _writeEntry(
        id,
        PendingEditsCompanion(
          artistId: Value(newTarget.artistId),
          albumId: Value(newTarget is AlbumScope ? newTarget.albumId : null),
          originalValuesJson: Value(jsonEncode(await _rowOf(newTarget))),
        ),
      );
      left.removeWhere((uuid, _) => here.contains(uuid));
    } else if (isRename) {
      await _takeBackOnTracks(id, only: here.toSet());
    } else {
      await _giveOwnEdits(entry, moved);
    }
    await _removeFromBatch(id, left.keys.toSet());
    if (isRename || moved.isEmpty || await _hasTracks(id)) return;
    await deleteEdit(id);
  }

  /// Rejects batch [id] if it is still there without a track. Returns whether
  /// it is over, by that or because it has gone.
  Future<bool> _endIfEmptied(int id) async {
    if (await _hasTracks(id)) return false;
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (entry != null) {
      await rejectEdit(id, collectionGoneRejectionReason(_targetOf(entry)));
    }
    return true;
  }

  /// Those of [listed] that are under the album or artist of [entry], or have
  /// the name of the artist it renames.
  Future<Set<String>> _tracksInPlace(
    PendingEdit entry,
    List<PendingBatchTrack> listed,
  ) async {
    if (entry.newArtistName == null) return _listedUnderTarget(entry);
    final name = tagMatchKey((await _artist(entry.artistId!))?.name);
    return {
      for (final track in listed)
        if (_MovedTrackQueries._namesArtist(
          _decodeFields(track.originalValuesJson ?? '{}'),
          name,
        ))
          track.uuidId,
    };
  }

  /// Each of [moved], tracks of the batch [entry], gets what it says as an
  /// edit of its own. No earlier edit of these tracks is open, so the new ones
  /// go before every other entry, and stay before the later edits.
  Future<void> _giveOwnEdits(
    PendingEdit entry,
    List<PendingBatchTrack> moved,
  ) async {
    final first = await customSelect(
      'SELECT MIN(id) AS id FROM pending_edits',
      readsFrom: {pendingEdits},
    ).map((row) => row.read<int>('id')).getSingle();
    await batch((b) {
      b.insertAll(pendingEdits, [
        for (final (i, track) in moved.indexed)
          PendingEditsCompanion.insert(
            id: Value(min(first, 1) - 1 - i),
            uuidId: Value(track.uuidId),
            valuesJson: entry.valuesJson,
            writeMode: entry.writeMode,
            baseRevision: Value(track.baseRevision),
            originalValuesJson: Value(track.originalValuesJson),
            tagsChanged: Value(track.tagsChanged),
            updatedAt: entry.updatedAt,
          ),
      ]);
    });
  }

  /// The server refused batch [entryId] because of a track that is deleted or
  /// being deleted, so it has saved no request for it: the tracks this device
  /// no longer has leave it. Returns whether some did and others are left; the
  /// batch then waits to be sent again.
  Future<bool> leaveOutDeletedTracks(int entryId) => transaction(() async {
    final left = await customUpdate(
      'DELETE FROM pending_batch_tracks WHERE edit_id = ? '
      'AND uuid_id NOT IN (SELECT uuid_id FROM tracks)',
      variables: [Variable.withInt(entryId)],
      updates: {pendingBatchTracks},
      updateKind: UpdateKind.delete,
    );
    if (left == 0 || !await _hasTracks(entryId)) return false;
    await keepEditWaiting(entryId, maybeSaved: false);
    return true;
  });

  /// How many rows it wrote: 0 when the entry is gone.
  Future<int> _writeEntry(int id, PendingEditsCompanion values) =>
      (update(pendingEdits)..where((t) => t.id.equals(id))).write(values);

  /// The server did not save the edit [entryId] and may do so later: it waits
  /// to be sent again, with [sentence] when the server gave one. It stays as it
  /// was sent only if a request for it [maybeSaved] it.
  Future<void> keepEditWaiting(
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
      sent: Value(true),
      rejectionReason: Value(null),
    ),
  );

  /// The batches the server saves in the background, in their order.
  Future<List<SentBatch>> sentBatches() async => [
    for (final entry in await _sentBatches().get())
      (
        entryId: entry.id,
        batchId: entry.batchId!,
        target: _targetOf(entry),
        writeMode: EditWriteMode.fromWire(entry.writeMode),
      ),
  ];

  /// Live form of [sentBatches], as the entries of the queue.
  Stream<List<PendingEdit>> watchSentBatches() => _sentBatches().watch();

  Selectable<PendingEdit> _sentBatches() => select(pendingEdits)
    ..where((t) => t.status.equals(PendingEditStatus.sent))
    ..orderBy([(t) => OrderingTerm.asc(t.id)]);

  /// The server saved a batch: [revisions] are its tracks' new ones. A track
  /// that a sync has brought at that revision or a newer one shows what the
  /// server has: the names a rename gets there can differ from those worked out
  /// here. A merge of two artists stays on the rows of the library while a sync
  /// has brought only some of the tracks: the others are not the old artist's
  /// any more either. The new name of an artist stays on their own row until a
  /// sync has written that row, which it does with a track listed under them.
  /// A batch that was to change files leaves a notice when [unwritten], the
  /// tracks whose files are not written yet, are more than the [filesLeft]
  /// that the server still writes.
  Future<void> settleSavedBatch(
    int entryId,
    Map<String, int> revisions, {
    Set<String> unwritten = const {},
    int filesLeft = 0,
  }) => transaction(() async {
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(entryId))).getSingleOrNull();
    if (entry == null) return;
    if (entry.writeMode == EditWriteMode.dbAndMaster.wire &&
        unwritten.length > filesLeft) {
      await into(unchangedFileNotices).insert(
        UnchangedFileNoticesCompanion.insert(
          batchId: entry.batchId!,
          unwrittenJson: jsonEncode([...unwritten]),
          stillToWrite: filesLeft,
        ),
      );
    }
    final synced = await _syncedSince(revisions);
    if (synced.isNotEmpty) {
      final keepsRows =
          entry.newArtistName != null &&
          (_showsMerge(entry)
              ? synced.length < revisions.length
              : !await _listsAnyOf(entry.artistId!, synced));
      if (keepsRows) {
        await _takeBackOnTracks(entryId, only: synced);
      } else {
        await takeBackEdit(entry, only: synced);
      }
    }
    final sentAt = {
      for (final track in await _tracksOfBatch(entryId))
        track.uuidId: track.baseRevision,
    };
    final steps = [
      for (final MapEntry(key: uuid, value: revision) in revisions.entries)
        (uuid: uuid, from: sentAt[uuid], to: revision),
    ];
    await _recordOwnEdits(steps);
    await _buildLaterEditsOn(steps, after: entryId);
    await _noteOwnMove(entry, revisions.values);
    await deleteEdit(entryId);
  });

  /// Whether one of [uuids] is listed under artist [artistId], leaving aside
  /// the merges that are not saved yet.
  Future<bool> _listsAnyOf(int artistId, Set<String> uuids) =>
      withRowEditsLifted(() async {
        final listed = await customSelect(
          'SELECT 1 FROM trackmetadata WHERE artist_id = ? '
          'AND uuid_id IN (SELECT value FROM json_each(?)) LIMIT 1',
          variables: [
            Variable.withInt(artistId),
            Variable.withString(jsonEncode([...uuids])),
          ],
          readsFrom: {trackmetadata},
        ).getSingleOrNull();
        return listed != null;
      });

  /// Those of [revisions] this device has at that revision or a later one.
  /// Before the answer is recorded, only the server's version can bring that.
  Future<Set<String>> _syncedSince(Map<String, int> revisions) async {
    final synced = await customSelect(
      'SELECT t.uuid_id FROM json_each(?) AS saved '
      'INNER JOIN tracks AS t ON t.uuid_id = saved.key '
      'WHERE t.revision >= saved.value',
      variables: [Variable.withString(jsonEncode(revisions))],
      readsFrom: {tracks},
    ).get();
    return {for (final row in synced) row.read<String>('uuid_id')};
  }

  /// The edits of the tracks of [steps] queued after entry [after] were made
  /// on top of it, so they build on the version its step led to. One made on a
  /// still newer version, which a sync had brought, keeps that. So does one
  /// made before the version the step led from, which did not show what another
  /// device had changed by then: it asks. A step from null takes every one.
  Future<void> _buildLaterEditsOn(
    List<_OwnEdit> steps, {
    required int after,
  }) async {
    for (final (edits, id)
        in <(TableInfo<Table, Object?>, GeneratedColumn<int>)>[
          (pendingEdits, pendingEdits.id),
          (pendingBatchTracks, pendingBatchTracks.editId),
        ]) {
      await customUpdate(
        'UPDATE ${edits.actualTableName} AS e SET base_revision = made '
        'FROM ($_ownEditSteps) WHERE e.uuid_id = edited AND e.${id.name} > ? '
        'AND (base_revision IS NULL OR (base_revision < made '
        'AND (made_on IS NULL OR base_revision >= made_on)))',
        variables: [_ownEditsOf(steps), Variable.withInt(after)],
        updates: {edits},
        updateKind: UpdateKind.update,
      );
    }
  }

  /// The server refused entry [id] for good: what it wrote is undone, and it
  /// stays, with [reason], until the person dismisses it.
  Future<void> rejectEdit(int id, String reason) => transaction(() async {
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(id))).getSingleOrNull();
    if (entry != null) await _undoEdit(entry, reason: reason);
  });

  /// The renames behind the kept entry [id] that list one of its tracks build
  /// on its versions of them too: the person has answered about those.
  Future<void> _buildRenamesBehind(int id) async {
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(id))).getSingle();
    final keptOn = entry.uuidId == null
        ? {
            for (final track in await _tracksOfBatch(id))
              track.uuidId: track.baseRevision,
          }
        : {entry.uuidId!: entry.baseRevision};
    await customUpdate(
      'UPDATE pending_batch_tracks SET base_revision = kept.value, '
      'tags_changed = ${_tagsChangedAfterAnswer('kept.key', 'kept.value')} '
      'FROM json_each(?1) kept WHERE uuid_id = kept.key '
      'AND base_revision < kept.value AND edit_id IN (SELECT id '
      'FROM pending_edits WHERE id > ?2 AND new_artist_name IS NOT NULL)',
      variables: [
        Variable.withString(jsonEncode(keptOn)),
        Variable.withInt(id),
      ],
      updates: {pendingBatchTracks},
      updateKind: UpdateKind.update,
    );
  }

  /// Undoes [entry], which stays as rejected, and brings the later batches in
  /// line with that.
  Future<void> _undoEdit(PendingEdit entry, {String? reason}) async {
    await takeBackEdit(entry);
    await _writeEntry(
      entry.id,
      PendingEditsCompanion(
        status: const Value(PendingEditStatus.rejected),
        rejectionReason: Value(reason),
        serverRevision: const Value(null),
        sent: const Value(false),
      ),
    );
    await _alignLaterBatches(entry);
  }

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

  /// The titles of the tracks of batch [entryId] that the server has newer
  /// versions of, by name; null for one without a title here, which is last.
  Future<List<String?>> titlesInConflict(int entryId) => customSelect(
    'SELECT tm.title FROM pending_batch_tracks b '
    'LEFT JOIN trackmetadata tm ON tm.uuid_id = b.uuid_id '
    'WHERE b.edit_id = ? AND b.server_revision IS NOT NULL '
    'ORDER BY tm.title IS NULL, tm.title COLLATE NOCASE, b.uuid_id',
    variables: [Variable.withInt(entryId)],
    readsFrom: {pendingBatchTracks, trackmetadata},
  ).map((row) => row.readNullable<String>('title')).get();

  /// The new name that batch [entryId] gives its artist belongs to the artist
  /// of [merge]: it is in conflict until the person agrees to merge the two
  /// ([rebaseBatch]) or gives the edit up ([markTakeServer]).
  Future<void> askAboutMerge(int entryId, UnexpectedMerge merge) => _writeEntry(
    entryId,
    PendingEditsCompanion(
      status: const Value(PendingEditStatus.conflicted),
      askedMergeArtistId: Value(merge.artistId),
      rejectionReason: Value(artistMergeQuestion(merge.artistName)),
      sent: const Value(false),
    ),
  );

  /// "Keep mine": the batch in conflict waits to be sent again, now on the
  /// revisions the server named, and shows on every track it has by now. A
  /// rename that asks whether to merge two artists is agreed to with it.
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
              PendingEditsCompanion.custom(
                status: const Constant(PendingEditStatus.pending),
                agreedMergeArtistId: coalesce([
                  pendingEdits.askedMergeArtistId,
                  pendingEdits.agreedMergeArtistId,
                ]),
                askedMergeArtistId: const Constant(null),
                rejectionReason: const Constant(null),
              ),
            );
    if (waiting == 0) return false;
    final tagsChanged = _tagsChangedAfterAnswer(
      'pending_batch_tracks.uuid_id',
      'pending_batch_tracks.server_revision',
    );
    await customUpdate(
      'UPDATE pending_batch_tracks SET server_revision = NULL, '
      'base_revision = COALESCE(server_revision, base_revision), '
      'tags_changed = $tagsChanged '
      'WHERE edit_id = ?',
      variables: [Variable.withInt(entryId)],
      updates: {pendingBatchTracks},
      updateKind: UpdateKind.update,
    );
    final entry = await (select(
      pendingEdits,
    )..where((t) => t.id.equals(entryId))).getSingle();
    if (entry.newArtistName != null) {
      await withRowEditsLifted(() => _spellRename(entry));
    }
    final uuids = {
      for (final track in await _tracksOfBatch(entryId)) track.uuidId,
    };
    await _showWaitingEditsAnew(uuids);
    return true;
  });

  /// Writes on the tracks of the rename [entry] what the server will write as
  /// things are now: on those that joined it in a conflict too, and where the
  /// spellings have changed. With the row edits lifted.
  Future<void> _spellRename(PendingEdit entry) async {
    final listed = await _tracksOfBatch(entry.id);
    final from = {
      for (final track in listed)
        if (track.valuesJson case final values?)
          track.uuidId: _decodeFields(values),
    };
    final here = await readEditableColumnsOf({
      for (final track in listed) track.uuidId,
    });
    final written = await _renameValues(entry.artistId!, entry.newArtistName!, {
      for (final track in listed)
        if (here[track.uuidId] case final now?)
          track.uuidId: {
            ...now,
            ..._decodeFields(track.originalValuesJson ?? '{}'),
          },
    }, rename: entry.id);
    final to = {
      ...from,
      for (final MapEntry(key: uuid, value: values)
          in (written ?? const {}).entries)
        if (values.isNotEmpty) uuid: values,
    };
    await _changeRename(entry.id, from: from, to: to);
    await _showWaitingEditsAnew(_MovedTrackQueries._changedIn(to, from: from));
  }

  /// [_spellRename] for each rename that was not sent, and that merges with
  /// nobody the person has not agreed to. The search entries are in step before
  /// and after: it changes the tags of tracks only, and the rows of artists and
  /// albums end as they were.
  Future<void> spellWaitingRenames() => transaction(() async {
    final waiting = [
      for (final entry in await _openBatches())
        if (entry.newArtistName != null && !entry.sent) entry,
    ];
    if (waiting.isEmpty) return;
    await withRowEditsLifted(rebuildParentFts: false, () async {
      for (final entry in waiting) {
        final merge = await artistMergeOf(
          entry.artistId!,
          entry.newArtistName!,
          rename: entry.id,
        );
        if (merge == null || merge.into.id == entry.agreedMergeArtistId) {
          await _spellRename(entry);
        }
      }
    });
  });

  /// "Take server": the entry in conflict, or with [waiting] the waiting edit
  /// of one track ([WaitingTrackEdit]), is given up, and goes once
  /// [finishTakeServer] has run for each of its tracks. The rows of its album
  /// or renamed artist stop showing it at once, and so do the tracks of a batch
  /// that the server did not name: what they had before is its version. Returns
  /// whether the entry is finished with that; null when there is nothing to
  /// resolve.
  Future<bool?> markTakeServer(int entryId, {bool waiting = false}) =>
      withRowEditsLifted(() async {
        final marked =
            await (update(pendingEdits)
                  ..where((t) => t.id.equals(entryId))
                  ..where(
                    (t) => waiting
                        ? t.isWaitingTrackEdit
                        : t.status.isIn(const [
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
        if (marked == 0) return null;
        final listed = await _tracksOfBatch(entryId);
        if (listed.isEmpty) return false; // the edit of a single track
        final unnamed = {
          for (final track in listed)
            if (track.serverRevision == null) track.uuidId,
        };
        await _takeBackOnTracks(entryId, only: unnamed);
        final entry = await (select(
          pendingEdits,
        )..where((t) => t.id.equals(entryId))).getSingle();
        if (_MovedTrackQueries._canMove(entry)) {
          await _alignLaterBatchesLifted(entry, only: unnamed);
        }
        await _removeFromBatch(entryId, unnamed);
        if (await _hasTracks(entryId)) return false;
        await deleteEdit(entryId);
        return true;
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

  /// [uuids] show what the server has. Does nothing when entry [entryId] is not
  /// a "take server". Returns whether the entry is finished, with no track
  /// left. The caller rebuilds the search entries of artists and albums.
  Future<bool> finishTakeServer(int entryId, Set<String> uuids) =>
      transaction(() async {
        final entry =
            await (select(pendingEdits)
                  ..where((t) => t.id.equals(entryId))
                  ..where((t) => t.status.equals(PendingEditStatus.takeServer)))
                .getSingleOrNull();
        if (entry == null) return false;
        await _alignLaterBatches(entry, only: uuids, rebuildParentFts: false);
        await _removeFromBatch(entryId, uuids);
        if (await _hasTracks(entryId)) return false;
        await deleteEdit(entryId);
        return true;
      });

  /// The person took the server's version of [uuid], which is [revision]: the
  /// edits of it made after the one they gave up build on that version. Not so
  /// after a waiting edit, which keeps its sentence: nobody was asked about
  /// another version, so the server still says when those edits are behind.
  Future<void> buildOnTakenServerVersion(String uuid, int revision) async {
    final taken = await customSelect(
      'SELECT MAX(id) AS id FROM ($_editedTracks) WHERE uuid_id = ? '
      "AND status = '${PendingEditStatus.takeServer}' "
      'AND id NOT IN (SELECT id FROM pending_edits '
      'WHERE uuid_id IS NOT NULL AND rejection_reason IS NOT NULL)',
      variables: [Variable.withString(uuid)],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).getSingle();
    final id = taken.read<int?>('id');
    if (id != null) {
      await _buildLaterEditsOn([
        (uuid: uuid, from: null, to: revision),
      ], after: id);
    }
  }

  /// A sync has just written the server's version of [uuids]. They show the
  /// edits that wait for them or are in conflict again, and undoing one goes
  /// back to that version. The caller updates the search entries.
  Future<void> showWaitingEditsAgain(Set<String> uuids) =>
      _showWaitingEdits(uuids, onServerValues: true);
}
