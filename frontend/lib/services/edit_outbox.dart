import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:drift/drift.dart'
    show BooleanExpressionOperators, OrderingTerm, Value;
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/batch_edit_sender.dart';
import 'package:frontend/services/edit_refusals.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:riverpod/riverpod.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;
import 'package:uuid/uuid.dart';

/// Escalates monotonically: once an edit opts into writing the master
/// file, a later DB-only edit must not downgrade it back to db_only.
EditWriteMode _escalate(EditWriteMode a, EditWriteMode b) =>
    (a == EditWriteMode.dbAndMaster || b == EditWriteMode.dbAndMaster)
    ? EditWriteMode.dbAndMaster
    : EditWriteMode.dbOnly;

/// What a Get info save needs before it may be submitted.
enum EditSavePlan { noChanges, confirmMasterWrite, ready }

/// The coalescing outbox for metadata edits, in the order they were made. An
/// edit writes optimistically to the local DB and queues here. A track has one
/// row, or one more after each batch (one edit of every track of an album or
/// an artist) queued since; its rows flush via PATCH — online or on reconnect —
/// through one path. Batches are sent by a [BatchEditSender]. An edit waits
/// behind each earlier one that is still open and shares a track with it.
///
/// Every state write is fenced by the session binding: a
/// user-initiated write captures `local_binding_id` when it starts, a flush
/// uses the token of the verified connection it was sent on, and the write
/// runs in a transaction that asserts the binding row still carries it. An
/// answer or edit that outlives a reset (or a re-bind) changes nothing.
///
/// Every flush response is checked against the bound server instance
/// (through the bound API client): a response from another instance
/// leaves its row untouched, stops the flush, and runs the different-server
/// flow.
class EditOutbox implements LossReporter {
  EditOutbox({
    required this.db,
    required this.api,
    required this.mutex,
    required this.ref,
    ServerBindingRepository? binding,
    Timer Function(Duration, void Function()) timer = Timer.new,
  }) : binding = binding ?? ServerBindingRepository(db),
       _timer = timer;

  final AppDatabase db;
  final TracksApi api;
  final AsyncMutex mutex;
  final Ref ref;
  final ServerBindingRepository binding;
  final Timer Function(Duration, void Function()) _timer;

  late final _batches = BatchEditSender(
    db: db,
    api: api,
    mutex: mutex,
    binding: binding,
    ref: ref,
    sendTrackEdits: (token) => flushLocked(bindingToken: token),
  );

  /// The current binding token, captured when a user-initiated write starts
  /// (before waiting on the mutex). No binding row: refused.
  Future<String> _captureToken() async {
    final token = (await binding.current())?.localBindingId;
    if (token == null) throw BindingFencedException('<no binding>');
    return token;
  }

  /// Unresolved edits a reset would discard, by the same definition as the
  /// pending-edits surface (pending + conflicted + rejected: a rejected edit
  /// still holds the user's values).
  @override
  Future<String?> pendingLossSummary() async {
    final counts = await db.pendingEditCounts();
    final n = counts.pending + counts.conflicted + counts.rejected;
    if (n == 0) return null;
    return '$n unsent metadata edit${n == 1 ? '' : 's'}';
  }

  /// What a Get info save must do first. A DB-only save with no edited
  /// field is a no-op. [enqueue] monotonically escalates the write mode of
  /// the queued edit it joins and never downgrades it, so the
  /// confirmation is gated on that EFFECTIVE mode, not just the requested one:
  /// otherwise a permanent file write could be saved without confirmation.
  Future<EditSavePlan> planSave(
    String uuidId,
    MetadataEdit edit,
    EditWriteMode requested,
  ) async {
    if (edit.isEmpty && requested == EditWriteMode.dbOnly) {
      return EditSavePlan.noChanges;
    }
    final joined = await db.trackEditToJoin(uuidId);
    final effective = joined != null && joined.isUnsettled
        ? _escalate(EditWriteMode.fromWire(joined.writeMode), requested)
        : requested;
    return effective == EditWriteMode.dbAndMaster
        ? EditSavePlan.confirmMasterWrite
        : EditSavePlan.ready;
  }

