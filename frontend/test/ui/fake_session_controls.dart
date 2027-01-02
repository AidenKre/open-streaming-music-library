import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:frontend/services/session_service.dart'
    show ServerBlockedReason;
import 'package:frontend/ui/session_controller.dart';

/// Scriptable session controls for widget tests.
class FakeSessionControls extends ChangeNotifier implements SessionControls {
  FakeSessionControls({this.phase = SessionPhase.live, this.onDisconnect});

  /// Puts this in the place of the controls, so that what [set] and
  /// [setBlocked] change is drawn.
  Override get asOverride => sessionControlsProvider.overrideWith((ref) {
    final changed = ref.notifyListeners;
    addListener(changed);
    ref.onDispose(() => removeListener(changed));
    return this;
  });

  @override
  SessionPhase phase;
  @override
  ServerBlockedReason serverBlocked = ServerBlockedReason.none;
  final Future<void> Function()? onDisconnect;
  final calls = <String>[];

  void set(SessionPhase next) {
    phase = next;
    notifyListeners();
  }

  void setBlocked(ServerBlockedReason reason) {
    serverBlocked = reason;
    notifyListeners();
  }

  @override
  Future<void> disconnect() async {
    calls.add('disconnect');
    await onDisconnect?.call();
  }

  @override
  Future<void> resetBlockedServer() async => calls.add('resetBlockedServer');

  @override
  Future<void> retryLibrarySync() async => calls.add('retrySync');

  @override
  Future<void> logout() async => calls.add('logout');

  @override
  Future<void> logOutKeepingUnsent() async => calls.add('logout keep');
}
