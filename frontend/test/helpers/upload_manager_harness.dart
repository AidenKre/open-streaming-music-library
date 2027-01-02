import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' as drift show QueryInterceptor;
import 'package:flutter/foundation.dart';
import 'package:frontend/database/database.dart' hide UploadRun;
import 'package:frontend/models/feature_blocks.dart';
import 'package:frontend/models/upload_group.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/capabilities.dart';
import 'package:frontend/services/feature_providers.dart';
import 'package:frontend/services/operations/durable_submission.dart';
import 'package:frontend/services/uploads/upload_digest_cache.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_preparation.dart';
import 'package:frontend/services/uploads/upload_review_transport.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/upload_source.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import 'devices.dart';
import 'fake_clock.dart';
import 'fake_uploads_api.dart';
import 'server_binding.dart';
import 'test_database.dart';

/// 100 files to a batch, and no transfer slot: nothing is ever sent.
const noSendingUploads = AdvertisedFeature(
  UploadsFeature(
    version: 1,
    limits: UploadLimits(maxFilesPerBatch: 100, receivesPerDevice: 0),
  ),
  fromCache: false,
);

/// The audio kinds the server of [listedFeature] lists.
const listedAudioKinds = ['flac', 'm4a', 'mp3', 'wav'];

/// A server's live block with [limits] that lists its audio kinds.
AdvertisedFeature<UploadsFeature> listedFeature(UploadLimits limits) =>
    AdvertisedFeature(
      UploadsFeature(
        version: 1,
        limits: limits,
        audioExtensions: listedAudioKinds,
      ),
      fromCache: false,
    );

/// An overview with the rows of a test's list beside it: the product's
/// overview holds no row (the page reads its rows a page at a time).
class UploadsOverviewWithRows extends UploadsOverview {
  UploadsOverviewWithRows(UploadsOverview overview, this.rows)
    : super(
        availability: overview.availability,
        counts: overview.counts,
        runs: overview.runs,
        otherBatches: overview.otherBatches,
        otherDeviceSending: overview.otherDeviceSending,
        transfersPaused: overview.transfersPaused,
      );

  final List<UploadRow> rows;
}

/// The Uploads page for [intents] by the product's own two rules: each
/// top-level intent's row through [UploadsOverview.rowFor] ([progress]: bytes
/// sent per item), and the header's counts through
/// [UploadCounts.fromTopLevelCounts] over the groups the store's
/// [UploadIntentStore.topLevelCountsSql] gives the same intents.
UploadsOverviewWithRows overviewOfIntents({
  required List<UploadIntentRecord> intents,
  Map<String, int> progress = const {},
  required UploadsAvailability availability,
  Set<String> otherDeviceSending = const {},
  bool transfersPaused = false,
  Map<String, Map<UploadItemState, int>>? runCounts,
  List<UploadRun> runs = const [],
}) {
  final top = [
    for (final i in intents)
      if (i.parentItemUuid == null) i,
  ];
  final folderRuns = {
    for (final r in runs)
      if (r.state == UploadRunState.needsFolder) r.runId,
  };
  final folderBatches = {
    for (final i in intents)
      if (folderRuns.contains(i.runId)) i.batchUuid,
  };
  UploadGroup group(UploadIntentRecord i) {
    if (isServerRefusedReview(i.state, i.lastErrorCode)) {
      return const RefusedReviewUploads();
    }
    if (UploadStateGroup.needsBytesHere.contains(i.state) &&
        folderBatches.contains(i.batchUuid)) {
      return const WaitingForFolderUploads();
    }
    if (i.state == UploadItemState.onOtherDevice && i.expectedSha256 == null) {
      return OtherDeviceUploads(i.batchUuid);
    }
    return SameStateUploads(i.state);
  }

  final topLevelCounts = <UploadGroup, int>{};
  for (final i in top) {
    topLevelCounts.update(group(i), (n) => n + 1, ifAbsent: () => 1);
  }
  final overview = UploadsOverview.of(
    availability: availability,
    otherDeviceSending: otherDeviceSending,
    transfersPaused: transfersPaused,
    topLevelCounts: topLevelCounts,
    runCounts: runCounts,
    runs: runs,
  );
  return UploadsOverviewWithRows(overview, [
    for (final i in top)
      overview.rowFor(i, progressBytes: progress[i.itemUuid]),
  ]);
}

/// A timer a test fires by hand.
class ManualTimer implements Timer {
  ManualTimer(this.duration, this._callback);
  final Duration duration;
  final void Function() _callback;
  bool _active = true;

