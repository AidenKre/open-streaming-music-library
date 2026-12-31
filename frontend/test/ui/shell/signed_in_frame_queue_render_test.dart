import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/player/player.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/scenarios/fakes/sample_library.dart';
import 'package:frontend/ui/design/osml_theme.dart';
import 'package:frontend/ui/home/home_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../features/queue/view/queue_stage.dart';
import '../../features/queue/view/sample_queue.dart';
import '../../helpers/pump_app.dart';
import '../../helpers/render_capture.dart';
import '../../helpers/signed_in_app.dart';
import '../../helpers/test_offline.dart';
import '../common/cover_stage.dart';
import '../design/buttons.dart' show buttonNamed;
import 'signed_in_stage.dart';

late SignedInStage _stage;

/// Home in the signed-in frame after a press on Queue, with the queue of the
/// approved pages.
void main() {
  _stage = SignedInStage();
  _renderTests();
}

void _renderTests() {
  testWidgets('Queue docks the queue beside a narrower Home', (tester) async {
    SharedPreferences.setMockInitialValues({'settings.theme': 'dark'});
    final covers = await approvedCovers(tester, coversOfQueue(sampleQueue));
    await captureRenders(
      tester,
      page: 'signed_in_frame',
      state: 'home_queue_docked',
      widths: [desktopWindow.width],
      height: desktopWindow.height,
      builder: (_) => _stage.app(
        home: CoverScope(
          covers: covers,
          offline: TestOffline(false),
          style: .asciiFullColor,
          child: signedInApp(
            markLettering: 'aiden music',
            markLabel: 'Aiden Music',
          ),
        ),
        overrides: QueueStage(
          tester,
          sampleQueue,
          placement: .docked,
        ).stateOverrides,
      ),
      beforeCapture: (tester) async {
        await tester.pumpAndSettle();
        _stage.harness.audio.showPlaying(sampleLibrary.playing, following: 7);
        await drawMotion(tester);
        await tester.tap(buttonNamed('Queue 7'));
        await drawMotion(tester);
        await untilEveryPicture(tester);

        expect(tester.takeException(), isNull);
        expect(
          tester.getRect(find.byType(QueueDockedPanel)).left,
          tester.getRect(find.byType(HomePage)).right,
        );
        expect(tester.getSize(find.byType(HomePage)).width, 866);
        expect(rowOf('Glass Harbour').hitTestable(), findsOneWidget);
        _expectReadableTitleInBar(tester);
      },
    );
    await teardownTree(tester);
  });
}

/// Its ink is that of the theme, not the one of the old pages.
void _expectReadableTitleInBar(WidgetTester tester) {
  final title = find.descendant(
    of: find.byType(PlayerBarSection),
    matching: find.text('Night Drive'),
  );
  expect(
    tester.widget<Text>(title).style!.color,
    tester.element(title).osml.color(.text),
  );
}
