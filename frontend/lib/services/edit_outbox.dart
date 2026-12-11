import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;

import 'package:drift/drift.dart'
    show BooleanExpressionOperators, OrderingTerm, Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/editable_fields.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:unorm_dart/unorm_dart.dart' as unorm;

/// The stored batch of an unsent edit: the touched fields and their values
/// (a null value is an explicit clear).
extension on PendingEdit {
  Map<String, Object?> get storedValues =>
      (jsonDecode(valuesJson) as Map).cast<String, Object?>();
}

EditWriteMode _parseMode(String wire) =>
    wire == 'db_and_master' ? EditWriteMode.dbAndMaster : EditWriteMode.dbOnly;

/// Escalates monotonically: once an edit batch opts into writing the master
/// file, a later DB-only edit must not downgrade it back to db_only.
EditWriteMode _escalate(EditWriteMode a, EditWriteMode b) =>
    (a == EditWriteMode.dbAndMaster || b == EditWriteMode.dbAndMaster)
    ? EditWriteMode.dbAndMaster
    : EditWriteMode.dbOnly;

/// The reason a rejected edit shows when the server refused its body as too
/// large (413).
const editTooLargeRejectionReason =
    'The server did not accept this edit. It was too large.';

/// What a Get info save needs before it may be submitted.
enum EditSavePlan { noChanges, confirmMasterWrite, ready }

