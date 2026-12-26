// Preparing a run's files one at a time. Per file: the shortcut
// (step 1), the streamed SHA-256 (step 2), a repeat within the run (step 3),
// reattaching to a waiting intent (step 4), asking the server up to
// [knownFilesBatchSize] files at a time (step 5), and queueing the rest
// (step 6): a batch is stored when full, its intents first and then its
// frozen allocation, as `addFiles` stores them, so sending starts with the
// first batch. Steps 1, 4 and 5 are seams: `uploadManagerProvider` wires the
// real ones; [noShortcut], [noReattach] and [serverUnknown] are used by tests
// only. Model code: imports nothing from `ui/`; a path is never sent or
// logged.
import 'dart:async';
import 'dart:developer' as developer;
import 'dart:math';

import 'package:drift/drift.dart' show Value;
import 'package:frontend/api/api_client.dart' show ApiException;
import 'package:frontend/api/authenticated_client.dart'
    show TokenWithheldException;
import 'package:frontend/api/gated_send.dart' show BindingNotVerified;
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/known_files_dtos.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:uuid/uuid.dart';

/// The most files one call to [ServerKnownFiles.lookup] carries.
const knownFilesBatchSize = 200;

/// After a call to the server that failed for a reason other than a
/// withheld token, the same files are not asked again sooner than this.
const knownFilesRetryDelay = Duration(seconds: 30);

/// The allocation body of one batch, the only builder of it: the
/// preparation freezes it when the batch is stored, and the pass rebuilds it
/// from the stored intents after a kill between the two, so the two never
/// differ. The items are listed by their selection index. [run] may be
/// absent (an intent with no run, or a run whose row is gone): the body is
/// then that of an upload that is reviewed. [importDuplicates]: an upload of
/// a file the library is known to have.
AllocationRequest allocationRequestOf(
  UploadRun? run,
  List<UploadIntentRecord> intents, {
  bool importDuplicates = false,
}) {
  final sorted = [...intents]
    ..sort((a, b) => a.selectionIndex.compareTo(b.selectionIndex));
  return AllocationRequest(
    batchUuid: sorted.first.batchUuid,
    autoImport: importDuplicates || (run?.autoImport ?? false),
    importDuplicates: importDuplicates,
    items: [
      for (final i in sorted)
        AllocationItem(
          itemUuid: i.itemUuid,
          filename: i.displayName,
          byteLength: i.descriptor!.length,
          sha256: i.descriptor!.sha256,
        ),
    ],
  );
}

/// Stores [request] as the batch's allocation still to be sent. The same body
/// stored before is left as it is; another one throws [SubmissionConflict].
Future<void> freezeAllocation(
  DurableSubmission submissions,
  String bindingToken,
  AllocationRequest request,
) => submissions.prepare(
  kind: uploadAllocationSubmissionKind,
  operationUuid: request.batchUuid,
  frozenBodyJson: request.toFrozenJson(),
  bindingToken: bindingToken,
);

/// Step 1: a local intent of this binding with the same path, length and
/// modification time whose digest is stored. Its digest and length stand
/// for the file, which is then not read.
abstract interface class PreparationShortcut {
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  );
}

/// Step 4: the item UUID of a local intent still waiting for bytes with this
/// digest and length; it takes this file as its source and no new item is
/// made.
abstract interface class ReattachLookup {
  Future<String?> waitingIntentFor(String sha256, int length);
}

/// Step 5: what the server knows of these files (at most
/// [knownFilesBatchSize] per call). A file absent from the answer is
/// unknown. A call that throws means the server could not be asked.
abstract interface class ServerKnownFiles {
  Future<Map<({String sha256, int length}), KnownFileStatus>> lookup(
    List<({String sha256, int length})> files,
  );
}

class _NoShortcut implements PreparationShortcut {
  const _NoShortcut();
  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async => null;
}

class _NoReattach implements ReattachLookup {
  const _NoReattach();
  @override
  Future<String?> waitingIntentFor(String sha256, int length) async => null;
}

class _ServerUnknown implements ServerKnownFiles {
  const _ServerUnknown();
  @override
  Future<Map<({String sha256, int length}), KnownFileStatus>> lookup(
    List<({String sha256, int length})> files,
  ) async => const {};
}

/// Step 1 over the local intents.
class IntentPreparationShortcut implements PreparationShortcut {
  IntentPreparationShortcut({
    required UploadIntentStore intents,
    required Future<String?> Function() bindingToken,
    UploadDigestCacheStore? digestCache,
  }) : _intents = intents,
       _bindingToken = bindingToken,
       _digestCache = digestCache;

