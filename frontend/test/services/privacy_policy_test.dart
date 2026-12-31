import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/privacy_policy.dart';

import '../helpers/test_container.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('the app holds the same policy the repository shows, without a session '
      'or a server', () async {
    final text = await testContainer().read(privacyPolicyProvider.future);

    expect(text, File('assets/PRIVACY.md').readAsStringSync());
  });

  test('the policy says what is kept, for how long, how to delete it and whom '
      'to ask', () async {
    final text = await testContainer().read(privacyPolicyProvider.future);

    for (final said in [
      'The app sends your data only to the server you connect it to.',
      'If someone else runs your server, they decide',
      '**Your account:** your username, and your password in a scrambled form',
      '**Your music:**',
      '**What you play:**',
      '**Your sign-ins:**',
      '**Your uploads:**',
      '**A request log:**',
      'There are no ads and no tracking.',
      'through TestFlight, Apple collects',
      'for as long as your account exists',
      'at most 30 days',
      '**Settings > Delete account**',
      'To withdraw your consent, delete your account.',
      'aidenmusic.app@gmail.com',
    ]) {
      expect(text, contains(said));
    }
  });
}