  /// A queued `db_and_master` edit of the track, alone or in a batch (Get info
  /// reopens with the master-write toggle on, so re-saving keeps escalating).
  Future<bool> hasPendingMasterWrite(String uuidId) async =>
      await db.pendingWriteMode(uuidId) == EditWriteMode.dbAndMaster.wire;

  /// Autocomplete values for an editable field (empty for free-text fields).
  Future<List<String>> fieldSuggestions(String fieldKey, String prefix) {
    switch (fieldKey) {
      case 'artist':
      case 'album_artist':
        return db.artistSuggestions(prefix);
      case 'album':
        return db.albumSuggestions(prefix);
      case 'genre':
        return db.genreSuggestions(prefix);
      default:
        return Future.value(const []);
    }
  }

  /// Optimistic local write + queue, then a best-effort flush ([flush] is a
  /// no-op offline). `base_revision` is the track's revision at submit (NULL
  /// forces the conflict path).
  Future<void> submit({
    required String uuidId,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
    required int? baseRevision,
  }) async {
    await enqueue(
      uuidId: uuidId,
      edit: edit,
      writeMode: writeMode,
      baseRevision: baseRevision,
    );
    unawaited(flush());
  }

  /// Optimistically apply [edit] locally and queue it, coalescing into the
  /// track's latest row unless a batch with the track was queued after it.
  Future<void> enqueue({
    required String uuidId,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
    required int? baseRevision,
  }) async {
    // An empty edit is still queued when it escalates to a master-file write
    // (re-tag the file from current DB values); a DB-only one is a no-op.
    if (edit.isEmpty && writeMode == EditWriteMode.dbOnly) return;
    final token = await _captureToken();
    // Held under the shared mutex so a concurrent `/changes` pull can't land its
    // blind full-row upsert between the optimistic write and the queue write
    // and clobber the just-applied edit. Both writes are one fenced
    // transaction.
    await mutex.run(
      () => binding.runFenced(token, () async {
        final existing = await db.trackEditToJoin(uuidId);

        // A conflicted row is resolved only via resolveKeepMine/resolveTakeServer
        // (explicit, user-driven) — an edit touching no fields must not
        // silently coalesce onto it and clear the conflict as a side effect of
        // re-escalating write mode (e.g. reopening Get Info on a conflicted
        // db_and_master track and saving with no field changes).
        if (edit.isEmpty && existing?.status == PendingEditStatus.conflicted) {
          return;
        }

        // Snapshot the pre-edit state on the first edit of a row — before the
        // optimistic write mutates the columns — and preserve it across
        // coalescing. This is what lets take-server/discard revert locally.
        // Preserving it across a take_server marker matters too: the columns
        // still hold the discarded edit's optimistic values, so re-reading
        // them here would poison a later revert. A rejected row is the
        // opposite: it was already reverted locally (and a `/changes` pull may
        // have landed since), so the current columns are the true "before".
        final original =
            existing != null && existing.status != PendingEditStatus.rejected
            ? existing.originalValuesJson ??
                  jsonEncode(await db.readEditableColumns(uuidId))
            : jsonEncode(await db.readEditableColumns(uuidId));

        await db.applyOptimisticTrackEdit(uuidId, edit.toPayload());

        var values = edit.toPayload();
        var mode = writeMode;
        var base = baseRevision;
        // A take_server marker is an edit the user explicitly discarded (its
        // refetch just hasn't run yet) — a fresh edit replaces it outright.
        // A rejected row is an edit the server permanently refused (already
        // reverted locally) — same treatment: coalescing onto either would
        // resurrect discarded/refused values, inherit the dead edit's
        // write-mode escalation, and build on its stale base. Losing the row
        // is fine: this edit's own flush bumps the revision, so the next
        // `/changes` pull re-sends the full row anyway.
        if (existing != null && existing.isUnsettled) {
          final prev = existing.values;
          values = {...prev, ...values}; // latest value per touched key wins
          mode = _escalate(
            EditWriteMode.fromWire(existing.writeMode),
            writeMode,
          );
          // Re-editing a conflicted row rebases onto the server's revision so
          // the next flush builds on server truth instead of 409-ing again on
          // the stale base; otherwise keep the row's first base.
          base =
              (existing.status == PendingEditStatus.conflicted &&
                  existing.serverRevision != null)
              ? existing.serverRevision
              : existing.baseRevision;
        }

        await db
            .into(db.pendingEdits)
            .insertOnConflictUpdate(
              PendingEditsCompanion(
                id: Value.absentIfNull(existing?.id),
                uuidId: Value(uuidId),
                valuesJson: Value(jsonEncode(values)),
                writeMode: Value(mode.wire),
                baseRevision: Value(base),
                status: const Value(PendingEditStatus.pending),
                serverRevision: const Value(null),
                originalValuesJson: Value(original),
                // A pending row keeps the server's sentence it waits with; any
                // other row's reason (a rejection's) does not carry over.
                rejectionReason: existing?.status == PendingEditStatus.pending
                    ? const Value.absent()
                    : const Value(null),
                updatedAt: Value(DateTime.now().millisecondsSinceEpoch),
              ),
            );
      }),
    );
    _batches.releaseAll();
  }

