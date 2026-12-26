import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../helpers/album_destination.dart';
import '../../helpers/close_top_page.dart';
import '../../helpers/painted_pixels.dart';
import 'tab_navigators_harness.dart';

/// A page that slides over another one, neither with a ground of its own.
void main() {
  _slideTests();
  _swipeTests();
}

/// Both let what is behind them through, so a place that shows both has a
/// colour of its own.
const _below = ColoredBox(color: Color(0x80FF0000), child: SizedBox.expand());
const _above = ColoredBox(color: Color(0x800000FF), child: SizedBox.expand());

const _step = Duration(milliseconds: 20);

Future<TabsHarness> _showRoot(WidgetTester tester) async {
  final harness = TabsHarness(
    tester,
    roots: const {ShellTab.home: _below},
    pages: {albumDestination(1): _above},
  );
  await harness.show();
  return harness;
}

/// Checks that each pixel across the window shows one of the two pages, but
/// for the one at their edge, and answers whether both are seen.
Future<bool> _showsEachPlaceOnce(WidgetTester tester, String reason) async {
  final pixels = await PaintedPixels.of(tester, find.byType(MaterialApp));
  final width = tester.view.physicalSize.width / tester.view.devicePixelRatio;
  var (both, neither, below, above) = (0, 0, 0, 0);
  for (final (at: _, :color) in pixels.pixelsIn(
    Rect.fromLTWH(0, 200, width, 0.5),
  )) {
    // Each page takes half of the green of the light ground.
    if (color.g < 0.35) {
      both++;
    } else if (color.g > 0.75) {
      neither++;
    } else if (color.r > color.b) {
      below++;
    } else {
      above++;
    }
  }
  expect(both, lessThanOrEqualTo(1), reason: 'both at once, $reason');
  expect(neither, lessThanOrEqualTo(1), reason: 'neither, $reason');
  return below > 0 && above > 0;
}

/// Looks at each step of the motion, until it is over.
Future<void> _expectSlide(WidgetTester tester, String reason) async {
  var seenTogether = 0;
  await tester.pump();
  for (var step = 1; tester.binding.hasScheduledFrame; step++) {
    await tester.pump(_step);
    if (await _showsEachPlaceOnce(tester, '$reason, step $step')) {
      seenTogether++;
    }
  }
  expect(seenTogether, greaterThan(2), reason: reason);
}

void _slideTests() {
  testWidgets(
    'at each moment of a page change every place shows one page only',
    (tester) async {
      final harness = await _showRoot(tester);

      harness.commands.open(albumDestination(1));
      await _expectSlide(tester, 'opening');

      closeTopPage(harness.container);
      await _expectSlide(tester, 'closing');

      harness.commands.open(albumDestination(1));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 200));
      closeTopPage(harness.container);
      await _expectSlide(tester, 'closing while it opens');
    },
    variant: const TargetPlatformVariant({.iOS, .macOS, .android, .linux}),
  );
}

void _swipeTests() {
  testWidgets('while a finger holds a page half way back every place shows '
      'one page only, and so while it goes on after that', (tester) async {
    final harness = await _showRoot(tester);
    harness.commands.open(albumDestination(1));
    await harness.show();

    final finger = await tester.startGesture(const Offset(5, 300));
    for (var step = 1; step <= 5; step++) {
      await finger.moveBy(const Offset(100, 0));
      await tester.pump();
      expect(
        await _showsEachPlaceOnce(tester, 'held at step $step'),
        step > 1 ? isTrue : anything,
      );
    }
    await finger.up();
    await _expectSlide(tester, 'let go');
    expect(harness.state.pages, isEmpty);
  }, variant: TargetPlatformVariant.only(.iOS));
}
