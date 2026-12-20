// The Last.fm links the app opens. This is the only path by which a URL
// reaches the system browser: the fixed credit, terms and privacy links, the
// profile link built here with the name percent-encoded, and the
// authorization URL only as a value its validator accepted. No ui/ import;
// logs nothing.
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:frontend/models/dto/lastfm_dtos.dart';
import 'package:frontend/models/lastfm_authorization_url.dart';
import 'package:frontend/services/external_browser.dart';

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

class LastfmLinks {
  LastfmLinks(this._browser);

  final ExternalBrowser _browser;

  Future<bool> _open(Uri uri) async {
    try {
      return await _browser.open(uri);
    } on Object {
      return false;
    }
  }

  Future<bool> openCredit() => _open(lastfmCreditUri);

  Future<bool> openTerms() => _open(lastfmTermsUri);

  Future<bool> openPrivacy() => _open(lastfmPrivacyUri);

  /// False, opening nothing, when [accountName] gives no profile link.
  Future<bool> openProfile(String accountName) async {
    final uri = lastfmProfileUri(accountName);
    return uri == null ? false : _open(uri);
  }

  Future<bool> openAuthorization(LastfmAuthorizationUrl url) => _open(url.uri);

  /// Opens [uri] when it is one of the links built here or an accepted
  /// authorization URL; false, opening nothing, for any other address.
  Future<bool> openLink(Uri uri) async =>
      _isLastfmLink(uri) && await _open(uri);

  static bool _isLastfmLink(Uri uri) {
    if ([lastfmCreditUri, lastfmTermsUri, lastfmPrivacyUri].contains(uri)) {
      return true;
    }
    if (LastfmAuthorizationUrl.tryParse(uri.toString()) != null) return true;
    final path = uri.pathSegments;
    return path.length == 2 && uri == lastfmProfileUri(path[1]);
  }
}

final lastfmLinksProvider = Provider<LastfmLinks>(
  (ref) => LastfmLinks(ref.watch(externalBrowserProvider)),
);
