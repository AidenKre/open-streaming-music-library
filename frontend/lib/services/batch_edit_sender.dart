import 'dart:async';
import 'dart:developer' as developer;

import 'package:collection/collection.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/batch_edit_dtos.dart';
import 'package:frontend/models/dto/client_track_dto.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/edit_refusals.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:riverpod/riverpod.dart';

/// The deletion of a listed track has begun on the server.
const _trackPendingDeletion = 'track_pending_deletion';

/// What became of a batch the server refused.
enum RefusedBatch {
  /// It stays in the queue, and in the way of the edits behind it.
  waits,

  /// It can be sent again at once: on newer versions of its tracks, without
  /// those that were deleted, or because the server has forgotten it.
  goesAgain,

  /// It is rejected, and the edits behind it may go.
  rejected,
}

/// Sends the edit outbox's batches, one at a time, in the order they were
/// made.
///
/// A batch that writes files can take minutes, so its request runs outside the
/// edit mutex: edits and the library sync go on meanwhile. Only taking a batch
/// from the queue and recording its answer hold the mutex. Every write is
/// fenced by the binding token, like the outbox's own.
class BatchEditSender {
  BatchEditSender({
    required this.db,
    required this.api,
    required this.mutex,
    required this.binding,
    required this.ref,
    required this.sendTrackEdits,
    required this.onSaving,
    required this.onFilesSaved,
    required this.onWaitOver,
    required this.timer,
  });

  final AppDatabase db;
  final TracksApi api;
  final AsyncMutex mutex;
  final ServerBindingRepository binding;
  final Ref ref;

  /// Sends the edits of single tracks that wait for nothing; false when
  /// nothing further may be sent. Takes the mutex itself, for one edit at a
  /// time.
  final Future<bool> Function(String bindingToken) sendTrackEdits;

  /// The server took a batch and saves it in the background.
  final void Function() onSaving;

  /// A batch that was to change files is saved, as [saved] tells.
  final void Function(String batchId, BatchEditSaved saved) onFilesSaved;

  /// The wait after a batch that could not be saved is over, and what waits
  /// may be sent again.
  final void Function() onWaitOver;

  final Timer Function(Duration, void Function()) timer;

  final _backoff = BackoffSchedule();
  Timer? _retry;
  bool _closed = false;

  /// The entries the server refused for a state of its own, such as a full
  /// disk. They are not sent until something released them.
  final _held = <int>{};

  final _passes = AsyncMutex();
  Future<void>? _nextPass;
  late String _token;

  /// The person asked for entry [entryId] again.
  void release(int entryId) => _held.remove(entryId);

  /// The person edited again.
  void releaseAll() => _held.clear();

  /// Nothing is sent again by itself any more.
  void close() {
    _closed = true;
    _retry?.cancel();
  }

  /// Sends again once the backoff, and at least [asked], has passed; a wait
  /// that already runs stays as it is.
  void _sendAgainLater([Duration? asked]) {
    if (_closed || !ref.mounted || (_retry?.isActive ?? false)) return;
    _retry = timer(_backoff.nextDelay(retryAfter: asked), onWaitOver);
  }

  /// [_sendAgainLater] when the reason of [e] passes by itself.
  void _sendAgainAfter(ApiException e) {
    if (e.passesByItself) _sendAgainLater(e.retryAfter);
  }

  /// A 5xx that is not the server's own answer says nothing about the
  /// request.
  bool _isAnswered(ApiException e) => e.statusCode < 500 || e.errorCode != null;

  /// [_sendAgainLater] after a sync that did not read the library, unless what
  /// failed it stays, as with a restored server: then the batch goes with the
  /// next sync that works.
  void _sendAgainAfterSync() {
    if (!ref.mounted) return;
    switch (ref.read(trackSyncProvider.notifier).lastFailure) {
      case null || NetworkException():
      case ApiException(passesByItself: true):
        _sendAgainLater();
    }
  }

  /// Sends every batch that may go, each once; one that lost deleted tracks
  /// goes again. A call during a pass runs another one after it, since what may
  /// go can have changed. A pass that gets to its end syncs when a saved edit,
  /// of a batch or of single tracks, can have moved tracks that this device has
  /// not read back, unless a sync of the pass has failed. A
  /// [ServerInstanceChangedException] is the caller's to report.
  Future<void> send(String bindingToken) {
    _token = bindingToken;
    return _nextPass ??= _passes.run(() {
      _nextPass = null;
      return _pass(_token);
    });
  }