  @override
  bool get isActive => _active;

  @override
  int get tick => 0;

  @override
  void cancel() => _active = false;

  void fire() {
    if (!_active) return;
    _active = false;
    _callback();
  }
}

/// Collects every timer the code under test starts.
class ManualTimers {
  final all = <ManualTimer>[];

  Completer<void>? _nextStart;

  Timer call(Duration d, void Function() f) {
    final t = ManualTimer(d, f);
    all.add(t);
    _nextStart?.complete();
    _nextStart = null;
    return t;
  }

  /// Completes when the code under test starts the next timer.
  Future<void> get nextStart => (_nextStart ??= Completer<void>()).future;

  List<ManualTimer> get active => [
    for (final t in all)
      if (t.isActive) t,
  ];

  /// Fires every active timer of exactly [d] (or all, when null).
  void fire([Duration? d]) {
    for (final t in active) {
      if (d == null || t.duration == d) t.fire();
    }
  }
}

/// A file source that records every read of its content.
class _CountingSource extends FileUploadSource {
  _CountingSource(FileUploadSource from, this._reads)
    : super(
        path: from.path,
        displayName: from.displayName,
        length: from.length,
        mtimeMs: from.mtimeMs,
      );
  final List<String> _reads;

  @override
  Stream<List<int>> openRead() {
    _reads.add(path);
    return super.openRead();
  }
}

/// A file held in the harness's memory: [UploadHarness.file].
class _HarnessFile extends FileUploadSource {
  _HarnessFile(
    this._files, {
    required super.path,
    required super.displayName,
    required super.length,
    super.mtimeMs,
  });
  final Map<String, ({List<int> bytes, int mtimeMs})> _files;

  @override
  Stream<List<int>> openRead() async* {
    final f = _files[path];
    if (f == null) throw const UploadSourceUnavailable();
    yield f.bytes;
  }

  @override
  Future<bool> unchangedSinceSelected() async {
    final f = _files[path];
    if (f == null || f.bytes.length != length) return false;
    final mtime = mtimeMs;
    return mtime == null || f.mtimeMs == mtime;
  }
}

/// A submission helper whose listing of unresolved rows can be followed by a
/// write of the test's: the way another path settles a row between the
/// pass's listing and its send.
class _ObservedSubmission extends DurableSubmission {
  _ObservedSubmission({
    required super.db,
    required super.binding,
    required super.clock,
    required this.afterListed,
  });
  final Future<void> Function()? Function() afterListed;

  @override
  Future<List<SubmissionRecord>> unresolved({
    required String bindingToken,
    String? kind,
  }) async {
    final rows = await super.unresolved(bindingToken: bindingToken, kind: kind);
    await afterListed()?.call();
    return rows;
  }
}

/// An `UploadManager` over a real in-memory database, a controlled binding
/// gate, the fake API, manual timers and a fake clock. [file] holds selected
/// files in memory; a real folder ([dir]) is made only when a test reads it
/// (folder walks).
class UploadHarness {
  UploadHarness._(this.db, this.binding, this.token, this.gate);

  static const memoryRoot = '/osml-harness-memory';
  final _files = <String, ({List<int> bytes, int mtimeMs})>{};
  var _mtimeMs = 1000;

  void _write(String path, String content) =>
      _files[path] = (bytes: utf8.encode(content), mtimeMs: ++_mtimeMs);

  static Future<UploadHarness> create({
    String instanceId = 'inst-1',
    ValueListenable<bool>? visible,
    UploadReviewTransport? review,
    drift.QueryInterceptor? interceptor,
    PreparationShortcut shortcut = noShortcut,
  }) async {
    final db = testDatabase(interceptor: interceptor, closeAtEnd: false);
    final binding = ServerBindingRepository(db);
    final token = await seedTestBinding(
      db,
      instanceId: instanceId,
      reconciled: true,
    );
    final gate = ControlledGate(db);
    final h = UploadHarness._(db, binding, token, gate);
    h.instanceId = instanceId;
    h.shortcut = shortcut;
    h.visible = visible ?? ValueNotifier(false);
    h.review = review;
    h.api = FakeUploadsApi(gate: gate.gate);
    h.manager = h.build();
    // The pruning pass the manager runs at start has ended before a test
    // counts reads or writes.
    await h.prunePassEnded;
    return h;
  }

