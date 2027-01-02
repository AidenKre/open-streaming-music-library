/// Contract for any subsystem whose local state must be wiped on a full
/// reset (e.g. Disconnect, or connecting to another server; not log-out).
///
/// New persistent subsystems implement this and get their place in the list of
/// `localResettablesProvider`. `LocalResetService` runs that list from top to
/// bottom, isolating failures so one broken subsystem cannot strand the rest
/// in a half-reset state.
abstract class LocalResettable {
  /// Wipes this subsystem's local state. Must be idempotent — reset can
  /// be triggered multiple times, including after a partial earlier run.
  Future<void> resetLocalState();
}

/// Reset quiesce participant: stops timers, cancels network work and settles
/// in-flight DB work when a reset starts (after the fence). Registered in
/// `localQuiescablesProvider`; best effort, bounded by a timeout.
abstract interface class Quiescable {
  /// Names the participant in reset diagnostics.
  String get quiesceName;

  Future<void> quiesce();
}

/// Contributes lines to the Disconnect confirmation's "will be lost" copy, none
/// when it has nothing pending. Registered in `lossReportersProvider`.
abstract interface class LossReporter {
  Future<List<String>> pendingLosses();
}

/// Thrown by a [LossReporter] that could not count all it has: [known] is the
/// line for what it did count.
class PartlyCounted implements Exception {
  PartlyCounted(this.known);
  final String known;
}
