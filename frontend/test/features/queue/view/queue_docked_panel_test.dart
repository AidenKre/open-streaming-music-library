import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/queue/queue.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';

import '../../../ui/design/buttons.dart' show buttonNamed;
import 'queue_stage.dart';

void main() {
  _headTests();
}

void _headTests() {
  testWidgets('the head of the docked panel stays while its rows scroll, and '
      'the row of the place stands right below it', (tester) async {
    final stage = QueueStage(
      tester,
      queueWith(played: 30, source: 60, place: const QueuePlace(20, 12)),
      placement: .docked,
    );
    await stage.show(window: wideWindow);
    final hide = tester.getRect(buttonNamed('Hide'));
    final headEnd =
        tester.getTopLeft(find.byType(QueueDockedPanel)).dy + _headHeight;
    expect(stage.topOf('Song 20'), closeTo(headEnd - 12, 0.1));

    stage.scroll.jumpTo(stage.scroll.pixels + 500);
    await tester.pump();
    expect(tester.getRect(buttonNamed('Hide')), hide);
    expect(find.text('62 tracks  ·  28 min').hitTestable(), findsOneWidget);
    final (:entryId, :offset, lastEntryId: _) = stage.commands.reports.last;
    expect(entryId, _entryAfterScroll);
    expect(offset, closeTo(_offsetAfterScroll, 0.1));

    await tester.tap(buttonNamed('Hide'));
    expect(stage.commands.calls, ['toggle docked']);

    stage.scroll.jumpTo(0);
    await tester.pump();
    expect(find.text('62 tracks  ·  28 min'), findsOneWidget);
  });
}

const _headHeight = 93.0;

/// Rows 20 to 29 take 440 of the 512 pixels; the current one, the 30th, has a
/// block of its own that is higher.
final _entryAfterScroll = entryAt(30);
const _offsetAfterScroll = 72.0;
