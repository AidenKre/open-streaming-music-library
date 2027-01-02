import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';

/// Recovers nothing, whatever asks for it, and keeps what was asked.
class NoRecovery extends RecoveryService {
  NoRecovery(super.ref);

  final List<RecoveryTrigger> asked = [];

  @override
  Future<void> runFor(RecoveryTrigger trigger) async => asked.add(trigger);
}
