import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:frontend/services/session_service.dart';

import 'auth_harness.dart';

void main() {
  setUp(storedPreferences);

  _firstSyncTests();
}

void _firstSyncTests() {
  group('the first library sync', () {
    test('runs once for a session, also when it is blocked and freed '
        'again', () async {
      final auth = await AuthHarness.live();
      expect(auth.service.activations, 1);
      auth.service.blocked.value = ServerBlockedReason.signedOut;
      expect(auth.state, isA<AuthBlocked>());
      auth.service.blocked.value = ServerBlockedReason.none;
      expect(auth.state, isA<AuthLive>());
      expect(auth.service.activations, 1);
    });

    test('runs once for a session that opens blocked', () async {
      final auth = await AuthHarness.launch(
        kind: SessionStartKind.offline,
        blocked: ServerBlockedReason.differentServer,
      );
      auth.service.blocked.value = ServerBlockedReason.none;
      expect(auth.service.activations, 1);
    });

    test('does not run without a session', () async {
      final signedOut = await AuthHarness.signedOut();
      final connecting = await AuthHarness.launch();
      expect(signedOut.service.activations, 0);
      expect(connecting.service.activations, 0);
      signedOut.service.blocked.value = ServerBlockedReason.signedOut;
      expect(signedOut.service.activations, 0);
      final live = await AuthHarness.live();
      expect(live.service.activations, 1);
    });
  });
}
