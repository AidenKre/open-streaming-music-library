import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override, ProviderListenable;
import 'package:frontend/database/database.dart' show PendingEdit;
import 'package:frontend/models/activity/activity_item.dart';
import 'package:frontend/models/app/sync_line.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/downloads_usage.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/services/activity/activity_feed.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/edit_outbox.dart';
import 'package:frontend/services/library_sync_status.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/services/settings_service.dart';
import 'package:frontend/services/stale_downloads_provider.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

import 'download_job.dart';
import 'fake_recents_pager.dart' show track;
import 'run_async_until.dart' show waitForEmission;
import 'test_offline.dart';
import 'upload_groups.dart';

/// A value a test sets, as a provider the overrides can watch.
class TestValue<T> extends Notifier<T> {
  TestValue(this._initial);
  final T _initial;

  @override
  T build() => _initial;

  void set(T value) => state = value;
}

NotifierProvider<TestValue<T>, T> testValue<T>(T initial) =>
    NotifierProvider(() => TestValue(initial));

class FakeDeleteJobsManager implements DeleteJobsManager {
  final _jobs = ValueNotifier<Map<String, DeleteJob>>(const {});

  @override
  ValueListenable<Map<String, DeleteJob>> get jobs => _jobs;

  @override
  final acknowledged = ValueNotifier<Set<String>>(const {});

  /// Calls of [loadUnfinished].
  int unfinishedReads = 0;

  /// What [loadUnfinished] answers.
  bool readsUnfinished = true;

  @override
  Future<bool> loadUnfinished() async {
    unfinishedReads++;
    return readsUnfinished;
  }

  void put(List<DeleteJob> jobs) =>
      _jobs.value = {for (final j in jobs) j.operationUuid: j};

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeConversionJobs extends ConversionJobsNotifier {
  FakeConversionJobs([this._initial = const []]);
  final List<ConversionJob> _initial;

  @override
  List<ConversionJob> build() => _initial;

  void put(List<ConversionJob> jobs) => state = jobs;

  /// The jobs [cancel] was asked for.
  final cancelled = <int>[];

  /// What [cancel] throws after it was recorded.
  Error? cancelError;

  @override
  Future<void> cancel(int jobId) async {
    cancelled.add(jobId);
    if (cancelError case final error?) throw error;
  }
}

class FakeDownloadManager extends ChangeNotifier implements DownloadManager {
  DownloadQueueState _state = const DownloadQueueState();

  @override
  DownloadQueueState get state => _state;

