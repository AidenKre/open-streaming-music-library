// The client upload manager. `addFiles` filters and hashes the selected
// files, splits them into batches within the advertised limits, and persists
// each batch's intents and frozen allocation request before any network
// call. Model code: no UI, messaging or navigation; it returns values a
// controller can show. `addFiles` sends nothing: it requests a pass of the
// manager's SingleFlightRunner, which allocates the batches.
import 'dart:async';
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io' show Directory, File, FileSystemException;

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart'
    show
        ValueListenable,
        ValueNotifier,
        mapEquals,
        setEquals,
        visibleForTesting;
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/authenticated_client.dart';
import 'package:frontend/api/uploads_api.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/dead_sign_in_records.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart'
    show deleteJobsManagerProvider;
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/operations/gate_wait.dart';
import 'package:frontend/services/operations/submission_failure_rules.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/uploads/transfer_executor.dart';
import 'package:frontend/services/uploads/upload_batch_ids.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_draft_codec.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart';
import 'package:frontend/services/uploads/upload_import_sync.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_other_device.dart';
import 'package:frontend/services/uploads/upload_polling.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_record_pruner.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/upload_types.dart';
import 'package:frontend/services/uploads/uploads_visibility.dart';
import 'package:path/path.dart' as p;
import 'package:riverpod/riverpod.dart';
import 'package:uuid/uuid.dart';

export 'package:frontend/services/uploads/upload_loss_reporter.dart';
export 'package:frontend/services/uploads/upload_types.dart';

class UploadManager {
  UploadManager({
    required UploadsApi api,
    required DurableSubmission submissions,
    required UploadIntentStore intents,
    required ServerBindingRepository binding,
    required ServerBindingGate gate,
    required Clock clock,
    required Future<AdvertisedFeature<UploadsFeature>?> Function() feature,
    required bool Function() isOffline,
    required UploadRunStore runs,
    required bool Function() importWithoutReview,
    required Future<Set<String>?> Function() unfinishedDeletionJobs,
    required Capabilities capabilities,
    PreparationShortcut shortcut = noShortcut,
    ServerKnownFiles known = serverUnknown,
    ReattachLookup reattach = noReattach,
    UploadDigestCacheStore? digestCache,
    Future<void> Function()? refreshCapabilities,
    String Function()? newUuid,
    String Function()? newBatchUuid,
    Timer Function(Duration, void Function()) timer = Timer.new,
    BackoffSchedule? passBackoff,
    BackoffSchedule? transferBackoff,
    ValueListenable<bool>? visible,
    UploadReviewTransport? review,

    /// Opens a transfer's source (injectable for deterministic tests).
    Future<FileUploadSource> Function(String path, {String? displayName})?
    openSource,

    /// Opens each walked file of a folder run for its preparation.
    Future<FileUploadSource> Function(String path)? openWalked,
  }) : _openSource = openSource ?? FileUploadSource.open,
       _openWalked = openWalked ?? FileUploadSource.open,
       _capabilities = capabilities,
       _api = api,
       _submissions = submissions,
       _intents = intents,
       _binding = binding,
       _gate = gate,
       _clock = clock,
       _feature = feature,
       _isOffline = isOffline,
       _runs = runs,
       _importWithoutReview = importWithoutReview,
       _pruner = UploadRecordPruner(
         intents: intents,
         submissions: submissions,
         unfinishedDeletionJobs: unfinishedDeletionJobs,
         now: () =>
             DateTime.fromMillisecondsSinceEpoch(clock.nowUtcMs(), isUtc: true),
         digestCache: digestCache,
       ),
       _shortcut = shortcut,
       _known = known,
       _reattach = reattach,
       _digestCache = digestCache,
       _refreshCapabilities = refreshCapabilities,
       _newUuid = newUuid ?? (() => const Uuid().v4()),
       _newBatchUuid = newBatchUuid ?? newUuid ?? OrderedBatchIds(clock).next,
       _timer = timer,
       _review = review ?? HttpUploadReviewTransport(api),
       _transferBackoff = transferBackoff ?? BackoffSchedule() {
    _runner = SingleFlightRunner(
      name: 'uploads',
      pass: _runPass,
      backoff: passBackoff ?? BackoffSchedule(),
      timer: timer,
    );
    _polling = UploadPolling(
      api: api,
      clock: clock,
      timer: timer,
      isClosed: () => _closing.isCompleted,
      isVisible: () => _visible.value,
      isOffline: _isOffline,
      onTick: _publishOtherDeviceSending,
      requestPass: () => _runner.request('poll'),
      anyRunActive: () async {
        final token = (await _binding.current())?.localBindingId;
        return token != null && await _runs.anyActiveWhileHidden(token);
      },
    );
    // Rows a previous run left committing are followed from the start.
    _polling.followFromNow();
    _visible = visible ?? ValueNotifier<bool>(false);
    _visible.addListener(_onVisibleChanged);
    if (_visible.value) _onVisibleChanged();
    // The pruning runs once at the start for this sign-in, then once a day;
    // nothing is stored about when it last ran.
    _prune();
    _pruneTimer = Timer.periodic(UploadRecordPruner.interval, (_) => _prune());
  }

  /// A stored batch is allocated only while fewer than this many allocated
  /// items of the binding are unsent.
  static const unsentWindow = 200;

  final UploadRecordPruner _pruner;
  Timer? _pruneTimer;

  /// The pruning pass running now; [quiesce] awaits it.
  Future<void>? _pruning;

  /// One pruning pass for the current sign-in, unless one is running or the
  /// manager quiesced. A failed pass is logged; the next one tries again.
  void _prune() {
    if (_closing.isCompleted || _pruning != null) return;
    _pruning = () async {
      try {
        final token = (await _binding.current())?.localBindingId;
        if (token == null || _closing.isCompleted) return;
        await _pruner.runOnce(token);
      } catch (e, st) {
        developer.log(
          'upload record pruning failed',
          name: 'UploadManager',
          error: e,
          stackTrace: st,
        );
      } finally {
        _pruning = null;
      }
    }();
  }

  final UploadReviewTransport _review;
  final Future<FileUploadSource> Function(String path, {String? displayName})
  _openSource;
  late final ValueListenable<bool> _visible;
  late final UploadPolling _polling;

  /// While hidden, with no follow window: the poll runs every 15 s as long
  /// as a run is active.
  Future<void> _armForActiveRun() async {
    if (_closing.isCompleted || _visible.value || _polling.armed) return;
    if (_runPollStopped || !await _polling.runActive()) return;
    if (_closing.isCompleted || _visible.value || _polling.armed) return;
    _polling.arm(hiddenRun: true);
  }

  void _onVisibleChanged() {
    _runPollStopped = false;
    _publishOtherDeviceSending();
    _polling.cancel();
    if (_closing.isCompleted) return;
    if (!_visible.value) {
      if (_polling.following) {
        _polling.arm();
      } else {
        unawaited(_armForActiveRun());
      }
      return;
    }
    _polling.arm();
    _polling.listAgain(); // the batch list is read at each page entry
    _adoptPending = true; // list the server's work once per page entry
    _entry++;
    // Entering the page re-reads even while a capability wait is pending.
    _runner.request('entered', bypassBackoff: true);
    _runner.request('poll');
  }

  /// The Cancel box opened: the server's state is read again now, through
  /// the poll's own pass. Nothing while closing, hidden or offline; a pass in
  /// backoff waits as a poll tick does.
  void pollNow() {
    if (_closing.isCompleted || !_visible.value || _isOffline()) return;
    _polling.listAgain();
    _runner.request('poll');
  }

  /// Set on page entry, cleared when the server listing finished.
  bool _adoptPending = false;

  /// Counts page entries: a listing that began before a later entry does not
  /// clear that entry's pending listing.
  int _entry = 0;

  final UploadsApi _api;
  final DurableSubmission _submissions;
  final UploadIntentStore _intents;
  final ServerBindingRepository _binding;
  final ServerBindingGate _gate;
  final Clock _clock;
  final Future<AdvertisedFeature<UploadsFeature>?> Function() _feature;
  final bool Function() _isOffline;
  final UploadRunStore _runs;
  final bool Function() _importWithoutReview;
  final PreparationShortcut _shortcut;
  final Future<FileUploadSource> Function(String path) _openWalked;
  final Capabilities _capabilities;
  final ServerKnownFiles _known;
  final ReattachLookup _reattach;
  final UploadDigestCacheStore? _digestCache;
  final Future<void> Function()? _refreshCapabilities;
  final String Function() _newUuid;

  /// Batch ids, ordered as they were made: one generator per manager, so
  /// every preparation of the sign-in shares it.
  final String Function() _newBatchUuid;
  final BackoffSchedule _transferBackoff;
  final Timer Function(Duration, void Function()) _timer;

  late final SingleFlightRunner _runner;

  /// The transfers' own state and loops; the manager hands in
  /// what its other code also reads.
  late final TransferExecutor _executor = TransferExecutor(
    api: _api,
    intents: _intents,
    submissions: _submissions,
    runs: _runs,
    clock: _clock,
    newUuid: _newUuid,
    openSource: _openSource,
    transferBackoff: _transferBackoff,
    closing: _closing.future,
    isClosed: () => isClosed,
    cancelRequested: _cancelRequested.contains,
    runHeld: _runsBeingCancelled.contains,
    instanceChanged: () => _instanceChanged,
    onInstanceChanged: _onInstanceChanged,
    onAuthParked: () => _authParked = true,
    // A transfer's end frees its slot at once, even while another loop's wait
    // holds the pass back: each loop waits for itself.
    requestPass: (reason) => _runner.request(reason, bypassBackoff: true),
    timer: _timer,
  );

  /// Hashes the sources, leaves out the ones the server would refuse, and
  /// persists the rest as `allocating` intents plus a prepared allocation
  /// submission per batch. Throws [UploadsUnavailable] (and writes nothing)
  /// when uploads aren't advertised or the binding is gone.
  ///
  /// [onRunStored] is called once, as soon as the run is stored, so a caller
  /// need not wait for the whole hashing; never when no run is made.
  Future<AddFilesResult> addFiles(
    List<FileUploadSource> sources, {
    void Function()? onRunStored,
  }) async {
    if (isClosed) throw const UploadsUnavailable();
    final advertised = await _feature();
    if (advertised == null) throw const UploadsUnavailable();
    final token = (await _binding.current())?.localBindingId;
    if (token == null) throw const UploadsUnavailable();
    final limits = advertised.block.limits;

    // The setting is read at the selection and never later.
    final autoImport = _importWithoutReview();
    final run = await _withRunsLock(() async {
      final created = await _runs.create(
        token,
        kind: UploadRunKind.files,
        label: 'Selected files',
        autoImport: autoImport,
        filesFound: sources.length,
        bytesFound: sources.fold<int>(0, (n, s) => n + s.length),
      );
      _ownRuns.add(created.runId);
      return created;
    });
    onRunStored?.call();
    return _prepareRun(token, limits, run, sources, const []);
  }

  /// Walks [path] for audio files (the controller does no I/O of its own).
  /// Throws [UploadSourceUnavailable] as the walk does.
  Future<FolderWalkResult> walkFolder(
    String path, {
    bool Function()? stopped,
    void Function(int audioFound)? onProgress,
  }) async => FolderWalk(
    audioExtensions: (await _feature())?.block.audioExtensions,
  ).walk(Directory(path), stopped: stopped, onProgress: onProgress);

  /// The source of a walked file: from the size and time the walk recorded
  /// (no second stat before the run appears; a file changed since is caught
  /// by `unchangedSinceSelected`), else opened.
  Future<FileUploadSource> _walkedSource(FolderWalkResult walk, File file) {
    final stat = walk.audioFileStats[file.path];
    if (stat == null) return _openWalked(file.path);
    return Future.value(
      FileUploadSource(
        path: file.path,
        displayName: p.basename(file.path),
        length: stat.size,
        mtimeMs: stat.mtimeMs,
      ),
    );
  }

