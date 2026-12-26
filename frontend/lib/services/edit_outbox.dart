import 'dart:async';
import 'dart:developer' as developer;

import 'package:collection/collection.dart';
import 'package:drift/drift.dart' show OrderingTerm, SimpleSelectStatement;
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/count_text.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/models/pending_edit_display.dart';
import 'package:frontend/models/tag_match_key.dart';
import 'package:frontend/models/track_names.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/activity/unchanged_files_toast.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/batch_edit_follower.dart';
import 'package:frontend/services/batch_edit_sender.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/edit_refusals.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/local_resettable.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:riverpod/riverpod.dart';
import 'package:uuid/uuid.dart';

/// What a Get info save needs before it may be submitted.
enum EditSavePlan { noChanges, confirmMasterWrite, ready }

/// Where an edit stands once it was tried.
enum EditStanding {
  /// The server has it.
  saved,

  /// The server took it and saves it in the background; a batch only.
  saving,

  /// It is sent once the app is connected to the server again.
  waiting,

  /// It is sent later although the app is connected: an older edit needs an
  /// answer first, or the server could not take it now.
  held,

  /// The server has a newer version of what it changes, or refused it. It is
  /// listed with the edits that need an answer.
  unresolved,
}

/// What one turn of sending the edits of single tracks did.
enum _FlushStep {
  /// One edit was tried, and another one waits.
  triedOne,

  /// There is nothing more to send now.
  done,

  /// Nothing further may be sent on this connection.
  stopped,
}

/// The outbox for metadata edits, in the order they were made. An edit shows in
/// the local DB at once and queues here. A new edit of a track joins the one
/// that waits for it and was never sent, unless a batch (one edit of every
/// track of an album or an artist) with the track was queued since; else it has
/// a row of its own. The rows of single tracks flush via PATCH, online or on
/// reconnect. A [BatchEditSender] sends the batches, and a [BatchEditFollower]
/// asks about those the server saves in the background. An edit waits behind
/// each earlier open one of the same track. One that moves a track also waits
/// behind an earlier batch for the album or artist it moves it to, and the new
/// name of an artist behind the earlier edits that moved a track away from
/// them.
///
/// What the person does is written at once, in one transaction. Only a request
/// that sends an edit or reads changes takes a turn on [mutex].
///
/// Every state write is fenced by the session binding: a
/// user-initiated write captures `local_binding_id` when it starts, a flush
/// uses the token of the verified connection it was sent on, and the write
/// runs in a transaction that asserts the binding row still carries it. An
/// answer or edit that outlives a reset (or a re-bind) changes nothing.
///
/// Every flush response is checked against the bound server instance
/// (through the bound API client): nothing of a response from another instance
/// is applied to its row, which stays marked as sent. The flush stops, and the
/// different-server flow runs.
class EditOutbox implements LossReporter {
  EditOutbox({
    required this.db,
    required this.api,
    required this.mutex,
    required this.ref,
    ServerBindingRepository? binding,
    this.timer = Timer.new,
  }) : binding = binding ?? ServerBindingRepository(db);

  final AppDatabase db;
  final TracksApi api;
  final AsyncMutex mutex;
  final Ref ref;
  final ServerBindingRepository binding;
  final Timer Function(Duration, void Function()) timer;

  late final BatchEditSender _batches = BatchEditSender(
    db: db,
    api: api,
    mutex: mutex,
    binding: binding,
    ref: ref,
    sendTrackEdits: _flushTrackEdits,
    onSaving: () => _follower.wake(),
    onFilesSaved: (batchId, saved) => _follower.followFiles(batchId, saved),
  );

  late final BatchEditFollower _follower = BatchEditFollower(
    sender: _batches,
    onVerifiedConnection: _onVerifiedConnection,
    onOutOfTheWay: () => unawaited(flush()),
    timer: timer,
  );

  /// The current binding token, captured when a user-initiated write starts. No
  /// binding row: refused.
  Future<String> _captureToken() async {
    final token = (await binding.current())?.localBindingId;
    if (token == null) throw BindingFencedException('<no binding>');
    return token;
  }

  /// Unresolved edits a reset would discard, by the same definition as the
  /// pending-edits surface (pending + conflicted + rejected: a rejected edit
  /// still holds the user's values).
  @override
  Future<List<String>> pendingLosses() async {
    final counts = await db.pendingEditCounts();
    final n = counts.pending + counts.conflicted + counts.rejected;
    if (n == 0) return const [];
    return [countText(n, '1 unsent metadata edit', 'unsent metadata edits')];
  }