  Future<void> _pass(String token) async {
    final tried = <int>{};
    final syncedFor = <int>{};
    var canSync = true;
    try {
      while (true) {
        final next = await mutex.run(() async {
          if (!mayAsk(token)) return null;
          return binding.runFenced(
            token,
            () async => db.takeBatchToSend(
              leavingOut: {..._held, ...tried},
              syncedTo: await SyncCursorStore(db).read(SyncStream.catalog),
              syncedFor: syncedFor,
            ),
          );
        });
        switch (next) {
          case null:
            if (canSync) await _readSavedMoves();
            return;
          case OutdatedBatch(:final entryId):
            canSync = canSync && await _sync();
            if (!canSync) _sendAgainAfterSync();
            (canSync ? syncedFor : tried).add(entryId);
            continue;
          case EmptiedBatch():
            break;
          case UnagreedMerge():
            continue; // the edits behind it wait for the answer too
          case ReadyBatch(:final entryId):
            tried.add(entryId);
            if (await _send(next, token) == RefusedBatch.goesAgain) {
              tried.remove(entryId);
            }
        }
        if (!mayAsk(token) || !await sendTrackEdits(token)) return;
      }
    } on ServerInstanceChangedException {
      rethrow;
    } on NetworkException catch (e) {
      // The server is unreachable or takes too long; the batch keeps its
      // request for the next pass.
      developer.log('batches wait: $e', name: 'BatchEditSender');
      _sendAgainLater();
    } on BindingFencedException {
      // A reset or a new sign-in: nothing here is this queue's any more.
    } catch (e) {
      // Callers do not wait for a pass; the queue is still as it was stored.
      developer.log('batches stopped: $e', name: 'BatchEditSender');
    }
  }

  /// Reads what changed on the server; false when it did not. Must not be
  /// called with the mutex held.
  Future<bool> _sync() async =>
      ref.mounted &&
      await ref.read(trackSyncProvider.notifier).syncFreshBetweenBatches();

  /// Syncs once while the new places of moved tracks are unread; after a sync
  /// that fails, the next pass asks again.
  Future<void> _readSavedMoves() async {
    final syncedTo = await SyncCursorStore(db).read(SyncStream.catalog);
    if (await db.hasUnreadMove(syncedTo: syncedTo)) await _sync();
  }

  /// Whether the server may be asked anything on the connection of [token] now.
  bool mayAsk(String token) {
    if (!ref.mounted || ref.read(offlineModeProvider)) return false;
    final gate = ref.read(serverBindingGateProvider).state;
    return gate is BindingVerified && gate.token == token;
  }

  /// Null when the batch is saved.
  Future<RefusedBatch?> _send(ReadyBatch next, String token) async {
    try {
      return await _sendAndRecord(next, token);
    } on ServerInstanceChangedException {
      rethrow;
    } on NetworkException {
      rethrow;
    } on BindingFencedException {
      rethrow;
    } on ApiException catch (e) {
      // The newer versions of the tracks in conflict were not given.
      _sendAgainAfter(e);
      return RefusedBatch.waits;
    } catch (e) {
      // Such as an answer this app cannot read. One batch must not hold up the
      // others, and this one is asked about again by the next pass.
      developer.log(
        'batch ${next.batch.batchId} skipped: $e',
        name: 'BatchEditSender',
      );
      return RefusedBatch.waits;
    }
  }

  Future<RefusedBatch?> _sendAndRecord(ReadyBatch next, String token) async {
    final batch = next.batch;
    try {
      switch (await api.batchEdit(batch)) {
        case BatchEditRunning():
          await _record(token, () => db.keepBatchSent(next.entryId));
          onSaving();
          return RefusedBatch.waits;
        case final BatchEditSaved saved:
          await recordSaved(next.entryId, saved, token);
          if (batch.writeMode == EditWriteMode.dbAndMaster) {
            onFilesSaved(batch.batchId, saved);
          }
          return null;
      }
    } on ServerInstanceChangedException {
      // Not delivered to the bound server.
      await _record(
        token,
        () => db.keepEditWaiting(next.entryId, maybeSaved: next.sentBefore),
      );
      rethrow;
    } on ApiException catch (e) {
      return recordRefusal(
        (
          entryId: next.entryId,
          batchId: batch.batchId,
          target: batch.target,
          writeMode: batch.writeMode,
        ),
        e,
        token,
        maybeSaved: next.sentBefore || !_isAnswered(e),
      );
    }
  }