  /// Creates the `folder` run for a walked folder and prepares it as
  /// [addFiles] prepares a `files` run. A walked file that cannot be opened is
  /// left out as unreadable. Throws [UploadsUnavailable] as [addFiles] does;
  /// [onRunStored] as [addFiles]'s.
  Future<AddFilesResult> addFolder(
    String rootPath,
    FolderWalkResult walk, {
    required bool autoImport,
    void Function()? onRunStored,
  }) async {
    if (isClosed) throw const UploadsUnavailable();
    final advertised = await _feature();
    if (advertised == null) throw const UploadsUnavailable();
    final token = (await _binding.current())?.localBindingId;
    if (token == null) throw const UploadsUnavailable();
    final limits = advertised.block.limits;

    final sources = <FileUploadSource>[];
    final unreadable = <String>[];
    for (final file in walk.audioFiles) {
      try {
        sources.add(await _walkedSource(walk, file));
      } on UploadSourceUnavailable {
        unreadable.add(p.basename(file.path));
      }
    }
    final run = await _withRunsLock(() async {
      final created = await _runs.create(
        token,
        kind: UploadRunKind.folder,
        label: p.basename(rootPath),
        rootPath: rootPath,
        autoImport: autoImport,
        filesFound: walk.audioFiles.length,
        bytesFound: walk.bytesFound,
      );
      _ownRuns.add(created.runId);
      return created;
    });
    onRunStored?.call();
    return _prepareRun(token, limits, run, sources, unreadable);
  }

  Future<AddFilesResult> _prepareRun(
    String token,
    UploadLimits limits,
    UploadRun run,
    List<FileUploadSource> sources,
    List<String> unreadable,
  ) async {
    // Closed meanwhile: nothing is prepared; the run is left as a stopped
    // preparation leaves it.
    if (isClosed) return const AddFilesResult(batchUuids: [], leftOut: []);
    final leftOut = <LeftOutFile>[];
    final batchUuids = <String>[];
    try {
      await _prepareUntilCancelWritten(token, limits, run, 'addFiles', (
        preparation,
        current,
        resumed,
      ) async {
        if (resumed) leftOut.clear();
        await preparation.run(
          current,
          sources,
          unreadable: unreadable,
          onLeftOut: leftOut.add,
          onBatchUuid: batchUuids.add,
          resumed: resumed,
        );
        return true;
      });
    } catch (_) {
      _preparations.remove(run.runId);
      // A preparation that broke off is not left `preparing` (and active)
      // for the session, nor ended as if every file were prepared: a folder
      // run waits for its folder to be picked again, which continues it; a
      // selection, which is held in memory only, is cancelled as a lost one
      // is, and its stored files are still sent. A run stopped meanwhile is
      // left as its stop leaves it. The throw still reaches the caller.
      await _brokeOff(token, run);
      rethrow;
    }
    _preparations.remove(run.runId);
    await _endPreparation(token, run.runId);
    return AddFilesResult(batchUuids: batchUuids, leftOut: leftOut);
  }

  /// Runs [attempt] with a new preparation, registered in [_preparations]
  /// so that [cancelRun], a stop at the limit and [quiesce] stop it (the
  /// caller removes it). A Cancel that stopped it holds it until the cancel
  /// is written; when the write failed it goes on as a resumed one, on the
  /// run as stored now: a file it stored is counted once, not read or
  /// queued again. Answers the last attempt's answer; a throw reaches the
  /// caller.
  Future<bool> _prepareUntilCancelWritten(
    String token,
    UploadLimits limits,
    UploadRun run,
    String reason,
    Future<bool> Function(
      UploadPreparation preparation,
      UploadRun run,
      bool resumed,
    )
    attempt,
  ) async {
    try {
      final preparation = _preparationFor(token, limits, reason, run.runId);
      final done = attempt(preparation, run, false);
      _preparations[run.runId] = (preparation: preparation, done: done);
      var prepared = await done;
      while (!await _cancelWritten(run.runId)) {
        if (isClosed ||
            _cancelledRuns.contains(run.runId) ||
            _limitedRuns.contains(run.runId)) {
          break;
        }
        final current = await _runs.find(token, run.runId);
        if (current == null || current.state != UploadRunState.preparing) {
          break;
        }
        // The stopped preparation's mark is not the resumed one's.
        _setWaitingForServer(run.runId, false);
        final again = _preparationFor(token, limits, reason, run.runId);
        final next = attempt(again, current, true);
        _preparations[run.runId] = (preparation: again, done: next);
        prepared = await next;
      }
      return prepared;
    } finally {
      // An ended, stopped or broken preparation never leaves its run marked.
      _setWaitingForServer(run.runId, false);
    }
  }

  Future<void> _brokeOff(String token, UploadRun run) async {
    if (isClosed ||
        _cancelledRuns.contains(run.runId) ||
        _limitedRuns.contains(run.runId)) {
      return;
    }
    try {
      await _runs.update(
        token,
        run.runId,
        state: run.kind == UploadRunKind.folder
            ? UploadRunState.needsFolder
            : UploadRunState.cancelled,
      );
    } catch (e) {
      developer.log('${e.runtimeType}', name: 'UploadManager');
    }
  }

  UploadPreparation _preparationFor(
    String token,
    UploadLimits limits,
    String reason,
    String runId,
  ) => UploadPreparation(
    shortcut: _shortcut,
    known: _known,
    reattach: _reattach,
    digestCache: _digestCache,
    askAgain: _askAgain,
    bindingToken: token,
    limits: limits,
    intents: _intents,
    runs: _runs,
    submissions: _submissions,
    clock: _clock,
    onBatchStored: () => _runner.request(reason),
    newUuid: _newUuid,
    newBatchUuid: _newBatchUuid,
    onWaitingForServer: (waiting) => _setWaitingForServer(runId, waiting),
  );

  /// A `folder` run an earlier manager left `preparing` (Windows, Linux),
  /// or one whose folder was picked again ([walked]): its preparation is
  /// registered now, so [cancelRun] and [quiesce] stop it, and it runs
  /// without being awaited.
  void _resumeFolderRun(
    String token,
    UploadLimits limits,
    UploadRun run, {
    FolderWalkResult? walked,
  }) {
    unawaited(() async {
      try {
        if (await _prepareUntilCancelWritten(
          token,
          limits,
          run,
          'resume',
          (preparation, current, _) =>
              _walkAndPrepare(token, preparation, current, walked),
        )) {
          await _endPreparation(token, run.runId);
        }
      } catch (e, st) {
        developer.log(
          'resuming a folder run failed',
          name: 'UploadManager',
          error: e,
          stackTrace: st,
        );
        // On any system the run then waits for its folder to be picked
        // again: it is not left `preparing` (and active) for the session,
        // and its files not prepared yet are not dropped. A run stopped
        // meanwhile is left as its stop leaves it.
        if (!isClosed &&
            !_cancelledRuns.contains(run.runId) &&
            !_limitedRuns.contains(run.runId)) {
          try {
            await _runs.update(
              token,
              run.runId,
              state: UploadRunState.needsFolder,
            );
          } catch (e, st) {
            developer.log(
              'a folder run whose resume failed could not wait for its folder',
              name: 'UploadManager',
              error: e,
              stackTrace: st,
            );
          }
        }
      } finally {
        _preparations.remove(run.runId);
      }
    }());
  }

  /// Walks the run's folder again, unless [walked], and prepares what it
  /// holds. A folder that cannot be listed sends the run to `needs_folder`.
  /// False when the run was not prepared.
  Future<bool> _walkAndPrepare(
    String token,
    UploadPreparation preparation,
    UploadRun run,
    FolderWalkResult? walked,
  ) async {
    // A limit stop ends the walk as a cancel does: the stop waits for it.
    bool stopped() =>
        isClosed ||
        _cancelledRuns.contains(run.runId) ||
        _limitedRuns.contains(run.runId);
    final root = run.rootPath;
    var walk = walked;
    if (walk == null) {
      try {
        if (root == null) throw const UploadSourceUnavailable();
        walk = await walkFolder(root, stopped: stopped);
      } on UploadSourceUnavailable {
        if (stopped()) return false;
        await _runs.update(token, run.runId, state: UploadRunState.needsFolder);
        return false;
      }
      if (stopped() || _limitedRuns.contains(run.runId)) return false;
      await _runs.update(
        token,
        run.runId,
        filesFound: Value(walk.audioFiles.length),
        bytesFound: Value(walk.bytesFound),
      );
    }
    final sources = <FileUploadSource>[];
    final unreadable = <String>[];
    for (final file in walk.audioFiles) {
      try {
        sources.add(await _walkedSource(walk, file));
      } on UploadSourceUnavailable {
        unreadable.add(p.basename(file.path));
      }
    }
    await preparation.run(run, sources, unreadable: unreadable, resumed: true);
    return true;
  }

  /// Continues a run waiting for its folder when [pickedPath] is that
  /// folder: walks the run's own `root_path` again, sets the run
  /// `preparing` and resumes its preparation (not awaited); true. False, and
  /// nothing changes, when the folder differs or the run does not wait for
  /// it. A folder that cannot be listed throws [UploadSourceUnavailable] and
  /// the run keeps waiting; throws [UploadsUnavailable] as [addFolder] does.
  /// [onProgress] is told the audio files found so far, as [walkFolder] does.
  /// A walk ended by [stopped] changes nothing: false, and the run keeps
  /// waiting for its folder.
  Future<bool> continueFolderRun(
    String runId,
    String pickedPath, {
    bool Function()? stopped,
    void Function(int audioFound)? onProgress,
  }) async {
    if (isClosed) throw const UploadsUnavailable();
    final token = (await _binding.current())?.localBindingId;
    if (token == null) throw const UploadsUnavailable();
    final run = await _runs.find(token, runId);
    final root = run?.rootPath;
    if (run == null ||
        root == null ||
        run.state != UploadRunState.needsFolder ||
        !_sameFolder(pickedPath, root)) {
      return false;
    }
    final limits = (await _feature())?.block.limits;
    if (limits == null) throw const UploadsUnavailable();
    final walk = await walkFolder(
      root,
      stopped: () => isClosed || (stopped?.call() ?? false),
      onProgress: onProgress,
    );
    if (isClosed || (stopped?.call() ?? false)) return false;
    return _withRunsLock(() async {
      final now = await _runs.find(token, runId);
      if (now == null ||
          now.state != UploadRunState.needsFolder ||
          _preparations.containsKey(runId)) {
        return false;
      }
      // A Stop pressed while the lock was awaited still writes nothing.
      if (isClosed || (stopped?.call() ?? false)) return false;
      await _runs.update(
        token,
        runId,
        state: UploadRunState.preparing,
        filesFound: Value(walk.audioFiles.length),
        bytesFound: Value(walk.bytesFound),
      );
      _ownRuns.add(runId);
      _resumeFolderRun(token, limits, now, walked: walk);
      return true;
    });
  }

  /// The two folders are one: each resolved through its links, then
  /// compared exactly; as given when either cannot be resolved.
  static bool _sameFolder(String picked, String root) {
    String? resolved(String path) {
      try {
        return Directory(path).resolveSymbolicLinksSync();
      } on FileSystemException {
        return null;
      }
    }

    final a = resolved(picked);
    final b = resolved(root);
    return a == null || b == null ? picked == root : a == b;
  }

  /// Cancels a run that is `preparing`, `sending` or `needs_folder`: its
  /// preparation stops, and its stored batches whose allocation was never
  /// sent are not allocated (their files end `cancelled`: the server never
  /// had them; for a run waiting for its folder their stored batch records
  /// go with them). Files the server holds whose bytes it has not received
  /// (queued, uploading, waiting to be picked again) are marked `cancelling`
  /// in the same write, and the server is told by the path that tells it
  /// for a row's Cancel; files whose bytes the server has (being checked,
  /// held for review, failed, imported) are kept. A run in any other state
  /// is left as it is.
  ///
  /// From the press until the cancel is written no transfer of the run
  /// starts; a preparation the press stopped waits for the write and, when
  /// the write failed, goes on.
  Future<void> cancelRun(String runId) async {
    if (isClosed) return;
    final held = _runsBeingCancelled.add(runId);
    final parked = _preparations.containsKey(runId)
        ? _cancelWrites.putIfAbsent(runId, Completer<bool>.new)
        : null;
    var written = false;
    try {
      await _cancelRun(runId);
      written = true;
    } finally {
      if (held) _runsBeingCancelled.remove(runId);
      if (parked != null && !parked.isCompleted) {
        _cancelWrites.remove(runId);
        parked.complete(written);
      }
    }
  }

