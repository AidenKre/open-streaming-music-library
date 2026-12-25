import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recently_added_harness.dart';

void main() {
  _rowMenuTests();
}

void _rowMenuTests() {
  for (final (system, always, how) in const [
    (TargetPlatform.android, true, 'always stands there'),
    (TargetPlatform.iOS, true, 'always stands there'),
    (TargetPlatform.macOS, false, 'waits for a pointer'),
  ]) {
    test("the '...' of an item $how on ${system.name}", () async {
      debugDefaultTargetPlatformOverride = system;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final h = await RecentlyAddedHarness.create();

      expect((await h.open()).alwaysShowsRowMenu, always);
    });
  }
}
