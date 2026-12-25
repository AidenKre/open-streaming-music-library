import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/playback/preview_player.dart';
import 'package:frontend/ui/preview_controller.dart';
import 'package:frontend/ui/uploads/upload_review_controller.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';

import '../../helpers/fake_preview_engine.dart';
import '../../helpers/preview_harness.dart';
import '../../helpers/pump_app.dart';
import '../fake_upload_review_controls.dart';

void main() {
  testWidgets('the page is built again for a new status, not a new position', (
    tester,
  ) async {
    final fake = FakeUploadReviewControls()..show(fakeReviewView('a'));
    final player = SettablePreviewPlayer();
    await pumpApp(
      tester,
      const UploadReviewPage(batchUuid: 'b-1', startAt: 'a'),
      surface: const Size(900, 1600),
      overrides: [
        uploadReviewControllerFactoryProvider.overrideWithValue(() => fake),
        previewControlsProvider.overrideWithValue(RecordingPreviewControls()),
        previewPlayerProvider.overrideWith(() => player),
      ],
    );
    // The page makes a new one each time it is built.
    Widget built() => tester.widget(find.byType(Scaffold));
    const source = StagedUploadPreview('a');

    player.show(source, PreviewStatus.playing, position: Duration.zero);
    await tester.pump();
    expect(find.text('Pause preview'), findsOneWidget);
    final whilePlaying = built();

    player.show(
      source,
      PreviewStatus.playing,
      position: const Duration(seconds: 1),
    );
    await tester.pump();
    expect(built(), same(whilePlaying));

    player.show(source, PreviewStatus.paused);
    await tester.pump();
    expect(find.text('Play preview'), findsOneWidget);
    await teardownTree(tester);
  });
}