  /// Whether the Cancel that stopped [runId]'s preparation was written;
  /// true when none did.
  Future<bool> _cancelWritten(String runId) =>
      _cancelWrites[runId]?.future ?? Future.value(true);

  /// The runs whose Cancel is between the press and its write.
  final _runsBeingCancelled = <String>{};

  /// The preparations a Cancel stopped, by run: completed with whether the
  /// cancel was written.
  final _cancelWrites = <String, Completer<bool>>{};

  Future<void> _cancelRun(String runId) async {
    if (isClosed) return;
    // A run still being prepared stops at once.
    final preparation = _preparations[runId];
    // Whether this press set the run's stop: a write that fails takes it back.
    final added = !_cancelledRuns.contains(runId);
    if (preparation != null) {
      _cancelledRuns.add(runId);
      preparation.preparation.stop();
    }
    final token = (await _binding.current())?.localBindingId;
    if (token == null) return;
    final run = await _runs.find(token, runId);
    if (run == null ||
        (run.state != UploadRunState.preparing &&
            run.state != UploadRunState.sending &&
            run.state != UploadRunState.needsFolder)) {
      return;
    }
    // No batch of a run waiting for its folder is allocated before the pick.
    final waitsForFolder = run.state == UploadRunState.needsFolder;
    _cancelledRuns.add(runId);
    if (preparation != null) {
      // A batch it is storing now is stored before the rows are read.
      try {
        await preparation.done;
      } catch (_) {}
    }
    // One transaction: a kill never leaves the run cancelled while files
    // the cancel reached still wait to be allocated, nor the other way round.
    final requested = <String>[];
    final List<UploadIntentRecord> moved;
    try {
      moved = await _binding.runFenced(token, () async {
        // The run is read again here: a limit stop that landed while the
        // preparation was awaited keeps its state and its line.
        final current = await _runs.find(token, runId);
        if (current == null ||
            (current.state != UploadRunState.preparing &&
                current.state != UploadRunState.sending &&
                current.state != UploadRunState.needsFolder)) {
          return const <UploadIntentRecord>[];
        }
        final notSent = <String, List<UploadIntentRecord>>{};
        // Files the server holds whose bytes it has not all received.
        final moved = <UploadIntentRecord>[];
        for (final i in await _intents.forRun(
          token,
          runId,
          states: const {...unsentStates, UploadIntentState.cancelling},
        )) {
          if (_serverHeldUnsent.contains(i.lastState)) {
            moved.add(i);
          } else {
            (notSent[i.batchUuid] ??= []).add(i);
          }
        }
        // A press that finds nothing left to cancel changes nothing: what is
        // being checked or held on the server is kept, so the run goes on.
        if (notSent.isEmpty &&
            moved.isEmpty &&
            preparation == null &&
            current.state == UploadRunState.sending) {
          _cancelledRuns.remove(runId);
          return const <UploadIntentRecord>[];
        }
        final neverSent = <List<UploadIntentRecord>>[];
        for (final MapEntry(key: batchUuid, value: items) in notSent.entries) {
          // A batch being allocated now, or sent before, is cancelled
          // through the server, as a row's Cancel is.
          if (batchUuid == _allocatingBatch || !await _neverSent(batchUuid)) {
            moved.addAll(
              items.where((i) => i.lastState == UploadIntentState.allocating),
            );
            continue;
          }
          neverSent.add(items);
        }
        if (moved.isNotEmpty) {
          for (final i in moved) {
            if (_cancelRequested.add(i.itemUuid)) requested.add(i.itemUuid);
            _runCancels.add(i.itemUuid);
          }
          await _setItems(
            token,
            moved,
            UploadIntentState.cancelling,
            null,
            onlyIfStateIn: const {
              UploadIntentState.allocating,
              ..._serverHeldUnsent,
            },
          );
        }
        for (final items in neverSent) {
          if (waitsForFolder) {
            // Ended below as a cancelled file of a never-sent batch is.
            await _setItems(
              token,
              items,
              UploadIntentState.cancelling,
              null,
              onlyIfStateIn: const {UploadIntentState.allocating},
            );
            continue;
          }
          await _setItems(
            token,
            items,
            ServerItemState.cancelled,
            null,
            onlyIfStateIn: const {
              UploadIntentState.allocating,
              UploadIntentState.cancelling,
            },
          );
          try {
            await _submissions.abandon(
              items.first.batchUuid,
              code: ServerItemState.cancelled,
            );
          } on SubmissionClosed {
            // The submissions are quiesced (a sign-out): the record stays
            // prepared, and the rows are still ended.
          }
        }
        // Its never-sent files end cancelled. A run waiting for its folder
        // deletes their stored batch records; any other settles them as
        // cancelled, so the pruning removes them with their rows.
        if (waitsForFolder) {
          await _intents.dropUnallocated(token, runId, spare: _allocatingBatch);
        }
        await _runs.update(token, runId, state: UploadRunState.cancelled);
        return moved;
      });
    } catch (_) {
      // A file whose row was never written stays sendable, and a run whose
      // cancel was never written is allocated again.
      _cancelRequested.removeAll(requested);
      _runCancels.removeAll(requested);
      if (added) _cancelledRuns.remove(runId);
      rethrow;
    }
    for (final i in moved) {
      _executor.abort(i.itemUuid);
    }
    if (moved.isNotEmpty) _runner.request('cancel', bypassBackoff: true);
  }

  /// The states of a run's files the server holds whose bytes it has not
  /// all received: [unsentStates] without `allocating`.
  static const _serverHeldUnsent = {
    ServerItemState.allocated,
    UploadIntentState.transferring,
    ServerItemState.receiving,
    UploadIntentState.needsReselect,
    UploadIntentState.sourceChanged,
  };

  /// The runs cancelled in this scope: none of their batches not yet sent
  /// is allocated, and no state of theirs is written any more.
  final _cancelledRuns = <String>{};

  /// Files a run's Cancel marked in this scope: each is cancelled only
  /// while the server has not received its bytes; one it has is kept.
  final _runCancels = <String>{};

  /// The server states in which a run's Cancel still cancels a file.
  static const _runCancellable = {
    ServerItemState.allocated,
    ServerItemState.receiving,
  };

  /// The runs stopped at the storage limit in this scope: nothing more of
  /// them is prepared, and none of their batches not yet sent is allocated.
  final _limitedRuns = <String>{};

  /// An allocation of [runId] was refused for the storage limit: the run
  /// stops preparing and allocating and goes to `stopped_at_limit`; its
  /// stored batches not yet allocated and the refused batch's files are
  /// deleted; `not_sent_limit` takes the refused batch's [refusedFiles],
  /// those batches' files and the files not yet prepared. Batches already
  /// allocated are still sent. A run the person cancelled keeps its state.
  /// [writeRefused], when given, writes the refused files inside the stop's
  /// own transaction: a stop that does not commit leaves them to be sent
  /// again, so the next pass replays the refusal and stops the run.
  Future<void> _stopRunAtLimit(
    String token,
    String runId,
    int refusedFiles, {
    Future<void> Function()? writeRefused,
  }) async {
    _limitedRuns.add(runId);
    final running = _preparations[runId];
    running?.preparation.stop();
    if (running != null) {
      // A batch it is storing now is stored before the rows are read.
      try {
        await running.done;
      } catch (_) {}
    }
    await _binding.runFenced(token, () async {
      if (writeRefused != null) await writeRefused();
      final run = await _runs.find(token, runId);
      if (run != null && run.state == UploadRunState.stoppedAtLimit) {
        // A later batch of the run refused as well (an answer that was lost
        // and the batch sent again): its files join the count, and the
        // state is already written.
        await _runs.addNotSentLimit(token, runId, refusedFiles);
        await _intents.dropRefusedAtLimit(token, runId);
        return;
      }
      if (run == null ||
          (run.state != UploadRunState.preparing &&
              run.state != UploadRunState.sending)) {
        return;
      }
      final dropped = await _intents.dropUnallocated(token, runId);
      // The refused batch's files are counted below; they are not kept as
      // rows as well.
      await _intents.dropRefusedAtLimit(token, runId);
      final found = run.filesFound;
      final unprepared = found == null
          ? 0
          : (found - (run.filesPrepared ?? 0)).clamp(0, found);
      await _runs.addNotSentLimit(
        token,
        runId,
        refusedFiles + dropped + unprepared,
      );
      await _runs.update(token, runId, state: UploadRunState.stoppedAtLimit);
    });
  }

  /// A stop at the limit that did not get to write: the run is no longer
  /// marked, and a run still `preparing` whose preparation ended meanwhile
  /// (its end skipped for the mark) is ended now, so it is not left
  /// `preparing` (and active) for the session.
  Future<void> _unmarkLimit(String token, String runId) async {
    _limitedRuns.remove(runId);
    if (_preparations.containsKey(runId)) return;
    try {
      final run = await _runs.find(token, runId);
      if (run?.state != UploadRunState.preparing) return;
      await _endPreparation(token, runId);
    } catch (e) {
      developer.log('${e.runtimeType}', name: 'UploadManager');
    }
  }

  /// The batch the running pass is allocating now, or null.
  String? _allocatingBatch;

  /// Whether the batch's allocation was never sent to the server.
  Future<bool> _neverSent(String batchUuid) async {
    final state = (await _submissions.find(batchUuid))?.state;
    return state == null || state == SubmissionState.prepared;
  }

  /// Whether an intent in [state] is unfinished
  /// ([UploadRunStore.finishedStates]).
  static bool _unfinished(String state) => UploadRunStore.unfinished(state);

  /// The hashing of the run ended: it is `sending` while one of its intents
  /// is unfinished, else `done`. A run stopped meanwhile is left as it is.
  Future<void> _endPreparation(String token, String runId) async {
    final open = (await _intents.forRun(
      token,
      runId,
    )).any((i) => _unfinished(i.lastState));
    if (isClosed ||
        _cancelledRuns.contains(runId) ||
        _limitedRuns.contains(runId)) {
      return;
    }
    await _runs.update(
      token,
      runId,
      state: open ? UploadRunState.sending : UploadRunState.done,
    );
  }

  /// A `sending` run with no unfinished intent left is `done`.
  Future<void> _settleRuns(String token) async {
    final sending = [
      for (final r in await _runs.forBinding(token))
        if (r.state == UploadRunState.sending) r.runId,
    ];
    if (sending.isEmpty) return;
    final counts = await _intents.runCounts(token);
    for (final runId in sending) {
      final open = (counts[runId] ?? const {}).keys.any(_unfinished);
      if (open || _cancelledRuns.contains(runId)) continue;
      await _runs.update(token, runId, state: UploadRunState.done);
      // The run's last tally is read once more after its last file.
      _polling.listAgain();
    }
  }

  /// Once, at this manager's first pass: a `files` run left `preparing` by
  /// an earlier one lost its selection (held in memory only), so the files
  /// not prepared are not added; the files it stored are sent, and it is
  /// `sending` (its line offers Cancel while some are left), or `done` when
  /// none is left. Where the folder can still be read, a `folder` run left
  /// `preparing` walks it again and its preparation continues; with no uploads
  /// block to take the limits from, the next pass looks again. Where the
  /// restart dropped access to the folder, a `folder` run left `preparing`, or
  /// `sending` with files that need their bytes from here, waits for the
  /// folder to be picked.
  Future<void> _endLostPreparations() =>
      _lostPreparations ??= _withRunsLock(() async {
        try {
          final token = (await _binding.current())?.localBindingId;
          if (token == null) {
            _lostPreparations = null;
            return;
          }
          final canReadFolders = _capabilities.keepsFolderAccessAfterRestart;
          var lookAgain = false;
          Map<String, Map<String, int>>? counts;
          for (final run in await _runs.forBinding(token)) {
            if (_ownRuns.contains(run.runId) ||
                _preparations.containsKey(run.runId)) {
              continue;
            }
            if (!canReadFolders &&
                run.kind == UploadRunKind.folder &&
                run.state == UploadRunState.sending) {
              counts ??= await _intents.runCounts(token);
              final byState = counts[run.runId] ?? const <String, int>{};
              if (needsBytesHereStates.any((s) => (byState[s] ?? 0) > 0)) {
                await _runs.update(
                  token,
                  run.runId,
                  state: UploadRunState.needsFolder,
                );
              }
              continue;
            }
            if (run.state != UploadRunState.preparing) continue;
            if (!canReadFolders && run.kind == UploadRunKind.folder) {
              await _runs.update(
                token,
                run.runId,
                state: UploadRunState.needsFolder,
              );
            } else if (run.kind == UploadRunKind.files) {
              counts ??= await _intents.runCounts(token);
              final byState = counts[run.runId] ?? const <String, int>{};
              final open = byState.entries.any(
                (e) => e.value > 0 && _unfinished(e.key),
              );
              await _runs.update(
                token,
                run.runId,
                state: open ? UploadRunState.sending : UploadRunState.done,
              );
            } else if (run.kind == UploadRunKind.folder && canReadFolders) {
              final limits = (await _feature())?.block.limits;
              if (limits == null) {
                lookAgain = true;
                continue;
              }
              _resumeFolderRun(token, limits, run);
            }
          }
          if (lookAgain) _lostPreparations = null;
        } catch (_) {
          _lostPreparations = null;
          rethrow;
        }
      });
  Future<void>? _lostPreparations;

