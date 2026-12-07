import 'dart:async';
import 'dart:developer' as developer;

import 'package:frontend/services/background/backoff_schedule.dart';

/// What one pass of a [SingleFlightRunner] reports.
sealed class PassOutcome {
  const PassOutcome();
}

/// Caught up: the backoff resets. With [rerunAfter], work waits for a
/// time and one more pass runs after that delay; a request meanwhile runs a
/// pass at once.
final class PassDone extends PassOutcome {
  const PassDone({this.rerunAfter});
  final Duration? rerunAfter;
}

/// The pass used its budget and work remains: run again after a yield.
final class PassMoreWork extends PassOutcome {
  const PassMoreWork();
}

/// The pass hit a wait that only a scope rebuild ends (a 401): the runner
/// parks, with no retry and no backoff change, until the scope ends or
/// [SingleFlightRunner.resumeParked] reopens it (the 401 came from another
/// server at the address, and the bound server is verified again).
final class PassParked extends PassOutcome {
  const PassParked();
}

/// The pass failed: retry after the backoff for [reason] ([retryAfter] is a
/// floor, e.g. a server Retry-After).
final class PassFailed extends PassOutcome {
  const PassFailed(this.reason, {this.retryAfter});
  final BackoffReason reason;
  final Duration? retryAfter;
}

/// Runs one subsystem's pass at a time. Requests (from any trigger)
/// start a pass, or coalesce into exactly one rerun while a pass runs or a
/// failure backs off. A budgeted pass that reports [PassMoreWork] runs again
/// after a yield; a [PassFailed] (or a pass that throws) schedules one
/// retry paced by the [BackoffSchedule]; [PassDone] resets the backoff.
/// [PassParked] ends the runner's work: later requests are ignored (a new
/// scope builds a new runner) unless [resumeParked] reopens it.
/// Generic: it knows nothing about the subsystem it runs.
class SingleFlightRunner {
  SingleFlightRunner({
    required this.name,
    required Future<PassOutcome> Function(Set<String> reasons) pass,
    required BackoffSchedule backoff,
    Timer Function(Duration, void Function()) timer = Timer.new,
  }) : _pass = pass,
       _backoff = backoff,
       _timer = timer;

  final String name;
  final Future<PassOutcome> Function(Set<String> reasons) _pass;
  final BackoffSchedule _backoff;
  final Timer Function(Duration, void Function()) _timer;

  /// Reasons collected since the last pass started.
  final _reasons = <String>{};
  bool _running = false;
  bool _bypassPending = false;
  bool _closed = false;

  /// Closed by a [PassParked], not by [quiesce]: [resumeParked] may reopen.
  bool _parked = false;
  Timer? _retry;

  /// The pass a [PassDone.rerunAfter] asked for; any pass that starts
  /// replaces it.
  Timer? _rerun;
  Future<void>? _loop;
  final _idleWaiters = <Completer<void>>[];

  /// Start a pass now, or (while one runs, or while a failure backs off)
  /// coalesce into one later pass. [bypassBackoff]: a recovery edge runs
  /// now and cancels a pending backoff retry.
  void request(String reason, {bool bypassBackoff = false}) {
    if (_closed) return;
    _reasons.add(reason);
    if (_running) {
      _bypassPending |= bypassBackoff;
      return; // the rerun after this pass picks it up
    }
    final retry = _retry;
    if (retry != null && retry.isActive && !bypassBackoff) return;
    retry?.cancel();
    _retry = null;
    _start();
  }

  bool get isRunning => _running;

  /// Reopens a runner a [PassParked] closed; the next [request] runs a pass.
  /// Never reopens a quiesced runner; a no-op when not parked.
  void resumeParked() {
    if (!_parked) return;
    _parked = false;
    _closed = false;
  }

  /// Completes when no pass is running or queued to run without waiting
  /// (a pending backoff retry does not count).
  Future<void> whenIdle() {
    if (!_running) return Future.value();
    final waiter = Completer<void>();
    _idleWaiters.add(waiter);
    return waiter.future;
  }

  /// Quiesce: no further passes; cancels a pending retry; completes
  /// once the pass in flight (if any) has finished. Idempotent.
  Future<void> quiesce() async {
    _closed = true;
    _parked = false;
    _retry?.cancel();
    _retry = null;
    _rerun?.cancel();
    _rerun = null;
    _reasons.clear();
    await _loop;
  }

  void _start() {
    _rerun?.cancel();
    _rerun = null;
    _running = true;
    // Promptly, but never inside the caller's own stack.
    _loop = Future<void>.microtask(_drive);
  }

  Future<void> _drive() async {
    try {
      while (!_closed) {
        final reasons = {..._reasons};
        _reasons.clear();
        _bypassPending = false;
        PassOutcome outcome;
        try {
          outcome = await _pass(reasons);
        } catch (e, st) {
          developer.log(
            '$name pass failed',
            name: 'SingleFlightRunner',
            error: e,
            stackTrace: st,
          );
          outcome = const PassFailed(BackoffReason.transient);
        }
        if (_closed) return;
        switch (outcome) {
          case PassDone(:final rerunAfter):
            _backoff.reset();
            if (_reasons.isEmpty) {
              if (rerunAfter != null) _rerun = _timer(rerunAfter, _onRerun);
              return;
            }
          case PassParked():
            _closed = true;
            _parked = true;
            _retry?.cancel();
            _retry = null;
            _reasons.clear();
            return;
          case PassMoreWork():
            await Future<void>.delayed(Duration.zero);
          case PassFailed(:final reason, :final retryAfter):
            if (_bypassPending) continue;
            _retry = _timer(
              _backoff.nextDelay(reason: reason, retryAfter: retryAfter),
              _onRetry,
            );
            return;
        }
      }
    } finally {
      _running = false;
      for (final waiter in _idleWaiters) {
        waiter.complete();
      }
      _idleWaiters.clear();
    }
  }

  void _onRetry() {
    _retry = null;
    if (_closed || _running) return;
    _start();
  }

  void _onRerun() {
    _rerun = null;
    if (_closed || _running) return;
    _start();
  }
}
