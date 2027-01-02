// Blocked (different server): a persistent banner offers Reset (keep the
// URL, bind to the server there) or Disconnect.
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/session_service.dart'
    show ServerBlockedReason;
import 'package:frontend/ui/widgets/server_blocked_banner.dart';

import '../fake_session_controls.dart';

void main() {
  Future<FakeSessionControls> pump(
    WidgetTester tester, {
    bool blocked = true,
  }) async {
    final fake = FakeSessionControls()
      ..serverBlocked = blocked
          ? ServerBlockedReason.differentServer
          : ServerBlockedReason.none;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [fake.asOverride],
        child: const MaterialApp(
          home: Scaffold(body: Column(children: [ServerBlockedBanner()])),
        ),
      ),
    );
    await tester.pump();
    return fake;
  }

  testWidgets('hidden while the session is not blocked', (tester) async {
    await pump(tester, blocked: false);
    expect(find.textContaining('Different server'), findsNothing);
    expect(find.widgetWithText(TextButton, 'Reset'), findsNothing);
  });

  testWidgets('appears when the controller reports the block', (tester) async {
    final fake = await pump(tester, blocked: false);
    fake.setBlocked(ServerBlockedReason.differentServer);
    await tester.pump();
    expect(find.textContaining('Different server'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Reset'), findsOneWidget);
    expect(find.widgetWithText(TextButton, 'Disconnect'), findsOneWidget);
  });

  for (final (button, call) in const [
    ('Reset', 'resetBlockedServer'),
    ('Disconnect', 'disconnect'),
  ]) {
    testWidgets('$button goes to the controls, which ask', (tester) async {
      final fake = await pump(tester);
      await tester.tap(find.widgetWithText(TextButton, button));
      await tester.pumpAndSettle();
      expect(fake.calls, [call]);
      expect(find.byType(BottomSheet), findsNothing);
    });
  }

  // A 401 signed the session out. The banner says so; its action is Log in,
  // which performs logout first, so the rebuilt scope opens at Log in with
  // the local data kept.
  group('signed out', () {
    Future<FakeSessionControls> pumpSignedOut(WidgetTester tester) async {
      final fake = await pump(tester, blocked: false);
      fake.setBlocked(ServerBlockedReason.signedOut);
      await tester.pump();
      return fake;
    }

    testWidgets('says signed out and offers Log in, not Reset/Disconnect', (
      tester,
    ) async {
      await pumpSignedOut(tester);
      expect(find.textContaining('Signed out'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Log in'), findsOneWidget);
      expect(find.textContaining('Different server'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Reset'), findsNothing);
      expect(find.widgetWithText(TextButton, 'Disconnect'), findsNothing);
    });

    testWidgets("the banner's Log in performs logout", (tester) async {
      final fake = await pumpSignedOut(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Log in'));
      await tester.pumpAndSettle();
      // A log-out that keeps the unsent changes.
      expect(fake.calls, ['logout keep']);
    });

    testWidgets('different server wins: its banner, not the signed-out one', (
      tester,
    ) async {
      final fake = await pumpSignedOut(tester);
      fake.setBlocked(ServerBlockedReason.differentServer);
      await tester.pump();
      expect(find.textContaining('Different server'), findsOneWidget);
      expect(find.textContaining('Signed out'), findsNothing);
    });
  });
}