  /// The harness's own temporary directory, made on first use.
  Directory get dir =>
      _dir ??= Directory.systemTemp.createTempSync('osml_7b1d');
  Directory? _dir;
  final AppDatabase db;
  final ServerBindingRepository binding;
  final String token;
  final ControlledGate gate;
  late String instanceId;
  late ValueListenable<bool> visible;
  UploadReviewTransport? review;
  late FakeUploadsApi api;
  late UploadManager manager;
  final clock = FakeClock(startUtcMs: 9000);
  final timers = ManualTimers();
  bool offline = false;

  /// The three seams of the preparation and the opener of walked files, as
  /// `build()` passes them (a relaunch takes the current values). Defaults:
  /// no shortcut, no reattach, every file unknown to the server, the
  /// manager's own opener.
  PreparationShortcut shortcut = noShortcut;
  ServerKnownFiles known = serverUnknown;
  ReattachLookup reattach = noReattach;
  UploadDigestCacheStore? digestCache;
  Future<FileUploadSource> Function(String path)? openWalked;

  /// The device the manager runs on (a relaunch takes the current value).
  /// Default: Linux, where a relaunch resumes a folder run by itself.
  Capabilities capabilities = linuxDevice;

  /// The paths whose content the preparation read, when [countingOpen] is
  /// [openWalked] (the transfers' reads go through [openSource] and are not
  /// counted here).
  final contentReads = <String>[];

  /// Opens as `FileUploadSource.open` (with the modification time) and
  /// returns a source that records each read of its content in
  /// [contentReads].
  Future<FileUploadSource> countingOpen(String path) async =>
      _CountingSource(await FileUploadSource.open(path), contentReads);

  /// Runs once after a pass has listed the unresolved submissions and before
  /// it sends them (null: nothing).
  Future<void> Function()? afterUnresolvedListed;

  /// The device setting Import without review, as the manager reads it.
  bool importWithoutReview = false;

  /// The server's unfinished deletion jobs, as the manager's pruning reads
  /// them (null: the list could not be read).
  Set<String>? unfinishedDeletionJobs;

  /// Completes once a pruning pass has asked for [unfinishedDeletionJobs]
  /// and returned: the first pass after the manager starts has ended.
  Future<void> get prunePassEnded => _prunePassEnded.future;
  final _prunePassEnded = Completer<void>();

  /// The run store over this harness's database.
  late final UploadRunStore runs = UploadRunStore(
    db: db,
    binding: binding,
    clock: clock,
  );

  /// The manager's `/app/info` re-read (null: none).
  Future<void> Function()? refreshCapabilities;
  int _n = 0;
  AdvertisedFeature<UploadsFeature>? feature = listedFeature(
    const UploadLimits(receivesPerDevice: 2),
  );

  /// A second manager over the same database (a relaunch).
  UploadManager build() => UploadManager(
    api: api,
    submissions: _ObservedSubmission(
      db: db,
      binding: binding,
      clock: clock,
      afterListed: () => afterUnresolvedListed,
    ),
    intents: UploadIntentStore(db: db, binding: binding, clock: clock),
    binding: binding,
    gate: gate.gate,
    clock: clock,
    feature: () async => feature,
    refreshCapabilities: refreshCapabilities,
    isOffline: () => offline,
    runs: runs,
    importWithoutReview: () => importWithoutReview,
    unfinishedDeletionJobs: () async {
      // Its waiters run after the pass that asked has returned.
      scheduleMicrotask(() {
        if (!_prunePassEnded.isCompleted) _prunePassEnded.complete();
      });
      return unfinishedDeletionJobs;
    },
    shortcut: shortcut,
    known: known,
    reattach: reattach,
    digestCache: digestCache,
    openWalked: openWalked,
    capabilities: capabilities,
    newUuid: () => 'u-${++_n}',
    timer: timers.call,
    passBackoff: BackoffSchedule(jitter: 0),
    transferBackoff: BackoffSchedule(jitter: 0),
    visible: visible,
    review: review,
    openSource: openSource,
  );

  /// Paths the manager opened for a transfer, in order.
  final opened = <String>[];

  /// Opens a source synchronously (a stat on the calling thread), so a
  /// transfer's start never waits on asynchronous file I/O whose completion
  /// order the test can't control.
  Future<FileUploadSource> openSource(String path, {String? displayName}) {
    opened.add(path);
    if (path.startsWith('$memoryRoot/')) {
      final entry = _files[path];
      if (entry == null) {
        return Future.error(const UploadSourceUnavailable());
      }
      return Future.value(
        _HarnessFile(
          _files,
          path: path,
          displayName: displayName ?? path.split('/').last,
          length: entry.bytes.length,
        ),
      );
    }
    final f = File(path);
    if (!f.existsSync()) return Future.error(const UploadSourceUnavailable());
    return Future.value(
      FileUploadSource(
        path: path,
        displayName: displayName ?? path.split('/').last,
        length: f.lengthSync(),
      ),
    );
  }