  /// The tracks that an edit with [newArtistNameField] of [artist] lists: all
  /// with the artist's name as Artist or Album artist, also those listed under
  /// another artist.
  Future<List<BatchEditTrack>> tracksToRename(ArtistScope artist) =>
      db.tracksNamingArtist(artist.artistId);

  /// Applies [edit] at once to every one of [tracks], which are those of
  /// [target], and queues it as one batch; an artist gets a new name with
  /// [newArtistNameField] and [tracksToRename]. Returns the new batch's id, or
  /// null when nothing was queued: the edit changes nothing, the new name is
  /// blank, or this device has none of the tracks any more.
  Future<String?> enqueueBatch({
    required CollectionScope target,
    required List<BatchEditTrack> tracks,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
  }) async {
    if (edit.isEmpty && writeMode == EditWriteMode.dbOnly) return null;
    if (edit.isTouched(newArtistNameField) &&
        savedName(edit.values[newArtistNameField] as String?) == null) {
      return null;
    }
    final token = await _captureToken();
    final batch = BatchEdit(
      batchId: const Uuid().v4(),
      target: target,
      tracks: tracks,
      values: edit.toPayload(),
      writeMode: writeMode,
    );
    final now = DateTime.now().millisecondsSinceEpoch;
    final queued = await mutex.run(
      () => binding.runFenced(token, () => db.queueBatchEdit(batch, now: now)),
    );
    if (!queued) return null;
    _batches.releaseAll();
    return batch.batchId;
  }

  /// Sends what waits: the pending rows of single tracks under the shared
  /// mutex, so a `/changes` pull cannot interleave (and clobber an in-flight
  /// edit), then the batches outside it. Ends when all of it was tried.
  Future<void> flush() => _onVerifiedConnection((token) async {
    if (await _flushTrackEdits(token)) await _batches.send(token);
  });

  Future<bool> _flushTrackEdits(String token) =>
      mutex.run(() => flushLocked(bindingToken: token));

  /// No question about a batch is asked any more.
  Future<void> dispose() => throw UnimplementedError();

  /// Sends the queued batches. Must not be called with the mutex held.
  Future<void> sendBatches() => _onVerifiedConnection(_batches.send);

  /// Sends the edit [entryId], which waits with the server's sentence, again
  /// now. A batch is otherwise not sent again until the next start of the app
  /// or the next edit; the edit of a single track goes with every flush.
  Future<void> retry(int entryId) {
    _batches.release(entryId);
    return flush();
  }

