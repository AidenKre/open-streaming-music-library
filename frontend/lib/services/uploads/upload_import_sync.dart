// The library sync that follows an import. It watches the grouped counts of
// the local upload intents, so it fires whoever wrote the imported /
// duplicate state (the status poll, a review answer) and whether or not a
// review page is open. Model code: nothing from ui/.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:frontend/providers/providers.dart';
import 'package:frontend/services/background/backoff_schedule.dart';
import 'package:frontend/services/background/single_flight_runner.dart';
import 'package:frontend/services/clock.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart'
    show reviewResolvedStates;
import 'package:frontend/services/uploads/upload_manager.dart'
    show uploadIntentStoreProvider;

/// Runs the library sync on the shared background runner. A sync that did
/// not run (false) or threw is tried again on the runner's backoff, at most
/// [retryLimit] times; past those it stays owed and is asked for again at
/// the next verified connection ([askIfOwed]). While imports land, a sync
/// follows at most once per [minGap]. It never touches an upload row.
class UploadImportSync {
  UploadImportSync(
    this._sync, {
    Timer Function(Duration, void Function()) timer = Timer.new,
    BackoffSchedule? backoff,
    Clock clock = const SystemClock(),
    this.minGap = Duration.zero,
  }) : _timer = timer,
       _clock = clock,
       _backoff = backoff ?? BackoffSchedule() {
    _runner = SingleFlightRunner(
      name: 'upload-import-sync',
      pass: _pass,
      backoff: _backoff,
      timer: timer,
    );
  }

  /// At most five tries again after a sync that did not happen (waits of 1,
  /// 2, 4, 8 and 16 s on the default ladder). Then it gives up: the next
  /// import asks again, and the sync every reconnect and app resume runs
  /// brings the tracks.
  static const retryLimit = 5;

  /// While imports land, the library sync is asked for at most once a
  /// minute. The app passes this as [minGap]; the
  /// default of no gap asks at every import.
  static const syncGap = Duration(minutes: 1);

  /// The least time between the starts of two syncs that imports ask for.
  final Duration minGap;

  final Future<bool> Function() _sync;
  final Timer Function(Duration, void Function()) _timer;
  final Clock _clock;
  final BackoffSchedule _backoff;
  late final SingleFlightRunner _runner;
  int? _lastArrived;
  Timer? _gapTimer;
  int? _lastStartMs;

  /// Changes with every import, so a sync that ran does not clear an import
  /// that landed while it was running.
  int _imports = 0;
  bool _owed = false;

  /// Whether an import still waits for a sync that ran: the last one did
  /// not run, or no sync has run since.
  bool get owed => _owed;

  /// No further syncs; cancels a pending retry; completes once a sync in
  /// flight has finished.
  Future<void> close() {
    _gapTimer?.cancel();
    _gapTimer = null;
    return _runner.quiesce();
  }

  /// A verified connection is back: a sync that did not run is asked for
  /// again now, with the retries counted anew.
  void askIfOwed() {
    if (!_owed) return;
    _backoff.reset();
    _runner.request('owed', bypassBackoff: true);
  }

  /// Requests a library sync when the number of items in the states an
  /// import arrives in (imported / duplicate) is higher than at the last
  /// event; [stateCounts] is the number of intents in each last state over
  /// every intent of the sign-in. The first event only sets the baseline.
  /// Imports that arrive while a sync runs give one more sync after it; one
  /// during a pending retry is covered by that retry. A sync error is never
  /// thrown to the caller. (An arrival in the same event as the pruning of an
  /// arrived record is seen at the next one; the owed sync and the ordinary
  /// catalog sync still bring the tracks.)
  void onStateCounts(Map<String, int> stateCounts) {
    var arrived = 0;
    for (final state in reviewResolvedStates) {
      arrived += stateCounts[state] ?? 0;
    }
    final before = _lastArrived;
    _lastArrived = arrived;
    if (before != null && arrived > before) {
      _imports++;
      _owed = true;
      _requestImport();
    }
  }

  /// Asks for the import's sync now, or when [minGap] has passed since the
  /// last one started.
  void _requestImport() {
    final last = _lastStartMs;
    if (minGap > Duration.zero && last != null) {
      final wait = minGap.inMilliseconds - (_clock.nowUtcMs() - last);
      if (wait > 0) {
        if (_gapTimer?.isActive != true) {
          _gapTimer = _timer(Duration(milliseconds: wait), () {
            _gapTimer = null;
            // A sync asked for meanwhile has brought the imports.
            if (_owed) _requestImport();
          });
        }
        return;
      }
    }
    _runner.request('import');
  }

  Future<PassOutcome> _pass(Set<String> reasons) async {
    _lastStartMs = _clock.nowUtcMs();
    final seen = _imports;
    bool ran;
    try {
      ran = await _sync();
    } catch (_) {
      ran = false;
    }
    if (ran) {
      if (seen == _imports) _owed = false;
      return const PassDone();
    }
    if (_backoff.attempts >= retryLimit) return const PassDone();
    return const PassFailed(BackoffReason.transient);
  }
}

/// The normal track sync, read only when an import asks for it; a fresh pull
/// (waits out a sync already in flight), so an import is never skipped.
final uploadLibrarySyncProvider = Provider<Future<bool> Function()>(
  (ref) =>
      () => ref.read(trackSyncProvider.notifier).syncFresh(),
);

/// Fed by a plain store subscription, not by Riverpod listeners: Riverpod
/// pauses a provider nobody listens to, and the manager is listened only
/// while an Uploads page is shown. Imports must sync regardless.
final uploadImportSyncProvider = Provider<UploadImportSync>((ref) {
  final sync = UploadImportSync(
    ref.read(uploadLibrarySyncProvider),
    clock: ref.read(clockProvider),
    minGap: UploadImportSync.syncGap,
  );
  // Read while building: the work below runs later, possibly after dispose.
  final store = ref.read(uploadIntentStoreProvider);
  final binding = ref.read(serverBindingRepositoryProvider);
  StreamSubscription<Map<String, int>>? sub;
  var disposed = false;
  ref.onDispose(() {
    disposed = true;
    unawaited(sub?.cancel());
    unawaited(sync.close());
  });
  unawaited(() async {
    final String? token;
    try {
      token = (await binding.current())?.localBindingId;
    } catch (_) {
      return; // no binding to read (scope closing): nothing to watch
    }
    if (disposed || token == null) return;
    sub = store.watchStateCounts(token).listen(sync.onStateCounts);
  }());
  return sync;
});
