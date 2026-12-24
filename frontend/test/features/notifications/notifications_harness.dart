import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/features/notifications/notifications_viewmodel.dart';
import 'package:frontend/models/app/effects_queue.dart';
import 'package:frontend/services/deletion/delete_job.dart';
import 'package:frontend/services/download/download_queue.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';

/// The notifications over the real feed and its adapters, with the jobs and
/// conditions for the test to steer. Nothing is reported at the start.
class NotificationsHarness {
  NotificationsHarness() {
    container.listen(notificationsStateProvider, (_, _) {});
  }

  final _fakes = ActivityFakes();
  late final ProviderContainer container = _fakes.container();

  NotificationsState get state => container.read(notificationsStateProvider);

  NotificationsCommands get commands =>
      container.read(notificationsCommandsProvider);

  /// The titles in the pop-up, from the top.
  List<String> get titles => [for (final row in state.rows) row.title];

  List<Effect> get effects => [
    for (final queued in container.read(effectsQueueProvider)) queued.effect,
  ];

  Future<void> offline(bool value) {
    _fakes.conditions.offline = value;
    return container.pump();
  }

  Future<void> edits({
    int pending = 0,
    int rejected = 0,
    List<String> waitingFor = const [],
  }) {
    _fakes.conditions.edits(
      pending: pending,
      rejected: rejected,
      waitingFor: waitingFor,
    );
    return container.pump();
  }

  Future<void> downloads({int waiting = 0, int failed = 0}) => _putDownloads([
    for (var i = 0; i < waiting; i++) downloadJob('waiting-$i', const Queued()),
    for (var i = 0; i < failed; i++)
      downloadJob('failed-$i', const Failed(message: 'no')),
  ]);

  /// One download that is as far as [progress] says.
  Future<void> downloadAt(double progress) =>
      _putDownloads([downloadJob('a', Active(progress: progress))]);

  Future<void> _putDownloads(List<DownloadJob> jobs) {
    _fakes.downloads.put(jobs);
    return container.pump();
  }

  /// The one deletion [phase] is about.
  Future<void> deletion(DeleteJobPhase phase) {
    _fakes.deletions.put([deleteJob('op', phase, targets: 3)]);
    return container.pump();
  }

  Future<void> uploads({
    List<UploadRunSummary> runs = const [],
    int readyForReview = 0,
  }) {
    container
        .read(_fakes.overview.notifier)
        .set(
          UploadsOverview(
            availability: UploadsAvailability.available,
            runs: runs,
            counts: UploadCounts(
              total: readyForReview,
              inProgress: 0,
              readyForReview: readyForReview,
              needsAttention: 0,
              done: 0,
              cancelled: 0,
              expired: 0,
            ),
          ),
        );
    return container.pump();
  }
}
