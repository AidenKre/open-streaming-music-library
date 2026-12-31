// The Last.fm links the app opens: the fixed credit, terms and privacy links,
// the profile link built here with the name percent-encoded, and the
// authorization URL only as a value its validator accepted. No ui/ import;
// logs nothing.
import 'package:frontend/models/app/destination_payloads.dart';
import 'package:frontend/models/dto/lastfm_dtos.dart';
import 'package:frontend/models/lastfm_authorization_url.dart';
import 'package:frontend/services/external_links.dart';
import 'package:riverpod/riverpod.dart';

/// "Scrobbling powered by Last.fm" links here.
final Uri lastfmCreditUri = Uri.parse('https://www.last.fm/');

/// Last.fm's terms of use.
final Uri lastfmTermsUri = Uri.parse('https://www.last.fm/legal/terms');

/// Last.fm's privacy policy.
final Uri lastfmPrivacyUri = Uri.parse('https://www.last.fm/legal/privacy');

/// `https://www.last.fm/user/<name>` with the name percent-encoded; null
/// when the name is not a plausible account name (which `.` and `..` are
/// not).
Uri? lastfmProfileUri(String accountName) {
  if (plausibleLastfmAccountName(accountName) == null) return null;
  return Uri.parse(
    'https://www.last.fm/user/${Uri.encodeComponent(accountName)}',
  );
}

/// What is said of a link that [LastfmLinks] could not open.
const lastfmLinkNotOpenedText = "Couldn't open your browser.";

class LastfmLinks {
  LastfmLinks(this._links);

  final ExternalLinks _links;

  Future<bool> openCredit() => _links.open(lastfmCreditUri);

  Future<bool> openTerms() => _links.open(lastfmTermsUri);

  Future<bool> openPrivacy() => _links.open(lastfmPrivacyUri);

  /// False, opening nothing, when [accountName] gives no profile link.
  Future<bool> openProfile(String accountName) async {
    final uri = lastfmProfileUri(accountName);
    return uri == null ? false : _links.open(uri);
  }

  Future<bool> openAuthorization(LastfmAuthorizationUrl url) =>
      _links.open(url.uri);

  /// Opens the page [link] names; false when none opened.
  Future<bool> open(LastfmLink link) => switch (link) {
    LastfmCreditLink() => openCredit(),
    LastfmTermsLink() => openTerms(),
    LastfmPrivacyLink() => openPrivacy(),
    LastfmProfileLink(:final accountName) => openProfile(accountName),
    LastfmAuthorizationLink(:final url) => openAuthorization(url),
  };
}

final lastfmLinksProvider = Provider<LastfmLinks>(
  (ref) => LastfmLinks(ref.watch(externalLinksProvider)),
);
