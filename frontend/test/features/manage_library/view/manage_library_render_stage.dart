import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../../ui/shell/sample_app_frame.dart';

/// Draws [child], the page of [destination], at both sizes of the approved
/// pages, as `<page>_<name>_<width>w_1x.png`, and has [expectDrawn] look at
/// each. A wide frame marks Settings, and a compact one no tab.
Future<void> drawAboveSettings(
  WidgetTester tester,
  Widget child, {
  required Destination destination,
  required String page,
  required String name,
  required List<Override> overrides,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  child,
  page: page,
  name: name,
  overrides: overrides,
  prepare: (_) async {
    ProviderScope.containerOf(
        tester.element(find.byWidget(child)),
      ).read(navigationCommandsProvider)
      ..open(const OpenSettings(), tab: .library)
      ..open(destination);
    await tester.pump();
  },
  expectDrawn: expectDrawn,
);