  /// The runs this manager made.
  final _ownRuns = <String>{};

  /// Orders making a run against the search for lost ones, so that a run
  /// being made is never taken for one an earlier manager left.
  Future<void> _runsLock = Future.value();

  Future<T> _withRunsLock<T>(Future<T> Function() body) {
    final result = _runsLock.then((_) => body());
    _runsLock = result.then((_) {}, onError: (Object _) {});
    return result;
  }

  /// The preparations running now, by run; [quiesce] stops them.
  final _preparations =
      <String, ({UploadPreparation preparation, Future<void> done})>{};

  /// Completed by the next pass that reaches the server.
  Completer<void>? _askAgainWaiter;

  /// When a preparation may ask the server again about files whose call
  /// threw: at the next pass past the offline, parked, capability and token
  /// checks.
  Future<void> _askAgain() {
    final waiter = _askAgainWaiter ??= Completer<void>();
    _armAskAgain();
    return waiter.future;
  }

  /// Requests a pass when [knownFilesRetryDelay] has passed since a
  /// preparation began to wait, so a wait never depends on an unrelated
  /// pass. At most one at a time.
  Timer? _askAgainTimer;

  /// When (UTC ms) [_askAgainTimer] is due; kept while a waiter completed
  /// early waits again, so the time left is not counted afresh.
  int? _askAgainDueMs;

  void _armAskAgain() {
    if (_closing.isCompleted || _askAgainTimer?.isActive == true) return;
    final now = _clock.nowUtcMs();
    final due = _askAgainDueMs;
    final dueMs = due != null && due > now
        ? due
        : now + knownFilesRetryDelay.inMilliseconds;
    _askAgainDueMs = dueMs;
    _askAgainTimer = _timer(Duration(milliseconds: dueMs - now), () {
      _askAgainTimer = null;
      _askAgainDueMs = null;
      if (_askAgainWaiter != null) _runner.request('askAgain');
    });
  }

  void _cancelAskAgain() {
    _askAgainTimer?.cancel();
    _askAgainTimer = null;
    _askAgainDueMs = null;
  }

  /// The transferring items with the bytes sent as each was first reported.
  /// It changes when an item starts or ends its transfer and not with each
  /// chunk: a chunk's bytes are [progressOf]'s, so a chunk rebuilds no page.
  ValueListenable<Map<String, int>> get progress => _executor.progress;

  /// Bytes sent so far by [itemUuid]'s transfer; null while it is not
  /// transferring (unknown, never 0). A chunk notifies this item's
  /// listeners only, so a row listening to it rebuilds alone. The notifier
  /// of an ended transfer nobody listens to is released.
  ValueListenable<int?> progressOf(String itemUuid) =>
      _executor.progressOf(itemUuid);

  /// The latest summary of each batch the server lists, by batch UUID.
  ValueListenable<Map<String, UploadBatch>> get batches => _polling.batches;

  /// The batches another device is sending, from this device's own reads
  /// and clock ([UploadArrivals]). In memory only.
  ValueListenable<Set<String>> get otherDeviceSending => _otherDeviceSending;
  final _otherDeviceSending = ValueNotifier<Set<String>>(const {});
  UploadArrivals _arrivals = UploadArrivals.empty;

  /// The runs whose preparation holds files back after a failed known-files
  /// call (so their line says the server is awaited). In memory only.
  ValueListenable<Set<String>> get preparationsWaitingForServer =>
      _waitingForServer;
  final _waitingForServer = ValueNotifier<Set<String>>(const {});

  void _setWaitingForServer(String runId, bool waiting) {
    if (_waitingForServer.value.contains(runId) == waiting) return;
    _waitingForServer.value = waiting
        ? {..._waitingForServer.value, runId}
        : ({..._waitingForServer.value}..remove(runId));
  }

  void _publishOtherDeviceSending() {
    final next = _arrivals.sendingBatches(_clock.nowUtcMs());
    if (!setEquals(next, _otherDeviceSending.value)) {
      _otherDeviceSending.value = next;
    }
  }

  /// How many items hold a progress notifier now.
  @visibleForTesting
  int get progressNotifierCount => _executor.progressNotifierCount;

  /// Items whose cancel this scope pressed: in the set from the press until
  /// its row is no longer `cancelling` and needs its bytes again. Added at a
  /// press (`cancel`, `_cancelRun`) and again by `cancel` when its row reads
  /// `cancelling` after its write; removed when a press's write fails or
  /// leaves the row not `cancelling` (only by the press that added it), and
  /// when a Retry returns the row to `allocated`. While in the set no
  /// transfer of it starts and a running one writes nothing; an entry left
  /// for an ended or kept row does nothing (dispatch reads only rows waiting
  /// for bytes).
  final _cancelRequested = <String>{};

  /// A 401 answered a transfer: nothing more is sent until the scope ends or
  /// [resumeAfterBoundServerBack] (another server had sent the 401).
  bool _authParked = false;

  /// Another server answered: every running PUT was stopped and leaves its
  /// row untouched. Cleared when a pass gets a verified token again.
  bool _instanceChanged = false;

  /// Another server answered while Uploads was hidden: the run poll of a
  /// hidden page stays off until the page is shown or the session resumes.
  bool _runPollStopped = false;

  void _onInstanceChanged() {
    _instanceChanged = true;
    _polling.stopFollowing();
    _polling.clearBatches();
    if (!_visible.value) {
      _runPollStopped = true; // a hidden page's run poll ends
      _polling.cancel();
    }
    _executor.abortAll();
  }

  /// Cancels one file. A rejected item (the server never had it) is just
  /// marked cancelled; any other unfinished item becomes `cancelling`, its
  /// running transfer is aborted, and the runner sends the DELETE.
  /// An item this device holds no intent for throws [UploadIntentMissing].
  Future<void> cancel(String itemUuid) async {
    if (isClosed) return;
    final token = (await _binding.current())?.localBindingId;
    if (token == null) return;
    final intent = await _intents.find(token, itemUuid);
    if (intent == null) throw const UploadIntentMissing();
    if (endedStates.contains(intent.lastState)) return;
    if (intent.lastState == UploadIntentState.rejected) {
      await _setItems(token, [intent], ServerItemState.cancelled, null);
      return;
    }
    final added = _cancelRequested.add(itemUuid);
    // The person aimed at this one file: it is cancelled as asked.
    _runCancels.remove(itemUuid);
    // Only over a state that may still be cancelled: a run's cancel may
    // have ended the file since it was read.
    try {
      await _setItems(
        token,
        [intent],
        UploadIntentState.cancelling,
        null,
        onlyIfStateIn: cancellableStates,
      );
    } catch (_) {
      if (added) _cancelRequested.remove(itemUuid);
      rethrow;
    }
    final now = await _intents.find(token, itemUuid);
    if (now?.lastState == UploadIntentState.cancelling) {
      // A Retry or another press may have removed it meanwhile.
      _cancelRequested.add(itemUuid);
    } else if (added) {
      _cancelRequested.remove(itemUuid);
    }
    _executor.abort(itemUuid);
    _runner.request('cancel', bypassBackoff: true);
  }

  /// Takes one ended file off this device's list; the server is not told.
  Future<void> dismiss(String itemUuid) async {
    final token = isClosed ? null : (await _binding.current())?.localBindingId;
    if (token != null) await _intents.dismiss(token, itemUuid);
  }

  /// Offers a file for an item whose source was lost (`needs_reselect`) or
  /// changed (`source_changed`). Only the identical bytes are accepted; the
  /// item is then sent again under a fresh transfer operation id.
  Future<ReselectOutcome> reselect(
    String itemUuid,
    FileUploadSource source,
  ) async {
    if (isClosed) return ReselectOutcome.notNeeded;
    final token = (await _binding.current())?.localBindingId;
    if (token == null) return ReselectOutcome.notNeeded;
    final intent = await _intents.find(token, itemUuid);
    if (intent == null ||
        (intent.lastState != UploadIntentState.needsReselect &&
            intent.lastState != UploadIntentState.sourceChanged)) {
      return ReselectOutcome.notNeeded;
    }
    final UploadSourceDescriptor descriptor;
    try {
      descriptor = await UploadSourceDescriptor.of(source);
    } on UploadSourceUnavailable {
      return ReselectOutcome.unreadable;
    } on UploadSourceChanged {
      return ReselectOutcome.changedWhileReading;
    }
    if (descriptor.length != intent.expectedLength ||
        descriptor.sha256.toLowerCase() !=
            intent.expectedSha256?.toLowerCase()) {
      return ReselectOutcome.differentFile;
    }
    await _intents.update(
      token,
      [itemUuid],
      source: Value(descriptor),
      lastState: const Value(UploadIntentState.allocated),
      lastErrorCode: const Value(null),
      transferOperationUuid: Value(_newUuid()),
      // Only over the state it read: a Cancel tapped while the file was
      // hashed is never written over.
      onlyIfStateIn: const {
        UploadIntentState.needsReselect,
        UploadIntentState.sourceChanged,
      },
    );
    _runner.request('reselect', bypassBackoff: true);
    return ReselectOutcome.accepted;
  }

  /// How long a hidden Uploads page follows this device's own commits.
  static const followLimit = UploadPolling.followLimit;

  /// A PUT whose progress has not moved for this long is aborted (the
  /// `putStream` call has no timeout of its own).
  static const stallTimeout = Duration(seconds: 60);

  /// How long a PUT whose every byte is sent may wait for the server's
  /// answer (it syncs and commits the file first) before it is aborted as
  /// stalled.
  static const answerTimeout = Duration(minutes: 10);

  /// How often a running PUT is checked for a stall.
  static const stallCheckInterval = Duration(seconds: 5);

  /// The submission helper this manager sends through.
  @visibleForTesting
  DurableSubmission get submissions => _submissions;

  /// [quiesce] has begun: nothing is sent any more.
  bool get isClosed => _closing.isCompleted;