  /// Waits for a verified connection first WITHOUT holding the edit mutex, so
  /// a blocked server can't freeze editing. Does nothing offline.
  Future<void> _onVerifiedConnection(
    Future<void> Function(String token) send,
  ) async {
    if (ref.read(offlineModeProvider)) return;
    final gate = ref.read(serverBindingGateProvider);
    final String token;
    final int? connection;
    try {
      token = await gate.awaitVerified();
      // Same synchronous segment as the token: the connection the flush runs
      // on.
      connection = gate.verifiedConnection;
    } on BindingGateClosedException {
      return;
    }
    try {
      await send(token);
    } on ServerInstanceChangedException catch (e) {
      if (connection != null) gate.reportDifferentInstance(connection, e);
    }
  }

  /// Sends the rows of single tracks, never a batch, for callers that already
  /// hold the mutex (the sync pull path, which flushes-then-pulls in one
  /// critical section). Every write a response causes is fenced by
  /// [bindingToken], the verified connection's binding token. Returns false
  /// when the flush stopped because the gate no longer carries that token (a
  /// different-server report, a new connection or a sign-out): the caller must
  /// send nothing further, e.g. skip its pull.
  Future<bool> flushLocked({required String bindingToken}) async {
    if (ref.read(offlineModeProvider)) return true;
    // The token may predate a reset fence (the flush waited on the mutex
    // meanwhile): read the rows only while the binding still carries it, so
    // edits the reset sheet said will be lost are never sent.
    final List<PendingEdit> rows;
    try {
      rows = await binding.runFenced(bindingToken, db.trackEditsToSend);
    } on BindingFencedException {
      return true;
    }
    // Sequential on purpose: the stamp check must be able to
    // stop the flush at the first response from another server instance, which
    // concurrent PATCHes would already have sent. Cost: one round trip per
    // pending row.
    for (final row in rows) {
      // A different-server report, a new connection or a sign-out since the
      // token was captured stops the flush: nothing further is sent.
      final gateState = ref.read(serverBindingGateProvider).state;
      if (gateState is! BindingVerified || gateState.token != bindingToken) {
        return false;
      }
      try {
        await _flushOne(row, bindingToken);
      } on ServerInstanceChangedException {
        rethrow; // not delivered: the row stays as it was, nothing more is sent
      } on NetworkException catch (e) {
        // The server is unreachable: the rest would only repeat the retries
        // while holding the mutex. Leave every remaining row pending.
        developer.log('flush stopped at ${row.uuidId}: $e', name: 'EditOutbox');
        return true;
      } catch (e) {
        // Unexpected 5xx after retries: leave this row pending and move on,
        // so one stuck track can't block the rest of the outbox.
        developer.log('flush skipped ${row.uuidId}: $e', name: 'EditOutbox');
      }
    }
    return true;
  }

