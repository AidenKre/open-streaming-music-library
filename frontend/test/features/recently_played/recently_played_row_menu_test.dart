import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'recently_played_harness.dart';

void main() {
  _rowMenuTests();
}

void _rowMenuTests() {
  test("the '...' of a played row always stands there on Android and iOS, and "
      'on macOS waits for a pointer', () async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (system, always) in const [
      (TargetPlatform.android, true),
      (TargetPlatform.iOS, true),
      (TargetPlatform.macOS, false),
    ]) {
      debugDefaultTargetPlatformOverride = system;
      final h = await RecentlyPlayedHarness.create();
      expect(
        (await h.open(overview)).alwaysShowsRowMenu,
        always,
        reason: system.name,
      );
    }
  });
}