  /// Asks the server to retry a failed or duplicate-conflict item, once, at
  /// the review version it reports now. An item back at `allocated` gets a
  /// fresh transfer operation id (a deliberate new send). Any other
  /// error, including a changed server, is rethrown with nothing written.
  /// An answer that leaves the item unfinished reopens its finished upload
  /// (`done` becomes `sending`), so a hidden page still follows it.
  /// An item this device holds no intent for throws [UploadIntentMissing].
  Future<RetryOutcome> retry(String itemUuid) async {
    if (isClosed || _isOffline()) throw const UploadsUnavailable();
    if (featureForNetwork(await _feature()) == null) {
      throw const UploadsUnavailable();
    }
    final token = (await _binding.current())?.localBindingId;
    if (token == null) throw const UploadsUnavailable();
    final intent = await _intents.find(token, itemUuid);
    if (intent == null) throw const UploadIntentMissing();

    final current = await _api.getItem(itemUuid, abortTrigger: _closing.future);

    // Writes only over a failed upload or a duplicate conflict: a Cancel
    // tapped while the request was in flight (the row now `cancelling`) is
    // never overwritten. A row reading `review_ready` is written over only
    // when the server held a duplicate conflict at the start (a fresh read
    // does not mirror one review state over the other, so the row may lag);
    // a truly review-ready row is never written over. True when the row took
    // the answer.
    final writable = current.rawState == ServerItemState.duplicateConflict
        ? const {ServerItemState.failed, ...reviewableStates}
        : const {ServerItemState.failed, ServerItemState.duplicateConflict};
    Future<bool> store(UploadItem item) async {
      final (took, reopened) = await _binding.runFenced(token, () async {
        await _intents.update(
          token,
          [itemUuid],
          lastState: Value(item.rawState),
          lastErrorCode: Value(item.error?.code),
          transferOperationUuid: item.rawState == ServerItemState.allocated
              ? Value(_newUuid())
              : const Value.absent(),
          onlyIfStateIn: writable,
        );
        final took =
            (await _intents.find(token, itemUuid))?.lastState == item.rawState;
        final runId = intent.runId;
        if (!took || runId == null || !_unfinished(item.rawState)) {
          return (took, false);
        }
        // A finished upload with a file moving again is sending: the hidden
        // poll follows it and _settleRuns ends it again. Only over done.
        if ((await _runs.find(token, runId))?.state != UploadRunState.done) {
          return (took, false);
        }
        await _runs.update(token, runId, state: UploadRunState.sending);
        return (took, true);
      });
      // A hidden page arms its 15 s poll at the pass's last step.
      if (reopened) _runner.request('retry', bypassBackoff: true);
      return took;
    }

    try {
      final item = await _api.retry(
        itemUuid,
        expectedReviewVersion: current.reviewVersion,
        abortTrigger: _closing.future,
      );
      if (await store(item)) {
        if (item.rawState == ServerItemState.allocated) {
          // It needs its bytes again: a cancel that did not end it no
          // longer holds its transfer back.
          _cancelRequested.remove(itemUuid);
          _runCancels.remove(itemUuid);
        }
        _polling.changedHere(intent.batchUuid);
      }
      if (item.rawState == ServerItemState.allocated) {
        _runner.request('retry', bypassBackoff: true);
      }
      return RetryOutcome.accepted;
    } on ApiException catch (e) {
      final outcome = e.statusCode != 409
          ? null
          : switch (e.errorCode) {
              'upload_item_not_retryable' => RetryOutcome.notRetryable,
              'upload_archive_children_held' =>
                RetryOutcome.archiveChildrenHeld,
              'upload_review_version_conflict' => RetryOutcome.changed,
              _ => null,
            };
      if (outcome == null) rethrow;
      // A second tap after a lost answer meets the 409 here: the item is
      // re-read, and one found `allocated` goes out again like an accepted
      // retry.
      final reread = await _api.getItem(
        itemUuid,
        abortTrigger: _closing.future,
      );
      final wrote = await store(reread);
      if (wrote && reread.rawState == ServerItemState.allocated) {
        _cancelRequested.remove(itemUuid);
        _runCancels.remove(itemUuid);
      }
      if (outcome == RetryOutcome.archiveChildrenHeld) {
        // The row keeps the reason, so it reads the sentence and offers no
        // Retry: the server's own flag (the failed archive was retryable) is
        // replaced, or it would win over the code.
        await _intents.update(
          token,
          [itemUuid],
          lastErrorCode: const Value('upload_archive_children_held'),
          lastErrorRetryable: const Value(false),
          onlyIfStateIn: const {ServerItemState.failed},
        );
      }
      if (reread.rawState == ServerItemState.allocated) {
        if (wrote) _polling.changedHere(intent.batchUuid);
        _runner.request('retry', bypassBackoff: true);
      }
      // A stale version whose item is now checking or queued one version
      // higher is this retry having happened (only a retry moves a failed or
      // held item there): the answer was lost, nothing changed behind the
      // person's back.
      if (outcome == RetryOutcome.changed &&
          (reread.rawState == ServerItemState.validating ||
              reread.rawState == ServerItemState.allocated) &&
          reread.reviewVersion == current.reviewVersion + 1) {
        return RetryOutcome.accepted;
      }
      return outcome;
    }
  }

  /// Freezes a review action (commit or resolve-duplicate) under one
  /// operation id per review version and asks the runner to send it. The
  /// same version reuses its id; a new version mints a new one.
  /// A [SubmissionConflict] (same id, different body) goes to the caller.
  /// An item this device holds no intent for is adopted from the server first;
  /// one that cannot be adopted throws [UploadIntentMissing].
  Future<void> submitReviewAction(
    String itemUuid,
    ReviewActionKind kind, {
    required int reviewVersion,
    required Map<String, dynamic> body,
  }) async {
    if (isClosed) throw const UploadsUnavailable();
    final token = (await _binding.current())?.localBindingId;
    if (token == null) throw const UploadsUnavailable();
    var intent = await _intents.find(token, itemUuid);
    if (intent == null) {
      // An item of another device: read it from the server and adopt it. An
      // item the server no longer has, or one adoption cannot take (a child of
      // an unknown parent, a top-level item that has ended), is refused; every
      // other failure to read it reaches the caller.
      final UploadItem item;
      try {
        item = await _api.getItem(itemUuid, abortTrigger: _closing.future);
      } on ApiException catch (e) {
        if (e.statusCode == 404 && e.errorCode == 'upload_item_not_found') {
          throw const UploadIntentMissing();
        }
        rethrow;
      }
      await _intents.adoptListedItems(token, [item]);
      intent = await _intents.find(token, itemUuid);
      if (intent == null) throw const UploadIntentMissing();
    }
    final state = intent.operationUuid == null
        ? null
        : (await _submissions.find(intent.operationUuid!))?.state;
    final reuse =
        intent.operationUuid != null &&
        intent.reviewGeneration == reviewVersion &&
        (state == null || _unresolved.contains(state));
    final operation = reuse ? intent.operationUuid! : _newUuid();
    if (!reuse) {
      await _intents.update(
        token,
        [itemUuid],
        operationUuid: Value(operation),
        reviewGeneration: Value(reviewVersion),
      );
    }
    await _submissions.prepare(
      kind: kind.submissionKind,
      operationUuid: operation,
      frozenBodyJson: jsonEncode({...body, 'operation_uuid': operation}),
      bindingToken: token,
    );
    await _intents.update(
      token,
      [itemUuid],
      lastState: const Value(UploadIntentState.reviewSubmitted),
      lastErrorCode: const Value(null),
      onlyIfStateIn: reviewableStates,
    );
    _runner.request('review', bypassBackoff: true);
  }

  /// Sends one confirmation without edits for each `import_failed` item
  /// without saved edits here, of a run ([runId], through its batches) or of
  /// one batch ([batchUuid]), and returns how many were sent. Only the batches
  /// whose polled summary counts a failed import are read, every item page
  /// of each. An item this device holds no row for ([UploadIntentMissing])
  /// is skipped and not counted; any other error ends the call and reaches
  /// the caller, what was prepared before it stays prepared. An item whose
  /// intent here holds saved edits (the review page's draft) is not sent: it
  /// stays for review and is counted in `kept`.
  Future<({int sent, int kept})> retryFailedImports({
    String? runId,
    String? batchUuid,
  }) async {
    assert(
      (runId == null) != (batchUuid == null),
      'give exactly one of runId and batchUuid',
    );
    if (isClosed) throw const UploadsUnavailable();
    final token = (await _binding.current())?.localBindingId;
    if (token == null) throw const UploadsUnavailable();
    final failed = {
      for (final MapEntry(:key, :value) in _polling.batches.value.entries)
        if ((value.importFailed ?? 0) > 0) key,
    };
    final batches = batchUuid != null
        ? {if (failed.contains(batchUuid)) batchUuid}
        : {
            for (final MapEntry(:key, :value) in (await _intents.batchRuns(
              token,
              failed,
            )).entries)
              if (value == runId) key,
          };
    var sent = 0;
    var kept = 0;
    for (final batch in batches) {
      // The review page's saved edits would be lost by a confirmation
      // without edits: such an item stays for review.
      final withEdits = {
        for (final r in await _intents.forBatches(
          token,
          {batch},
          const {
            ServerItemState.reviewReady,
            ServerItemState.committing,
            UploadIntentState.reviewSubmitted,
          },
        ))
          if (decodeDraft(r.draftJson).isNotEmpty) r.itemUuid,
      };
      String? cursor;
      // A repeated cursor would loop forever.
      final seenCursors = <String>{};
      do {
        final page = await _api.listItems(
          batch,
          after: cursor,
          limit: _adoptItemPageSize,
          abortTrigger: _closing.future,
        );
        for (final item in page.items) {
          if (item.rawState != ServerItemState.reviewReady ||
              item.holdReason != UploadHoldReason.importFailed) {
            continue;
          }
          // A confirmation cannot help an item the library change refused.
          if (serverRefusedReviewCodes.contains(item.error?.code)) continue;
          // Nor one the server marks not retryable: it counts only the
          // others as failed imports.
          if (item.error?.retryable == false) continue;
          if (withEdits.contains(item.itemUuid)) {
            kept++;
            continue;
          }
          try {
            await submitReviewAction(
              item.itemUuid,
              ReviewActionKind.commit,
              reviewVersion: item.reviewVersion,
              body: CommitBody(
                baseReviewVersion: item.reviewVersion,
                edits: const {},
                writeTags: false,
                acknowledged: AcknowledgedDuplicates.none,
              ).toJson(),
            );
            sent++;
          } on UploadIntentMissing {
            continue;
          }
        }
        cursor = page.nextAfter;
      } while (cursor != null && seenCursors.add(cursor));
    }
    return (sent: sent, kept: kept);
  }

  /// A submission still waiting for an answer; a settled one is never reused.
  static const _unresolved = {
    SubmissionState.prepared,
    SubmissionState.sent,
    SubmissionState.ambiguous,
  };

  /// Requests a pass (e.g. at scope start, to resume unfinished intents).
  void start() => _runner.request('start');

  /// Requests a pass for [reason] (recovery edges bypass a pending backoff).
  void request(String reason, {bool bypassBackoff = false}) =>
      _runner.request(reason, bypassBackoff: bypassBackoff);

  /// Completes when no pass is running, or the running one waits for the
  /// binding gate to verify (a wait only the gate or [quiesce] ends).
  ///
  /// [waitForPass]: completes only when no pass runs or is queued to run at
  /// once, gate waits and answers included. A test seam: nothing in the app
  /// calls [idle]. The future never completes while a pass waits at the
  /// binding gate, until the gate opens or [quiesce] ends the wait. Never
  /// await it from inside a pass: the pass would wait for itself. Neither
  /// the backoff retry timer nor the timer of a pass's `rerunAfter` is
  /// waited for.
  Future<void> idle({bool waitForPass = false}) => waitForPass
      ? _runner.whenIdle()
      : _gateWait.waiting
      ? Future.value()
      : Future.any([_runner.whenIdle(), _gateWait.nextWaitBegins]);

  Future<void> quiesce() async {
    if (!_closing.isCompleted) _closing.complete();
    _pruneTimer?.cancel();
    _pruneTimer = null;
    final pruning = _pruning;
    // A stopped preparation ends after the database write it is making.
    final preparing = [
      for (final running in _preparations.values) running.done,
    ];
    for (final running in _preparations.values) {
      running.preparation.stop();
    }
    _executor.abortAll(); // ends the PUTs and their watchdogs
    _polling.cancel();
    _cancelAskAgain();
    _visible.removeListener(_onVisibleChanged);
    await _runner.quiesce();
    await _executor.close();
    for (final done in preparing) {
      try {
        await done;
      } catch (_) {}
    }
    // The pass logs its own failure; its deletes land before this returns.
    await pruning;
  }

  final _closing = Completer<void>();

  /// A pass's wait for the server check; [quiesce] ends it.
  late final _gateWait = GateWait(gate: _gate, closing: _closing.future);

