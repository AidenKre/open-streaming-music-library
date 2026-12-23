import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/models/conversion_job.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/services/conversion/conversion_jobs_provider.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/download_manager.dart';
import 'package:frontend/services/download_providers.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';

/// A value a test sets, as a provider the overrides can watch.
class TestValue<T> extends Notifier<T> {
  TestValue(this._initial);
  final T _initial;

  @override
  T build() => _initial;

  void set(T value) => state = value;
}

class FakeDeleteJobsManager implements DeleteJobsManager {
  final _jobs = ValueNotifier<Map<String, DeleteJob>>(const {});

  @override
  ValueListenable<Map<String, DeleteJob>> get jobs => _jobs;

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

/// Every manager an activity adapter reads, faked.
class ActivityFakes {
  final overview =
      NotifierProvider<TestValue<UploadsOverview?>, UploadsOverview?>(
        () => TestValue(null),
      );
  final deletions = FakeDeleteJobsManager();
  final conversions = FakeConversionJobs();
  final downloads = FakeDownloadManager();

  ProviderContainer container() => ProviderContainer.test(
    overrides: [
      uploadsOverviewProvider.overrideWith((ref) => ref.watch(overview)),
      deleteJobsManagerProvider.overrideWithValue(deletions),
      conversionJobsProvider.overrideWith(() => conversions),
      downloadManagerProvider.overrideWithValue(downloads),
    ],
  );
}

UploadsOverview uploadsOverview(
  List<UploadRunSummary> runs, {
  UploadsAvailability availability = UploadsAvailability.available,
  bool transfersPaused = false,
}) => UploadsOverview(
  availability: availability,
  transfersPaused: transfersPaused,
  counts: const UploadCounts(
    total: 0,
    inProgress: 0,
    readyForReview: 0,
    needsAttention: 0,
    done: 0,
    cancelled: 0,
    expired: 0,
  ),
  runs: runs,
);

/// A run whose files still to send are those it has not prepared plus the
/// [queued] ones, which wait for the server to get their bytes.
UploadRunSummary uploadRun(
  String runId, {
  String label = 'Album',
  String state = UploadRunState.sending,
  int? filesFound,
  int? filesPrepared,
  int queued = 0,
  int imported = 0,
}) => UploadRunSummary(
  UploadRun(
    runId: runId,
    localBindingId: 'bind',
    kind: UploadRunKind.folder,
    label: label,
    rootPath: null,
    autoImport: false,
    state: state,
    filesFound: filesFound,
    bytesFound: null,
    filesPrepared: filesPrepared,
    alreadyOnServer: null,
    leftOut: null,
    notSentLimit: null,
    createdAt: 0,
    updatedAt: 0,
  ),
  {
    if (queued > 0) ServerItemState.allocated: queued,
    if (imported > 0) ServerItemState.imported: imported,
  },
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

DownloadJob downloadJob(String uuidId, DownloadStatus status) => DownloadJob(
  uuidId: uuidId,
  title: 'Song',
  artist: 'Artist',
  quality: 'original',
  status: status,
);
