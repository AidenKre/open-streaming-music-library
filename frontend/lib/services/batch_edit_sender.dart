import 'dart:developer' as developer;

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/library_scope.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/edit_refusals.dart';
import 'package:frontend/services/edit_sync_mutex.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:riverpod/riverpod.dart';

/// The server knows nothing of a batch that was asked about, as after its
/// library was restored. The batch is sent again.
const _unknownBatch = 'batch_edit_not_found';

/// The deletion of a listed track has begun on the server.
const _trackPendingDeletion = 'track_pending_deletion';

/// What became of a batch the server refused.
enum RefusedBatch {
  /// It stays in the queue, and in the way of the edits behind it.
  waits,

  /// It can be sent again at once, without the tracks that were deleted.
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
    required this.onFilesLeft,
  });

  final AppDatabase db;
  final TracksApi api;
  final AsyncMutex mutex;
  final ServerBindingRepository binding;
  final Ref ref;

  /// Sends the edits of single tracks that wait for nothing; false when
  /// nothing further may be sent. Called with the mutex held.
  final Future<bool> Function(String bindingToken) sendTrackEdits;

  /// The server took a batch and saves it in the background.
  final void Function() onSaving;

  /// The batch is saved, and files of it may still have to be written.
  final void Function(String batchId) onFilesLeft;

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

  /// Sends every batch that may go, each once; one that lost deleted tracks
  /// goes again. A call during a pass runs another one after it, since what may
  /// go can have changed. A [ServerInstanceChangedException] is the caller's to
  /// report.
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
            return;
          case OutdatedBatch(:final entryId):
            canSync = canSync && await _sync();
            (canSync ? syncedFor : tried).add(entryId);
            continue;
          case EmptiedBatch():
            break;
          case ReadyBatch(:final entryId):
            tried.add(entryId);
            switch (await _send(next, token)) {
              case RefusedBatch.waits:
                continue;
              case RefusedBatch.goesAgain:
                tried.remove(entryId);
              case RefusedBatch.rejected || null:
                break;
            }
        }
        final goOn = await mutex.run(
          () async => mayAsk(token) && await sendTrackEdits(token),
        );
        if (!goOn) return;
      }
    } on ServerInstanceChangedException {
      rethrow;
    } on NetworkException catch (e) {
      // The server is unreachable or takes too long; the batch keeps its
      // request for the next pass.
      developer.log('batches wait: $e', name: 'BatchEditSender');
    } on BindingFencedException {
      // A reset or a new sign-in: nothing here is this queue's any more.
    } catch (e) {
      // Callers do not wait for a pass; the queue is still as it was stored.
      developer.log('batches stopped: $e', name: 'BatchEditSender');
    }
  }

  /// Reads what changed on the server; false when that failed. Must not be
  /// called with the mutex held.
  Future<bool> _sync() async =>
      ref.mounted &&
      await ref.read(trackSyncProvider.notifier).syncFreshBetweenBatches();

  /// Whether the server may be asked anything on the connection of [token] now.
  bool mayAsk(String token) {
    if (!ref.mounted || ref.read(offlineModeProvider)) return false;
    final gate = ref.read(serverBindingGateProvider).state;
    return gate is BindingVerified && gate.token == token;
  }

  /// Null when the batch is saved.
  Future<RefusedBatch?> _send(ReadyBatch next, String token) async {
    final batch = next.batch;
    try {
      switch (await api.batchEdit(batch)) {
        case BatchEditRunning():
          await _record(token, () => db.keepBatchSent(next.entryId));
          onSaving();
          return RefusedBatch.waits;
        case final BatchEditSaved saved:
          await recordSaved(next.entryId, saved, token);
          if (await _mayHaveFilesLeft(batch, saved)) onFilesLeft(batch.batchId);
          return null;
      }
    } on ServerInstanceChangedException {
      // Not delivered to the bound server.
      await _record(
        token,
        () => db.keepBatchWaiting(next.entryId, maybeSaved: next.sentBefore),
      );
      rethrow;
    } on NetworkException {
      rethrow;
    } on BindingFencedException {
      rethrow;
    } on ApiException catch (e) {
      // A 5xx that is not the server's own answer says nothing about the
      // request.
      final isAnswered = e.statusCode < 500 || e.errorCode != null;
      return recordRefusal(
        (entryId: next.entryId, batchId: batch.batchId, target: batch.target),
        e,
        token,
        maybeSaved: next.sentBefore || !isAnswered,
      );
    } catch (e) {
      // Such as an answer this app cannot read. One batch must not hold up the
      // others, and this one is asked about again by the next pass.
      developer.log(
        'batch ${batch.batchId} skipped: $e',
        name: 'BatchEditSender',
      );
      return RefusedBatch.waits;
    }
  }

  Future<void> _record(String token, Future<void> Function() write) =>
      mutex.run(() => binding.runFenced(token, write));

  /// The server saved the batch [entryId].
  Future<void> recordSaved(int entryId, BatchEditSaved saved, String token) =>
      _record(token, () => db.settleSavedBatch(entryId, saved.revisions));

  /// The server refused [batch] with [e]. [maybeSaved]: a request for it was
  /// sent whose outcome is not known.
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
    // The server looks for a saved request before it looks for the tracks, so
    // either answer says that there is none.
    final isGone = e.statusCode == 404 && e.errorCode != _unknownBatch;
    final isUnsaved = isGone || e.errorCode == _trackPendingDeletion;
    // Without the server's changes, a deleted track may still be listed here.
    final knowsDeletions = !isGone || await _sync();
    if (isUnsaved) {
      final goesAgain = await mutex.run(
        () => binding.runFenced(
          token,
          () => db.leaveOutDeletedTracks(batch.entryId),
        ),
      );
      if (goesAgain) return RefusedBatch.goesAgain;
    }
    if (_rejectionOf(e, batch.target) case final reason? when knowsDeletions) {
      await _record(token, () => db.rejectEdit(batch.entryId, reason));
      // What may be edited can have changed on the server.
      if (e.statusCode == 422 && ref.mounted) ref.invalidate(appInfoProvider);
      return RefusedBatch.rejected;
    }
    if (_conflictsOf(e) case final conflicts?) {
      await _record(
        token,
        () => db.setBatchInConflict(batch.entryId, conflicts),
      );
      return RefusedBatch.waits;
    }
    final sentence = switch ((e.statusCode, e.errorCode)) {
      (_, _unknownBatch) => null,
      (507, _) => e.serverSentence,
      _ => e.finalRefusalMessage,
    };
    if (sentence != null) _held.add(batch.entryId);
    await _record(
      token,
      () => db.keepBatchWaiting(
        batch.entryId,
        maybeSaved: maybeSaved && !isUnsaved,
        sentence: sentence,
      ),
    );
    return RefusedBatch.waits;
  }

  /// Whether a file of [batch] that [saved] does not call written may still be:
  /// the server never writes tags to a WAV file.
  Future<bool> _mayHaveFilesLeft(BatchEdit batch, BatchEditSaved saved) async {
    if (batch.writeMode != EditWriteMode.dbAndMaster) return false;
    final codecs = await db.codecsOf(saved.unwritten);
    return codecs.any((c) => AudioCodecFamily.of(c) != AudioCodecFamily.pcm);
  }

  /// Why the server will never take this batch; null when it may.
  static String? _rejectionOf(ApiException e, CollectionScope target) =>
      switch ((e.statusCode, e.errorCode)) {
        (_, _unknownBatch) => null,
        (404, _) => collectionGoneRejectionReason(target),
        (413, _) => editTooLargeRejectionReason,
        (422, _) ||
        (409, 'name_in_use' || 'album_name_in_use') => rejectionReasonFrom(e),
        // Made again, the edit gets an id of its own.
        (409, 'operation_conflict') =>
          'The server did not accept this edit. Make it again.',
        _ => null,
      };

  /// The current revision of each track the server has a newer version of;
  /// null when the answer is no revision conflict.
  static Map<String, int>? _conflictsOf(ApiException e) {
    if (e.statusCode != 409 || e.errorCode != 'revision_conflict') return null;
    return {
      for (final track in e.details!['conflicts'] as List)
        (track as Map)['uuid_id'] as String: track['current_revision'] as int,
    };
  }
}
