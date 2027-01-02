import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// A mouse that has come to [place] on the screen, and hovers there.
Future<TestGesture> mouseAt(WidgetTester tester, Offset place) async {
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: place);
  await mouse.moveTo(place);
  return mouse;
}

/// Puts a mouse over [part] until the end of the test.
Future<void> hoverOver(WidgetTester tester, Finder part) async {
  final mouse = await mouseAt(tester, tester.getCenter(part));
  addTearDown(mouse.removePointer);
  await tester.pump();
}

/// Turns the wheel of a mouse at [place], to scroll down by [by] pixels.
Future<void> turnWheel(
  WidgetTester tester,
  Offset place, {
  required double by,
}) {
  final wheel = TestPointer(90, PointerDeviceKind.mouse)..hover(place);
  return tester.sendEventToBinding(wheel.scroll(Offset(0, by)));
}

/// Moves two fingers up a trackpad, to scroll down by [by] pixels what is at
/// [place].
Future<void> swipeTrackpad(
  WidgetTester tester,
  Offset place, {
  required double by,
}) async {
  final fingers = await tester.createGesture(kind: PointerDeviceKind.trackpad);
  await fingers.panZoomStart(place);
  await fingers.panZoomUpdate(place, pan: Offset(0, -by));
  await fingers.panZoomEnd();
}

/// Presses and lifts the right button of a mouse at [place].
Future<void> rightClickAt(WidgetTester tester, Offset place) async {
  final mouse = await tester.startGesture(
    place,
    buttons: kSecondaryButton,
    kind: PointerDeviceKind.mouse,
  );
  await mouse.up();
  await mouse.removePointer();
  await tester.pump();
}
