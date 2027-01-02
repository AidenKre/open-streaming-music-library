import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/queue/queue_viewmodel.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/ui/artist_ui.dart';
import 'package:frontend/models/ui/queue_origin.dart';
import 'package:frontend/ui/common/page_state.dart';

import '../../../ui/design/buttons.dart' show buttonNamed;
import 'queue_stage.dart';

void main() {
  _emptyTests();
  _failureTests();
  _waitingTests();
}

const _failed = ErrorStatus(message: queueLoadFailedMessage, canRetry: true);
const _pageFailed = ErrorStatus(
  message: queueRowsFailedMessage,
  canRetry: true,
);

void _emptyTests() {
  for (final placement in QueuePlacement.values) {
    testWidgets('without a row the ${placement.name} says that nothing is '
        'queued, and under it what to do', (tester) async {
      await QueueStage(
        tester,
        noRows(const EmptyStatus()),
        placement: placement,
      ).show();
      expect(
        find.text('Nothing queued.\nPlay or queue music and it shows here.'),
        findsOneWidget,
      );
      expect(find.textContaining('No music yet'), findsNothing);
      expect(find.textContaining('tracks'), findsNothing);
      expect(buttonNamed('Clear'), findsNothing);
    });
  }
}

void _failureTests() {
  testWidgets('a queue that could not be read says so and can be read again', (
    tester,
  ) async {
    final stage = QueueStage(tester, noRows(_failed));
    await stage.show();
    expect(find.textContaining('load the queue'), findsWidgets);
    await tester.tap(buttonNamed('Try again'));
    expect(stage.commands.calls, ['retry']);
  });

  testWidgets('rows that may be out of date stay under the words of the '
      'failure', (tester) async {
    final stage = QueueStage(tester, queueWith(status: _failed));
    await stage.show();
    expect(rowOf('Song 1'), findsOneWidget);
    expect(find.text(queueLoadFailedMessage), findsOneWidget);
    await tester.tap(buttonNamed('Try again'));
    expect(stage.commands.calls, ['retry']);
  });

  for (final isBefore in [true, false]) {
    testWidgets('a page of rows ${isBefore ? 'before' : 'after'} the others '
        'that could not be read says so there and can be read again', (
      tester,
    ) async {
      final stage = QueueStage(
        tester,
        queueWith(
          played: 1,
          place: const QueuePlace(0, -60),
          beforeStatus: isBefore ? _pageFailed : const ReadyStatus(),
          afterStatus: isBefore ? const ReadyStatus() : _pageFailed,
        ),
      );
      await stage.show();
      final words = tester.getTopLeft(find.text(queueRowsFailedMessage)).dy;
      expect(words < stage.topOf('Song 0'), isBefore);
      expect(words > stage.topOf('Song 6'), !isBefore);
      await tester.tap(buttonNamed('Try again'));
      expect(stage.commands.calls, ['retry']);
    });
  }

  testWidgets('more rows on their way are announced after the last one', (
    tester,
  ) async {
    final stage = QueueStage(
      tester,
      queueWith(afterStatus: const LoadingStatus()),
    );
    await stage.show();
    expect(
      tester.getTopLeft(find.text('Loading more…')).dy,
      greaterThan(stage.topOf('Song 5')),
    );
    expect(find.byType(ListEnd), findsWidgets);
  });
}

void _waitingTests() {
  for (final (origin, words) in [
    (const LibraryOrigin(), 'Your queue is waiting.'),
    (
      const ArtistOrigin(ArtistUI(id: 4, name: 'Ann')),
      'Your queue from Ann is waiting.',
    ),
  ]) {
    testWidgets('a queue from ${origin.name} that waits for the network is '
        'named, and nothing says to play another', (tester) async {
      await QueueStage(
        tester,
        queueOf(const [], status: const EmptyStatus(), waitingFrom: origin),
      ).show();
      expect(
        find.text('$words\nIt shows here when you are back online.'),
        findsOneWidget,
      );
      expect(find.textContaining('Play or queue'), findsNothing);
      expect(find.textContaining('Nothing queued'), findsNothing);
    });
  }
}
