import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/upload_review/upload_review.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/session_controller.dart';

import '../../../helpers/frame_parts.dart';
import '../../../helpers/pump_app.dart';
import '../../../helpers/signed_in_app.dart';
import '../../../helpers/test_database.dart';
import '../../../ui/browse_harness.dart';
import '../../../ui/fake_session_controls.dart';
import 'upload_review_page_stage.dart';

void main() {
  _openingTests();
}

void _openingTests() {
  late Directory directory;
  late BrowseHarness harness;
  setUpAll(() async {
    directory = await Directory.systemTemp.createTemp('upload-review-opening');
  });
  tearDownAll(() => directory.delete(recursive: true));
  setUp(() async {
    harness = await BrowseHarness.create(testDatabase(), directory: directory);
    // Before the database closes.
    addTearDown(harness.dispose);
  });

  testWidgets('the review opens in the tab, and Back leads to the page of the '
      'tab', (tester) async {
    await pumpApp(
      tester,
      signedInAppWith(const Text('tab root')),
      surface: const Size(900, 1600),
      overrides: [
        ...reviewFakes(reviewState()),
        sessionControlsProvider.overrideWithValue(FakeSessionControls()),
      ],
      wrap: (home, overrides) =>
          harness.wrap(home, appInfo: defaultAppInfo(), overrides: overrides),
    );
    await tester.pump();
    askForDestination(tester.element(find.text('tab root')), opened);
    await tester.pumpAndSettle();
    final page = find.byType(UploadReviewPage);
    expect(page, findsOneWidget);
    expect(isAboveFrame(tester, page), isFalse);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(page, findsNothing);
    expect(find.text('tab root'), findsOneWidget);
    await teardownTree(tester);
  });
}
