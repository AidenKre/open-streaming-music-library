import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../ui/design/covered_page_sample.dart' show openOverSample;
import '../../../ui/design/panel_stage.dart';
import 'deletion_review_samples.dart';
import 'deletion_review_stage.dart';

void main() {
  _dismissedTests();
  _endedTests();
}

final _ready = reviewSamples['several_right']!;
final _sending = reviewSamples['sending']!;

/// Beside the sheet, over the page of a compact window.
const _outside = Offset(4, 20);

final _cancels = {
  ...cancels,
  'the scrim': (WidgetTester tester) => tester.tapAt(_outside),
};

void _dismissedTests() {
  for (final MapEntry(key: name, value: cancel) in _cancels.entries) {
    testWidgets('$name closes the review and cancels it once, and does nothing '
        'while it is sent', (tester) async {
      final stage = DeletionReviewStage(tester, _sending);
      await stage.open();
      // A screen reader is not offered to close what cannot be closed.
      if (name != 'a screen reader') await cancel(tester);
      await tester.pumpAndSettle();
      expect(stage.isShown, isTrue);
      expect(stage.commands.calls, isEmpty);

      stage.state = _ready;
      await tester.pumpAndSettle();
      await cancel(tester);
      await tester.pumpAndSettle();
      expect(stage.isShown, isFalse);
      expect(stage.commands.calls, ['cancel']);
    });
  }
}

void _endedTests() {
  testWidgets('the review closes when the deletion was handed over, below '
      'another panel too', (tester) async {
    final stage = DeletionReviewStage(tester, _sending);
    await stage.open();
    await openOverSample(
      tester,
      place: .centred,
      builder: (_) => const Text('A question'),
    );

    stage.state = reviewState(isOpen: false, tracks: approvedTracks);
    await tester.pumpAndSettle();
    expect(stage.isShown, isFalse);
    expect(find.text('A question'), findsOneWidget);
    expect(stage.commands.calls, isEmpty);
  });

  testWidgets('a review that is over from the start opens nothing', (
    tester,
  ) async {
    final stage = DeletionReviewStage(
      tester,
      reviewState(isOpen: false, tracks: const []),
    );
    await stage.open();
    expect(stage.isShown, isFalse);
  });
}
