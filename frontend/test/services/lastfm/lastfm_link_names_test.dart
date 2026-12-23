import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/lastfm_authorization_url.dart';
import 'package:frontend/services/external_browser.dart';
import 'package:frontend/services/lastfm/lastfm_links.dart';

import '../../helpers/fake_external_browser.dart';
import '../../helpers/fake_lastfm_api.dart' show fakeLastfmUrl;

void main() {
  test('a link by name opens its own page', () async {
    final browser = FakeExternalBrowser();
    final container = ProviderContainer.test(
      overrides: [externalBrowserProvider.overrideWithValue(browser)],
    );
    final links = container.read(lastfmLinksProvider);
    final url = LastfmAuthorizationUrl.tryParse(fakeLastfmUrl)!;
    for (final link in [
      const LastfmCreditLink(),
      const LastfmTermsLink(),
      const LastfmPrivacyLink(),
      const LastfmProfileLink('listener_01'),
      LastfmAuthorizationLink(url),
    ]) {
      expect(await links.open(link), isTrue);
    }
    expect(browser.opened.map((u) => u.toString()), [
      'https://www.last.fm/',
      'https://www.last.fm/legal/terms',
      'https://www.last.fm/legal/privacy',
      'https://www.last.fm/user/listener_01',
      fakeLastfmUrl,
    ]);
  });
}
