import 'package:frontend/services/recovery/recoverable.dart';
import 'package:frontend/services/recovery/recovery_service.dart';

/// Recovers nothing, whatever asks for it.
class NoRecovery extends RecoveryService {
  NoRecovery(super.ref);

  @override
  Future<void> runFor(RecoveryTrigger trigger) async {}
}
