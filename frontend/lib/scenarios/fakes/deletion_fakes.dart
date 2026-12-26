import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/models/dto/library_tools_dtos.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/repositories/browse_repository.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/deletion/delete_jobs_manager.dart';
import 'package:frontend/services/deletion/delete_jobs_wiring.dart';
import 'package:frontend/services/deletion/deletion_preview.dart';

/// Deletions in memory: every track is ready to be deleted but for those in
/// [_newerRevisions], and a deletion that was handed over is not answered.
class ScenarioDeletions implements DeleteJobsManager {
  ScenarioDeletions({Map<String, int> newerRevisions = const {}})
    : _newerRevisions = newerRevisions;

  /// The revision on the server of the tracks that changed there, by id.
  final Map<String, int> _newerRevisions;

  final _jobs = ValueNotifier<Map<String, DeleteJob>>(const {});

  @override
  ValueListenable<Map<String, DeleteJob>> get jobs => _jobs;

  List<Override> get overrides => [
    deleteJobsManagerProvider.overrideWithValue(this),
    browseRepositoryProvider.overrideWithValue(_SampleTracks()),
    trackSyncProvider.overrideWithBuild((_, _) => const TrackSyncState()),
  ];

  @override
  Future<bool> loadUnfinished() async => true;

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