  final UploadIntentStore _intents;
  final Future<String?> Function() _bindingToken;
  final UploadDigestCacheStore? _digestCache;

  @override
  Future<({String sha256, int length})?> lookup(
    String path,
    int length,
    int? mtimeMs,
  ) async {
    if (mtimeMs == null) return null;
    final token = await _bindingToken();
    if (token == null) return null;
    final row = await _intents.findByPath(token, path);
    final sha256 = row?.expectedSha256;
    final storedLength = row?.expectedLength;
    final descriptor = row?.descriptor;
    if (row == null ||
        sha256 == null ||
        storedLength == null ||
        descriptor == null ||
        storedLength != length ||
        descriptor.length != length ||
        descriptor.mtimeMs != mtimeMs) {
      return await _digestCache?.find(
        token,
        path,
        length: length,
        mtimeMs: mtimeMs,
      );
    }
    return (sha256: sha256, length: storedLength);
  }
}

/// Step 4 over the local intents.
class IntentReattachLookup implements ReattachLookup {
  IntentReattachLookup({
    required UploadIntentStore intents,
    required Future<String?> Function() bindingToken,
  }) : _intents = intents,
       _bindingToken = bindingToken;

  final UploadIntentStore _intents;
  final Future<String?> Function() _bindingToken;

  @override
  Future<String?> waitingIntentFor(String sha256, int length) async {
    final token = await _bindingToken();
    if (token == null) return null;
    final row = await _intents.findWaitingByDigest(
      token,
      sha256: sha256,
      length: length,
    );
    return row?.itemUuid;
  }
}

/// Step 5 over the server's `known-files` route: one call of
/// `UploadsApi.knownFiles` per call of [lookup]. A 404 (a server without the
/// route) answers an empty map: every file of the call is unknown and the
/// call is not repeated. Every other failure is rethrown unchanged: the
/// server could not be asked, which is not "all unknown".
class ApiServerKnownFiles implements ServerKnownFiles {
  ApiServerKnownFiles({required UploadsApi api}) : _api = api;

  final UploadsApi _api;

  @override
  Future<Map<({String sha256, int length}), KnownFileStatus>> lookup(
    List<({String sha256, int length})> files,
  ) async {
    final List<KnownFile> known;
    try {
      known = await _api.knownFiles([
        for (final f in files) KnownFileQuery(f.sha256, f.length),
      ]);
    } on ApiException catch (e) {
      if (e.statusCode == 404) return const {};
      rethrow;
    }
    return {
      for (final k in known) (sha256: k.sha256, length: k.byteLength): k.status,
    };
  }
}

/// Every file is read and hashed.
const PreparationShortcut noShortcut = _NoShortcut();

/// No file is reattached.
const ReattachLookup noReattach = _NoReattach();

/// Sends nothing: every file is unknown to the server.
const ServerKnownFiles serverUnknown = _ServerUnknown();

class _Prepared {
  const _Prepared(this.source, this.key);
  final FileUploadSource source;
  final ({String sha256, int length}) key;
}

class UploadPreparation {
  UploadPreparation({
    required PreparationShortcut shortcut,
    required ServerKnownFiles known,
    required ReattachLookup reattach,
    required Future<void> Function() askAgain,
    required String bindingToken,
    required UploadLimits limits,
    required UploadIntentStore intents,
    required UploadRunStore runs,
    required DurableSubmission submissions,
    required Clock clock,
    required void Function() onBatchStored,
    String Function()? newUuid,
    String Function()? newBatchUuid,
    UploadDigestCacheStore? digestCache,
    void Function(bool waiting)? onWaitingForServer,
  }) : _shortcut = shortcut,
       _onWaitingForServer = onWaitingForServer,
       _digestCache = digestCache,
       _known = known,
       _reattach = reattach,
       _askAgain = askAgain,
       _token = bindingToken,
       _limits = limits,
       _intents = intents,
       _runs = runs,
       _submissions = submissions,
       _clock = clock,
       _onBatchStored = onBatchStored,
       _newUuid = newUuid ?? (() => const Uuid().v4()),
       _newBatchUuid = newBatchUuid ?? newUuid ?? (() => const Uuid().v4());

