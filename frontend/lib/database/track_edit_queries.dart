part of 'database.dart';

/// What an edit of one track shares with the server's version of the track.
extension SavedEdit on PendingEdit {
  /// Whether [server] has every value of this edit. Without a field there is
  /// nothing to tell it by. A year alone is enough for an edit of the year:
  /// the date can have been changed since.
  bool isSavedIn(ClientTrackDto server) {
    final edited = values;
    final saved = withYearAndDate(edited);
    return edited.isNotEmpty &&
        _hasTags(server, {
          for (final field in edited.keys) field: saved[field],
        });
  }

  /// Whether the tags in [server] are those from before this edit with its
  /// values.
  bool _isOnlyChangeIn(ClientTrackDto server) {
    final original = originalValuesJson;
    if (original == null) return false;
    return _hasTags(server, {
      ..._decodeFields(original),
      ...withYearAndDate(values),
    });
  }

  /// The server stores text in the NFC form.
  static bool _hasTags(ClientTrackDto server, Map<String, Object?> tags) =>
      tags.entries.every((tag) {
        if (!editableMetadataColumns.contains(tag.key)) return false;
        final (saved, own) = (
          server.metadata.editableValue(tag.key),
          tag.value,
        );
        return saved is String && own is String
            ? unorm.nfc(saved) == unorm.nfc(own)
            : saved == own;
      });
}

