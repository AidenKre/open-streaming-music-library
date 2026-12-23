import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/external_browser.dart';
import 'package:frontend/services/external_links.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/fake_external_browser.dart';

const _policy =
    'https://github.com/AidenKre/open-streaming-music-library/blob/main/'
    'PRIVACY.md';

void main() {
  late FakeExternalBrowser browser;
  late ExternalLinks links;

  // Only the browser is faked: there is no server, sign-in or database here.
  setUp(() {
    browser = FakeExternalBrowser();
    final container = ProviderContainer(
      overrides: [externalBrowserProvider.overrideWithValue(browser)],
    );
    addTearDown(container.dispose);
    links = container.read(externalLinksProvider);
  });

  test('the policy is PRIVACY.md on the default branch', () {
    expect(privacyPolicyUri.toString(), _policy);
  });

  test('the policy opens without a session, giving nothing to show', () async {
    expect(await links.openPrivacyPolicy(), isNull);
    expect(browser.opened.map((u) => u.toString()), [_policy]);
  });

  test('a browser that says no gives the address back', () async {
    browser.answer = false;
    expect((await links.openPrivacyPolicy()).toString(), _policy);
  });

  test('a browser that throws gives the address back', () async {
    browser.error = StateError('no browser');
    expect((await links.openPrivacyPolicy()).toString(), _policy);
  });
}