  /// One pass: allocates every batch that still has `allocating` intents.
  Future<PassOutcome> _runPass(Set<String> reasons) async {
    try {
      await _endLostPreparations();
    } on BindingFencedException {
      return const PassDone();
    }
    if (_authParked) return _parked();
    if (_isOffline()) return const PassFailed(BackoffReason.offline);
    var feature = featureForNetwork(await _feature());
    if (feature == null && _refreshCapabilities != null) {
      // Online with no live block (a failed /app/info read leaves it cached or
      // absent): re-read once and decide on the fresh answer.
      try {
        await _refreshCapabilities();
      } catch (_) {}
      feature = featureForNetwork(await _feature());
    }
    if (feature == null) {
      return const PassFailed(BackoffReason.capabilityMissing);
    }
    try {
      final token = await _gateWait.token();
      if (token == null) return const PassDone();
      final waiter = _askAgainWaiter;
      _askAgainWaiter = null;
      final due = _askAgainDueMs;
      if (due == null || _clock.nowUtcMs() >= due) _cancelAskAgain();
      waiter?.complete();
      _instanceChanged = false;
      // Only the batches the pass can act on are read: those of a file the
      // person cancelled, and the oldest batches waiting for their
      // allocation, as many files as the window of unsent files has room
      // for. The files that wait for their turn beyond it, and the files
      // already sent, are never read.
      final cancelling = await _intents.forBindingInStates(token, const {
        UploadIntentState.cancelling,
      });
      // A run waiting for its folder sends nothing until the pick, so its
      // unsent items do not hold back the uploads that can be sent.
      var unsent = await _intents.countInStates(
        token,
        UploadIntentState.awaitingBytes,
        excludeRunsInState: UploadRunState.needsFolder,
      );
      final room = unsentWindow - unsent;
      final waiting = await _intents.oldestWaiting(
        token,
        limit: room,
        excludeRunsInState: UploadRunState.needsFolder,
      );
      // A batch is allocated whole: the batches of the cancelled files, and
      // those of the waiting files when the read stopped at the window (it
      // may have cut one), are read whole.
      final rows = {for (final i in waiting) i.itemUuid: i};
      for (final i in await _intents.forBatches(
        token,
        {
          for (final i in cancelling) i.batchUuid,
          if (waiting.length >= room)
            for (final i in waiting) i.batchUuid,
        },
        const {UploadIntentState.allocating, UploadIntentState.cancelling},
      )) {
        rows[i.itemUuid] = i;
      }
      // Oldest first, as the list shows them.
      final ordered = rows.values.toList()
        ..sort(
          (a, b) => a.createdAtMs != b.createdAtMs
              ? a.createdAtMs.compareTo(b.createdAtMs)
              : a.batchUuid != b.batchUuid
              ? a.batchUuid.compareTo(b.batchUuid)
              : a.selectionIndex != b.selectionIndex
              ? a.selectionIndex.compareTo(b.selectionIndex)
              : a.itemUuid.compareTo(b.itemUuid),
        );
      final batches = <String, List<UploadIntentRecord>>{};
      for (final intent in ordered) {
        (batches[intent.batchUuid] ??= []).add(intent);
      }
      // A run waiting for its folder allocates nothing until the pick.
      final waitingForFolder = batches.isEmpty
          ? const <String>{}
          : {
              for (final r in await _runs.forBinding(token))
                if (r.state == UploadRunState.needsFolder) r.runId,
            };
      var transient = false;
      var batchThrew = false;
      for (final MapEntry(key: batchUuid, value: items) in batches.entries) {
        if (items.any((i) => waitingForFolder.contains(i.runId))) continue;
        // A batch never sent whose every file was cancelled is ended on the
        // device: the server never knew its files, and announcing them would
        // count them against the storage limit.
        if (_allocating(items).isEmpty &&
            _cancelling(items).isNotEmpty &&
            !items.every((i) => i.expectedSha256 == null) &&
            await _neverSent(batchUuid)) {
          await _binding.runFenced(token, () async {
            await _setItems(
              token,
              _cancelling(items),
              ServerItemState.cancelled,
              null,
              onlyIfStateIn: const {UploadIntentState.cancelling},
            );
            if (await _submissions.find(batchUuid) != null) {
              await _submissions.abandon(
                batchUuid,
                code: ServerItemState.cancelled,
              );
            }
          });
          continue;
        }
        if (!await _needsAllocation(items)) continue;
        // A stored batch waits while the window of unsent items is full. A
        // batch with nothing to send (only cancelled files) adds nothing to
        // it and goes through.
        if (unsent >= unsentWindow && _allocating(items).isNotEmpty) continue;
        final runId = items.map((i) => i.runId).nonNulls.firstOrNull;
        if (runId != null &&
            (_cancelledRuns.contains(runId) || _limitedRuns.contains(runId)) &&
            await _neverSent(batchUuid)) {
          continue;
        }
        final SubmissionOutcome outcome;
        _allocatingBatch = batchUuid;
        try {
          outcome = await _allocate(token, batchUuid, items);
        } on SubmissionConflict catch (e) {
          // The batch's stored body is not the one its rows build now: it
          // can never be sent. Its rows end rejected; the other batches go on.
          developer.log('${e.runtimeType}', name: 'UploadManager');
          await _setItems(
            token,
            items,
            UploadIntentState.rejected,
            null,
            onlyIfStateIn: const {
              UploadIntentState.allocating,
              UploadIntentState.cancelling,
            },
          );
          continue;
        } catch (e) {
          if (_endsPass(e)) rethrow;
          // Any other throw (an answer the app cannot read, a withheld
          // token) holds back only this batch: the others, the cancels, the
          // review answers and the dispatch go on; the pass is retried.
          developer.log('${e.runtimeType}', name: 'UploadManager');
          batchThrew = true;
          continue;
        } finally {
          _allocatingBatch = null;
        }
        switch (outcome) {
          case SubmissionAccepted():
            unsent += _allocating(items).length;
            await _setItems(
              token,
              _allocating(items),
              UploadIntentState.allocated,
              null,
              onlyIfStateIn: const {UploadIntentState.allocating},
            );
          case SubmissionRejected(:final code):
            final refusedFiles = _allocating(items).length;
            // A batch that held no file to send never stops its run.
            final limitRun =
                code == storageLimitExceededCode && refusedFiles > 0
                ? runId
                : null;
            // The run is marked stopped before the refused files are
            // written: a preparation ending meanwhile then leaves the run to
            // the stop instead of writing it `done`.
            final marked = limitRun != null && _limitedRuns.add(limitRun);
            Future<void> writeRefused() async {
              await _setItems(
                token,
                _allocating(items),
                UploadIntentState.rejected,
                code,
                onlyIfStateIn: const {UploadIntentState.allocating},
              );
              await _setItems(
                token,
                _cancelling(items),
                ServerItemState.cancelled,
                null,
                onlyIfStateIn: const {UploadIntentState.cancelling},
              );
            }

            try {
              if (limitRun != null) {
                // The refused files are written by the stop itself: a stop
                // that does not commit leaves them for the next pass.
                await _stopRunAtLimit(
                  token,
                  limitRun,
                  refusedFiles,
                  writeRefused: writeRefused,
                );
              } else {
                await writeRefused();
              }
            } catch (_) {
              if (marked) await _unmarkLimit(token, limitRun);
              rethrow;
            }
          case SubmissionAmbiguous(:final cause):
            if (isUnauthorized(cause)) {
              return _parked();
            }
            transient = true;
          case SubmissionFenced():
            return const PassDone();
        }
        if (transient) break;
      }
      if (batchThrew) transient = true;
      // Hidden with a run active: the batch list is read, but no more often
      // than the hidden interval; a follow window's quicker ticks read only
      // the followed batches.
      final hiddenRunPoll =
          reasons.contains('poll') &&
          !_visible.value &&
          !_runPollStopped &&
          _polling.hiddenListDue &&
          await _polling.runActive();
      // The adoption's read of the batch list serves this pass's poll too.
      var listedHere = false;
      // A list this pass found broken is not read again in the same pass.
      var listBroken = false;
      // User actions first, then the status poll; none waits for a transfer.
      final steps = [
        () => _sendCancels(token),
        () => _sendReviewActions(token),
        if (_adoptPending && _visible.value)
          () async {
            final result = await _adoptServerWork(
              token,
              onListBroken: () => listBroken = true,
            );
            listedHere = result is _StepDone;
            return result;
          },
        if (reasons.contains('poll') && _visible.value)
          () async => _pollStatuses(
            token,
            useList:
                listedHere || _polling.listOwed || await _runs.anyActive(token),
            listWhileServerDriven: true,
            refresh: !listedHere && !listBroken,
          ),
        if (hiddenRunPoll)
          () => _pollStatuses(token, useList: true, readUnlisted: false),
        () => _followOwnCommits(
          token,
          poll: reasons.contains('poll') && !_visible.value,
          listRead: hiddenRunPoll,
        ),
        _armHiddenRunPoll,
      ];
      for (final step in steps) {
        switch (await step()) {
          case _StepDone():
            break;
          case _StepRetry():
            transient = true;
          case _StepParked():
            return _parked();
        }
      }
      await _settleRuns(token);
      // The free slots start now; a slot that waits makes the pass come
      // back when it may send. A slot's wait is no failure: the pass's own
      // backoff does not climb and other requests still run a pass.
      await _executor.dispatch(token, feature.limits);
      final wait = _executor.transferWait();
      return transient
          ? PassFailed(BackoffReason.transient, retryAfter: wait)
          : PassDone(rerunAfter: wait);
    } on BindingFencedException {
      return const PassDone();
    } on BindingGateClosedException {
      return const PassDone();
    } on ServerInstanceChangedException {
      _onInstanceChanged();
      return const PassFailed(BackoffReason.offline);
    } on UploadTransferAborted {
      return const PassDone(); // quiesce ended a query
    }
  }

  /// A pass of a hidden page keeps the poll armed while a run is active.
  Future<_StepResult> _armHiddenRunPoll() async {
    if (!_visible.value && !_polling.armed && !_polling.following) {
      await _armForActiveRun();
    }
    return const _StepDone();
  }

  /// The bound server is verified again after another server's 401: the
  /// 401 park ends, this device's own commits still in flight are followed
  /// again (as from the start), and the next request runs a pass.
  void resumeAfterBoundServerBack() {
    _authParked = false;
    _runPollStopped = false;
    _polling.followFromNow();
    _runner.resumeParked();
  }

  /// A wait for auth: nothing is followed until a new pass gets through.
  PassOutcome _parked() {
    _polling.stopFollowing();
    return const PassParked();
  }

  static List<UploadIntentRecord> _allocating(List<UploadIntentRecord> items) =>
      [
        for (final i in items)
          if (i.lastState == UploadIntentState.allocating) i,
      ];

  static List<UploadIntentRecord> _cancelling(List<UploadIntentRecord> items) =>
      [
        for (final i in items)
          if (i.lastState == UploadIntentState.cancelling) i,
      ];

