/// Every page the app opens outside itself goes through here. Model code:
/// nothing from `ui/`, and nothing that needs a signed-in session.
library;

import 'package:frontend/services/external_browser.dart';
import 'package:riverpod/riverpod.dart';

class ExternalLinks {
  ExternalLinks(this._browser);

  final ExternalBrowser _browser;

  /// True when the platform says [uri] opened. Never throws.
  Future<bool> open(Uri uri) async {
    try {
      return await _browser.open(uri);
    } on Object {
      return false;
    }
  }
}

final externalLinksProvider = Provider<ExternalLinks>(
  (ref) => ExternalLinks(ref.watch(externalBrowserProvider)),
);
