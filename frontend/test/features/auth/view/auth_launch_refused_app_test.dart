import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/api/api_client_provider.dart';
import 'package:frontend/features/auth/auth.dart';
import 'package:frontend/main.dart';
import 'package:frontend/playback/audio_service_bridge.dart';
import 'package:frontend/services/recovery/recovery_service.dart';
import 'package:frontend/services/session/server_address.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../helpers/devices.dart';
import '../../../helpers/fake_secure_backend.dart';
import '../../../helpers/no_recovery.dart';
import '../../../helpers/test_database.dart';
import '../../../ui/browse_harness.dart' show teardownTree;
import 'auth_stage.dart' show fieldOf;

const _saved = 'http://music.example.net';

void main() {
  _launchTests();
}

void _launchTests() {
  testWidgets('a saved http address that is refused opens the connect page at '
      'launch, with the address and the reason, and sends nothing', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({'serverUrl': _saved});
    final directory = await tester.runAsync(
      () => Directory.systemTemp.createTemp('osml-refused-'),
    );
    addTearDown(() => directory!.delete(recursive: true));
    final requests = <http.Request>[];
    ApiClient client(String url) => testApiClient(
      url,
      MockClient((request) async {
        requests.add(request);
        return http.Response('{}', 200);
      }),
    );
    final db = testDatabase();

    await tester.pumpWidget(
      FrontendApp(
        db: db,
        audioHandler: AudioServiceBridge(),
        coverArtDirectory: directory!,
        loadSessionUrl: () async => _saved,
        credentialStore: FakeKeychainStore(FakeSecureBackend(), directory),
        loadCredentials: () async => null,
        capabilities: iPhoneDevice,
        testOverrides: [
          apiClientProvider.overrideWithValue(client(_saved)),
          unauthenticatedApiClientProvider.overrideWithValue(client),
          recoveryServiceProvider.overrideWith(NoRecovery.new),
        ],
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AuthPages), findsOneWidget);
    expect(fieldOf(tester, 'Server address').text, _saved);
    expect(find.text(httpsRequiredMessage), findsOneWidget);
    expect(requests, isEmpty);
    await teardownTree(tester);
  });
}