  void put(List<DownloadJob> jobs) {
    _state = DownloadQueueState(jobs: jobs);
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSettings extends SettingsNotifier {
  @override
  Future<AppSettings> build() async => const AppSettings();

  void put(AppSettings settings) => state = AsyncData(settings);
}

/// What the conditions of the activity feed are read from, faked. None holds
/// at the start, and what the device's database would say is not known yet.
class ConditionFakes {
  final _offline = TestOffline(false);
  final _settings = _FakeSettings();
  final _blocked = testValue(ServerBlockedReason.none);
  final _syncLine = testValue<SyncLine>(const NoSyncLine());
  // Synchronous: what a test adds is there when the setter returns.
  final _downloaded = StreamController<DownloadsUsage>(sync: true);
  final _stale = StreamController<List<TrackUI>>(sync: true);
  final _edits =
      StreamController<({int pending, int conflicted, int rejected})>(
        sync: true,
      );
  final _waitingSentences = StreamController<List<String>>(sync: true);
  final _questions = StreamController<List<String>>(sync: true);

  late final ProviderContainer _container;

  List<Override> get overrides => [
    offlineModeProvider.overrideWith(() => _offline),
    settingsProvider.overrideWith(() => _settings),
    serverBlockedProvider.overrideWith((ref) => ref.watch(_blocked)),
    syncLineProvider.overrideWith((ref) => ref.watch(_syncLine)),
    downloadedStatsProvider.overrideWith((ref) => _downloaded.stream),
    staleDownloadsProvider.overrideWith((ref) => _stale.stream),
    pendingEditCountsProvider.overrideWith((ref) => _edits.stream),
    waitingEditSentencesProvider.overrideWith(
      (ref) => _waitingSentences.stream,
    ),
    editQuestionsProvider.overrideWith((ref) => _questions.stream),
  ];

  /// Listens to what [container], made with [overrides], holds.
  void attach(ProviderContainer container) {
    _container = container;
    for (final provider in <ProviderListenable<Object?>>[
      offlineModeProvider,
      downloadedStatsProvider,
      staleDownloadsProvider,
      pendingEditCountsProvider,
      waitingEditSentencesProvider,
      editQuestionsProvider,
    ]) {
      container.listen(provider, (_, _) {});
    }
  }

  set offline(bool value) => _offline.set(value);

  set blocked(ServerBlockedReason reason) =>
      _container.read(_blocked.notifier).set(reason);

  void sync(SyncLine line) => _container.read(_syncLine.notifier).set(line);

  set downloadedTracks(int count) => _downloaded.add(
    DownloadsUsage(trackCount: count, bytes: count * 1000, quality: null),
  );

  set staleDownloads(int count) =>
      _stale.add([for (var i = 0; i < count; i++) track('stale-$i')]);

  Future<void> notifyOfStaleDownloads(bool value) async {
    await _container.read(settingsProvider.future);
    _settings.put(
      const AppSettings().withValue(Setting.notifyStaleDownloads, value),
    );
  }

  void edits({
    int pending = 0,
    int conflicted = 0,
    int rejected = 0,
    List<String> waitingFor = const [],
    List<String> asking = const [],
  }) {
    _edits.add((pending: pending, conflicted: conflicted, rejected: rejected));
    _waitingSentences.add(waitingFor);
    _questions.add(asking);
  }
}

/// All that an activity adapter reads, faked.
class ActivityFakes {
  final overview = testValue<UploadsOverview?>(null);
  final deletions = FakeDeleteJobsManager();
  final conversions = FakeConversionJobs();
  final downloads = FakeDownloadManager();
  final conditions = ConditionFakes();
  final _sentBatches = StreamController<List<PendingEdit>>(sync: true);

  /// The batches that run in the background on the server.
  set sentBatches(List<PendingEdit> batches) => _sentBatches.add(batches);

  /// With [uploads], what these say of the uploads, in place of [overview].
  ProviderContainer container({List<Override>? uploads}) {
    final container = ProviderContainer.test(
      overrides: [
        ...?uploads,
        if (uploads == null)
          uploadsOverviewProvider.overrideWith((ref) => ref.watch(overview)),
        deleteJobsManagerProvider.overrideWithValue(deletions),
        conversionJobsProvider.overrideWith(() => conversions),
        downloadManagerProvider.overrideWithValue(downloads),
        sentBatchEditsProvider.overrideWith((ref) => _sentBatches.stream),
        ...conditions.overrides,
      ],
    );
    container.listen(sentBatchEditsProvider, (_, _) {});
    conditions.attach(container);
    return container;
  }
}

/// The feed over the real adapters, with what they read for a test to steer.
class FakedActivityFeed {
  FakedActivityFeed() {
    _container.listen(activityFeedProvider, (_, _) {});
  }

  final _fakes = ActivityFakes();
  late final ProviderContainer _container = _fakes.container();

  ConditionFakes get conditions => _fakes.conditions;

  set uploads(UploadsOverview overview) =>
      _container.read(_fakes.overview.notifier).set(overview);

  Future<List<ActivityItem>> items() async {
    await _container.pump();
    return _container.read(activityFeedProvider);
  }

  /// The items once they are such that [matches].
  Future<List<ActivityItem>> itemsWhere(
    bool Function(List<ActivityItem> items) matches,
  ) => waitForEmission(
    subscribe: (onValue) => _container
        .listen(
          activityFeedProvider,
          (_, next) => onValue(next),
          fireImmediately: true,
        )
        .close,
    matches: matches,
  );

  Future<List<String>> titles() async => [
    for (final item in await items()) item.title,
  ];

  void closeBanner(String id) =>
      _container.read(activityFeedCommandsProvider).dismissFromBanner(id);
}

UploadsOverview uploadsOverview(
  List<UploadRunSummary> runs, {
  int needsAttention = 0,
  int readyForReview = 0,
  int inProgress = 0,
  UploadsAvailability availability = UploadsAvailability.available,
  bool transfersPaused = false,
}) => UploadsOverview(
  availability: availability,
  transfersPaused: transfersPaused,
  counts: UploadCounts(
    total: needsAttention + readyForReview + inProgress,
    inProgress: inProgress,
    readyForReview: readyForReview,
    needsAttention: needsAttention,
    done: 0,
    cancelled: 0,
    expired: 0,
  ),
  runs: runs,
);

/// An overview of the uploads in each state of [byState], without runs.
UploadsOverview uploadsInStates(Map<UploadItemState, int> byState) =>
    UploadsOverview.of(
      availability: UploadsAvailability.available,
      topLevelCounts: groupsByState(byState),
    );

/// A run whose files still to send are those it has not prepared plus the
/// [queued] ones, which wait for the server to get their bytes, or
/// [serverNeeds] of them, when the server's last list says that. [toPickAgain]
/// wait for the person to pick them again; [serverKeeps] are those a cancel
/// keeps. The server is [receiving] some more.
UploadRunSummary uploadRun(
  String runId, {
  String kind = UploadRunKind.folder,
  String label = 'Album',
  String state = UploadRunState.sending,
  int? filesFound,
  int? filesPrepared,
  int? notSentLimit,
  int queued = 0,
  int receiving = 0,
  int toPickAgain = 0,
  int imported = 0,
  int forReview = 0,
  int duplicatesToCheck = 0,
  int checking = 0,
  int? leftOut,
  int? alreadyOnServer,
  int? serverNeeds,
  int? serverKeeps,
  int? importFailed,
  List<String> reviewBatches = const [],
}) => UploadRunSummary(
  UploadRun(
    runId: runId,
    localBindingId: 'bind',
    kind: kind,
    label: label,
    rootPath: null,
    autoImport: false,
    state: state,
    filesFound: filesFound,
    bytesFound: null,
    filesPrepared: filesPrepared,
    alreadyOnServer: alreadyOnServer,
    leftOut: leftOut,
    notSentLimit: notSentLimit,
    createdAt: 0,
    updatedAt: 0,
  ),
  {
    if (queued > 0) UploadItemState.allocated: queued,
    if (receiving > 0) UploadItemState.receiving: receiving,
    if (toPickAgain > 0) UploadItemState.needsReselect: toPickAgain,
    if (imported > 0) UploadItemState.imported: imported,
    if (forReview > 0) UploadItemState.reviewReady: forReview,
    if (duplicatesToCheck > 0)
      UploadItemState.duplicateConflict: duplicatesToCheck,
    if (checking > 0) UploadItemState.validating: checking,
  },
  tallyNeedBytes: serverNeeds,
  tallyKept: serverKeeps,
  importFailed: importFailed,
  reviewBatchUuid: reviewBatches.firstOrNull,
  reviewBatchUuids: reviewBatches,
);

/// A job of [targets] tracks, with one item per entry of [items].
DeleteJob deleteJob(
  String operationUuid,
  DeleteJobPhase phase, {
  int targets = 1,
  List<DeleteItemStatus> items = const [],
}) => DeleteJob(
  operationUuid: operationUuid,
  phase: phase,
  targets: [
    for (var i = 0; i < targets; i++)
      DeletionTargetDto(uuidId: 'track-$i', baseRevision: 1),
  ],
  items: [
    for (final (i, status) in items.indexed)
      DeleteJobItem(
        uuid: 'track-$i',
        baseRevision: 1,
        status: status,
        rawStatus: status.name,
        errorCode: null,
        tombstoneRevision: null,
        details: const [],
      ),
  ],
);

ConversionJob conversionJob(int jobId, ConversionStatus status) =>
    ConversionJob(
      jobId: jobId,
      uuidId: 'track-$jobId',
      targetCodec: 'aac',
      targetContainer: 'm4a',
      status: status,
    );

DownloadJob downloadJob(String uuidId, DownloadStatus status) => trackJob(
  uuidId,
  title: 'Song',
  artist: 'Artist',
  quality: 'original',
  status: status,
);

/// An edit of the album [album] of [artist], or of the artist when [album] is
/// null, that the server saves in the background. Both names are those from
/// before the edit.
PendingEdit sentBatch(
  String batchId, {
  String? album,
  required String artist,
}) => PendingEdit(
  id: 1,
  batchId: batchId,
  albumId: album == null ? null : 3,
  artistId: 7,
  valuesJson: '{"album":"New","artist":"New"}',
  writeMode: 'db_only',
  status: 'sent',
  originalValuesJson: jsonEncode({'album': ?album, 'artist': artist}),
  sent: true,
  onOwnRow: false,
  updatedAt: 0,
);
