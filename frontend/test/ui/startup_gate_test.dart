import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/providers/offline_mode_provider.dart';
import 'package:frontend/ui/server_address_page.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/server_binding.dart';
import '../helpers/signed_in_app.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

/// Pumps the real `StartupGate` at the server-address screen; the tests call
/// `ServerAddressPage.onConnect` (the session controller's `connect`)
/// without pumping the post-connect frame, so the signed-in app (whose provider
/// graph is irrelevant to these tests) is never built.
Future<ServerAddressPage> _pumpServerAddressPage(
  WidgetTester tester,
  ProviderContainer container,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(home: signInGate()),
    ),
  );
  await tester.pumpAndSettle();
  expect(find.byType(ServerAddressPage), findsOneWidget);
  return tester.widget<ServerAddressPage>(find.byType(ServerAddressPage));
}

void main() {
  testWidgets('a successful manual connect clears offline mode', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({}); // no saved serverUrl
    final mock = MockClient(
      (req) async => req.url.path.endsWith('/app/info')
          ? http.Response(
              '{"server":{"instance_id":"inst-1"},'
              '"auth":{"version":1,"signup_enabled":true}}',
              200,
            )
          : http.Response('{"message": "Healthy"}', 200),
    );
    // Connect writes the binding row and verifies the server's identity
    // through the binding gate (probe answered immediately).
    final container = testContainer(
      db: testDatabase(),
      offline: true,
      overrides: [
        unauthenticatedApiClientProvider.overrideWithValue(
          (url) => testApiClient(url, mock),
        ),
        autoVerifiedGateOverride(startOnRead: false),
      ],
    );

    final loginPage = await _pumpServerAddressPage(tester, container);
    expect(container.read(offlineModeProvider), isTrue);

    await loginPage.onConnect('http://localhost:8000');

    expect(
      container.read(offlineModeProvider),
      isFalse,
      reason: 'a passing health check must clear offline mode on connect',
    );
  });

  testWidgets('a failed manual connect does not strand the app offline', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final mock = MockClient(
      (_) async => throw const SocketException('unreachable'),
    );
    // Real notifier — starts online. The health check must not flip it.
    final container = testContainer(
      overrides: [
        unauthenticatedApiClientProvider.overrideWithValue(
          (url) => testApiClient(url, mock),
        ),
      ],
    );

    final loginPage = await _pumpServerAddressPage(tester, container);
    expect(container.read(offlineModeProvider), isFalse);

    await loginPage.onConnect('http://typo.invalid:9999');

    expect(
      container.read(offlineModeProvider),
      isFalse,
      reason: 'a failed connect attempt must not enter offline mode',
    );
  });
}