  final PreparationShortcut _shortcut;
  final UploadDigestCacheStore? _digestCache;
  final ServerKnownFiles _known;
  final ReattachLookup _reattach;
  final Future<void> Function() _askAgain;
  final String _token;
  final UploadLimits _limits;
  final UploadIntentStore _intents;
  final UploadRunStore _runs;
  final DurableSubmission _submissions;
  final Clock _clock;
  final void Function() _onBatchStored;
  final String Function() _newUuid;
  final String Function() _newBatchUuid;

  /// Told when files are held back after a failed known-files call (true)
  /// and when a later call is answered (false); only on a change.
  final void Function(bool waiting)? _onWaitingForServer;
  bool _waitingForServer = false;

  void _setWaitingForServer(bool waiting) {
    if (_waitingForServer == waiting) return;
    _waitingForServer = waiting;
    _onWaitingForServer?.call(waiting);
  }

  bool _stopping = false;
  final _stopped = Completer<void>();

  late UploadRun _run;
  late String _runId;
  void Function(LeftOutFile file)? _onLeftOut;
  void Function(String batchUuid)? _onBatchUuid;
  int _prepared = 0;
  int _leftOut = 0;
  int? _alreadyOnServer;
  bool _resumed = false;

  /// A resumed run's `files_prepared` as stored: its counts are kept until
  /// the recount passes it, so a reader of `files_found − files_prepared`
  /// never takes a file prepared before for one not met yet.
  int _storedPrepared = 0;

  /// The digests and lengths the run holds (step 3).
  final _held = <({String sha256, int length})>{};

  /// Hashed, not yet asked about.
  final _pending = <_Prepared>[];

  /// Their call threw: asked again first, once [_askAgain] allows it.
  final _unasked = <_Prepared>[];
  bool _failureWasWithheld = false;
  int _failedAtMs = 0;
  Future<bool>? _askAgainWaiting;
  bool _askAgainDone = false;

  /// Unknown to the server, waiting for their batch to fill.
  final _batch = <_Prepared>[];
  int _batchBytes = 0;

  /// Prepares [files] for [run] in order. Ends early after [stop].
  /// [onLeftOut] hears of each file left out for a reason a person is told
  /// (not of a file repeated in the run); [onBatchUuid] of each batch
  /// stored, in order. [unreadable] are the display names of walked files
  /// that could not be opened. [resumed]: the run was prepared before (an
  /// app restart); its counts start again as for a new run but are written
  /// only once they pass the stored ones, and at the end; a file the run
  /// already holds is counted, never read or queued again.
  Future<void> run(
    UploadRun run,
    List<FileUploadSource> files, {
    void Function(LeftOutFile file)? onLeftOut,
    void Function(String batchUuid)? onBatchUuid,
    List<String> unreadable = const [],
    bool resumed = false,
  }) async {
    _run = run;
    _runId = run.runId;
    _onLeftOut = onLeftOut;
    _onBatchUuid = onBatchUuid;
    _resumed = resumed;
    _prepared = resumed ? 0 : run.filesPrepared ?? 0;
    _leftOut = resumed ? 0 : run.leftOut ?? 0;
    _alreadyOnServer = resumed ? null : run.alreadyOnServer;
    _storedPrepared = resumed ? run.filesPrepared ?? 0 : 0;
    // Walked files that could not be opened count as prepared and left out
    // before the first file, so the counts add up to the files found.
    if (unreadable.isNotEmpty) {
      for (final name in unreadable) {
        _onLeftOut?.call(LeftOutFile(name, LeftOutReason.unreadable));
        _leftOut++;
        _prepared++;
      }
      await _writeCounts();
    }
    for (final source in files) {
      if (_stopping) return;
      await _prepareOne(source);
      if (_stopping) return;
      // While a failed call may not be repeated yet, the next files are
      // still hashed; they are asked about once it may.
      if (_shouldAsk() && _mayAskAgain() && !await _ask()) return;
    }
    while (_pending.isNotEmpty || _unasked.isNotEmpty) {
      if (!await _ask()) return;
    }
    if (_batch.isNotEmpty && !_stopping) await _storeBatch();
    // The recount's own counts are final, even below the stored ones.
    if (_resumed && !_stopping) await _writeCounts(always: true);
  }

  /// Completes with [stop].
  Future<void> get stopped => _stopped.future;

  /// Ends preparation after the current file's step, and a wait to ask the
  /// server again at once: nothing more is asked or queued.
  void stop() {
    _stopping = true;
    if (!_stopped.isCompleted) _stopped.complete();
  }

