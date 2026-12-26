import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/features/manage_library/deletions_viewmodel.dart';
import 'package:frontend/features/manage_library/manage_library.dart';
import 'package:frontend/models/app/load_status.dart';
import 'package:frontend/models/deletion_history_text.dart';
import 'package:frontend/ui/common/job_row.dart';

import '../../../helpers/app_fonts.dart';
import '../../../helpers/typed_parts.dart';
import '../../../ui/design/buttons.dart' show buttonNamed;
import 'deletions_page_stage.dart';

void main() {
  setUpAll(loadAppFonts);

  _rowTests();
  _detailsTests();
  _endTests();
}

const _widths = [390.0, 1280.0];

/// The row of a deletion whose title begins with [status].
Finder _row(String status) => find.byWidgetPredicate(
  (part) => part is JobRow && part.title.startsWith(status),
  description: 'the row "$status"',
);

Finder _buttonIn(Finder row, String label) =>
    find.descendant(of: row, matching: buttonNamed(label));

void _rowTests() => group('a deletion', () {
  testWidgets('says its state, tracks, reason and time, and leaves out what is '
      'not known', (tester) async {
    await showDeletions(
      tester,
      deletionsState(
        unfinished: [
          runningDeletion,
          refusedDeletion,
          deletionRow(
            'bare',
            status: 'Sending to the server',
            isUnderWay: true,
          ),
        ],
        receipts: approvedReceipts.take(2).toList(),
      ),
      names: const {'r5': 'Paper Kite, Tin Mirror, Cold Porch'},
      width: 1280,
    );
    final rows = tester.widgetList<JobRow>(find.byType(JobRow));
    expect(
      [
        for (final row in rows)
          (row.title, row.details.join(' | '), row.status),
      ],
      [
        (
          'Deleting  ·  3 tracks',
          'Salt Line, Velvet Notes, Hollow Road',
          JobStatus.running,
        ),
        (
          'The server refused the request  ·  1 track',
          'Salt Line | A track in this request is already being deleted. '
              'Nothing was deleted. | 2 Dec 2026, 6:20 PM',
          JobStatus.incomplete,
        ),
        ('Sending to the server', '', JobStatus.running),
        (
          'Deleted  ·  3 tracks',
          'Paper Kite, Tin Mirror, Cold Porch | 2 Dec 2026, 5:12 PM',
          JobStatus.done,
        ),
        (
          'Some tracks were not deleted  ·  2 tracks',
          '1 Dec 2026, 9:40 PM',
          JobStatus.incomplete,
        ),
      ],
    );
    expect(find.text('2 running  ·  2 receipts'), findsOneWidget);
    // One that went wrong has Dismiss only where the state offers it.
    expect(_buttonIn(_row('The server refused'), 'Dismiss'), findsOneWidget);
    expect(_buttonIn(_row('Some tracks'), 'Dismiss'), findsNothing);
  });

  testWidgets('of 100 tracks has a low closed row on a phone', (tester) async {
    await showDeletions(
      tester,
      deletionsState(
        unfinished: [
          deletionRow(
            'many',
            count: '100 tracks',
            names: trackNamesText([
              for (var i = 1; i <= 100; i++) 'Marble Stairs $i',
            ]),
          ),
        ],
      ),
      width: 390,
    );
    expect(tester.getSize(find.byType(JobRow)).height, lessThan(150));
  });

  testWidgets('that is over and not among the receipts yet is done, and is not '
      'counted as running', (tester) async {
    await showDeletions(
      tester,
      deletionsState(unfinished: [runningDeletion, deletionRow('over')]),
      width: 390,
    );
    expect(tester.widget<JobRow>(_row('Deleting')).status, JobStatus.running);
    expect(tester.widget<JobRow>(_row('Deleted')).status, JobStatus.done);
    expect(find.text('1 running'), findsOneWidget);
  });

  testWidgets('that went wrong can be dismissed, by its own id', (
    tester,
  ) async {
    final commands = await showDeletions(
      tester,
      deletionsState(unfinished: [unknownDeletion, runningDeletion]),
      width: 390,
    );
    expect(_buttonIn(_row('Deleting'), 'Dismiss'), findsNothing);
    await tester.tap(_buttonIn(_row('Status unknown'), 'Dismiss'));
    expect(commands.calls, ['dismiss unknown']);
    // Nothing runs that is not under way, and there is no receipt to count.
    expect(find.text('1 running'), findsOneWidget);
  });
});

