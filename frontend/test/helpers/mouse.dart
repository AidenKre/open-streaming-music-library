import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// A mouse that has come to [place] on the screen, and hovers there.
Future<TestGesture> mouseAt(WidgetTester tester, Offset place) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: place);
  await mouse.moveTo(place);
  return mouse;
}