  Future<void> _flushOne(PendingEdit row, String bindingToken) async {
    // Re-checked per row, right before its request: a fence may land while
    // other rows are in flight.
    if ((await binding.current())?.localBindingId != bindingToken) return;
    final values = row.values;
    final body = <String, dynamic>{
      ...values,
      'base_revision': row.baseRevision,
      'write_mode': row.writeMode,
    };
    try {
      final resp = await api.patchTrack(row.uuidId!, body);
      // 200: record the revision this edit produced so the next edit's
      // base_revision builds on server truth instead of the stale pre-flush
      // value (which would 409 against this client's own edit), then drop the
      // row. This path holds the shared mutex, so the write can't race a pull.
      final newRevision = resp['revision'];
      await binding.runFenced(
        bindingToken,
        () => db.settleTrackEdit(
          row,
          revision: newRevision is int ? newRevision : null,
          // A 200 means the server held exactly `base_revision` right before
          // this edit (anything else 409s), so a download current as of that
          // revision differs from server truth only by this user's own edit
          // -- carry it forward rather than flag the user's own save as a
          // stale download. Server-originated changes never pass through
          // here.
          currentAsOf: row.baseRevision,
        ),
      );
    } on ApiException catch (e) {
      final waits = e.statusCode >= 500 && e.finalRefusalMessage != null;
      // A waiting edit keeps the sentence it waited with through any answer
      // that settles nothing (a retryable 409, a 5xx not marked final, a 401):
      // it ends only when the edit is accepted, refused in the server's own
      // words, or goes to the conflict path below.
      switch (e.statusCode) {
        case 409:
          // A retryable 409 (e.g. track_pending_deletion) is not a revision
          // conflict: leave the row pending; the next flush sends it again.
          if (!e.isDefinitiveRefusal) rethrow;
          // The edit's new file name is another track's: this edit is refused,
          // not in conflict. Rejected like a 422, with the server's sentence.
          if (e.errorCode == 'name_in_use') {
            await _reject(row, bindingToken, rejectionReasonFrom(e));
            return;
          }
          // A 409 can be manufactured by our own transport retry: attempt 1
          // committed server-side but its response was lost, so the retried
          // base_revision was stale. Fetch server truth and value-compare —
          // if every field this edit touched already holds our value, the
          // edit IS applied: reconcile and drop the row instead of prompting
          // the user to resolve a conflict against their own values.
          if (await _resolveIfAlreadyApplied(row, bindingToken)) return;
          await binding.runFenced(
            bindingToken,
            () =>
                (db.update(
                  db.pendingEdits,
                )..where((t) => t.id.equals(row.id))).write(
                  PendingEditsCompanion(
                    status: const Value(PendingEditStatus.conflicted),
                    serverRevision: Value(_serverRevisionFrom(e)),
                    rejectionReason: const Value(null),
                  ),
                ),
          );
        case 404:
        case 410:
          // Track gone server-side: revert the (guarded) optimistic write and
          // keep the row as a visible rejection — the user saw "Saved", so the
          // save silently un-happening needs a surface. The stale local track
          // itself is removed by the next `/changes` pull (the delete
          // tombstone carries a revision above the watermark).
          await _reject(row, bindingToken, trackGoneRejectionReason);
        case 422:
          // Permanent rejection (capability drift / locked field / validation):
          // revert the optimistic write to the pre-edit snapshot so the local
          // DB doesn't keep a value the server refused, refresh caps, and keep
          // the row as a visible rejection until the user dismisses it.
          await _reject(row, bindingToken, rejectionReasonFrom(e));
          ref.invalidate(appInfoProvider);
        case 413:
          // The body is over a size cap (the server's, or one in front of
          // it): sending the same edit again would be refused again.
          // Rejected like a 422, so it is not sent again and later edits of
          // the track do not merge into it.
          await _reject(row, bindingToken, editTooLargeRejectionReason);
        case _ when waits:
          // The server refused (`retryable: false`) for a state of its own
          // its admin can put right (a file or folder it may not read): the
          // person's edit is kept and stays pending, with the server's
          // sentence shown while it waits. The next flush sends it again.
          await binding.runFenced(
            bindingToken,
            () =>
                (db.update(db.pendingEdits)
                      ..where((t) => t.id.equals(row.id))
                      ..where(
                        (t) => t.status.equals(PendingEditStatus.pending),
                      ))
                    .write(
                      PendingEditsCompanion(
                        rejectionReason: Value(e.finalRefusalMessage),
                      ),
                    ),
          );
          developer.log(
            'edit waits on the server: ${row.uuidId}',
            name: 'EditOutbox',
          );
        default:
          rethrow; // 5xx etc. — retry later
      }
    }
  }

