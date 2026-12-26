import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/api/library_tools_api.dart';
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';
import 'package:frontend/services/server_binding_gate.dart';
import 'package:frontend/services/session_service.dart';

/// Deletions in memory: every track is ready to be deleted but for those in
/// [_newerRevisions], and a deletion that was handed over is not answered.
/// [history] is what the server has finished, the newest first.
class ScenarioDeletions implements DeleteJobsManager {
  ScenarioDeletions({
    Map<String, int> newerRevisions = const {},
    List<DeleteJob> underWay = const [],
    this.history = const [],
    this.unreadableId,
  }) : _newerRevisions = newerRevisions,
       _jobs = ValueNotifier({
         for (final job in underWay) job.operationUuid: job,
       });

  final List<DeletionJobDto> history;

  /// The deletion of [history] whose tracks cannot be read the first time.
  String? unreadableId;

  /// The revision on the server of the tracks that changed there, by id.
  final Map<String, int> _newerRevisions;

  final ValueNotifier<Map<String, DeleteJob>> _jobs;
  final _acknowledged = ValueNotifier<Set<String>>(const {});
  final _followFailed = StreamController<FollowFailed>.broadcast();

  @override
  ValueListenable<Map<String, DeleteJob>> get jobs => _jobs;

  @override
  ValueListenable<Set<String>> get acknowledged => _acknowledged;

  @override
  Stream<FollowFailed> get followFailed => _followFailed.stream;

  List<Override> get overrides => [
    ...jobOverrides,
    browseRepositoryProvider.overrideWithValue(_SampleTracks()),
  ];

  /// [overrides] without the library, for a scenario that brings its own.
  List<Override> get jobOverrides => [
    deleteJobsManagerProvider.overrideWithValue(this),
    trackSyncProvider.overrideWithBuild((_, _) => const TrackSyncState()),
  ];

  /// The server with its [history], which is connected.
  List<Override> get serverOverrides => [
    libraryToolsApiProvider.overrideWithValue(_ScenarioHistory(this)),
    serverBindingGateProvider.overrideWithValue(_VerifiedServer()),
    serverBlockedProvider.overrideWithValue(ServerBlockedReason.none),
    zoneOffsetProvider.overrideWithValue((_) => Duration.zero),
  ];

  @override
  Future<bool> loadUnfinished() async => true;

  @override
  void follow(String operationUuid) {
    if (operationUuid == unreadableId) {
      unreadableId = null;
      _followFailed.add((operationUuid: operationUuid, reason: .unreadable));
      return;
    }
    final receipt = history.firstWhere(
      (job) => job.operationUuid == operationUuid,
    );
    _jobs.value = {
      ..._jobs.value,
      operationUuid: DeleteJob.fromDto(receipt, const []),
    };
  }

  @override
  void dismiss(String operationUuid) =>
      _acknowledged.value = {..._acknowledged.value, operationUuid};

  @override
  Future<DeletionPreview> preview(List<DeletionCandidate> candidates) async =>
      DeletionPreview([
        for (final candidate in candidates) _previewOf(candidate),
      ]);

  PreviewedTarget _previewOf(DeletionCandidate candidate) {
    final track = sampleLibrary.tracks.firstWhere(
      (it) => it.uuidId == candidate.uuid,
    );
    final onServer = _newerRevisions[track.uuidId] ?? candidate.baseRevision;
    return PreviewedTarget(
      uuid: track.uuidId,
      baseRevision: candidate.baseRevision,
      serverRevision: onServer,
      title: track.title,
      artist: track.artist,
      album: track.album,
      masterExists: true,
      // As large as a FLAC file of its length.
      masterSize: track.duration!.round() * 120000,
      verdict: onServer == candidate.baseRevision ? .ready : .conflict,
    );
  }

  @override
  bool awaitingAnswer(Iterable<String> uuids) => _jobs.value.values.any(
    (job) => job.targets.any((target) => uuids.contains(target.uuidId)),
  );

  @override
  Future<String> submit(
    DeletionPreview preview, {
    required int confirmedCount,
    String? mustRemain,
  }) async {
    final operation = 'operation ${_jobs.value.length + 1}';
    _jobs.value = {
      ..._jobs.value,
      operation: DeleteJob(
        operationUuid: operation,
        phase: .submitting,
        targets: [
          for (final target in preview.targets)
            DeletionTargetDto(
              uuidId: target.uuid,
              baseRevision: target.baseRevision,
            ),
        ],
      ),
    };
    return operation;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Finds the tracks of the sample library. Anything else fails.
class _SampleTracks implements BrowseRepository {
  @override
  Future<List<TrackUI>> getTracksByUuids(List<String> uuids) async => [
    for (final uuid in uuids)
      ...sampleLibrary.tracks.where((track) => track.uuidId == uuid),
  ];

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Gives the history of [_deletions], a few at a time. Anything else fails.
class _ScenarioHistory implements LibraryToolsApi {
  _ScenarioHistory(this._deletions);

  final ScenarioDeletions _deletions;

  List<DeletionJobDto> get _history => _deletions.history;

  static const _pageSize = 5;

  @override
  Future<DeletionJobPageDto> listJobs({
    String? after,
    int? limit,
    bool unfinished = false,
    Future<void>? abortTrigger,
    bool waitForBinding = true,
  }) async {
    final from = 1 + _history.indexWhere((job) => job.operationUuid == after);
    final rest = _history.skip(from);
    final page = rest.take(_pageSize);
    return DeletionJobPageDto(
      jobs: [
        for (final job in page)
          DeletionJobSummaryDto(
            operationUuid: job.operationUuid,
            createdAt: job.createdAt,
            status: job.status,
            itemCount: job.itemCount,
            stateCounts: const {},
          ),
      ],
      nextAfter: rest.length > _pageSize ? page.last.operationUuid : null,
    );
  }

  @override
  Future<DeletionJobDto> getJob(
    String operationUuid, {
    Future<void>? abortTrigger,
  }) async => _history.firstWhere(
    (job) =>
        job.operationUuid == operationUuid &&
        operationUuid != _deletions.unreadableId,
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The connection to the server of the scenarios. Anything else fails.
class _VerifiedServer implements ServerBindingGate {
  @override
  bool get isVerifiedNow => true;

  @override
  BindingGateState get state =>
      const BindingVerified(token: 'token', instanceId: 'server');

  @override
  Stream<BindingGateState> get states => const Stream.empty();

  @override
  bool get lastVerdictFailed => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
