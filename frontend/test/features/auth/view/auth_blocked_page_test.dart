import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/session_service.dart';
import 'package:frontend/ui/shell/blocked_server_page.dart';
import 'package:frontend/ui/shell/destination_switch.dart';

import 'auth_stage.dart' show buttonCalled, press;
import 'gated_app.dart';

const _open = 'open the blocked server';

void main() {
  _answerTests();
  _leavingTests();
}

/// Stands where the notice about the blocked server is in the running app.
class _Item extends ConsumerWidget {
  const _Item();

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: TextButton(
      onPressed: () => openDestination(context, ref, const OpenChangeServer()),
      child: const Text(_open),
    ),
  );
}

Future<GatedApp> _opened(
  WidgetTester tester,
  ServerBlockedReason reason,
) async {
  final app = await GatedApp.show(tester, root: const _Item(), blocked: reason);
  await tester.tap(find.text(_open));
  await tester.pumpAndSettle();
  return app;
}

Future<void> _press(WidgetTester tester, String button) async {
  await press(tester, button);
  await tester.pumpAndSettle();
}

void _answerTests() {
  testWidgets('a device that was signed out can only log in, which keeps the '
      'unsent work', (tester) async {
    final app = await _opened(tester, ServerBlockedReason.signedOut);
    expect(buttonCalled('Reset and reconnect'), findsNothing);
    expect(buttonCalled('Reset and disconnect'), findsNothing);
    app.thenLaunches(SessionStartKind.logIn);
    await _press(tester, 'Sign in');
    expect(app.service.calls, ['logout keep']);
    expect(app.isOpen, isFalse);
  });

  for (final (button, calls, blockedResets) in [
    ('Reset and reconnect', ['reloadSession'], 1),
    ('Reset and disconnect', ['resetLocalData', 'reloadSession'], 0),
  ]) {
    testWidgets('another server: $button asks and then does it', (
      tester,
    ) async {
      final app = await _opened(tester, ServerBlockedReason.differentServer);
      expect(buttonCalled('Sign in'), findsNothing);
      await _press(tester, button);
      expect(app.service.calls, isEmpty);
      expect(app.service.blockedResets, 0);
      app.thenLaunches(SessionStartKind.serverAddress);
      // The question's button says what the page's does.
      await tester.tap(buttonCalled(button).last);
      await tester.pumpAndSettle();
      expect(app.service.calls, calls);
      expect(app.service.blockedResets, blockedResets);
      expect(app.isOpen, isFalse);
    });
  }
}

void _leavingTests() {
  testWidgets('Back returns to the app', (tester) async {
    await _opened(tester, ServerBlockedReason.differentServer);
    expect(find.text(_open).hitTestable(), findsNothing);
    await _press(tester, 'Back');
    expect(find.text(_open).hitTestable(), findsOneWidget);
    expect(buttonCalled('Reset and reconnect'), findsNothing);
  });

  testWidgets('the page leaves by itself once the server is no longer '
      'blocked', (tester) async {
    final app = await _opened(tester, ServerBlockedReason.differentServer);
    app.service.blocked.value = ServerBlockedReason.none;
    await tester.pumpAndSettle();
    expect(find.text(_open).hitTestable(), findsOneWidget);
    expect(buttonCalled('Back'), findsNothing);
  });

  testWidgets('only the answers leave where something lies above them', (
    tester,
  ) async {
    final app = await _opened(tester, ServerBlockedReason.differentServer);
    unawaited(
      Navigator.of(tester.element(find.byType(BlockedServerPage))).push(
        PageRouteBuilder<void>(
          opaque: false,
          pageBuilder: (_, _, _) => const Text('a page above'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    app.service.blocked.value = ServerBlockedReason.none;
    await tester.pumpAndSettle();
    expect(find.text('a page above'), findsOneWidget);
    expect(find.byType(BlockedServerPage, skipOffstage: false), findsNothing);
  });
}