  /// True when the server already holds exactly the values this edit wrote —
  /// the "conflict" is against our own committed edit (lost response +
  /// transport retry) or a value-identical concurrent edit. The local base
  /// revision is raised to the server's and the row dropped. Best-effort: any
  /// refetch failure returns false and the normal conflict path proceeds.
  Future<bool> _resolveIfAlreadyApplied(
    PendingEdit row,
    String bindingToken,
  ) async {
    final ClientTrackDto dto;
    try {
      dto = await api.getTrack(row.uuidId!);
    } on ServerInstanceChangedException {
      rethrow;
    } catch (_) {
      return false;
    }
    final edited = row.values;
    // An empty edit (the "re-tag master from current DB values" flow with no
    // field edits) has no field to verify equality against, so it can never
    // be soundly self-resolved — always fall through to the conflict path.
    if (edited.isEmpty) return false;
    // A master-file edit the server refused while it waited: equal database
    // values do not show the file was written, so the person resolves it.
    if (EditWriteMode.fromWire(row.writeMode) == EditWriteMode.dbAndMaster &&
        row.rejectionReason != null) {
      return false;
    }
    for (final entry in edited.entries) {
      if (!editableMetadataColumns.contains(entry.key)) return false;
      final serverValue = dto.metadata.editableValue(entry.key);
      final editedValue = entry.value;
      // The server NFC-normalizes string fields before storing; compare
      // normalized so a decomposed-vs-composed Unicode value that was
      // successfully applied doesn't read as a false conflict.
      final equal = (serverValue is String && editedValue is String)
          ? unorm.nfc(serverValue) == unorm.nfc(editedValue)
          : serverValue == editedValue;
      if (!equal) return false;
    }
    // Unlike a 200, a 409 can't prove the server's revision moved ONLY by
    // our edit (a conversion or new artwork could have landed too), so only
    // carry a current download forward when the server's audio + artwork
    // still match what's stored locally; otherwise leave it to flag as stale
    // (the safe direction). The local row is only a valid "before" snapshot
    // while no `/changes` pull has applied anything since the edit's base: a
    // pull could already have overwritten it with server truth (e.g. a
    // conversion), which would then trivially "match" the server.
    await binding.runFenced(bindingToken, () async {
      final localRevision = await _localRevision(row.uuidId!);
      final carryForward =
          localRevision == row.baseRevision &&
          await _audioAndArtUnchanged(row.uuidId!, dto);
      await db.settleTrackEdit(
        row,
        revision: dto.revision,
        currentAsOf: carryForward ? row.baseRevision : null,
      );
    });
    developer.log(
      '409 was our own applied edit — resolved: ${row.uuidId}',
      name: 'EditOutbox',
    );
    return true;
  }

  Future<int?> _localRevision(String uuidId) async {
    final track = await (db.select(
      db.tracks,
    )..where((t) => t.uuidId.equals(uuidId))).getSingleOrNull();
    return track?.revision;
  }

  /// True when [dto]'s intrinsic audio fields and artwork match the local
  /// `trackmetadata` row -- i.e. nothing a downloaded file embeds besides tags
  /// changed server-side.
  Future<bool> _audioAndArtUnchanged(String uuidId, ClientTrackDto dto) async {
    final local = await (db.select(
      db.trackmetadata,
    )..where((t) => t.uuidId.equals(uuidId))).getSingleOrNull();
    if (local == null) return false;
    final m = dto.metadata;
    return local.codec == m.codec &&
        local.bitrateKbps == m.bitrateKbps &&
        local.sampleRateHz == m.sampleRateHz &&
        local.channels == m.channels &&
        local.hasAlbumArt == m.hasAlbumArt &&
        local.coverArtId == m.coverArtId;
  }

  /// "Keep my edit": rebase onto the server's current revision and re-queue. A
  /// batch is answered as a whole.
  Future<void> resolveKeepMine(int entryId) async {
    final token = await _captureToken();
    // Held under the shared mutex so this read-modify-write can't race a
    // concurrent enqueue() reading stale (pre-rebase) row state.
    final rebased = await mutex.run(
      () => binding.runFenced(token, () async {
        final row =
            await (db.select(db.pendingEdits)
                  ..where((t) => t.id.equals(entryId) & t.uuidId.isNotNull())
                  ..where((t) => t.status.equals(PendingEditStatus.conflicted)))
                .getSingleOrNull();
        if (row == null) return db.rebaseBatch(entryId);
        await (db.update(
          db.pendingEdits,
        )..where((t) => t.id.equals(entryId))).write(
          PendingEditsCompanion(
            baseRevision: Value(row.serverRevision),
            status: const Value(PendingEditStatus.pending),
            serverRevision: const Value(null),
          ),
        );
        return true;
      }),
    );
    if (rebased) await flush();
  }

