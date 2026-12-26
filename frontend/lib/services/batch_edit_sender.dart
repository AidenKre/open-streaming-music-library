import 'dart:developer' as developer;

import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/tracks_api.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/batch_edit.dart';
import 'package:frontend/models/dto/batch_edit_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';
import 'package:frontend/playback/codec_support.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/repositories/sync_cursor_store.dart';
import 'package:frontend/services/activity/unchanged_files_toast.dart';
import 'package:frontend/services/app_info_service.dart';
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
    required this.onTried,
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

  /// The batch is saved, and files of it may still have to be written.
  final void Function(String batchId) onFilesLeft;

  /// The entry had its turn; [isAnswered] when that left it saved, running, or
  /// with a question or a reason for the person.
  final void Function(int entryId, {required bool isAnswered}) onTried;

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
            if (!canSync) onTried(entryId, isAnswered: false);
            continue;
          case EmptiedBatch(:final entryId):
            onTried(entryId, isAnswered: true);
          case UnagreedMerge(:final entryId):
            onTried(entryId, isAnswered: true);
            continue; // the edits behind it wait for the answer too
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
        if (!mayAsk(token) || !await sendTrackEdits(token)) return;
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

  /// Reads what changed on the server; false when it did not. Must not be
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
    try {
      return await _sendAndRecord(next, token);
    } on ServerInstanceChangedException {
      rethrow;
    } on NetworkException {
      onTried(next.entryId, isAnswered: false);
      rethrow;
    } on BindingFencedException {
      rethrow;
    } catch (e) {
      // Such as an answer this app cannot read. One batch must not hold up the
      // others, and this one is asked about again by the next pass.
      developer.log(
        'batch ${next.batch.batchId} skipped: $e',
        name: 'BatchEditSender',
      );
      onTried(next.entryId, isAnswered: false);
      return RefusedBatch.waits;
    }
  }

  Future<RefusedBatch?> _sendAndRecord(ReadyBatch next, String token) async {
    final batch = next.batch;
    try {
      switch (await api.batchEdit(batch)) {
        case BatchEditRunning():
          await _record(token, () => db.keepBatchSent(next.entryId));
          onTried(next.entryId, isAnswered: true);
          onSaving();
          return RefusedBatch.waits;
        case final BatchEditSaved saved:
          await recordSaved(next.entryId, saved, token);
          onTried(next.entryId, isAnswered: true);
          if (batch.writeMode == EditWriteMode.dbAndMaster) {
            await _mayHaveFilesLeft(saved)
                ? onFilesLeft(batch.batchId)
                : tellUnchangedFiles(saved, filesLeft: 0);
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
      // A 5xx that is not the server's own answer says nothing about the
      // request.
      final isAnswered = e.statusCode < 500 || e.errorCode != null;
      return recordRefusal(
        (
          entryId: next.entryId,
          batchId: batch.batchId,
          target: batch.target,
          writeMode: batch.writeMode,
        ),
        e,
        token,
        maybeSaved: next.sentBefore || !isAnswered,
      );
    }
  }

  Future<void> _record(String token, Future<void> Function() write) =>
      mutex.run(() => binding.runFenced(token, write));

  /// The server saved the batch [entryId].
  Future<void> recordSaved(int entryId, BatchEditSaved saved, String token) =>
      _record(token, () => db.settleSavedBatch(entryId, saved.revisions));

  /// The server refused [batch] with [e]. [maybeSaved]: a request for it was
  /// sent whose outcome is not known. Throws a [FormatException], with nothing
  /// recorded, when this app cannot read [e].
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
    final settled = isUpToDate ? refusal : const EditWaits(null);
    switch (settled) {
      case EditRejected(:final reason):
        await _record(token, () => db.rejectEdit(batch.entryId, reason));
        // What may be edited can have changed on the server.
        if (e.statusCode == 422 && ref.mounted) ref.invalidate(appInfoProvider);
        onTried(batch.entryId, isAnswered: true);
        return RefusedBatch.rejected;
      case EditInConflict():
        final conflicts = batchEditConflictsFromJson(e.details!);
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
    onTried(batch.entryId, isAnswered: settled.saysWhy);
    return RefusedBatch.waits;
  }

  /// Tells the person of the files that a batch was to change and never will,
  /// now that [saved] and the number of [filesLeft] to write are known.
  void tellUnchangedFiles(BatchEditSaved saved, {required int filesLeft}) {
    if (!ref.mounted) return;
    ref.read(unchangedFilesToastProvider)(
      saved.unwritten,
      stillToWrite: filesLeft,
    );
  }

  /// Whether a file that [saved] does not call written may still be: the server
  /// never writes tags to a WAV file.
  Future<bool> _mayHaveFilesLeft(BatchEditSaved saved) async {
    final codecs = await db.codecsOf(saved.unwritten);
    return codecs.any((c) => AudioCodecFamily.of(c) != AudioCodecFamily.pcm);
  }
}