  Future<void> _prepareOne(FileUploadSource source) async {
    final maxFileBytes = switch (_limits.maxFileBytes) {
      SizeLimitBytes(:final bytes) => bytes,
      SizeLimitNone() || SizeLimitUnknown() => null,
    };
    if (_resumed && await _heldBefore(source)) return;
    if (source.length == 0) return _leaveOut(source, LeftOutReason.empty);
    if (maxFileBytes != null && source.length > maxFileBytes) {
      return _leaveOut(source, LeftOutReason.tooLarge);
    }
    var key = await _shortcut.lookup(
      source.path,
      source.length,
      source.mtimeMs,
    );
    if (key == null) {
      try {
        // A stop ends the wait for the hash at once, and its reading at the
        // next chunk.
        final digest = await Future.any<SourceDigest?>([
          digestUploadSource(_StoppableSource(source, () => _stopping)),
          _stopped.future.then((_) => null),
        ]);
        if (_stopping || digest == null) return;
        key = (sha256: digest.sha256, length: digest.length);
      } on UploadSourceUnavailable {
        if (_stopping) return;
        return _leaveOut(source, LeftOutReason.unreadable);
      } on UploadSourceChanged {
        if (_stopping) return;
        return _leaveOut(source, LeftOutReason.changedWhileReading);
      }
      if (!await source.unchangedSinceSelected()) {
        return _leaveOut(source, LeftOutReason.changedWhileReading);
      }
      final mtimeMs = source.mtimeMs;
      if (mtimeMs != null) {
        try {
          await _digestCache?.remember(
            _token,
            sourcePath: source.path,
            length: key.length,
            mtimeMs: mtimeMs,
            sha256: key.sha256,
          );
        } catch (e) {
          developer.log('${e.runtimeType}', name: 'UploadPreparation');
        }
      }
    }
    if (!_held.add(key)) return _leaveOut(source, null);
    final waiting = await _reattach.waitingIntentFor(key.sha256, key.length);
    if (waiting != null) return _joinEarlier(waiting, source, key);
    _pending.add(_Prepared(source, key));
  }

  /// [source] is sent with the earlier upload that [itemUuid] belongs to: this
  /// run counts it as one left out, and its notice says so.
  Future<void> _joinEarlier(
    String itemUuid,
    FileUploadSource source,
    ({String sha256, int length}) key,
  ) async {
    if (_stopping) return;
    await _reattachTo(itemUuid, source, key);
    await _leaveOut(source, LeftOutReason.sentWithEarlierUpload);
  }

  /// A resumed run's file it already holds: not read, asked about or
  /// queued again; its digest joins the held set and it counts once. A row
  /// waiting for bytes takes the file again when its length and modification
  /// time are unchanged; a changed file is left to its row, whose transfer
  /// verifies the content.
  Future<bool> _heldBefore(FileUploadSource source) async {
    final row = await _intents.findInRunByPath(_token, _runId, source.path);
    if (row == null) return false;
    final sha256 = row.expectedSha256;
    final length = row.expectedLength;
    if (sha256 != null && length != null) {
      final key = (sha256: sha256, length: length);
      _held.add(key);
      final descriptor = row.descriptor;
      if (UploadStateGroup.waitingForBytes.contains(row.state) &&
          descriptor != null &&
          descriptor.length == source.length &&
          descriptor.mtimeMs == source.mtimeMs) {
        await _reattachTo(row.itemUuid, source, key);
      }
    }
    _prepared++;
    await _writeCounts();
    return true;
  }

  /// A waiting intent takes [source] as its file, and a `needs_reselect` one
  /// is made ready to send again, as `UploadManager.reselect` leaves a row.
  /// Each write is only over the states it applies to.
  Future<void> _reattachTo(
    String itemUuid,
    FileUploadSource source,
    ({String sha256, int length}) key,
  ) async {
    await _intents.update(
      _token,
      [itemUuid],
      source: Value(_descriptorOf(source, key)),
      onlyIfStateIn: UploadStateGroup.waitingForBytes.states,
    );
    await _intents.update(
      _token,
      [itemUuid],
      lastState: Value(UploadItemState.allocated.wireName),
      lastErrorCode: const Value(null),
      transferOperationUuid: Value(_newUuid()),
      onlyIfStateIn: {UploadItemState.needsReselect},
    );
    _onBatchStored();
  }

  /// Counts [source] as left out; a [reason] is reported, a repeat (null)
  /// is not.
  Future<void> _leaveOut(FileUploadSource source, LeftOutReason? reason) {
    if (reason != null) {
      _onLeftOut?.call(LeftOutFile(source.displayName, reason));
    }
    _leftOut++;
    _prepared++;
    return _writeCounts();
  }