void _detailsTests() => group('Details', () {
  for (final width in _widths) {
    testWidgets('open a deletion of the first part and a receipt each in its '
        'own way, and close either, at $width', (tester) async {
      final closed = await showDeletions(
        tester,
        approvedDeletions,
        width: width,
      );
      await tester.tap(_buttonIn(_row('Deleting'), 'Details'));
      await tester.tap(_buttonIn(_row('Some tracks'), 'Details'));
      expect(closed.calls, ['open unfinished run', 'open receipt r4']);

      final opened = await showDeletions(
        tester,
        deletionsState(
          unfinished: [openedRow(runningDeletion, mixedDetails)],
          receipts: [openedRow(approvedReceipts[1], mixedDetails)],
        ),
        width: width,
      );
      expect(buttonNamed('Details'), findsNothing);
      await tester.tap(_buttonIn(_row('Deleting'), 'Hide'));
      await tester.tap(_buttonIn(_row('Some tracks'), 'Hide'));
      expect(opened.calls, ['close run', 'close r4']);
    });
  }

  testWidgets('list each track with what became of it', (tester) async {
    await showDeletions(
      tester,
      deletionsState(receipts: [openedRow(approvedReceipts[1], mixedDetails)]),
      width: 390,
    );
    final spoken = spokenLabels(tester);
    expect(
      spoken,
      containsAllInOrder([
        'Amber Moon, Mira Velde, Deleted',
        "Distant Road, Oda Brink, Not deleted: the server couldn't move the "
            'file, so nothing was removed',
      ]),
    );
  });

  testWidgets('leave out what is not known of a track, and never show its id', (
    tester,
  ) async {
    await showDeletions(
      tester,
      deletionsState(
        unfinished: [
          openedRow(
            runningDeletion,
            DeletionDetails(
              status: const ReadyStatus(),
              tracks: const [
                DeletionTrack(
                  id: 'id-1',
                  title: 'Unknown track',
                  artist: null,
                  outcomeText: null,
                  wasNotDeleted: false,
                ),
                DeletionTrack(
                  id: 'id-2',
                  title: null,
                  artist: null,
                  outcomeText: 'Waiting to be deleted',
                  wasNotDeleted: false,
                ),
              ],
            ),
          ),
        ],
      ),
      width: 1280,
    );
    final spoken = spokenLabels(tester);
    expect(spoken, contains('Unknown track'));
    expect(spoken, contains('Waiting to be deleted'));
    expect(find.textContaining('id-'), findsNothing);
    expect(find.textContaining('null'), findsNothing);
  });

  testWidgets('that could not be read say so in their row, and are read again '
      'where that can help', (tester) async {
    for (final canRetry in [true, false]) {
      final commands = await showDeletions(
        tester,
        deletionsState(
          receipts: [
            approvedReceipts.first,
            openedRow(
              approvedReceipts[1],
              DeletionDetails(
                status: ErrorStatus(message: 'It broke.', canRetry: canRetry),
              ),
            ),
          ],
        ),
        width: 390,
      );
      expect(find.text('It broke.'), findsOneWidget);
      final again = buttonNamed('Try again');
      expect(again, findsExactly(canRetry ? 1 : 0));
      if (canRetry) await tester.tap(again);
      expect(commands.calls, [if (canRetry) 'try r4 again']);
    }
  });
});

void _endTests() => group('the receipts', () {
  testWidgets('go on with Load more only while there are more and none are '
      'being read', (tester) async {
    Future<List<String>> show({
      required bool hasMore,
      LoadStatus more = const ReadyStatus(),
    }) async => (await showDeletions(
      tester,
      deletionsState(
        receipts: approvedReceipts,
        hasMore: hasMore,
        moreStatus: more,
      ),
      width: 1280,
    )).calls;
    final loadMore = buttonNamed('Load more');

    final calls = await show(hasMore: true);
    await tester.tap(loadMore);
    expect(calls, ['load more']);

    await show(hasMore: false);
    expect(loadMore, findsNothing);
    await show(hasMore: true, more: const LoadingStatus());
    expect(loadMore, findsNothing);
    expect(find.text('Loading more…'), findsOneWidget);

    final failed = await show(
      hasMore: true,
      more: const ErrorStatus(message: 'It broke.', canRetry: true),
    );
    expect(loadMore, findsNothing);
    await tester.tap(buttonNamed('Try again'));
    expect(failed, ['try again']);
  });

  testWidgets('have their names read only once they come near the screen', (
    tester,
  ) async {
    final asked = <String>[];
    await showDeletions(
      tester,
      deletionsState(
        receipts: [
          for (var i = 0; i < 80; i++) deletionRow('r$i', count: '1 track'),
        ],
      ),
      width: 390,
      height: 844,
      names: const {},
      asked: asked,
    );
    expect(asked, contains('r0'));
    expect(asked, isNot(contains('r60')));

    await tester.fling(
      find.byType(DeletionsPage),
      const Offset(0, -9000),
      9000,
    );
    await tester.pumpAndSettle();
    expect(asked, contains('r60'));
  });

  testWidgets('that could not be read at all are read again', (tester) async {
    final commands = await showDeletions(
      tester,
      deletionsState(
        status: const ErrorStatus(message: 'It broke.', canRetry: true),
      ),
      width: 390,
    );
    expect(find.byType(JobRow), findsNothing);
    await tester.tap(buttonNamed('Try again'));
    expect(commands.calls, ['try again']);
  });
});
