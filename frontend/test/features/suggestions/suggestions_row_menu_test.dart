import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'suggestions_harness.dart';

void main() {
  _rowMenuTests();
}

void _rowMenuTests() {
  test("the '...' of a card always stands there on a device that is touched, "
      'and waits for a pointer on a computer', () async {
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    for (final (system, always) in const [
      (TargetPlatform.android, true),
      (TargetPlatform.iOS, true),
      (TargetPlatform.macOS, false),
    ]) {
      debugDefaultTargetPlatformOverride = system;
      final h = await SuggestionsHarness.create();

      expect(h.listen().alwaysShowsRowMenu, always, reason: system.name);
    }
  });
}
