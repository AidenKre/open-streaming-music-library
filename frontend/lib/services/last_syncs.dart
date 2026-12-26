import 'dart:developer' as developer;

import 'package:frontend/models/app/value_equal.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/local_reset_service.dart';
import 'package:riverpod/riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A job whose last good end is remembered.
enum SyncJob {
  library('lastSync.library'),
  history('lastSync.history'),
  downloadCheck('lastSync.downloadCheck');

  const SyncJob(this._key);

  /// Where the time is stored, in Unix milliseconds UTC.
  final String _key;
}

const _listensSentKey = 'lastSync.listensSent';

/// The listens sent since the last good end of [SyncJob.history].
const _listensSinceKey = 'lastSync.listensSince';

int? _storedInt(SharedPreferences prefs, String key) =>
    switch (prefs.get(key)) {
      final int value => value,
      _ => null,
    };

/// When each [SyncJob] last ended well on this device, in UTC. A time that is
/// not known is absent.
final class LastSyncs extends ValueEqual {
  LastSyncs({Map<SyncJob, DateTime> endedAt = const {}, this.listensSent})
    : endedAt = Map.unmodifiable(endedAt);

  LastSyncs._stored(SharedPreferences prefs)
    : this(
        endedAt: {
          for (final job in SyncJob.values)
            if (_storedInt(prefs, job._key) case final ms?)
              job: DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
        },
        listensSent: _storedInt(prefs, _listensSentKey),
      );

  final Map<SyncJob, DateTime> endedAt;

  /// The listens sent between the last two good ends of [SyncJob.history];
  /// null while it has no known end.
  final int? listensSent;

  @override
  List<Object?> get fields => [endedAt, listensSent];
}

/// One run of a job, from [LastSyncsNotifier.start]. Once a reset or a log-out
/// begins, what it reports is dropped. A report never throws.
class SyncRun {
  SyncRun._(this._syncs, this._job, this._generation);

  final LastSyncsNotifier _syncs;
  final SyncJob _job;
  final int _generation;

  /// Counts listens the server took, for the next good end of the history.
  Future<void> listensSent(int count) => _syncs._store(
    this,
    (prefs, _) => [
      prefs.setInt(
        _listensSinceKey,
        (_storedInt(prefs, _listensSinceKey) ?? 0) + count,
      ),
    ],
  );

  Future<void> endedWell() => _syncs._store(
    this,
    (prefs, nowMs) => [
      if (_job == SyncJob.history) ...[
        prefs.setInt(_listensSentKey, _storedInt(prefs, _listensSinceKey) ?? 0),
        prefs.remove(_listensSinceKey),
      ],
      prefs.setInt(_job._key, nowMs),
    ],
  );
}

class LastSyncsNotifier extends AsyncNotifier<LastSyncs> {
  @override
  Future<LastSyncs> build() async =>
      LastSyncs._stored(await ref.read(sharedPreferencesProvider.future));

  SyncRun start(SyncJob job) => SyncRun._(this, job, _resetGeneration);

  int get _resetGeneration => ref.read(localResetServiceProvider).generation;

  /// The preferences answer with a new value as soon as it is set, so [writes],
  /// which only starts its writes, needs no lock against another report.
  Future<void> _store(
    SyncRun run,
    List<Future<bool>> Function(SharedPreferences prefs, int nowMs) writes,
  ) async {
    try {
      final nowMs = ref.read(clockProvider).nowUtcMs();
      await future; // else the first read could replace the state set here
      final prefs = await ref.read(sharedPreferencesProvider.future);
      if (!ref.mounted || _resetGeneration != run._generation) return;
      final written = Future.wait(writes(prefs, nowMs));
      state = AsyncData(LastSyncs._stored(prefs));
      if ((await written).contains(false)) throw StateError('not saved');
    } catch (e) {
      developer.log(
        'the last ${run._job.name} sync was not kept: ${e.runtimeType}',
        name: 'LastSyncs',
      );
    }
  }
}

final lastSyncsProvider = AsyncNotifierProvider<LastSyncsNotifier, LastSyncs>(
  LastSyncsNotifier.new,
);