  /// Writes the counts; a resumed run's only once the recount has passed
  /// the stored ones, unless [always].
  Future<void> _writeCounts({bool always = false}) async {
    if (!always && _resumed && _prepared <= _storedPrepared) return;
    await _runs.update(
      _token,
      _runId,
      filesPrepared: Value(_prepared),
      leftOut: Value(_leftOut),
      alreadyOnServer: Value(_alreadyOnServer),
    );
  }

  /// Step 5 is due: a full call's worth is pending, or the pending files
  /// could fill the current batch.
  bool _shouldAsk() {
    if (_pending.isEmpty) return false;
    if (_pending.length >= knownFilesBatchSize) return true;
    final maxFiles = _limits.maxFilesPerBatch;
    final maxBytes = _limits.maxBatchBytes;
    if (maxFiles != null && _batch.length + _pending.length >= maxFiles) {
      return true;
    }
    if (maxBytes != null) {
      final pendingBytes = _pending.fold<int>(0, (n, p) => n + p.key.length);
      if (_batchBytes + pendingBytes >= maxBytes) return true;
    }
    return false;
  }

  /// Asks the server about the files held after a failed call first, then
  /// the pending ones. False when stopped.
  Future<bool> _ask() async {
    if (_unasked.isNotEmpty && !await _askAgainWait()) return false;
    final toAsk = [..._unasked, ..._pending];
    _unasked.clear();
    _pending.clear();
    for (var start = 0; start < toAsk.length; start += knownFilesBatchSize) {
      final call = toAsk.sublist(
        start,
        min(start + knownFilesBatchSize, toAsk.length),
      );
      final Map<({String sha256, int length}), KnownFileStatus> answer;
      try {
        // A stop ends the wait for the server's answer at once.
        final answered =
            await Future.any<
              Map<({String sha256, int length}), KnownFileStatus>?
            >([
              _known.lookup([for (final p in call) p.key]),
              _stopped.future.then((_) => null),
            ]);
        if (answered == null || _stopping) return false;
        answer = answered;
        _setWaitingForServer(false);
      } on TokenWithheldException {
        _holdBack(toAsk.sublist(start), withheld: true);
        return !_stopping;
      } on BindingNotVerified {
        // Nothing was sent: held as a withheld token is.
        _holdBack(toAsk.sublist(start), withheld: true);
        return !_stopping;
      } catch (_) {
        _holdBack(toAsk.sublist(start), withheld: false);
        return !_stopping;
      }
      if (_stopping) return false;
      await _skip([
        ...call.where((p) => answer[p.key] == KnownFileStatus.inLibrary),
      ]);
      var counted = false;
      for (final p in call) {
        switch (answer[p.key]) {
          case KnownFileStatus.inLibrary:
            break; // counted by _skip
          case KnownFileStatus.waiting || KnownFileStatus.failedBefore:
            _onLeftOut?.call(
              LeftOutFile(
                p.source.displayName,
                answer[p.key] == KnownFileStatus.waiting
                    ? LeftOutReason.waitingOnServer
                    : LeftOutReason.failedBefore,
              ),
            );
            _leftOut++;
            _prepared++;
            counted = true;
          case null:
            if (!await _queue(p)) return false;
        }
      }
      if (counted) await _writeCounts();
    }
    return true;
  }

  /// The library has [files]: each picked one gets a finished row, so that the
  /// person can act on it, and is counted by it; those of a folder are only
  /// counted. The counts are written at once: a stop never leaves a row that
  /// counts as not prepared.
  Future<void> _skip(List<_Prepared> files) async {
    if (files.isEmpty) return;
    if (_run.kind == UploadRunKind.folder) {
      _alreadyOnServer = (_alreadyOnServer ?? 0) + files.length;
    } else {
      await _intents.insertAll(
        _token,
        _intentsOf(_newBatchUuid(), files),
        state: UploadItemState.duplicate,
      );
    }
    _prepared += files.length;
    await _writeCounts();
  }

  void _holdBack(List<_Prepared> files, {required bool withheld}) {
    _unasked.addAll(files);
    _setWaitingForServer(true);
    _failureWasWithheld = withheld;
    _failedAtMs = _clock.nowUtcMs();
    _askAgainWaiting = null;
    _askAgainDone = false;
  }