  /// "Take server version": discard the local edit and land on *current*
  /// server truth via the authoritative single-track refetch. A plain pull
  /// can't be trusted here: a prior `/changes` may already have advanced the
  /// watermark past the conflicting revision and would fetch nothing.
  ///
  /// The row is marked `take_server` FIRST and deleted only after the refetch
  /// succeeds. No snapshot revert: the refetch overwrites anyway, and while
  /// the marker is outstanding (offline, transient failure, a sync in flight)
  /// the local row honestly keeps the user's optimistic values instead of
  /// reverting to a third state that nothing would ever repair.
  /// [retryTakeServerResolutions] finishes outstanding markers after each
  /// sync, so a resolution made offline self-heals on reconnect.
  Future<void> resolveTakeServer(int entryId) async {
    // Held under the shared mutex so this marker write can't race a
    // concurrent enqueue() reading the pre-marker row state — otherwise a
    // fresh edit could coalesce onto the just-discarded edit before this
    // write lands, silently undoing the "take server" choice.
    final token = await _captureToken();
    // Only an unresolved conflict (or an earlier take-server marker) is
    // resolved: a row a tombstone already rejected keeps its rejection.
    final marked = await mutex.run(
      () => binding.runFenced(token, () => db.markTakeServer(entryId)),
    );
    if (!marked) return;
    // The edits behind it are free now.
    if (await _finishTakeServer(entryId: entryId)) await flush();
  }

  /// Refetch server truth for the tracks of every take-server marker, or of
  /// [entryId]'s. A marker is deleted only when the refetch of each of its
  /// tracks actually ran (refreshTrack returns false when offline, when a sync
  /// is in flight, or on failure — the marker then survives for the next
  /// retry, with the tracks that are left). Returns whether one was finished.
  Future<bool> _finishTakeServer({int? entryId}) async {
    final open = await db.tracksToTakeFromServer(entryId: entryId);
    // The reap is fenced by the binding the refetches started under; a reset
    // in between makes it a no-op (swallowed: nothing left to reap).
    final token = (await binding.current())?.localBindingId;
    if (open.isEmpty || token == null) return false;
    var finished = false;
    for (final track in open) {
      if (!ref.mounted) break;
      final refreshed = await ref
          .read(trackSyncProvider.notifier)
          .refreshTrack(track.uuidId, rebuildParentFts: open.length == 1);
      if (!refreshed) continue;
      // Reap under the shared mutex, and only while the row is still a marker:
      // a re-edit queued behind the refetch replaces the row with a fresh
      // pending edit that must survive (deleting it would silently discard a
      // save the user was already told succeeded).
      try {
        final gone = await mutex.run(
          () => binding.runFenced(
            token,
            () => db.finishTakeServer(track.entryId, track.uuidId),
          ),
        );
        finished = finished || gone;
      } on BindingFencedException {
        // Reset (or re-bind) since the refetch started: leave the new store be.
        break;
      }
    }
    // The (small, cheap, but still redundant N times) parent-FTS rebuild,
    // once after all of them instead of once per track.
    if (open.length > 1) await db.rebuildParentFtsIndexes();
    return finished && ref.mounted;
  }

  /// Finish take-server resolutions whose refetch couldn't run when the user
  /// made them. Called after each sync completes, outside its critical
  /// section (refreshTrack re-takes the shared guards itself), and before it
  /// sends the batches.
  Future<void> retryTakeServerResolutions() async {
    if (await _finishTakeServer()) {
      await _onVerifiedConnection(_flushTrackEdits);
    }
  }

