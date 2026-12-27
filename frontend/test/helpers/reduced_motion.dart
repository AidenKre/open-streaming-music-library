import 'package:flutter_test/flutter_test.dart';

/// Turns on the device's own setting to reduce motion until the test ends, for
/// a test that waits until nothing moves any more: a long title or a place that
/// is loading moves without end otherwise.
void reduceMotion(WidgetTester tester) {
  final system = tester.platformDispatcher;
  addTearDown(system.clearAccessibilityFeaturesTestValue);
  system.accessibilityFeaturesTestValue = const FakeAccessibilityFeatures(
    reduceMotion: true,
  );
}
