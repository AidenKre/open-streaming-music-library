import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

/// Mounts [home] under one `ProviderScope` and `MaterialApp`, or, when [wrap]
/// is given, under the tree it builds (for example `BrowseHarness.wrap`).
/// [wrap] receives [home] and [overrides] and returns the whole tree; it must
/// not change which providers are overridden.
///
/// With [surface] the view gets that size at a pixel ratio of 1 and is put
/// back when the test ends. [scaffold] puts [home] in a `Scaffold`'s body.
/// Only the first frame is pumped; a test that needs more pumps itself.
Future<void> pumpApp(
  WidgetTester tester,
  Widget home, {
  List<Override> overrides = const [],
  bool scaffold = false,
  Size? surface,
  Widget Function(Widget home, List<Override> overrides)? wrap,
}) async {
  if (surface != null) {
    tester.view.physicalSize = surface;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }
  final page = scaffold ? Scaffold(body: home) : home;
  await tester.pumpWidget(
    wrap != null
        ? wrap(page, overrides)
        : ProviderScope(
            overrides: overrides,
            child: MaterialApp(home: page),
          ),
  );
}

/// Unmounting a page cancels a drift stream subscription, which schedules a
/// zero-duration timer; flush it inside the test body so the binding's
/// pending-timer invariant passes.
Future<void> teardownTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await tester.pump(const Duration(milliseconds: 1));
}
