import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/downloads/downloads.dart';
import 'package:frontend/features/downloads/downloads_viewmodel.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';

import '../../../ui/shell/sample_app_frame.dart';
import 'downloads_page_stage.dart';

/// Draws the page in [state] at both sizes of the approved pages, as
/// `downloads_<name>_<width>w_1x.png`, and has [expectDrawn] look at each
/// once [prepare] is done.
Future<void> drawDownloads(
  WidgetTester tester,
  DownloadsState state, {
  required String name,
  Future<void> Function()? prepare,
  required void Function(Size window) expectDrawn,
}) => drawInSampleFrame(
  tester,
  const DownloadsPage(),
  page: 'downloads',
  name: name,
  overrides: downloadsFakes(state),
  isOffline: state.isOffline,
  covers: const {0, 1, 4},
  prepare: (_) async {
    _openFromSettings(tester);
    await tester.pump();
    await prepare?.call();
  },
  expectDrawn: expectDrawn,
);

/// Has the navigation say that the page is open above Settings, on the tab that
/// the frame shows. A wide frame marks Settings then, and a compact one no tab.
void _openFromSettings(WidgetTester tester) {
  ProviderScope.containerOf(
      tester.element(find.byType(DownloadsPage)),
    ).read(navigationCommandsProvider)
    ..open(const OpenSettings(), tab: .library)
    ..open(const OpenDownloads());
}