  /// Sends the frozen review actions that are not settled yet, each through
  /// its submission: a lost answer is resolved by the item's status first.
  Future<_StepResult> _sendReviewActions(String token) async {
    // The unresolved submissions are few: they are read first, and only
    // their files, by operation id, whatever state the poll wrote since.
    final unresolved = {
      for (final action in ReviewActionKind.values)
        action.submissionKind: await _submissions.unresolved(
          bindingToken: token,
          kind: action.submissionKind,
        ),
    };
    final intents = await _intents.forOperations(token, {
      for (final rows in unresolved.values)
        for (final row in rows) row.operationUuid,
    });
    var result = const _StepDone() as _StepResult;
    for (final kind in ReviewActionKind.values) {
      for (final row in unresolved[kind.submissionKind]!) {
        final intent = intents
            .where((i) => i.operationUuid == row.operationUuid)
            .firstOrNull;
        if (intent == null) {
          // Replaced by a newer review version: never sent now, settled so
          // that no pass reads it again and the pruner can remove it.
          await _submissions.abandon(row.operationUuid, code: 'review_stale');
          continue;
        }
        final SubmissionOutcome outcome;
        try {
          outcome = await _submissions.submit(
            row.operationUuid,
            send: (r) async => await _review.send(
              kind,
              intent.itemUuid,
              r.frozenBodyJson!,
              abortTrigger: Future.any([r.abortSignal, _closing.future]),
            ),
            status: (_) async {
              final UploadItem item;
              try {
                item = await _api.getItem(
                  intent.itemUuid,
                  abortTrigger: _closing.future,
                );
              } catch (e) {
                throw StatusQueryFailed(e);
              }
              final state = item.rawState;
              // A resolve-duplicate is acted on only by `duplicate`: an item
              // still in `duplicate_conflict` was not resolved.
              final resolve = kind == ReviewActionKind.resolveDuplicate;
              final accepted = resolve
                  ? const {ServerItemState.duplicate}
                  : reviewAcceptedStates;
              if (accepted.contains(state)) {
                return StatusAccepted(item.toReceipt());
              }
              final pending = resolve
                  ? reviewableStates
                  : const {ServerItemState.reviewReady};
              return pending.contains(state) &&
                      item.reviewVersion == intent.reviewGeneration
                  ? const StatusAbsent()
                  : const StatusRejected('review_stale');
            },
            onFailure: (e) => switch (e) {
              // A failed status query never settles the operation as refused.
              StatusQueryFailed(:final cause) =>
                commonFailure(cause) ??
                    SubmissionAmbiguousAs(
                      cause is ApiException && cause.statusCode == 401
                          ? cause.errorCode ?? 'http_401'
                          : 'status_unavailable',
                    ),
              // A refused review answer is final whatever `retryable` says.
              _ => commonFailure(e) ?? refusalIsFinal(e),
            },
          );
        } catch (e, st) {
          if (_endsPass(e)) rethrow;
          // A refused or withheld send holds back only this action: the
          // other steps and the dispatch go on, and the pass is retried.
          final cause = e is StatusQueryFailed ? e.cause : e;
          final failure = _stepFailure(cause);
          if (failure == null) {
            // Not a failure of the request: its own error reaches the runner.
            if (e is StatusQueryFailed) {
              Error.throwWithStackTrace(cause, st);
            }
            rethrow;
          }
          if (failure is _StepParked) return failure;
          result = failure;
          continue;
        }
        switch (outcome) {
          case SubmissionAccepted(:final receipt):
            await _intents.update(token, [
              intent.itemUuid,
            ], lastState: Value(receipt['state'] as String));
            _polling.changedHere(intent.batchUuid);
            if (receipt['state'] == ServerItemState.committing) {
              _polling.followFromNow();
            }
          case SubmissionRejected(:final code):
            // The item was reviewable before the send: it is again, whatever
            // the follow-up read says.
            await _intents.update(
              token,
              [intent.itemUuid],
              lastState: const Value(ServerItemState.reviewReady),
              lastErrorCode: Value(code),
              onlyIfStateIn: const {UploadIntentState.reviewSubmitted},
            );
            try {
              final item = await _api.getItem(
                intent.itemUuid,
                abortTrigger: _closing.future,
              );
              await _intents.update(
                token,
                [intent.itemUuid],
                lastState: Value(item.rawState),
                lastErrorCode: Value(
                  code == 'review_stale' ? item.error?.code ?? code : code,
                ),
                // A Cancel tapped during the read is never written over.
                onlyIfStateIn: reviewableStates,
              );
            } on ServerInstanceChangedException {
              rethrow;
            } catch (e) {
              if (_endsPass(e)) rethrow;
              // An answer the app cannot read holds back only this action.
              final failure = _stepFailure(e);
              if (failure == null) {
                developer.log('${e.runtimeType}', name: 'UploadManager');
              }
              if (failure is _StepParked) return failure;
              result = failure ?? const _StepRetry();
            }
          case SubmissionAmbiguous(:final cause):
            if (isUnauthorized(
              cause is StatusQueryFailed ? cause.cause : cause,
            )) {
              return const _StepParked();
            }
            result = const _StepRetry();
          case SubmissionFenced():
            break;
        }
      }
    }
    return result;
  }

  /// What a failed request means for a pass step: a 401 is a wait for auth,
  /// a transport or API error a retry. Null for anything else (the caller
  /// rethrows it).
  static _StepResult? _stepFailure(Object e) => switch (e) {
    ApiException(statusCode: 401) => const _StepParked(),
    // A withheld request (the server is not verified; nothing was sent) is
    // retried like a transport failure.
    ApiException() ||
    NetworkException() ||
    TimeoutException() ||
    TokenWithheldException() => const _StepRetry(),
    _ => null,
  };

  /// Whether [e] is one the pass itself ends on (the sign-in fenced, the
  /// gate closed, another server, the manager closing); any other throw of
  /// one batch or one listing is that step's retry.
  static bool _endsPass(Object e) =>
      e is BindingFencedException ||
      e is BindingGateClosedException ||
      e is ServerInstanceChangedException ||
      e is UploadTransferAborted;

  /// The failure hook cases every submission shares: another server answered,
  /// or the manager is closing. The rows stay as they were.
  static SubmissionFailureDisposition? commonFailure(Object e) => switch (e) {
    // TokenWithheldException: nothing was sent, the rows stay as they were.
    ServerInstanceChangedException() ||
    UploadTransferAborted() ||
    TokenWithheldException() => const LeaveSubmissionUntouched(),
    _ => null,
  };

  /// How many items an item page is read with at page entry.
  static const _adoptItemPageSize = 100;

  /// Lists the user's batches and items on the server and adopts the ones
  /// this device has no intent for (no source: never transferred from here);
  /// a known ready row takes an ended state. Clears [_adoptPending] on success.
  /// The batch list is read through the poll's summaries; a batch's item
  /// pages are read only when no row here is of that batch or its counts on
  /// the server differ from those of its rows here.
  Future<_StepResult> _adoptServerWork(
    String token, {
    required void Function() onListBroken,
  }) async {
    final entry = _entry;
    try {
      // A list that repeated a cursor is incomplete: the pages that did
      // arrive are adopted, and the adoption stays owed.
      var incomplete = false;
      Map<String, UploadBatch> batches;
      try {
        await _polling.refreshBatches(abortTrigger: _closing.future);
        batches = _polling.batches.value;
      } on BatchListRepeatedCursor catch (e) {
        developer.log('${e.runtimeType}', name: 'UploadManager');
        incomplete = true;
        onListBroken();
        batches = e.received;
      }
      final listed = batches.keys.toSet();
      for (final batch in batches.values) {
        final here = await _intents.batchCounts(token, batch.batchUuid);
        if (here.isNotEmpty && mapEquals(here, batch.stateCounts)) continue;
        // No row here and every file ended on the server: nothing to adopt.
        // Counts the server did not give are unknown, so the batch is read.
        if (here.isEmpty &&
            batch.stateCounts.isNotEmpty &&
            batch.stateCounts.keys.every(endedStates.contains)) {
          continue;
        }
        String? cursor;
        // A repeated cursor would loop forever.
        final seenCursors = <String>{};
        do {
          final page = await _api.listItems(
            batch.batchUuid,
            after: cursor,
            limit: _adoptItemPageSize,
            abortTrigger: _closing.future,
          );
          _arrivals = _arrivals.observe(page.items, _clock.nowUtcMs());
          await _intents.adoptListedItems(token, page.items);
          await _intents.storeRetryable(token, page.items);
          await _intents.mirrorReviewStates(token, page.items);
          cursor = page.nextAfter;
        } while (cursor != null && seenCursors.add(cursor));
      }
      // Only a complete list can tell that a batch was left out; the next
      // pass lists again.
      if (incomplete) return const _StepRetry();
      // A failed row of a batch the listing left out: the server may have
      // forgotten that batch (retention). Read it once to tell. An unpacked
      // archive is finished on the server and stays as it is.
      const failed = ServerItemState.failed;
      final unlisted = <String, List<String>>{};
      for (final i in await _intents.forBindingInStates(token, const {
        failed,
      })) {
        if (!listed.contains(i.batchUuid)) {
          (unlisted[i.batchUuid] ??= []).add(i.itemUuid);
        }
      }
      for (final MapEntry(key: batch, value: rows) in unlisted.entries) {
        try {
          await _api.getBatch(batch, abortTrigger: _closing.future);
        } catch (e) {
          if (await _endIfBatchForgotten(
            token,
            e,
            rows,
            onlyIfStateIn: const {failed},
          )) {
            continue;
          }
          final failure = _stepFailure(e);
          if (e is ServerInstanceChangedException ||
              e is UploadTransferAborted ||
              failure == null ||
              failure is _StepParked) {
            rethrow;
          }
          // Any other failure leaves this batch's rows as they are; the next
          // page entry reads it again.
        }
      }
    } catch (e) {
      if (_endsPass(e)) rethrow;
      final failure = _stepFailure(e);
      if (failure != null) return failure;
      // A page the app cannot read: the next pass lists again.
      developer.log('${e.runtimeType}', name: 'UploadManager');
      return const _StepRetry();
    } finally {
      _publishOtherDeviceSending();
    }
    if (entry == _entry) _adoptPending = false;
    return const _StepDone();
  }

  /// Reads the item pages of the batches that hold an item in a state the
  /// server changes on its own, and stores each such item's new state. Also
  /// reads the batches of rows waiting for another device (their stored
  /// state is left to the mirror rule), to tell whether it is sending them.
  Future<_StepResult> _pollStatuses(
    String token, {
    Set<String>? only,
    bool useList = false,
    bool listWhileServerDriven = false,
    bool readUnlisted = true,
    bool refresh = true,
  }) async {
    try {
      return await _readStatuses(
        token,
        only: only,
        useList: useList,
        listWhileServerDriven: listWhileServerDriven,
        readUnlisted: readUnlisted,
        refresh: refresh,
      );
    } finally {
      // Also after a failed read: time alone ends "being sent".
      _publishOtherDeviceSending();
    }
  }

  Future<_StepResult> _readStatuses(
    String token, {
    Set<String>? only,
    required bool useList,
    required bool listWhileServerDriven,
    required bool readUnlisted,
    required bool refresh,
  }) async {
    // Only the batches the poll acts on are read: those holding a row the
    // server changes on its own or one waiting for another device. A batch's
    // own rows are read when its item pages are.
    const polled = {...serverDrivenStates, UploadIntentState.onOtherDevice};
    final held = await _intents.batchStates(token, polled);
    // While a run is active, or a row here is still with the server or
    // waits for another device, the batch list first: item pages only for
    // the batches whose counts changed since their last read. Otherwise
    // every such batch is read.
    final list = useList || (listWhileServerDriven && held.isNotEmpty);
    if (list && refresh) {
      try {
        await _polling.refreshBatches(abortTrigger: _closing.future);
      } catch (e) {
        if (_endsPass(e)) rethrow;
        final failure = _stepFailure(e);
        if (failure != null) return failure;
        // A list the app cannot read: the next pass reads it again.
        developer.log('${e.runtimeType}', name: 'UploadManager');
        return const _StepRetry();
      }
    }
    if (list && refresh) {
      // A file another device is still sending is counted `receiving` by the
      // server: the line stays up although no item page is read for an
      // unchanged summary.
      _arrivals = _arrivals.seenReceiving({
        for (final e in held.entries)
          if (e.value.contains(UploadIntentState.onOtherDevice) &&
              (_polling.batches.value[e.key]?.stateCounts[ServerItemState
                          .receiving] ??
                      0) >
                  0)
            e.key,
      }, _clock.nowUtcMs());
    }
    final batches = {
      for (final batch in held.keys)
        if ((only == null || only.contains(batch)) &&
            (!list || _polling.needsItems(batch, readUnlisted: readUnlisted)))
          batch,
    };
    _StepResult? retry;
    for (final batch in batches) {
      final local = <String, UploadIntentRecord>{};
      final waiting = <String, UploadIntentRecord>{};
      for (final i in await _intents.forBatches(token, {batch}, polled)) {
        if (i.lastState == UploadIntentState.onOtherDevice) {
          waiting[i.itemUuid] = i;
        } else {
          local[i.itemUuid] = i;
        }
      }
      try {
        String? cursor;
        // A repeated cursor would loop forever.
        final seenCursors = <String>{};
        do {
          final page = await _api.listItems(
            batch,
            after: cursor,
            limit: _adoptItemPageSize,
            abortTrigger: _closing.future,
          );
          _arrivals = _arrivals.observe(page.items, _clock.nowUtcMs());
          await _intents.adoptListedChildren(token, page.items);
          await _intents.storeRetryable(token, page.items);
          // A waiting row whose file arrived takes the server's state.
          await _intents.mirrorReviewStates(token, [
            for (final item in page.items)
              if (waiting.containsKey(item.itemUuid)) item,
          ]);
          for (final item in page.items) {
            final intent = local[item.itemUuid];
            if (intent == null ||
                (intent.lastState == item.rawState &&
                    intent.lastErrorCode == item.error?.code)) {
              continue;
            }
            await _intents.update(
              token,
              [item.itemUuid],
              lastState: Value(item.rawState),
              lastErrorCode: Value(item.error?.code),
              onlyIfStateIn: serverDrivenStates,
            );
            // A row that left the server's hands may have ended after the
            // list was read: the list is read once more.
            if (!serverDrivenStates.contains(item.rawState)) {
              _polling.listAgain();
            }
          }
          cursor = page.nextAfter;
        } while (cursor != null && seenCursors.add(cursor));
        _polling.itemsRead(batch);
      } catch (e) {
        if (await _endIfBatchForgotten(
          token,
          e,
          [...local.keys, ...waiting.keys],
          onlyIfStateIn: {
            ...serverDrivenStates,
            UploadIntentState.onOtherDevice,
          },
        )) {
          continue;
        }
        if (_endsPass(e)) rethrow;
        final failure = _stepFailure(e);
        if (failure is _StepParked) return failure;
        if (failure == null) {
          // A page the app cannot read holds back only this batch.
          developer.log('${e.runtimeType}', name: 'UploadManager');
        }
        retry = const _StepRetry();
      }
    }
    return retry ?? const _StepDone();
  }