  /// The intent store over this harness's database.
  UploadIntentStore get store =>
      UploadIntentStore(db: db, binding: binding, clock: clock);

  /// Verifies the gate's connection (answers that connection's own probe with
  /// [instanceId] and waits for the attempt to end), then waits for the pass
  /// it let through, and any rerun queued at once, to end ([settlePass]).
  /// Transfers the pass started run on after it: a test that reads a PUT waits
  /// on [FakeUploadsApi.putEntered].
  Future<void> verify() async {
    await verifyGate(gate, url: 'http://test', instanceId: instanceId);
    await settlePass();
  }

  /// Waits for an already requested pass, and any rerun it queued at once,
  /// to end (gate waits and answers included; a retry timer is not waited
  /// for).
  Future<void> settlePass() => manager.idle(waitForPass: true);

  /// A selected file [name] holding [content], kept in memory under
  /// [memoryRoot] (no real file). A second call with the same name replaces
  /// it.
  Future<FileUploadSource> file(String name, String content) async {
    final path = '$memoryRoot/$name';
    _write(path, content);
    final entry = _files[path]!;
    return _HarnessFile(
      _files,
      path: path,
      displayName: name,
      length: entry.bytes.length,
      mtimeMs: entry.mtimeMs,
    );
  }

  /// Deletes the file behind [source] (one of [file]'s).
  void deleteFile(FileUploadSource source) {
    _checkMemory(source.path);
    _files.remove(source.path);
  }

  /// Writes [content] into the file behind [source] (one of [file]'s),
  /// making it again after a [deleteFile].
  void writeFile(FileUploadSource source, String content) {
    _checkMemory(source.path);
    _write(source.path, content);
  }

  /// The file behind [source] opened again, as `FileUploadSource.open`
  /// would: its current length and modification time. Throws
  /// [UploadSourceUnavailable] when it is gone.
  Future<FileUploadSource> reopen(FileUploadSource source) async {
    final entry = _files[source.path];
    if (entry == null) throw const UploadSourceUnavailable();
    return _HarnessFile(
      _files,
      path: source.path,
      displayName: source.path.split('/').last,
      length: entry.bytes.length,
      mtimeMs: entry.mtimeMs,
    );
  }

  void _checkMemory(String path) {
    if (!path.startsWith('$memoryRoot/')) {
      throw StateError('not a file of the harness\'s memory');
    }
  }

  /// Lets every pass, write and fake answer run: one turn of the event loop
  /// for what is ready, then the manager's own signal that no pass is running
  /// (or that the running one waits for the binding gate).
  Future<void> pump() async {
    await Future<void>.delayed(Duration.zero);
    await manager.idle();
  }

  /// The Uploads row of [itemUuid] (the only row, when null), projected
  /// from every intent of the binding.
  Future<UploadRow> overviewRow({String? itemUuid}) async {
    final rows = overviewOfIntents(
      intents: await store.forBinding(token),
      progress: const {},
      availability: UploadsAvailability.available,
    ).rows;
    return itemUuid == null
        ? rows.single
        : rows.singleWhere((row) => row.itemUuid == itemUuid);
  }

  Future<List<Map<String, Object?>>> intents() async => [
    for (final r
        in await db
            .customSelect(
              'SELECT item_uuid, batch_uuid, last_state, last_error_code, '
              'transfer_operation_uuid, local_binding_id FROM upload_intents '
              'ORDER BY batch_uuid, selection_index',
            )
            .get())
      r.data,
  ];

  Future<Map<String, String>> states() async => {
    for (final r in await intents())
      r['item_uuid'] as String: r['last_state'] as String,
  };

  Future<List<Map<String, Object?>>> submissions() async => [
    for (final r
        in await db
            .customSelect(
              'SELECT operation_uuid, kind, state, error_code, updated_at '
              'FROM durable_submissions ORDER BY created_at, operation_uuid',
            )
            .get())
      r.data,
  ];

  Future<void> dispose() async {
    await manager.quiesce();
    gate.dispose();
    await db.close();
    _dir?.deleteSync(recursive: true);
  }
}
