import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/external_browser.dart';
import 'package:frontend/services/external_links.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/fake_external_browser.dart';

final _page = Uri.parse('https://example.com/page');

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

  test('a page opens in the browser, without a session', () async {
    expect(await links.open(_page), isTrue);
    expect(browser.opened, [_page]);
  });

  test('a browser that says no answers false', () async {
    browser.answer = false;
    expect(await links.open(_page), isFalse);
  });

  test('a browser that throws answers false', () async {
    browser.error = StateError('no browser');
    expect(await links.open(_page), isFalse);
  });
}