/// The coalescing outbox for track metadata edits. One row per track; an edit
/// writes optimistically to the local DB and queues here, then flushes via
/// PATCH — online or on reconnect — through one path.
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
  }) : binding = binding ?? ServerBindingRepository(db);

  final AppDatabase db;
  final TracksApi api;
  final AsyncMutex mutex;
  final Ref ref;
  final ServerBindingRepository binding;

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
  /// field is a no-op. [enqueue] monotonically escalates the write mode
  /// against an already queued master write and never downgrades it, so the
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
    final effective = await hasPendingMasterWrite(uuidId)
        ? EditWriteMode.dbAndMaster
        : requested;
    return effective == EditWriteMode.dbAndMaster
        ? EditSavePlan.confirmMasterWrite
        : EditSavePlan.ready;
  }

  /// A queued `db_and_master` edit for the track (Get info reopens with the
  /// master-write toggle on, so re-saving keeps escalating).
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

  /// Optimistically apply [edit] locally and queue it, coalescing into any
  /// existing row for [uuidId].
  Future<void> enqueue({
    required String uuidId,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
    required int? baseRevision,
  }) async {
    // An empty edit is still queued when it escalates to a master-file write
    // (re-tag the file from current DB values); only a no-op DB-only edit
    // exits.
    if (edit.isEmpty && writeMode == EditWriteMode.dbOnly) return;
    final token = await _captureToken();
    // Held under the shared mutex so a concurrent `/changes` pull can't land its
    // blind full-row upsert between the optimistic write and the queue write
    // and clobber the just-applied edit. Both writes are one fenced
    // transaction.
    await mutex.run(
      () => binding.runFenced(token, () async {
        final existing = await (db.select(
          db.pendingEdits,
        )..where((t) => t.uuidId.equals(uuidId))).getSingleOrNull();

        // A conflicted row is resolved only via resolveKeepMine/resolveTakeServer
        // (explicit, user-driven) — an edit touching no fields must not
        // silently coalesce onto it and clear the conflict as a side effect of
        // re-escalating write mode (e.g. reopening Get Info on a conflicted
        // db_and_master track and saving with no field changes).
        if (edit.isEmpty && existing?.status == PendingEditStatus.conflicted) {
          return;
        }

        // Snapshot the pre-edit state on the first edit of a batch — before the
        // optimistic write mutates the columns — and preserve it across
        // coalescing. This is what lets take-server/discard revert locally.
        // Preserving it across a take_server marker matters too: the columns
        // still hold the discarded batch's optimistic values, so re-reading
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
        // A take_server marker is a batch the user explicitly discarded (its
        // refetch just hasn't run yet) — a fresh edit replaces it outright.
        // A rejected row is a batch the server permanently refused (already
        // reverted locally) — same treatment: coalescing onto either would
        // resurrect discarded/refused values, inherit the dead batch's
        // write-mode escalation, and build on its stale base. Losing the row
        // is fine: this batch's own flush bumps the revision, so the next
        // `/changes` pull re-sends the full row anyway.
        if (existing != null &&
            existing.status != PendingEditStatus.takeServer &&
            existing.status != PendingEditStatus.rejected) {
          final prev = existing.storedValues;
          values = {...prev, ...values}; // latest value per touched key wins
          mode = _escalate(_parseMode(existing.writeMode), writeMode);
          // Re-editing a conflicted row rebases onto the server's revision so
          // the next flush builds on server truth instead of 409-ing again on
          // the stale base; otherwise keep the batch's first base.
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
  }

  /// Flush all pending rows. Waits for a verified connection first
  /// WITHOUT holding the edit mutex, so a blocked server can't
  /// freeze editing; then flushes under the shared mutex so a `/changes`
  /// pull cannot interleave (and clobber an in-flight edit).
  Future<void> flush() async {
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
      await mutex.run(() => flushLocked(bindingToken: token));
    } on ServerInstanceChangedException catch (e) {
      if (connection != null) gate.reportDifferentInstance(connection, e);
    }
  }

  /// Flush variant for callers that already hold the mutex (the sync pull path,
  /// which flushes-then-pulls in one critical section). Every write a
  /// response causes is fenced by [bindingToken], the verified connection's
  /// binding token. Returns false when the flush stopped because the gate no
  /// longer carries that token (a different-server report, a new connection or
  /// a sign-out): the caller must send nothing further, e.g. skip its pull.
  Future<bool> flushLocked({required String bindingToken}) async {
    if (ref.read(offlineModeProvider)) return true;
    // The token may predate a reset fence (the flush waited on the mutex
    // meanwhile): read the rows only while the binding still carries it, so
    // edits the reset sheet said will be lost are never sent.
    final List<PendingEdit> rows;
    try {
      rows = await binding.runFenced(
        bindingToken,
        () => (db.select(
          db.pendingEdits,
        )..where((t) => t.status.equals(PendingEditStatus.pending))).get(),
      );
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
    final values = row.storedValues;
    final body = <String, dynamic>{
      ...values,
      'base_revision': row.baseRevision,
      'write_mode': row.writeMode,
    };
    try {
      final resp = await api.patchTrack(row.uuidId, body);
      // 200: record the revision this edit produced so the next edit's
      // base_revision builds on server truth instead of the stale pre-flush
      // value (which would 409 against this client's own edit), then drop the
      // row. This path holds the shared mutex, so the write can't race a pull.
      final newRevision = resp['revision'];
      await binding.runFenced(bindingToken, () async {
        if (newRevision is int) {
          // A 200 means the server held exactly `base_revision` right before
          // this edit (anything else 409s), so a download current as of that
          // revision differs from server truth only by this user's own edit
          // -- carry it forward rather than flag the user's own save as a
          // stale download. Server-originated changes never pass through
          // here.
          await db.recordOwnEditRevision(
            row.uuidId,
            newRevision,
            currentAsOf: row.baseRevision,
          );
        }
        await _delete(row.uuidId);
      });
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
            await binding.runFenced(bindingToken, () async {
              await _revertToSnapshot(row);
              await _markRejected(row.uuidId, _rejectionReasonFrom(e));
            });
            return;
          }
          // A 409 can be manufactured by our own transport retry: attempt 1
          // committed server-side but its response was lost, so the retried
          // base_revision was stale. Fetch server truth and value-compare —
          // if every field this batch touched already holds our value, the
          // edit IS applied: reconcile and drop the row instead of prompting
          // the user to resolve a conflict against their own values.
          if (await _resolveIfAlreadyApplied(row, bindingToken)) return;
          await binding.runFenced(
            bindingToken,
            () =>
                (db.update(
                  db.pendingEdits,
                )..where((t) => t.uuidId.equals(row.uuidId))).write(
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
          await binding.runFenced(bindingToken, () async {
            await _revertToSnapshot(row);
            await _markRejected(row.uuidId, trackGoneRejectionReason);
          });
        case 422:
          // Permanent rejection (capability drift / locked field / validation):
          // revert the optimistic write to the pre-edit snapshot so the local
          // DB doesn't keep a value the server refused, refresh caps, and keep
          // the row as a visible rejection until the user dismisses it.
          await binding.runFenced(bindingToken, () async {
            await _revertToSnapshot(row);
            await _markRejected(row.uuidId, _rejectionReasonFrom(e));
          });
          ref.invalidate(appInfoProvider);
        case 413:
          // The body is over a size cap (the server's, or one in front of
          // it): sending the same edit again would be refused again.
          // Rejected like a 422, so it is not sent again and later edits of
          // the track do not merge into it.
          await binding.runFenced(bindingToken, () async {
            await _revertToSnapshot(row);
            await _markRejected(row.uuidId, editTooLargeRejectionReason);
          });
        case _ when waits:
          // The server refused (`retryable: false`) for a state of its own
          // its admin can put right (a file or folder it may not read): the
          // person's edit is kept and stays pending, with the server's
          // sentence shown while it waits. The next flush sends it again.
          await binding.runFenced(
            bindingToken,
            () =>
                (db.update(db.pendingEdits)
                      ..where((t) => t.uuidId.equals(row.uuidId))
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

  /// True when the server already holds exactly the values this batch wrote —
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
      dto = await api.getTrack(row.uuidId);
    } on ServerInstanceChangedException {
      rethrow;
    } catch (_) {
      return false;
    }
    final edited = row.storedValues;
    // An empty batch (the "re-tag master from current DB values" flow with no
    // field edits) has no field to verify equality against, so it can never
    // be soundly self-resolved — always fall through to the conflict path.
    if (edited.isEmpty) return false;
    // A master-file edit the server refused while it waited: equal database
    // values do not show the file was written, so the person resolves it.
    if (_parseMode(row.writeMode) == EditWriteMode.dbAndMaster &&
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
      final localRevision = await _localRevision(row.uuidId);
      final carryForward =
          localRevision == row.baseRevision &&
          await _audioAndArtUnchanged(row.uuidId, dto);
      await db.recordOwnEditRevision(
        row.uuidId,
        dto.revision,
        currentAsOf: carryForward ? row.baseRevision : null,
      );
      await _delete(row.uuidId);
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

  /// Revert a track's optimistic write back to the pre-edit snapshot captured
  /// at the first edit of the batch — but only the fields this batch touched,
  /// and only where the current local value is still the batch's optimistic
  /// value. If something newer overwrote a field (a `/changes` pull upserting
  /// server truth while the row sat pending), that value is at/below the
  /// watermark and would never be re-sent, so blindly resurrecting the stale
  /// snapshot over it is unrepairable — leave it in place instead. Pure DB
  /// work — the caller decides whether the shared mutex is held.
  Future<void> _revertToSnapshot(PendingEdit row) async {
    final snapshotJson = row.originalValuesJson;
    if (snapshotJson == null) return;
    final snapshot = (jsonDecode(snapshotJson) as Map).cast<String, Object?>();
    final edited = row.storedValues;
    final current = await db.readEditableColumns(row.uuidId);
    if (current.isEmpty) return; // track row already gone locally
    final revert = <String, Object?>{
      for (final entry in edited.entries)
        if (current[entry.key] == entry.value) entry.key: snapshot[entry.key],
    };
    if (revert.isEmpty) return;
    await db.applyOptimisticTrackEdit(row.uuidId, revert);
  }

  /// "Keep my edit": rebase onto the server's current revision and re-queue.
  Future<void> resolveKeepMine(String uuidId) async {
    final token = await _captureToken();
    // Held under the shared mutex so this read-modify-write can't race a
    // concurrent enqueue() reading stale (pre-rebase) row state.
    final rebased = await mutex.run(
      () => binding.runFenced(token, () async {
        final row =
            await (db.select(db.pendingEdits)
                  ..where((t) => t.uuidId.equals(uuidId))
                  ..where((t) => t.status.equals(PendingEditStatus.conflicted)))
                .getSingleOrNull();
        if (row == null) return false;
        await (db.update(
          db.pendingEdits,
        )..where((t) => t.uuidId.equals(uuidId))).write(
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
  Future<void> resolveTakeServer(String uuidId) async {
    // Held under the shared mutex so this marker write can't race a
    // concurrent enqueue() reading the pre-marker row state — otherwise a
    // fresh edit could coalesce onto the just-discarded batch before this
    // write lands, silently undoing the "take server" choice.
    final token = await _captureToken();
    // Only an unresolved conflict (or an earlier take-server marker) is
    // resolved: a row a tombstone already rejected keeps its rejection.
    final marked = await mutex.run(
      () => binding.runFenced(
        token,
        () =>
            (db.update(db.pendingEdits)
                  ..where((t) => t.uuidId.equals(uuidId))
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
                ),
      ),
    );
    if (marked == 0) return;
    await _refetchTakeServer(uuidId);
  }

  /// Refetch server truth for a take-server marker; the row is deleted only
  /// when the refetch actually ran (refreshTrack returns false when offline,
  /// when a sync is in flight, or on failure — the marker then survives for
  /// the next retry).
  Future<void> _refetchTakeServer(
    String uuidId, {
    bool rebuildParentFts = true,
  }) async {
    // The reap is fenced by the binding the refetch started under; a reset
    // in between makes it a no-op (swallowed: nothing left to reap).
    final token = (await binding.current())?.localBindingId;
    if (token == null) return;
    final refreshed = await ref
        .read(trackSyncProvider.notifier)
        .refreshTrack(uuidId, rebuildParentFts: rebuildParentFts);
    if (!refreshed) return;
    // Reap under the shared mutex, and only while the row is still a marker:
    // a re-edit queued behind the refetch replaces the row with a fresh
    // pending batch that must survive (deleting it would silently discard a
    // save the user was already told succeeded).
    try {
      await mutex.run(
        () => binding.runFenced(
          token,
          () =>
              (db.delete(db.pendingEdits)
                    ..where((t) => t.uuidId.equals(uuidId))
                    ..where(
                      (t) => t.status.equals(PendingEditStatus.takeServer),
                    ))
                  .go(),
        ),
      );
    } on BindingFencedException {
      // Reset (or re-bind) since the refetch started: leave the new store be.
    }
  }

  /// Finish take-server resolutions whose refetch couldn't run when the user
  /// made them. Called after each sync completes, outside its critical
  /// section (refreshTrack re-takes the shared guards itself).
  Future<void> retryTakeServerResolutions() async {
    final rows = await (db.select(
      db.pendingEdits,
    )..where((t) => t.status.equals(PendingEditStatus.takeServer))).get();
    if (rows.isEmpty) return;
    // Defer the (small, cheap, but still redundant N times) parent-FTS
    // rebuild to once after the whole batch instead of once per row.
    for (final row in rows) {
      await _refetchTakeServer(row.uuidId, rebuildParentFts: false);
    }
    await db.rebuildParentFtsIndexes();
  }

  /// Mark a permanently rejected edit: the optimistic write is already
  /// reverted, the row stays visible (banner + sheet) with a short reason
  /// until the user dismisses it. Rejected rows are never re-flushed
  /// ([flushLocked] selects only `pending`).
  Future<void> _markRejected(String uuidId, String reason) async {
    await (db.update(
      db.pendingEdits,
    )..where((t) => t.uuidId.equals(uuidId))).write(
      PendingEditsCompanion(
        status: const Value(PendingEditStatus.rejected),
        rejectionReason: Value(reason),
        serverRevision: const Value(null),
      ),
    );
    developer.log('edit rejected: $uuidId — $reason', name: 'EditOutbox');
  }

  /// A short human-readable reason from the server's error body (the string
  /// `detail` FastAPI sends for domain rejections like an empty-track edit);
  /// generic fallback for shapes we can't parse (pydantic's list detail).
  String _rejectionReasonFrom(ApiException e) {
    if (e.errorCode == 'name_in_use') {
      // Never detailMessage here: on a map it falls back to the error code.
      for (final key in const ['message', 'msg']) {
        final value = e.details?[key];
        if (value is String && value.isNotEmpty) return value;
      }
      return 'Another track in your library already has this file name.';
    }
    final detail = e.hasStringDetail ? e.detailMessage : null;
    if (detail != null) return detail;
    return 'Rejected by the server (invalid or locked field)';
  }

  /// Dismiss a rejected edit from the banner/sheet.
  Future<void> dismissRejected(String uuidId) async {
    final token = await _captureToken();
    // Under the outbox lock and only while the row is still `rejected`: a
    // save made since the sheet opened turned it into a fresh pending batch,
    // which a stale Dismiss must not delete.
    await mutex.run(
      () => binding.runFenced(
        token,
        () =>
            (db.delete(db.pendingEdits)
                  ..where((t) => t.uuidId.equals(uuidId))
                  ..where((t) => t.status.equals(PendingEditStatus.rejected)))
                .go(),
      ),
    );
  }

  Stream<List<PendingEdit>> watchConflicts() {
    return (db.select(
      db.pendingEdits,
    )..where((t) => t.status.equals(PendingEditStatus.conflicted))).watch();
  }

  Stream<List<PendingEdit>> watchRejected() {
    return (db.select(
      db.pendingEdits,
    )..where((t) => t.status.equals(PendingEditStatus.rejected))).watch();
  }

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

  Future<void> _delete(String uuidId) =>
      (db.delete(db.pendingEdits)..where((t) => t.uuidId.equals(uuidId))).go();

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
