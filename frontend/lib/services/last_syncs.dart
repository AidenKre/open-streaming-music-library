import 'package:frontend/models/app/value_equal.dart';
import 'package:riverpod/riverpod.dart';

/// A job whose last good end is remembered.
enum SyncJob { library, history, downloadCheck }

/// When each [SyncJob] last ended well on this device, in UTC. A time that is
/// not known is absent.
final class LastSyncs extends ValueEqual {
  LastSyncs({Map<SyncJob, DateTime> endedAt = const {}, this.listensSent})
    : endedAt = Map.unmodifiable(endedAt);

  final Map<SyncJob, DateTime> endedAt;

  /// The listens sent between the last two good ends of [SyncJob.history];
  /// null while it has no known end.
  final int? listensSent;

  @override
  List<Object?> get fields => [endedAt, listensSent];
}

/// One run of a job, from [LastSyncsNotifier.start]. Once a reset or a log-out
/// begins, what it reports is dropped.
class SyncRun {
  /// Counts listens the server took, for the next good end of the history.
  Future<void> listensSent(int count) => throw UnimplementedError();

  Future<void> endedWell() => throw UnimplementedError();
}

class LastSyncsNotifier extends AsyncNotifier<LastSyncs> {
  @override
  Future<LastSyncs> build() => throw UnimplementedError();

  SyncRun start(SyncJob job) => throw UnimplementedError();
}

final lastSyncsProvider = AsyncNotifierProvider<LastSyncsNotifier, LastSyncs>(
  LastSyncsNotifier.new,
);
