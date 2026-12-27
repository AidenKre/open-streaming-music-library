/// Contract for any subsystem whose local state must be wiped on a full
/// reset (e.g. Disconnect, or connecting to another server; not log-out).
///
/// New persistent subsystems implement this and register themselves in
/// `localResettablesProvider`. `LocalResetService` sorts by priority and
/// invokes each one, isolating failures so one broken subsystem cannot
/// strand the rest in a half-reset state.
abstract class LocalResettable {
  /// Higher priorities run first. Use the constants on [ResetPriority] so
  /// the ordering between subsystems stays explicit.
  int get resetPriority;

  /// Wipes this subsystem's local state. Must be idempotent — reset can
  /// be triggered multiple times, including after a partial earlier run.
  Future<void> resetLocalState();
}

/// Priority slots that encode the dependency order between reset steps.
///
/// The ordering matters: background work must stop before its inputs are
/// deleted; files must be removed before the DB rows that reference them.
class ResetPriority {
  static const stopBackgroundWork = 100; // polling (playback is quiesced first)
  static const cancelInFlight = 80; // download workers
  static const deleteFiles = 60;
  static const clearCaches = 40;
  static const wipeDatabase = 20;
  static const clearPreferences = 10;
}

/// Reset quiesce participant: stops timers, cancels network work and settles
/// in-flight DB work when a reset starts (after the fence). Registered in
/// `localQuiescablesProvider`; best effort, bounded by a timeout.
abstract interface class Quiescable {
  /// Names the participant in reset diagnostics.
  String get quiesceName;

  Future<void> quiesce();
}

/// Contributes a line to the Disconnect confirmation's "will be lost" copy,
/// or null when it has nothing pending. Registered in
/// `lossReportersProvider`.
abstract interface class LossReporter {
  Future<String?> pendingLossSummary();
}

/// Thrown by a [LossReporter] that could not count all it has: [known] is the
/// line for what it did count.
class PartlyCounted implements Exception {
  PartlyCounted(this.known);
  final String known;
}
