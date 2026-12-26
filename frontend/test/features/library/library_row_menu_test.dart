import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'library_page_harness.dart';

void main() {
  _rowMenuTests();
}

void _rowMenuTests() {
  for (final (system, always, how) in const [
    (TargetPlatform.android, true, 'always stands there'),
    (TargetPlatform.iOS, true, 'always stands there'),
    (TargetPlatform.macOS, false, 'waits for a pointer'),
  ]) {
    test("the '...' of a row $how on ${system.name}", () async {
      debugDefaultTargetPlatformOverride = system;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final h = await LibraryPageHarness.create();

      expect((await h.open()).alwaysShowsRowMenu, always);
    });
  }
}