  /// Take back a permanently refused edit: its optimistic write is reverted,
  /// and the row stays visible (banner + sheet) with a short reason until the
  /// user dismisses it. Rejected rows are never re-flushed ([flushLocked]
  /// selects only `pending`).
  Future<void> _reject(
    PendingEdit row,
    String bindingToken,
    String reason,
  ) async {
    await binding.runFenced(bindingToken, () => db.rejectEdit(row.id, reason));
    developer.log('edit rejected: ${row.uuidId} — $reason', name: 'EditOutbox');
  }

  /// Dismiss a rejected edit from the banner/sheet.
  Future<void> dismissRejected(int entryId) async {
    final token = await _captureToken();
    // Under the outbox lock and only while the row is still `rejected`: a
    // save made since the sheet opened turned it into a fresh pending edit,
    // which a stale Dismiss must not delete.
    await mutex.run(
      () => binding.runFenced(token, () async {
        final row = await (db.select(
          db.pendingEdits,
        )..where((t) => t.id.equals(entryId))).getSingleOrNull();
        if (row?.status != PendingEditStatus.rejected) return;
        await db.deleteEdit(entryId);
      }),
    );
  }

  Stream<List<PendingEdit>> watchConflicts() =>
      _watchThoseIn(PendingEditStatus.conflicted);

  Stream<List<PendingEdit>> watchRejected() =>
      _watchThoseIn(PendingEditStatus.rejected);

  /// The batches the server saves in the background.
  Stream<List<PendingEdit>> watchSentBatches() => throw UnimplementedError();

  Stream<List<PendingEdit>> _watchThoseIn(String status) => (db.select(
    db.pendingEdits,
  )..where((t) => t.status.equals(status))).watch();

  /// The server's sentences the pending edits wait with, each once.
  Stream<List<String>> watchWaitingSentences() {
    final query = db.selectOnly(db.pendingEdits)
      ..addColumns([db.pendingEdits.rejectionReason])
      ..where(
        db.pendingEdits.status.equals(PendingEditStatus.pending) &
            db.pendingEdits.rejectionReason.isNotNull(),
      )
      ..orderBy([OrderingTerm.asc(db.pendingEdits.updatedAt)]);
    return query
        .map((row) => row.read(db.pendingEdits.rejectionReason))
        .watch()
        .map(waitingEditSentences);
  }

  int? _serverRevisionFrom(ApiException e) {
    final rev = e.details?['current_revision'];
    return rev is int ? rev : null;
  }
}

final editOutboxProvider = Provider<EditOutbox>((ref) {
  return EditOutbox(
    db: ref.read(databaseProvider),
    api: ref.read(tracksApiProvider),
    mutex: ref.read(editSyncMutexProvider),
    ref: ref,
    binding: ref.read(serverBindingRepositoryProvider),
  );
});

/// Live (pending, conflicted, rejected) counts driving the global
/// pending-edits surface.
final pendingEditCountsProvider =
    StreamProvider<({int pending, int conflicted, int rejected})>((ref) {
      return ref.watch(databaseProvider).watchPendingEditCounts();
    });

/// The server's sentences for the pending edits that wait on its admin (each
/// once), shown under the pending-edits banner's count.
final waitingEditSentencesProvider = StreamProvider<List<String>>((ref) {
  return ref.watch(editOutboxProvider).watchWaitingSentences();
});

/// Live list of conflicted edits for the resolution sheet.
final conflictedEditsProvider = StreamProvider<List<PendingEdit>>((ref) {
  return ref.watch(editOutboxProvider).watchConflicts();
});

/// Live list of permanently rejected edits for the banner sheet (visible with
/// their reason until dismissed).
final rejectedEditsProvider = StreamProvider<List<PendingEdit>>((ref) {
  return ref.watch(editOutboxProvider).watchRejected();
});

/// Live list of the batches the server saves in the background.
final sentBatchEditsProvider = StreamProvider<List<PendingEdit>>(
  (ref) => ref.watch(editOutboxProvider).watchSentBatches(),
);
