import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/models/app/navigation.dart';
import 'package:frontend/models/ui/track_ui.dart';
import 'package:frontend/services/app_info_service.dart';
import 'package:frontend/ui/get_info_page.dart';
import 'package:frontend/ui/navigation/ask_for_destination.dart';
import 'package:frontend/ui/preview_controller.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/uploads/upload_review_controller.dart';

import '../../helpers/fake_preview_engine.dart';
import '../../helpers/frame_parts.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';
import '../fake_upload_review_controls.dart';

late Directory _directory;
late BrowseHarness _harness;
late FakeUploadReviewControls _review;

const _track = TrackUI(
  uuidId: 't-1',
  createdAt: 0,
  lastUpdated: 0,
  title: 'Imported song',
  artist: 'Artist',
  duration: 120,
  bitrateKbps: 320,
  sampleRateHz: 44100,
  channels: 2,
  hasAlbumArt: false,
);

/// Which page the upload review opens, and what is left of the review.
void main() {
  setUpAll(() async {
    _directory = await Directory.systemTemp.createTemp('upload-review-opening');
  });
  tearDownAll(() => _directory.delete(recursive: true));
  setUp(() async {
    _harness = await BrowseHarness.create(
      testDatabase(),
      directory: _directory,
    );
    addTearDown(_harness.dispose);
    _review = FakeUploadReviewControls();
  });
  _viewTrackTests();
}

/// Shows an empty tab, and gives the context of its page.
Future<BuildContext> _showTab(WidgetTester tester) async {
  await pumpApp(
    tester,
    signedInAppWith(const Text('tab root')),
    surface: const Size(900, 1600),
    overrides: [
      uploadReviewControllerFactoryProvider.overrideWithValue(() => _review),
      previewControlsProvider.overrideWithValue(RecordingPreviewControls()),
      sessionControlsProvider.overrideWithValue(FakeSessionControls()),
    ],
    wrap: (home, overrides) =>
        _harness.wrap(home, appInfo: defaultAppInfo(), overrides: overrides),
  );
  await tester.pump();
  return tester.element(find.text('tab root'));
}

void _viewTrackTests() {
  testWidgets('View track opens on top of the review, on no tab, and Back '
      'returns to the typed tags', (tester) async {
    final tab = await _showTab(tester);
    askForDestination(tab, OpenUploadReview(batchUuid: 'b-1', startAt: 'b'));
    _review
      ..show(fakeReviewView('b'), detected: {'title': 'Detected'})
      ..lastImported = const ReviewImported('a.flac', _track)
      ..changed();
    await tester.pumpAndSettle();
    final title = find.descendant(
      of: find.byKey(const ValueKey('field_title')),
      matching: find.byType(EditableText),
    );
    await tester.enterText(title, 'Typed');

    await tester.tap(find.text('View track'));
    await tester.pumpAndSettle();
    final info = find.byType(GetInfoPage);
    expect(tester.widget<GetInfoPage>(info).track.uuidId, 't-1');
    expect(isAboveFrame(tester, info), isTrue);
    expect(
      ProviderScope.containerOf(tab).read(navigationProvider).pages,
      isEmpty,
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(info, findsNothing);
    expect(tester.widget<EditableText>(title).controller.text, 'Typed');
    await teardownTree(tester);
  });
}