  /// True when no call failed, or a failed call may be repeated now. Starts
  /// the wait for that without awaiting it.
  bool _mayAskAgain() {
    if (_unasked.isEmpty) return true;
    unawaited(_askAgainWait());
    return _askAgainDone;
  }

  /// The one wait after the last failed call, started on first need.
  Future<bool> _askAgainWait() {
    final started = _askAgainWaiting;
    if (started != null) return started;
    final wait = _waitToAskAgain();
    unawaited(
      wait.then(
        (_) => _askAgainDone = true,
        onError: (Object _) => _askAgainDone = true,
      ),
    );
    return _askAgainWaiting = wait;
  }

  /// Waits until a failed call may be repeated: the next [_askAgain], and
  /// after a failure other than a withheld token not before
  /// [knownFilesRetryDelay] has passed. False when stopped.
  Future<bool> _waitToAskAgain() async {
    do {
      await Future.any([_askAgain(), _stopped.future]);
      if (_stopping) return false;
    } while (!_failureWasWithheld &&
        _clock.nowUtcMs() < _failedAtMs + knownFilesRetryDelay.inMilliseconds);
    return true;
  }

  /// Step 6: adds [file] to the current batch, storing the batch first when
  /// the file would not fit and afterwards when it is full. False when
  /// stopped.
  Future<bool> _queue(_Prepared file) async {
    final maxFiles = _limits.maxFilesPerBatch;
    final maxBytes = _limits.maxBatchBytes;
    final length = file.key.length;
    if (_batch.isNotEmpty &&
        maxBytes != null &&
        _batchBytes + length > maxBytes) {
      if (_stopping) return false;
      await _storeBatch();
    }
    _batch.add(file);
    _batchBytes += length;
    if ((maxFiles != null && _batch.length >= maxFiles) ||
        (maxBytes != null && _batchBytes >= maxBytes)) {
      if (_stopping) return false;
      await _storeBatch();
    }
    return true;
  }

  /// The rows of [files] as the batch [batchUuid] of the run.
  List<NewUploadIntent> _intentsOf(String batchUuid, List<_Prepared> files) => [
    for (final (i, file) in files.indexed)
      NewUploadIntent(
        itemUuid: _newUuid(),
        batchUuid: batchUuid,
        selectionIndex: i,
        displayName: file.source.displayName,
        descriptor: _descriptorOf(file.source, file.key),
        runId: _runId,
      ),
  ];

  static UploadSourceDescriptor _descriptorOf(
    FileUploadSource source,
    ({String sha256, int length}) key,
  ) => UploadSourceDescriptor(
    path: source.path,
    length: key.length,
    sha256: key.sha256,
    mtimeMs: source.mtimeMs,
  );

  /// Stores the batch's intents, then its frozen allocation, then requests a
  /// pass so sending starts.
  Future<void> _storeBatch() async {
    final batch = List.of(_batch);
    _batch.clear();
    _batchBytes = 0;
    final batchUuid = _newBatchUuid();
    final intents = _intentsOf(batchUuid, batch);
    await _intents.insertAll(
      _token,
      intents,
      state: UploadItemState.allocating,
    );
    final now = _clock.nowUtcMs();
    final request = allocationRequestOf(_run, [
      for (final i in intents)
        UploadIntentRecord(
          itemUuid: i.itemUuid,
          batchUuid: i.batchUuid,
          parentItemUuid: null,
          selectionIndex: i.selectionIndex,
          displayName: i.displayName,
          lastState: UploadItemState.allocating.wireName,
          lastErrorCode: null,
          operationUuid: null,
          transferOperationUuid: null,
          reviewGeneration: null,
          draftJson: null,
          localBindingId: _token,
          createdAtMs: now,
          updatedAtMs: now,
          expectedLength: i.descriptor.length,
          expectedSha256: i.descriptor.sha256,
          descriptor: i.descriptor,
          runId: i.runId,
          sourcePath: i.descriptor.path,
        ),
    ]);
    await freezeAllocation(_submissions, _token, request);
    _prepared += batch.length;
    await _writeCounts();
    _onBatchUuid?.call(batchUuid);
    _onBatchStored();
  }
}

/// [source] whose reading ends at the next chunk once [stopping] holds.
class _StoppableSource implements UploadSource {
  _StoppableSource(this._source, this._stopping);
  final UploadSource _source;
  final bool Function() _stopping;

  @override
  String get displayName => _source.displayName;

  @override
  int get length => _source.length;

  @override
  Stream<List<int>> openRead() =>
      _source.openRead().takeWhile((_) => !_stopping());
}