  /// When [e] says the batch ended and the server forgot it, its rows
  /// [itemUuids] in [onlyIfStateIn] end here as expired; returns whether it
  /// did.
  Future<bool> _endIfBatchForgotten(
    String token,
    Object e,
    List<String> itemUuids, {
    required Set<String> onlyIfStateIn,
  }) async {
    if (!isBatchForgotten(e)) return false;
    await _intents.update(
      token,
      itemUuids,
      lastState: const Value(ServerItemState.expired),
      lastErrorCode: const Value('upload_batch_not_found'),
      onlyIfStateIn: onlyIfStateIn,
    );
    return true;
  }

  /// While Uploads is hidden: keeps reading the batches that hold this
  /// device's own committing rows (an import ends on the server seconds after
  /// the commit is answered) until they end or the follow window does.
  Future<_StepResult> _followOwnCommits(
    String token, {
    required bool poll,
    bool listRead = false,
  }) async {
    if (!_polling.hasFollowWindow) return const _StepDone();
    Future<Set<String>> own() async => {
      for (final i in await _intents.forBindingInStates(token, const {
        ServerItemState.committing,
      }))
        if (i.operationUuid != null) i.batchUuid,
    };
    var batches = await own();
    _StepResult result = const _StepDone();
    if (poll && batches.isNotEmpty && _polling.following) {
      result = await _pollStatuses(
        token,
        only: batches,
        useList: listRead,
        refresh: false,
      );
      if (result is _StepParked) {
        _polling.stopFollowing();
        return result;
      }
      batches = await own();
    }
    if (batches.isEmpty || !_polling.following) {
      _polling.stopFollowing();
    } else if (!_visible.value && (!_polling.armed || _polling.armedSlow)) {
      _polling.arm();
    }
    return result;
  }

  /// Whether the batch's allocation is still to be sent: an item is
  /// `allocating`, or one was cancelled after the batch may have been sent
  /// and before the server accepted it (the frozen body includes it). A
  /// batch never sent with only cancelled files is ended on the device.
  Future<bool> _needsAllocation(List<UploadIntentRecord> items) async {
    if (items.any((i) => i.lastState == UploadIntentState.allocating)) {
      return true;
    }
    if (_cancelling(items).isEmpty) return false;
    // Adopted work (no row was picked on this device) is never allocated here.
    if (items.every((i) => i.expectedSha256 == null)) return false;
    final state = (await _submissions.find(items.first.batchUuid))?.state;
    return state == SubmissionState.sent || state == SubmissionState.ambiguous;
  }

  /// Sends the pending cancels, never delayed by a transfer wait. A batch
  /// whose allocation is still pending waits for it: the frozen body
  /// includes the item.
  Future<_StepResult> _sendCancels(String token) async {
    // Only the cancelled files are read, then the files waiting in their
    // own batches: they decide which of those batches still wait for their
    // allocation.
    final cancelling = await _intents.forBindingInStates(token, const {
      UploadIntentState.cancelling,
    });
    final all = await _intents.forBatches(
      token,
      {for (final i in cancelling) i.batchUuid},
      const {UploadIntentState.allocating, UploadIntentState.cancelling},
    );
    final byBatch = <String, List<UploadIntentRecord>>{};
    for (final i in all) {
      (byBatch[i.batchUuid] ??= []).add(i);
    }
    final pendingBatches = {
      for (final MapEntry(:key, :value) in byBatch.entries)
        if (await _needsAllocation(value)) key,
    };
    var result = const _StepDone() as _StepResult;
    for (final intent in _cancelling(all)) {
      if (pendingBatches.contains(intent.batchUuid)) continue;
      try {
        UploadItem item;
        var accepted = true;
        try {
          // A file a run's Cancel marked is read first: one whose bytes the
          // server has (the answer to its upload lost) takes the server's
          // state and is kept.
          final held = _runCancels.contains(intent.itemUuid)
              ? await _api.getItem(
                  intent.itemUuid,
                  abortTrigger: _closing.future,
                )
              : null;
          if (held != null && !_runCancellable.contains(held.rawState)) {
            item = held;
            accepted = false;
          } else {
            item = await _api.cancelItem(
              intent.itemUuid,
              abortTrigger: _closing.future,
            );
          }
        } on ApiException catch (e) {
          if (e.statusCode == 404) {
            await _setItems(token, [intent], ServerItemState.cancelled, null);
            continue;
          }
          if (e.statusCode != 409 ||
              e.errorCode != 'upload_item_not_cancellable') {
            rethrow;
          }
          accepted = false;
          item = await _api.getItem(
            intent.itemUuid,
            abortTrigger: _closing.future,
          );
        }
        // A server that still holds the file as sendable did not act on the
        // cancel: the user's `cancelling` stays and is never undone.
        if (awaitingOrReceivingBytesStates.contains(item.rawState)) continue;
        await _intents.update(
          token,
          [intent.itemUuid],
          lastState: Value(item.rawState),
          lastErrorCode: Value(item.error?.code),
          onlyIfStateIn: const {UploadIntentState.cancelling},
        );
        if (accepted) _polling.changedHere(intent.batchUuid);
      } catch (e) {
        if (_endsPass(e)) rethrow;
        // An answer the app cannot read holds back only this file.
        final failure = _stepFailure(e);
        if (failure == null) {
          developer.log('${e.runtimeType}', name: 'UploadManager');
        }
        if (failure is _StepParked) return failure;
        result = failure ?? const _StepRetry();
      }
    }
    return result;
  }

  Future<SubmissionOutcome> _allocate(
    String token,
    String batchUuid,
    List<UploadIntentRecord> items,
  ) async {
    // A batch's intents share one run; with no run ID, or no row for it,
    // the body is built without a run and the batch is still allocated.
    final runId = items.map((i) => i.runId).nonNulls.firstOrNull;
    final run = runId == null ? null : await _runs.find(token, runId);
    final request = allocationRequestOf(run, items);
    // Idempotent for the same body: covers a kill between the intent insert
    // and the prepare.
    await _submissions.prepare(
      kind: 'upload_allocation',
      operationUuid: batchUuid,
      frozenBodyJson: request.toFrozenJson(),
      bindingToken: token,
    );
    return _submissions.submit(
      batchUuid,
      send: (r) async {
        final result = await _api.allocate(
          r.frozenBodyJson!,
          abortTrigger: Future.any([r.abortSignal, _closing.future]),
        );
        return {'batch_uuid': result.batch.batchUuid};
      },
      status: (_) async {
        try {
          final batch = await _api.getBatch(
            batchUuid,
            abortTrigger: _closing.future,
          );
          return StatusAccepted({'batch_uuid': batch.batchUuid});
        } on ApiException catch (e) {
          if (e.statusCode == 404) return const StatusAbsent();
          rethrow;
        }
      },
      onFailure: commonFailure,
    );
  }

  Future<void> _setItems(
    String token,
    List<UploadIntentRecord> items,
    String state,
    String? errorCode, {
    Set<String>? onlyIfStateIn,
  }) => _intents.update(
    token,
    [for (final i in items) i.itemUuid],
    lastState: Value(state),
    lastErrorCode: Value(errorCode),
    onlyIfStateIn: onlyIfStateIn,
  );
}

sealed class _StepResult {
  const _StepResult();
}

final class _StepDone extends _StepResult {
  const _StepDone();
}

/// A step failed transiently: the pass ends in a retry.
final class _StepRetry extends _StepResult {
  const _StepRetry();
}

final class _StepParked extends _StepResult {
  const _StepParked();
}

/// One manager per scope, on the scope's [DurableSubmission]; quiesced when
/// the scope is disposed and by a reset.
final uploadManagerProvider = Provider<UploadManager>((ref) {
  final manager = UploadManager(
    api: ref.read(uploadsApiProvider),
    submissions: ref.read(durableSubmissionProvider),
    intents: ref.read(uploadIntentStoreProvider),
    binding: ref.read(serverBindingRepositoryProvider),
    gate: ref.read(serverBindingGateProvider),
    clock: ref.read(clockProvider),
    feature: () async {
      try {
        return await readFeature(ref, uploadsFeatureProvider);
      } on FeatureUnread {
        return null;
      }
    },
    isOffline: () => ref.read(offlineModeProvider),
    runs: ref.read(uploadRunStoreProvider),
    importWithoutReview: () =>
        ref.read(settingsProvider).get(Setting.importWithoutReview),
    unfinishedDeletionJobs: () async {
      try {
        return ref.mounted
            ? await ref.read(deleteJobsManagerProvider).unfinishedJobIds()
            : null;
      } catch (_) {
        return null;
      }
    },
    capabilities: ref.read(capabilitiesProvider),
    shortcut: IntentPreparationShortcut(
      intents: ref.read(uploadIntentStoreProvider),
      bindingToken: () async =>
          (await ref.read(serverBindingRepositoryProvider).current())
              ?.localBindingId,
      digestCache: ref.read(uploadDigestCacheStoreProvider),
    ),
    known: ApiServerKnownFiles(api: ref.read(uploadsApiProvider)),
    digestCache: ref.read(uploadDigestCacheStoreProvider),
    reattach: IntentReattachLookup(
      intents: ref.read(uploadIntentStoreProvider),
      bindingToken: () async =>
          (await ref.read(serverBindingRepositoryProvider).current())
              ?.localBindingId,
    ),
    refreshCapabilities: () async {
      if (ref.mounted) ref.invalidate(appInfoProvider);
    },
    visible: ref.read(uploadsVisibilityProvider).visible,
    review: ref.read(uploadReviewTransportProvider),
  );
  ref.onDispose(manager.quiesce);
  // The import-triggered library sync lives as long as the manager.
  ref.listen(uploadImportSyncProvider, (_, _) {});
  return manager;
});

/// The scope's upload intent store.
final uploadIntentStoreProvider = Provider<UploadIntentStore>(
  (ref) => UploadIntentStore(
    db: ref.read(databaseProvider),
    binding: ref.read(serverBindingRepositoryProvider),
    clock: ref.read(clockProvider),
    keptTokens: () => ref.read(deadSignInRecordsProvider).keptTokens(),
  ),
);

/// The scope's upload run store.
final uploadRunStoreProvider = Provider<UploadRunStore>(
  (ref) => UploadRunStore(
    db: ref.read(databaseProvider),
    binding: ref.read(serverBindingRepositoryProvider),
    clock: ref.read(clockProvider),
  ),
);

/// The intents of one batch of the current binding, live (what the review
/// of that batch shows); empty without a binding.
final uploadBatchIntentsProvider =
    StreamProvider.family<List<UploadIntentRecord>, String>((ref, batchUuid) {
      // Read while building: the stream body runs later, possibly after the
      // scope was disposed, and must not use ref then.
      final store = ref.read(uploadIntentStoreProvider);
      final binding = ref.read(serverBindingRepositoryProvider);
      return () async* {
        final token = (await binding.current())?.localBindingId;
        if (token == null) {
          yield const <UploadIntentRecord>[];
          return;
        }
        yield* store.watchBatch(token, batchUuid);
      }();
    });