  /// What a Get info save must do first. A DB-only save with no edited
  /// field is a no-op. An edit that [enqueue] joins with another one, or that
  /// answers a conflict, takes over the wish to change the file, so the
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
    return switch (await db.writeModeOfSave(uuidId, edit, requested)) {
      EditWriteMode.dbAndMaster => EditSavePlan.confirmMasterWrite,
      EditWriteMode.dbOnly => EditSavePlan.ready,
    };
  }

  /// A queued `db_and_master` edit of the track, alone or in a batch (Get info
  /// reopens with the master-write toggle on, so re-saving keeps escalating).
  Future<bool> hasPendingMasterWrite(String uuidId) async =>
      await db.pendingWriteMode(uuidId) == EditWriteMode.dbAndMaster.wire;

  /// [hasPendingMasterWrite], live.
  Stream<bool> watchPendingMasterWrite(String uuidId) => db
      .watchPendingEditCounts()
      .asyncMap((_) => hasPendingMasterWrite(uuidId))
      .distinct();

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

  /// Shows [edit] on the track and queues it ([AppDatabase.saveTrackEdit]).
  /// [baseRevision] is the revision of the track that the edit was made on; the
  /// server answers a null one as a conflict. [seenTags] are the tags it had
  /// when the person started to edit them.
  Future<void> enqueue({
    required String uuidId,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
    required int? baseRevision,
    Map<String, Object?>? seenTags,
  }) async {
    // An empty edit is still queued when it escalates to a master-file write
    // (re-tag the file from current DB values); a DB-only one is a no-op.
    if (edit.isEmpty && writeMode == EditWriteMode.dbOnly) return;
    await binding.runFenced(
      await _captureToken(),
      () => db.saveTrackEdit(
        uuidId,
        edit,
        writeMode: writeMode,
        baseRevision: baseRevision,
        now: ref.read(clockProvider).nowUtcMs(),
      ),
    );
    _batches.releaseAll();
  }

  /// Applies [edit] at once to every one of [tracks], which are those this
  /// device lists under [target], and to those that the person's own edits
  /// moved there since the last sync, and queues it as one batch. Returns the
  /// new batch's id, or null when nothing was queued: the edit changes nothing,
  /// or this device has none of the tracks any more.
  Future<String?> enqueueBatch({
    required CollectionScope target,
    required List<BatchEditTrack> tracks,
    required MetadataEdit edit,
    required EditWriteMode writeMode,
    Map<String, Map<String, Object?>> seenTags = const {},
  }) async {
    if (edit.isEmpty && writeMode == EditWriteMode.dbOnly) return null;
    final listed = {for (final track in tracks) track.uuidId};
    return _queueBatch((batchId) async {
      final moved = await db.tracksMovedInto(
        target,
        syncedTo: await SyncCursorStore(db).read(SyncStream.catalog),
      );
      return BatchFieldsEdit(
        batchId: batchId,
        target: target,
        tracks: [
          ...tracks,
          for (final track in moved)
            if (!listed.contains(track.uuidId)) track,
        ],
        values: edit.toPayload(),
        writeMode: writeMode,
      );
    });
  }

  /// Gives [artist] the name [newName] at once, on every track that has the old
  /// one as Artist or Album artist, also under an artist of another name, and
  /// queues that as one batch. [mergeWith] is the artist who has the name
  /// already, when the person agreed to merge the two. If it belongs to any
  /// other artist by the time it is to be sent, the edit asks them first.
  /// [seenRevisions] are those the edit started from, by track.
  /// Returns what [enqueueBatch] does; null for a blank name too.
  Future<String?> enqueueArtistRename(
    ArtistScope artist,
    String newName, {
    required ArtistScope? mergeWith,
    required EditWriteMode writeMode,
    Map<String, int?> seenRevisions = const {},
    Map<String, Map<String, Object?>> seenTags = const {},
  }) async {
    final name = savedName(newName);
    if (name == null) return null;
    return _queueBatch(
      (batchId) async => ArtistRename(
        batchId: batchId,
        target: artist,
        newName: name,
        mergeWith: mergeWith,
        tracks: [
          for (final track in await db.tracksNamingArtist(artist.artistId))
            track.asSeen(seenRevisions),
        ],
        writeMode: writeMode,
      ),
    );
  }

  /// Queues the batch [make] gives for a new id; null when there is no track.
  Future<String?> _queueBatch(
    Future<BatchEdit> Function(String batchId) make,
  ) async {
    final token = await _captureToken();
    final batchId = const Uuid().v4();
    final now = ref.read(clockProvider).nowUtcMs();
    final queued = await binding.runFenced(
      token,
      () async => db.queueBatchEdit(await make(batchId), now: now),
    );
    if (!queued) return null;
    _batches.releaseAll();
    return batchId;
  }

  /// [AppDatabase.closeAnsweredMerges], once a sync has written the server's
  /// changes.
  Future<void> closeAnsweredMerges() => throw UnimplementedError();

  /// Sends what waits: the pending rows of single tracks under the shared
  /// mutex, so a `/changes` pull never reads the server while one of them is
  /// being saved there, then the batches outside it. Ends when all of it was
  /// tried.
  Future<void> flush() => _onVerifiedConnection((token) async {
    if (await _flushTrackEdits(token)) await _batches.send(token);
  });

  /// Tries to send what waits, and tells where the newest edit of the track
  /// [uuidId] stands as soon as it no longer waits, or once all was tried:
  /// batches it is not behind can take minutes more. Where the server could not
  /// be verified, which can last, the edit is said to wait.
  Future<EditStanding> sendTrackEdit(String uuidId) => _sendAndWatch(
    db.select(db.pendingEdits)
      ..where((t) => t.uuidId.equals(uuidId))
      ..orderBy([(t) => OrderingTerm.desc(t.id)])
      ..limit(1),
  );

  /// [sendTrackEdit] for the batch [batchId].
  Future<EditStanding> sendBatch(String batchId) =>
      _sendAndWatch(_batchEntry(batchId));

  SimpleSelectStatement<$PendingEditsTable, PendingEdit> _batchEntry(
    String batchId,
  ) => db.select(db.pendingEdits)..where((t) => t.batchId.equals(batchId));

  /// What a person reads of the batch [batchId] that is unresolved: why the
  /// server refused it, what it asks, or which tracks changed there. Null once
  /// the batch is gone.
  Future<String?> unresolvedSentence(String batchId) async {
    final entry = await _batchEntry(batchId).getSingleOrNull();
    if (entry == null || entry.rejectionReason != null) {
      return entry?.rejectionReason;
    }
    final titles = await db.titlesInConflict(entry.id);
    return changedTracksSentence([...titles.map(trackTitleOrUnknown)]);
  }

  /// [entry] gives the edit, or nothing once the server has it.
  Future<EditStanding> _sendAndWatch(
    SimpleSelectStatement<$PendingEditsTable, PendingEdit> entry,
  ) async {
    if (!ref.mounted) return EditStanding.waiting;
    final sending = flush();
    await ref.read(serverBindingGateProvider).verdictSettled();
    if (!_isConnected) {
      unawaited(sending);
      return EditStanding.waiting;
    }
    final settled = Completer<EditStanding>();
    final watch = entry.watchSingleOrNull().map(_standingOf).listen((now) {
      final isOpen = now == EditStanding.waiting || now == EditStanding.held;
      if (!isOpen && !settled.isCompleted) settled.complete(now);
    });
    try {
      return await Future.any([
        settled.future,
        sending.then((_) async => _standingOf(await entry.getSingleOrNull())),
      ]);
    } finally {
      unawaited(watch.cancel());
    }
  }

  EditStanding _standingOf(PendingEdit? entry) => switch (entry?.status) {
    null => EditStanding.saved,
    PendingEditStatus.pending when _isConnected => EditStanding.held,
    PendingEditStatus.pending => EditStanding.waiting,
    PendingEditStatus.sent => EditStanding.saving,
    _ => EditStanding.unresolved,
  };

  bool get _isConnected =>
      ref.mounted &&
      !ref.read(offlineModeProvider) &&
      ref.read(serverBindingGateProvider).isVerifiedNow;

  /// Whether anything further may be sent.
  Future<bool> _flushTrackEdits(String token) async =>
      await flushTrackEditsThen(token, () async => true) ?? false;

  /// Sends the queued batches and asks about those the server saves in the
  /// background. Must not be called with the mutex held.
  Future<void> sendBatches() => _onVerifiedConnection(
    (token) => Future.wait([_follower.ask(), _batches.send(token)]),
  );

  /// No question about a batch is asked any more.
  Future<void> dispose() => _follower.quiesce();

  /// Sends the edit [entryId], which waits with the server's sentence, again
  /// now. A batch is otherwise not sent again until the next start of the app
  /// or the next edit; the edit of a single track goes with every flush.
  Future<void> retry(int entryId) {
    _batches.release(entryId);
    return flush();
  }

  /// Waits for a verified connection first WITHOUT holding the edit mutex, so
  /// a blocked server can't freeze a sync. Does nothing offline.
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

  /// Sends the rows of single tracks, never a batch, and then runs [then] with
  /// the mutex held since it found no other row to send. It holds the mutex for
  /// one row at a time, so a sync that waits gets its turn in between. Must not
  /// be called with the mutex held. Every write a response causes is fenced by
  /// [bindingToken], the verified connection's binding token. Returns null,
  /// without [then], when the gate no longer carries that token (a
  /// different-server report, a new connection or a sign-out): the caller must
  /// send nothing further. The person is told once, for all the rows together,
  /// of the files they wanted changed that the server leaves as they are.
  Future<T?> flushTrackEditsThen<T extends Object>(
    String bindingToken,
    Future<T> Function() then,
  ) async {
    final tried = <int>{};
    final unchangedFiles = <String>{};
    try {
      while (true) {
        final (step, result) = await mutex.run(() async {
          final step = await _flushNext(bindingToken, tried, unchangedFiles);
          return (step, step == _FlushStep.done ? await then() : null);
        });
        if (step != _FlushStep.triedOne) return result;
      }
    } finally {
      if (ref.mounted) ref.read(unchangedFilesToastProvider)(unchangedFiles);
    }
  }

  /// Sends the next row that is not in [tried]. An edit behind another one of
  /// its track comes up once that one is saved. Adds the track to
  /// [unchangedFiles] when its file should have changed and never will.
  Future<_FlushStep> _flushNext(
    String bindingToken,
    Set<int> tried,
    Set<String> unchangedFiles,
  ) async {
    if (!ref.mounted) return _FlushStep.stopped;
    if (ref.read(offlineModeProvider)) return _FlushStep.done;
    // The token may predate a reset fence (the flush waited on the mutex
    // meanwhile): take the row only while the binding still carries it, so
    // edits the reset sheet said will be lost are never sent.
    final PendingEdit? row;
    try {
      row = await binding.runFenced(
        bindingToken,
        () => db.takeTrackEditToSend(tried),
      );
    } on BindingFencedException {
      return _FlushStep.done;
    }
    if (row == null) return _FlushStep.done;
    // One at a time: a different-server report, a new connection or a sign-out
    // since the token was captured must stop the flush at the first response
    // from another server instance.
    final gateState = ref.read(serverBindingGateProvider).state;
    if (gateState is! BindingVerified || gateState.token != bindingToken) {
      await _putBack(row, bindingToken);
      return _FlushStep.stopped;
    }
    tried.add(row.id);
    try {
      if (await _flushOne(row, bindingToken)) unchangedFiles.add(row.uuidId!);
    } on ServerInstanceChangedException {
      // Nothing more is sent. The edit stays marked as sent: an earlier attempt
      // of the same request can have reached the bound server.
      rethrow;
    } on NetworkException catch (e) {
      // The rest would only repeat the retries.
      developer.log('flush stopped at ${row.uuidId}: $e', name: 'EditOutbox');
      return _FlushStep.done;
    } catch (e) {
      // Leave this row pending and move on, so one stuck track can't block
      // the rest of the outbox.
      developer.log('flush skipped ${row.uuidId}: $e', name: 'EditOutbox');
    }
    return await db.nextTrackEditToSend(tried) == null
        ? _FlushStep.done
        : _FlushStep.triedOne;
  }

  /// The edit [row] was not sent after all, and waits as it did before it was
  /// taken.
  Future<void> _putBack(PendingEdit row, String bindingToken) async {
    try {
      await binding.runFenced(
        bindingToken,
        () => db.keepEditWaiting(row.id, maybeSaved: row.sent),
      );
    } on BindingFencedException {
      // A reset or a sign-out: the queue is not this flush's any more.
    }
  }

  /// Returns whether [row] is saved in the library only, though the person
  /// wanted its file changed too. An answer that does not say so is no reason
  /// to think it.
  Future<bool> _flushOne(PendingEdit row, String bindingToken) async {
    final values = row.values;
    final body = <String, dynamic>{
      ...values,
      'base_revision': row.baseRevision,
      'write_mode': row.writeMode,
    };
    try {
      final resp = await api.patchTrack(row.uuidId!, body);
      final newRevision = resp['revision'];
      await binding.runFenced(
        bindingToken,
        () => db.settleTrackEdit(
          row,
          revision: newRevision is int ? newRevision : null,
        ),
      );
      return row.writeMode == EditWriteMode.dbAndMaster.wire &&
          resp['master_written'] == false &&
          resp['master_pending'] == false;
    } on ApiException catch (e) {
      await _recordRefusal(row, e, bindingToken);
      return false;
    }
  }

  /// The server refused the edit [row] with [e]. A waiting edit keeps the
  /// sentence it waits with through an answer that settles nothing and has none
  /// of its own.
  Future<void> _recordRefusal(
    PendingEdit row,
    ApiException e,
    String bindingToken,
  ) async {
    developer.log('edit refused: ${row.uuidId}: $e', name: 'EditOutbox');
    switch (editRefusalOf(e)) {
      case EditRejected(:final reason):
        // The row stays as a visible rejection: the person saw "Saved".
        await binding.runFenced(
          bindingToken,
          () => db.rejectEdit(row.id, reason),
        );
        // What may be edited can have changed on the server.
        if (e.statusCode == 422) ref.invalidate(appInfoProvider);
      case EditInConflict():
        await _recordConflict(row, e, bindingToken);
      case EditWaits(:final sentence?):
        // It may be saved all the same: the client sends a request again whose
        // answer was lost, and this can be the answer to the second one.
        await binding.runFenced(
          bindingToken,
          () =>
              db.keepEditWaiting(row.id, maybeSaved: true, sentence: sentence),
        );
      case EditWaits() || EditWouldMerge():
        break; // no edit of one track merges artists
    }
  }

  /// The server has another version of the track than [row] was sent on. When
  /// that has every value of the edit, it is the edit's own, whose answer was
  /// lost (our transport's retry can cause this), or one like it: the row is
  /// settled. Else the row is in conflict, and the version read here is stored,
  /// so the person sees what they are asked about. Throws when the server
  /// cannot be asked now: the row then stays as it was sent.
  Future<void> _recordConflict(
    PendingEdit row,
    ApiException refusal,
    String bindingToken,
  ) async {
    ClientTrackDto? read;
    try {
      read = await api.getTrack(row.uuidId!);
    } on ApiException catch (e) {
      if (editRefusalOf(e) is EditWaits) rethrow;
    }
    final server = read;
    // A master-file edit the server refused while it waited: equal database
    // values do not show the file was written, so the person resolves it.
    final mayBeUnwritten =
        EditWriteMode.fromWire(row.writeMode) == EditWriteMode.dbAndMaster &&
        row.rejectionReason != null;
    if (server != null && !mayBeUnwritten && row.isSavedIn(server)) {
      await binding.runFenced(
        bindingToken,
        () => db.settleSavedTrackEdit(row, server),
      );
      developer.log(
        '409 was our own applied edit — resolved: ${row.uuidId}',
        name: 'EditOutbox',
      );
      return;
    }
    final sync = ref.read(trackSyncProvider.notifier);
    await binding.runFenced(bindingToken, () async {
      // In conflict first: the stored version must not be taken for one the
      // edit made while it still counts as under way.
      await db.setTrackEditInConflict(
        row.id,
        server?.revision ?? _serverRevisionFrom(refusal),
      );
      if (server != null) await sync.storeTrack(bindingToken, server);
    });
  }

  /// "Keep my edit": rebase onto the server's current revision and re-queue, a
  /// batch as a whole. A merge that a rename asks about is agreed to with it.
  Future<void> resolveKeepMine(int entryId) async {
    final token = await _captureToken();
    final rebased = await binding.runFenced(
      token,
      () => db.rebaseEdit(entryId),
    );
    if (rebased) await flush();
  }

  /// "Take server version": discard the local edit and land on *current*
  /// server truth via the authoritative refetch of each track in conflict. A
  /// plain pull can't be trusted here: a prior `/changes` may already have
  /// advanced the watermark past the conflicting revision.
  ///
  /// The row is marked `take_server` FIRST and deleted only after the refetch
  /// succeeds. Until then (offline, transient failure, a sync in flight) the
  /// track can keep the user's values, and a new edit of it waits behind.
  /// [retryTakeServerResolutions] finishes outstanding markers after each sync.
  Future<void> resolveTakeServer(int entryId) async {
    final token = await _captureToken();
    // Only an unresolved conflict (or an earlier take-server marker) is
    // resolved: a row a tombstone already rejected keeps its rejection.
    final isFinished = await binding.runFenced(
      token,
      () => db.markTakeServer(entryId),
    );
    if (isFinished == null) return;
    // The edits behind it are free now.
    if (isFinished || await _finishTakeServer(entryId: entryId)) await flush();
  }

  /// How many tracks are read before those of them that were read are finished:
  /// what an app that is stopped on the way asks for again.
  static const takeServerChunk = 50;

  /// Refetch server truth for the tracks of every take-server marker, or of
  /// [entryId]'s. A marker is deleted only when each refetch actually ran
  /// (refreshTrack returns false when offline, when a sync is in flight, or on
  /// failure); it survives with the tracks that are left. The tracks of a chunk
  /// are finished together with the search entries of their artists and albums,
  /// so an app that is stopped leaves none that the search does not find.
  /// Returns whether a marker was finished. One run at a time: `refreshTrack`
  /// does not read beside another.
  Future<bool> _finishTakeServer({int? entryId}) =>
      _takingServer.run(() => _readAndFinishTakeServer(entryId));

  final _takingServer = AsyncMutex();

  Future<bool> _readAndFinishTakeServer(int? entryId) async {
    final open = await db.tracksToTakeFromServer(entryId: entryId);
    // The reap is fenced by the binding the refetches started under; a reset
    // in between makes it a no-op (swallowed: nothing left to reap).
    final token = (await binding.current())?.localBindingId;
    if (open.isEmpty || token == null) return false;
    final uuids = {for (final track in open) track.uuidId};
    var finished = false;
    try {
      for (final chunk in uuids.slices(takeServerChunk)) {
        final read = <String>{};
        for (final uuid in chunk) {
          if (!ref.mounted) break;
          final isRefreshed = await ref
              .read(trackSyncProvider.notifier)
              .refreshTrack(uuid, rebuildParentFts: false);
          if (isRefreshed) read.add(uuid);
        }
        if (read.isEmpty) continue;
        final entries = open
            .where((track) => read.contains(track.uuidId))
            .groupSetsBy((track) => track.entryId);
        await binding.runFenced(token, () async {
          for (final MapEntry(key: entryId, value: tracks) in entries.entries) {
            final gone = await db.finishTakeServer(entryId, {
              for (final track in tracks) track.uuidId,
            });
            finished = finished || gone;
          }
          // Always, for a run that was stopped can have stored a track of this
          // chunk already: this one then finds nothing new in it.
          await db.rebuildParentFtsIndexes();
        });
      }
    } on BindingFencedException {
      // Reset (or re-bind) since the refetches started: leave the new store be.
    }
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

  /// Dismiss a rejected edit from the banner/sheet.
  Future<void> dismissRejected(int entryId) async {
    final token = await _captureToken();
    // Only while the row is still `rejected`: a sheet can stay open while its
    // entry goes.
    await binding.runFenced(token, () async {
      final row = await (db.select(
        db.pendingEdits,
      )..where((t) => t.id.equals(entryId))).getSingleOrNull();
      if (row?.status != PendingEditStatus.rejected) return;
      await db.deleteEdit(entryId);
    });
  }

  Stream<List<PendingEdit>> watchConflicts() =>
      _watchThoseIn(PendingEditStatus.conflicted);

  Stream<List<PendingEdit>> watchRejected() =>
      _watchThoseIn(PendingEditStatus.rejected);

  Stream<List<PendingEdit>> _watchThoseIn(String status) => (db.select(
    db.pendingEdits,
  )..where((t) => t.status.equals(status))).watch();

  int? _serverRevisionFrom(ApiException e) {
    final rev = e.details?['current_revision'];
    return rev is int ? rev : null;
  }
}

final editOutboxProvider = Provider<EditOutbox>((ref) {
  final outbox = EditOutbox(
    db: ref.read(databaseProvider),
    api: ref.read(tracksApiProvider),
    mutex: ref.read(editSyncMutexProvider),
    ref: ref,
    binding: ref.read(serverBindingRepositoryProvider),
  );
  ref.onDispose(outbox.dispose);
  return outbox;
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
  return ref
      .watch(databaseProvider)
      .watchEditSentences(PendingEditStatus.pending);
});

/// What the edits in conflict ask the person, each question once. One that met
/// newer versions on the server has none.
final editQuestionsProvider = StreamProvider<List<String>>(
  (ref) => ref
      .watch(databaseProvider)
      .watchEditSentences(PendingEditStatus.conflicted),
);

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
  (ref) => ref.watch(databaseProvider).watchSentBatches(),
);