/// The edits of single tracks: how a new one is queued, and what each answer of
/// the server or the person does with one.
mixin _TrackEditQueries
    on
        _$AppDatabase,
        _SearchIndex,
        _AlbumEditRows,
        _EditOutboxQueries,
        _MovedTrackQueries,
        _BatchEditQueries {
  /// Shows [edit] on the track [uuid] and queues it. It joins the waiting edit
  /// of the track that was never sent, unless it would overtake the edit of an
  /// album or artist it moves the track to; else it waits behind the earlier
  /// ones as one of its own. One that replaces every field of the edit in
  /// conflict answers that question, and builds on the version it was about; a
  /// year or a date replaces both. A rejected edit was undone and is not shown
  /// any more. An answer from a form that shows a field it writes with another
  /// value than the track has now was opened before that: it asks again.
  ///
  /// [baseRevision] is the version the person saw, with the tags [seenTags].
  /// If it is one that their own edits have replaced since, the edit builds on
  /// the newest of those ([_buildOnSeenTags] for any other). Returns the id of
  /// the entry that has the edit.
  Future<int> saveTrackEdit(
    String uuid,
    MetadataEdit edit, {
    required EditWriteMode writeMode,
    required int? baseRevision,
    required int now,
    Map<String, Object?>? seenTags,
  }) => transaction(() async {
    final taken = await _takenInBy(uuid, edit);
    final (:answered, :rejected, joined: _) = taken;
    var joined = taken.joined;
    // Read before anything is undone: a form opened now shows these.
    final isUnseen =
        answered != null &&
        seenTags != null &&
        await _showsOther(uuid, edit, seenTags);
    final mode = Value(_modeWith(writeMode, [joined, answered]).wire);
    if (answered != null) await _undoEdit(answered);
    for (final over in [?answered, ?rejected]) {
      await deleteEdit(over.id);
    }
    // A later rename can have got the track back, and the edit goes behind it.
    if (joined != null) joined = (await _takenInBy(uuid, edit)).joined;
    (int, Map<String, Object?>)? added;
    if (joined != null) {
      await _writeEntry(
        joined.id,
        PendingEditsCompanion(
          valuesJson: Value(
            jsonEncode(joinedFields(joined.values, edit.toPayload())),
          ),
          writeMode: mode,
          updatedAt: Value(now),
        ),
      );
    } else {
      final original = await readEditableColumns(uuid);
      final id = await into(pendingEdits).insert(
        PendingEditsCompanion(
          uuidId: Value(uuid),
          valuesJson: Value(jsonEncode(edit.toPayload())),
          writeMode: mode,
          baseRevision: Value(baseRevision),
          originalValuesJson: Value(jsonEncode(original)),
          updatedAt: Value(now),
        ),
      );
      await _buildOnOwnEdits(pendingEdits, pendingEdits.id, id);
      added = (id, original);
    }
    if (answered?.serverRevision case final revision?) {
      await _buildLaterEditsOn([
        (uuid: uuid, from: null, to: revision),
      ], after: answered!.id);
    }
    if (added case (final id, final original)) {
      await _buildOnSeenTags(
        pendingEdits,
        pendingEdits.id,
        id,
        seen: {uuid: ?seenTags},
        now: {uuid: original},
      );
    }
    final entryId = joined?.id ?? added!.$1;
    if (isUnseen) await _askAgain(entryId, answered.serverRevision);
    await applyOptimisticTrackEdit(uuid, withYearAndDate(edit.toPayload()));
    return entryId;
  });

  /// Whether a field that [edit] writes on the track [uuid] shows another value
  /// now than [seen], on the form it was made on.
  Future<bool> _showsOther(
    String uuid,
    MetadataEdit edit,
    Map<String, Object?> seen,
  ) async {
    final shown = await readEditableColumns(uuid);
    return withYearAndDate(
      edit.toPayload(),
    ).keys.any((field) => seen[field] != shown[field]);
  }

  /// The edit [entryId] answers a question from a form that did not show what
  /// it writes over: it asks in turn.
  Future<void> _askAgain(int entryId, int? serverRevision) async {
    await setTrackEditInConflict(entryId, serverRevision);
    await _writeEntry(
      entryId,
      const PendingEditsCompanion(tagsChanged: Value(true)),
    );
  }

  /// The write mode [edit] of the track [uuid] is queued with when the person
  /// asks for [requested].
  Future<EditWriteMode> writeModeOfSave(
    String uuid,
    MetadataEdit edit,
    EditWriteMode requested,
  ) async {
    final (:joined, :answered, rejected: _) = await _takenInBy(uuid, edit);
    return _modeWith(requested, [joined, answered]);
  }

  /// The person's wish to change the file is never dropped.
  static EditWriteMode _modeWith(
    EditWriteMode requested,
    List<PendingEdit?> takenIn,
  ) => takenIn.any((e) => e?.writeMode == EditWriteMode.dbAndMaster.wire)
      ? EditWriteMode.dbAndMaster
      : requested;

  /// The entries of the track that a new [edit] of it takes the place of. None
  /// from before a batch with the track that is still open, or before one into
  /// whose album or artist [edit] moves it: the new edit goes behind that.
  Future<({PendingEdit? joined, PendingEdit? answered, PendingEdit? rejected})>
  _takenInBy(String uuid, MetadataEdit edit) async {
    final rows = await customSelect(
      'SELECT e.* FROM pending_edits e WHERE e.uuid_id = ?1 '
      'AND NOT EXISTS (SELECT 1 FROM ($_editedTracks) later '
      'WHERE later.uuid_id = ?1 AND later.id > e.id AND later.in_batch '
      "AND later.status <> '${PendingEditStatus.rejected}') "
      'ORDER BY e.id DESC',
      variables: [Variable.withString(uuid)],
      readsFrom: {pendingEdits, pendingBatchTracks},
    ).get();
    final entries = [
      for (final row in rows) await pendingEdits.mapFromRow(row),
    ];
    final last = entries.firstOrNull;
    final canJoin =
        last?.status == PendingEditStatus.pending &&
        !last!.sent &&
        !await _wouldOvertakeBatch(last, edit);
    final replaced = withYearAndDate(edit.toPayload());
    return (
      joined: canJoin ? last : null,
      answered: entries.firstWhereOrNull(
        (e) =>
            e.status == PendingEditStatus.conflicted &&
            e.values.isNotEmpty &&
            e.values.keys.every(replaced.containsKey),
      ),
      rejected: last?.status == PendingEditStatus.rejected ? last : null,
    );
  }

  /// [nextTrackEditToSend], as it was before it is marked as sent now.
  Future<PendingEdit?> takeTrackEditToSend(Set<int> leavingOut) =>
      transaction(() async {
        final next = await nextTrackEditToSend(leavingOut);
        if (next != null) {
          await _writeEntry(
            next.id,
            const PendingEditsCompanion(sent: Value(true)),
          );
        }
        return next;
      });

  /// The server saved [entry], which made [revision] of the track (null: not
  /// told). It held exactly the version the edit was sent on until then, so a
  /// download that was current stays so ([recordOwnEditRevision]).
  Future<void> settleTrackEdit(PendingEdit entry, {required int? revision}) =>
      transaction(() async {
        final uuid = entry.uuidId!;
        if (revision != null) {
          await recordOwnEditRevision(
            uuid,
            revision,
            currentAsOf: entry.baseRevision,
          );
          await _buildLaterEditsOn([
            (uuid: uuid, from: entry.baseRevision, to: revision),
          ], after: entry.id);
          await _noteOwnMove(entry, [revision]);
        }
        await deleteEdit(entry.id);
      });

  /// The server refused [entry] as built on an old version, but [server], what
  /// it has now, holds the edit's values: it was saved and the answer was lost.
  ///
  /// Another device can have changed the track since. The later edits and this
  /// device's row then keep the version they are on, so that the next one asks
  /// and a sync brings the change. A download stays current only while the
  /// audio and artwork are those this device read with the version the edit
  /// was sent on.
  Future<void> settleSavedTrackEdit(PendingEdit entry, ClientTrackDto server) =>
      transaction(() async {
        final uuid = entry.uuidId!;
        await buildOnUnansweredEdits([server]);
        if (entry._isOnlyChangeIn(server)) {
          final isCurrent =
              await revisionOf(uuid) == entry.baseRevision &&
              await hasAudioAndArtOf(server);
          await recordOwnEditRevision(
            uuid,
            server.revision,
            currentAsOf: isCurrent ? entry.baseRevision : null,
          );
        }
        await _noteOwnMove(entry, [server.revision]);
        await deleteEdit(entry.id);
      });

  /// The server has [versions] of tracks, not yet written here. Where one
  /// differs from this device's only by an edit that was sent and whose answer
  /// was lost, that edit made it, and the later edits build on it.
  Future<void> buildOnUnansweredEdits(Iterable<ClientTrackDto> versions) async {
    final sent = await (select(pendingEdits).join([
      innerJoin(
        tracks,
        tracks.uuidId.equalsExp(pendingEdits.uuidId) &
            tracks.revision.equalsExp(pendingEdits.baseRevision),
        useColumns: false,
      ),
    ])..where(pendingEdits.sent & _isWaiting)).get();
    if (sent.isEmpty) return;
    final byTrack = {for (final version in versions) version.uuidId: version};
    for (final row in sent) {
      final entry = row.readTable(pendingEdits);
      final (uuid, base) = (entry.uuidId!, entry.baseRevision!);
      final server = byTrack[uuid];
      if (server == null ||
          server.revision <= base ||
          !entry._isOnlyChangeIn(server)) {
        continue;
      }
      final step = (uuid: uuid, from: base, to: server.revision);
      await _noteOwnEdit(step);
      await _buildLaterEditsOn([step], after: entry.id);
    }
  }

  Expression<bool> get _isWaiting =>
      pendingEdits.status.equals(PendingEditStatus.pending);

  /// The server has a newer version of the track of entry [entryId]:
  /// [serverRevision], or null when it did not say which.
  Future<void> setTrackEditInConflict(int entryId, int? serverRevision) =>
      _writeEntry(
        entryId,
        PendingEditsCompanion(
          status: const Value(PendingEditStatus.conflicted),
          serverRevision: Value(serverRevision),
          rejectionReason: const Value(null),
          sent: const Value(false),
        ),
      );

  /// "Keep mine": the entry in conflict waits to be sent again, on the version
  /// the server named; a batch as [rebaseBatch] says. Returns false when it is
  /// not in conflict any more.
  Future<bool> rebaseEdit(int entryId) => transaction(() async {
    final waiting =
        await (update(pendingEdits)..where(
              (t) =>
                  t.id.equals(entryId) &
                  t.uuidId.isNotNull() &
                  t.status.equals(PendingEditStatus.conflicted),
            ))
            .write(
              PendingEditsCompanion.custom(
                status: const Constant(PendingEditStatus.pending),
                baseRevision: pendingEdits.serverRevision,
                serverRevision: const Constant(null),
                tagsChanged: CustomExpression(
                  _tagsChangedAfterAnswer(
                    'pending_edits.uuid_id',
                    'pending_edits.server_revision',
                  ),
                ),
              ),
            );
    final isKept = waiting > 0 || await rebaseBatch(entryId);
    if (isKept) await _buildRenamesBehind(entryId);
    return isKept;
  });
}
