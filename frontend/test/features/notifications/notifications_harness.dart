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
    _container.listen(notificationsStateProvider, (_, _) {});
  }

  final _fakes = ActivityFakes();
  late final ProviderContainer _container = _fakes.container();

  NotificationsState get state => _container.read(notificationsStateProvider);

  NotificationsCommands get commands =>
      _container.read(notificationsCommandsProvider);

  /// The titles in the pop-up, from the top.
  List<String> get titles => [for (final row in state.rows) row.title];

  List<Effect> get effects => [
    for (final queued in _container.read(effectsQueueProvider)) queued.effect,
  ];

  Future<void> offline(bool value) {
    _fakes.conditions.offline = value;
    return _container.pump();
  }

  Future<void> edits({int pending = 0, int rejected = 0}) {
    _fakes.conditions.edits(pending: pending, rejected: rejected);
    return _container.pump();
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
    return _container.pump();
  }

  /// The one deletion [phase] is about.
  Future<void> deletion(DeleteJobPhase phase) {
    _fakes.deletions.put([deleteJob('op', phase, targets: 3)]);
    return _container.pump();
  }

  Future<void> uploads({
    List<UploadRunSummary> runs = const [],
    int readyForReview = 0,
  }) {
    _container
        .read(_fakes.overview.notifier)
        .set(uploadsOverview(runs, readyForReview: readyForReview));
    return _container.pump();
  }
}
