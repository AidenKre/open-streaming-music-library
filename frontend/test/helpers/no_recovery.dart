import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';

/// Recovers nothing, whatever asks for it.
class NoRecovery extends RecoveryService {
  NoRecovery(super.ref);

  @override
  Future<void> runFor(RecoveryTrigger trigger) async {}
}

/// Records in [runs] what asked for a recovery, and recovers nothing.
class RecordingRecovery extends NoRecovery {
  RecordingRecovery(super.ref, this.runs);
  final List<RecoveryTrigger> runs;

  @override
  Future<void> runFor(RecoveryTrigger trigger) async => runs.add(trigger);
}
