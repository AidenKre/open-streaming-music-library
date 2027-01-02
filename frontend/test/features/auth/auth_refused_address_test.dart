// The https rule seen from the view model, over the real session on a platform
// that requires it: a refused address reaches the transport zero times.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/auth/auth_viewmodel.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'auth_harness.dart';

const _sentence =
    'Use an https:// address. http:// works only for a server on this '
    'computer.';
const _refused = 'http://music.example.com';

void main() {
  test('a typed address that is refused keeps its text', () async {
    storedPreferences();
    final (container, requests) = await realSession();
    await container.read(authCommandsProvider).connect(_refused);
    expect(
      container.read(authStateProvider),
      AuthConnect(knownServers: const [], address: _refused, error: _sentence),
    );
    expect(requests, isEmpty);
  });

  test('a saved address that is refused at launch gives the same', () async {
    storedPreferences({'serverUrl': _refused});
    final (container, requests) = await realSession();
    expect(
      container.read(authStateProvider),
      AuthConnect(knownServers: const [], address: _refused, error: _sentence),
    );
    expect(requests, isEmpty);
  });

  test('a saved address that is refused at sign-in sends nothing', () async {
    storedPreferences({'serverUrl': 'https://music.example.com'});
    final (container, requests) = await realSession();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('serverUrl', _refused);
    await container.read(authCommandsProvider).signIn('sam', 'secret-pw');
    expect(
      container.read(authStateProvider),
      isSignIn(error: _sentence, username: 'sam'),
    );
    expect(requests, isEmpty);
  });
}