  Future<void> _record(String token, Future<void> Function() write) =>
      mutex.run(() => binding.runFenced(token, write));

  /// The server saved the batch [entryId].
  Future<void> recordSaved(
    int entryId,
    BatchEditSaved saved,
    String token,
  ) async {
    await _record(
      token,
      () => db.settleSavedBatch(
        entryId,
        saved.revisions,
        unwritten: saved.unwritten,
        filesLeft: saved.filesLeft,
      ),
    );
    _backoff.reset();
  }

  /// The server refused [batch] with [e]. [maybeSaved]: a request for it was
  /// sent whose outcome is not known. Throws, with nothing recorded, when this
  /// app cannot read [e] or the server does not give a track in conflict.
  Future<RefusedBatch> recordRefusal(
    SentBatch batch,
    ApiException e,
    String token, {
    required bool maybeSaved,
  }) async {
    developer.log(
      'batch ${batch.batchId} was not saved: $e',
      name: 'BatchEditSender',
    );
    final refusal = editRefusalOf(e, collection: batch.target);
    // The server looks for a saved request before it looks for the tracks, so
    // either answer says that there is none.
    final isGone = refusal is EditTargetGone;
    final isUnsaved = isGone || e.errorCode == _trackPendingDeletion;
    // Without the server's changes, a deleted track may still be listed here,
    // and another artist may still have the new name.
    final needsSync = isGone || refusal is EditWouldMerge;
    final isUpToDate = !needsSync || await _sync();
    if (isUnsaved) {
      final goesAgain = await mutex.run(
        () => binding.runFenced(
          token,
          () => db.leaveOutDeletedTracks(batch.entryId),
        ),
      );
      if (goesAgain) return RefusedBatch.goesAgain;
    }
    if (isUpToDate) {
      _sendAgainAfter(e);
    } else {
      _sendAgainAfterSync();
    }
    switch (isUpToDate ? refusal : const EditWaits(null)) {
      case EditRejected(:final reason):
        await _record(token, () => db.rejectEdit(batch.entryId, reason));
        // What may be edited can have changed on the server.
        if (e.statusCode == 422 && ref.mounted) ref.invalidate(appInfoProvider);
        return RefusedBatch.rejected;
      case EditInConflict():
        final conflicts = batchEditConflictsFromJson(e.details!);
        if (await _buildOnNewVersions(batch.entryId, conflicts.keys, token)) {
          return RefusedBatch.goesAgain;
        }
        await _record(
          token,
          () => db.setBatchInConflict(batch.entryId, conflicts),
        );
      case EditWouldMerge():
        final merge = unexpectedMergeFromJson(e.details!);
        await _record(token, () => db.askAboutMerge(batch.entryId, merge));
      case EditWaits(:final sentence):
        if (sentence != null) _held.add(batch.entryId);
        await _record(
          token,
          () => db.keepEditWaiting(
            batch.entryId,
            maybeSaved: maybeSaved && !isUnsaved,
            sentence: sentence,
          ),
        );
    }
    return isUnknownBatch(e) ? RefusedBatch.goesAgain : RefusedBatch.waits;
  }

  /// Reads the tracks [uuids] that batch [entryId] is behind on, a group at a
  /// time, up to the first group with a deleted track or a changed tag. True
  /// when there is none, and the batch goes again.
  Future<bool> _buildOnNewVersions(
    int entryId,
    Iterable<String> uuids,
    String token,
  ) async {
    final versions = <ClientTrackDto>[];
    try {
      for (final group in uuids.slices(TracksApi.lookupLimit)) {
        final found = await api.getTracks(group);
        if (found.length < group.length) return false;
        for (final version in found) {
          if (!await db.holdsTagsBefore(entryId, version)) return false;
        }
        versions.addAll(found);
      }
    } on ApiException catch (e) {
      if (editRefusalOf(e) is EditWaits) rethrow;
      return false;
    }
    final sync = ref.read(trackSyncProvider.notifier);
    return mutex.run(
      () => binding.runFenced(token, () async {
        final build = await db.buildBatchOn(entryId, versions);
        if (build == BatchBuild.built) {
          await sync.storeTracks(token, versions);
        }
        return build != BatchBuild.asks;
      }),
    );
  }
}
