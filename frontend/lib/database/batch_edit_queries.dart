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
typedef SentBatch = ({int entryId, String batchId, CollectionScope target});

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
    final entry = first.sent ? first : await _alignTracks(first);
    if (entry == null) return EmptiedBatch(id);
    if (!first.sent) {
      if (await _unagreedMerge(entry) case final merge?) {
        await askAboutMerge(id, merge);
        return UnagreedMerge(id);
      }
    }
    await _writeEntry(id, const PendingEditsCompanion(sent: Value(true)));
    return ReadyBatch(id, await _batchOf(entry), sentBefore: first.sent);
  });

  /// The artist who has the new name that [entry] gives its artist, unless the
  /// person agreed to merge with that one.
  Future<UnexpectedMerge?> _unagreedMerge(PendingEdit entry) async {
    final newName = entry.newArtistName;
    if (newName == null) return null;
    // The rows show the queued renames, this one's own among them.
    final merge = await withRowEditsLifted(
      () => artistMergeOf(entry.artistId!, newName),
    );
    if (merge == null || merge.into.id == entry.agreedMergeArtistId) {
      return null;
    }
    return (artistId: merge.into.id, artistName: savedName(merge.into.name)!);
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
        'AND (earlier.album_id IS NOT NULL '
        'OR earlier.new_artist_name IS NOT NULL) '
        "AND earlier.status <> '${PendingEditStatus.rejected}'))",
  );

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
  /// earlier batch waits behind that one; a rejected edit holds nothing up.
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
      if (!await _movesIntoEarlierBatch(edit)) return edit;
      passedOver.add(edit.id);
    }
  }

  /// Brings the tracks of the batch [entry] in line with the album or artist it
  /// names. When all of them went to another one together, the batch is for
  /// that one now. Else one that is listed elsewhere gets the values as an edit
  /// of its own; one without the name of the artist to rename, or no longer on
  /// this device, just leaves. Returns the entry as it is now, or null when no
  /// track is left and it is over.
  Future<PendingEdit?> _alignTracks(PendingEdit entry) async {
    final id = entry.id;
    // The rows show merges that are not saved yet, this batch's own among them.
    final allGotOwnEdits = await withRowEditsLifted(() async {
      final listed = await _tracksOfBatch(id);
      final inPlace = await _tracksInPlace(entry, listed);
      final left = {
        for (final track in listed)
          if (!inPlace.contains(track.uuidId)) track.uuidId: track,
      };
      if (left.isEmpty) return false;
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
          ),
        );
        left.removeWhere((uuid, _) => here.contains(uuid));
      } else if (isRename) {
        await _takeBackOnTracks(id, only: here.toSet());
      } else {
        await _giveOwnEdits(entry, moved);
      }
      for (final chunk in left.keys.slices(idsPerStatement)) {
        await (delete(
          pendingBatchTracks,
        )..where((t) => t.editId.equals(id) & t.uuidId.isIn(chunk))).go();
      }
      if (isRename || moved.isEmpty || await _hasTracks(id)) return false;
      await deleteEdit(id);
      return true;
    });
    if (allGotOwnEdits) return null;
    if (await _hasTracks(id)) {
      return (select(pendingEdits)..where((t) => t.id.equals(id))).getSingle();
    }
    await rejectEdit(id, collectionGoneRejectionReason(_targetOf(entry)));
    return null;
  }

  /// Those of [listed] that are under the album or artist of [entry], or have
  /// the name of the artist it renames.
  Future<Set<String>> _tracksInPlace(
    PendingEdit entry,
    List<PendingBatchTrack> listed,
  ) async {
    if (entry.newArtistName != null) {
      final key = tagMatchKey((await _artist(entry.artistId!))?.name);
      return {
        for (final track in listed)
          if (_decodeFields(track.originalValuesJson ?? '{}') case final tags
              when key != null &&
                  (tagMatchKey(tags['artist'] as String?) == key ||
                      tagMatchKey(tags['album_artist'] as String?) == key))
            track.uuidId,
      };
    }
    final (column, target) = _MovedTrackQueries._listedBy(_targetOf(entry));
    final rows = await customSelect(
      'SELECT b.uuid_id FROM pending_batch_tracks b '
      'JOIN trackmetadata tm ON tm.uuid_id = b.uuid_id '
      'WHERE b.edit_id = ? AND tm.$column = ?',
      variables: [Variable.withInt(entry.id), Variable.withInt(target)],
      readsFrom: {pendingBatchTracks, trackmetadata},
    ).get();
    return {for (final row in rows) row.read<String>('uuid_id')};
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
  /// to be sent again, with [sentence] when the server gave one. The request of
  /// a batch stays fixed only if one that was sent [maybeSaved] it.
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
    for (final chunk in uuids.slices(idsPerStatement)) {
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
  /// that a sync has brought at that revision or a newer one shows what the
  /// server has: the names a rename gets there can differ from those worked out
  /// here. A merge of two artists stays on the rows of the library while a sync
  /// has brought only some of the tracks: the others are not the old artist's
  /// any more either. The new name of an artist stays on their own row until a
  /// sync has written that row, which it does with a track listed under them.
  Future<void> settleSavedBatch(int entryId, Map<String, int> revisions) =>
      transaction(() async {
        final entry = await (select(
          pendingEdits,
        )..where((t) => t.id.equals(entryId))).getSingleOrNull();
        if (entry == null) return;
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
        for (final MapEntry(key: uuid, value: revision) in revisions.entries) {
          await recordOwnEditRevision(
            uuid,
            revision,
            currentAsOf: sentAt[uuid],
          );
          await _buildLaterEditsOn(uuid, revision, after: entryId);
        }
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
    final synced = <String>{};
    for (final chunk in revisions.keys.slices(idsPerStatement)) {
      final rows = await (select(
        tracks,
      )..where((t) => t.uuidId.isIn(chunk))).get();
      for (final row in rows) {
        if (row.revision >= revisions[row.uuidId]!) synced.add(row.uuidId);
      }
    }
    return synced;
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
      await _noteOwnMove(entry, [revision]);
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

  /// The server has a newer version of the track of entry [entryId]:
  /// [serverRevision], or null when it did not say which.
  Future<void> setTrackEditInConflict(int entryId, int? serverRevision) =>
      _writeEntry(
        entryId,
        PendingEditsCompanion(
          status: const Value(PendingEditStatus.conflicted),
          serverRevision: Value(serverRevision),
          rejectionReason: const Value(null),
        ),
      );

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
    final before = await readSearchBeforeWrite(
      trackIds: uuids,
      artistIds: const {},
      albumIds: const {},
    );
    await _showWaitingEdits(uuids, onServerValues: false);
    await applySearchDelta(before, parentsPruned: false);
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
  /// or renamed artist stop showing it at once, and so do the tracks of a batch
  /// that the server did not name: what they had before is its version. Returns
  /// whether the entry is finished with that; null when there is nothing to
  /// resolve.
  Future<bool?> markTakeServer(int entryId) => withRowEditsLifted(() async {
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
    if (marked == 0) return null;
    final listed = await _tracksOfBatch(entryId);
    if (listed.isEmpty) return false; // the edit of a single track
    await _takeBackOnTracks(
      entryId,
      only: {
        for (final track in listed)
          if (track.serverRevision == null) track.uuidId,
      },
    );
    await (delete(
      pendingBatchTracks,
    )..where((t) => t.editId.equals(entryId) & t.serverRevision.isNull())).go();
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
        if (await _hasTracks(entryId)) return false;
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
    for (final chunk in uuids.slices(idsPerStatement)) {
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
