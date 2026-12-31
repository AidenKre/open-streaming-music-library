// What a sign-in sends of the name and the password as they were typed.
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/api/api_client.dart';
import 'package:frontend/services/session_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/session_parts.dart';
import '../helpers/test_container.dart';
import '../helpers/test_database.dart';

void main() {
  test('log in and create account send the username without the white space '
      'around it, and the password as typed', () async {
    SharedPreferences.setMockInitialValues({
      SessionService.serverUrlKey: 'http://s',
    });
    final sent = <String, Object?>{};
    ApiClient client(String url) => testApiClient(
      url,
      MockClient((request) async {
        sent[request.url.path] = jsonDecode(request.body);
        return http.Response('{"detail": "refused"}', 401);
      }),
    );
    final service = testContainer(
      db: testDatabase(),
      overrides: sessionApiOverrides(
        authenticated: client('http://s'),
        unauthenticated: client,
      ),
    ).read(sessionServiceProvider);

    await service.login(' alice ', ' secret 12 ');
    await service.register('\talice ', ' secret 12 ');

    const typed = {'username': 'alice', 'password': ' secret 12 '};
    expect(sent, {'/auth/login': typed, '/auth/register': typed});
  });
}
