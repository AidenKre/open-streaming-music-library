// The Uploads page renders only what `UploadsControls` says (counts, per-item
// bytes, progress, status and error) and forwards every input to it.
import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/database/database.dart';
import 'package:frontend/models/server_blocked_reason.dart';
import 'package:frontend/models/upload_filter.dart';
import 'package:frontend/repositories/server_binding_repository.dart';
import 'package:frontend/services/uploads/upload_folder_walk.dart'
    show FolderWalkResult;
import 'package:frontend/services/uploads/upload_intent_store.dart'
    show UploadIntentRecord, UploadIntentStore;
import 'package:frontend/services/uploads/upload_manager.dart';
import 'package:frontend/services/uploads/upload_zip_children.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';
import 'package:frontend/services/uploads/uploads_overview_provider.dart';
import 'package:frontend/ui/session_controller.dart';
import 'package:frontend/ui/uploads/upload_review_controller.dart';
import 'package:frontend/ui/uploads/upload_review_page.dart';
import 'package:frontend/ui/uploads/uploads_controller.dart';
import 'package:frontend/ui/uploads/uploads_page.dart';
import 'package:frontend/ui/widgets/offline_banner.dart';
import 'package:frontend/ui/widgets/server_blocked_banner.dart';

import '../../helpers/fake_clock.dart';
import '../../helpers/server_binding.dart';
import '../../helpers/test_database.dart';
import '../browse_harness.dart';
import '../fake_session_controls.dart';
import '../fake_upload_review_controls.dart';
import '../fake_uploads_controls.dart';

/// The Uploads list's reads, answered by hand: each subscription gets a fresh
/// synchronous controller, and each requested offset and each cancellation is
/// recorded, so a test emits exactly when the page has asked.
class _ScriptedListReads extends UploadsListReads {
  _ScriptedListReads(super.store, super.binding);

  final counts = <StreamController<int>>[];
  final pages =
      <({int offset, StreamController<List<UploadIntentRecord>> c})>[];
  final requested = <int>[];
  final cancelled = <int>[];

  Iterable<StreamController<Object?>> get all => [
    ...counts,
    for (final p in pages) p.c,
  ];

  @override
  Stream<int> watchRowCount({UploadFilter filter = UploadFilter.all}) {
    final c = StreamController<int>(sync: true);
    counts.add(c);
    return c.stream;
  }

  @override
  Stream<List<UploadIntentRecord>> watchPage({
    required int offset,
    required int limit,
    UploadFilter filter = UploadFilter.all,
  }) {
    expect(limit, uploadsListPageSize);
    requested.add(offset);
    final c = StreamController<List<UploadIntentRecord>>(
      sync: true,
      onCancel: () => cancelled.add(offset),
    );
    pages.add((offset: offset, c: c));
    addTearDown(() => unawaited(c.close()));
    return c.stream;
  }
}

/// A controller whose cancel ends the run at once, as the real one does while
/// connected: the run's line stops offering Cancel during the press.
class _EndingRunControls extends FakeUploadsControls {
  @override
  Future<void> cancelRun(String runId) async {
    await super.cancelRun(runId);
    runs = [
      for (final r in runs)
        r.runId == runId
            ? UploadRunLine(
                runId: r.runId,
                label: r.label,
                line: null,
                offersCancel: false,
              )
            : r,
    ];
    notifyListeners();
  }
}

/// A controller that keeps the `confirm` the page handed to Add folder and
/// to Choose folder, so a test can answer it as the controller would.
class _AskingControls extends FakeUploadsControls {
  Future<bool>? answer;

  static final walk = FolderWalkResult(
    audioFiles: [File('a.mp3'), File('b.flac')],
    bytesFound: 2048,
    otherFiles: 1,
  );

  @override
  Future<void> addFolder({
    required Future<bool> Function(
      FolderWalkResult result,
      String folderName,
      bool notThisUploadsFolder,
    )
    confirm,
  }) async {
    calls.add('addFolder');
    answer = confirm(walk, 'Music', false);
  }
}

/// [stream]'s first value. The subscription is cancelled without waiting for
/// it: a drift stream's cancel completes on a zero-duration timer, which the
/// test's next frame runs.
Future<T> _firstOf<T>(Stream<T> stream) {
  final first = Completer<T>();
  late final StreamSubscription<T> sub;
  sub = stream.listen((value) {
    if (first.isCompleted) return;
    first.complete(value);
    unawaited(sub.cancel());
  });
  return first.future;
}

Finder _row(String uuid) => find.byKey(ValueKey('upload-row-$uuid'));
Finder _inRow(String uuid, Finder f) =>
    find.descendant(of: _row(uuid), matching: f);

void main() {
  late AppDatabase db;
  late BrowseHarness harness;
  late FakeUploadsControls fake;
  late FakeSessionControls session;
  late FakeUploadReviewControls review;
  late FakeUploadManager progress;

  setUp(() async {
    db = testDatabase(closeAtEnd: false);
    harness = await BrowseHarness.create(db);
    session = FakeSessionControls();
    progress = FakeUploadManager();
  });
  tearDown(() async {
    await harness.dispose();
    await db.close();
  });

  Future<void> pumpPage(
    WidgetTester tester,
    UploadsOverview? overview, {
    Size size = const Size(800, 1200),
    List<UploadRunLine> runs = const [],
    FakeUploadsControls? controls,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    fake = (controls ?? FakeUploadsControls())
      ..overview = overview
      ..runs = runs;
    review = FakeUploadReviewControls();
    await tester.pumpWidget(
      harness.wrap(
        const UploadsPage(),
        overrides: [
          uploadsControllerFactoryProvider.overrideWithValue(() => fake),
          sessionControlsProvider.overrideWithValue(session),
          uploadReviewControllerFactoryProvider.overrideWithValue(() => review),
        ],
      ),
    );
    await tester.pump();
  }

  testWidgets('a spinner until the uploads load', (tester) async {
    await pumpPage(tester, null);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Uploads'), findsOneWidget); // the app bar title
    await teardownTree(tester);
  });

  testWidgets('no uploads yet', (tester) async {
    await pumpPage(tester, fakeUploadsOverview(const []));
    expect(find.text('No uploads yet.'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('no uploads yet is not said under a run still being prepared '
      'or a batch of another device', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview(const []),
      runs: const [
        UploadRunLine(
          runId: 'r1',
          label: 'Music',
          line: 'Preparing 3 of 5,000',
          offersCancel: true,
        ),
      ],
    );
    expect(find.text('Preparing 3 of 5,000'), findsOneWidget);
    expect(find.text('No uploads yet.'), findsNothing);
    await teardownTree(tester);

    await pumpPage(
      tester,
      fakeUploadsOverview(const []),
      controls: FakeUploadsControls()
        ..otherBatches = const [
          UploadBatchLine(
            batchUuid: 'o1',
            title: 'Other upload',
            tally: '3 files · 2 failed',
            importFailed: null,
            reviewBatchUuid: null,
          ),
        ],
    );
    expect(find.text('3 files · 2 failed'), findsOneWidget);
    expect(find.text('No uploads yet.'), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('overall counts, and no limits line', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview(
        [fakeUploadRow('a')],
        counts: const UploadCounts(
          total: 4,
          inProgress: 1,
          readyForReview: 1,
          needsAttention: 1,
          done: 1,
          cancelled: 0,
          expired: 0,
        ),
      ),
    );
    expect(
      find.text(
        '4 files · 1 in progress · 1 ready for review · 1 needs attention '
        '· 1 done',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('files at a time'), findsNothing);
    await teardownTree(tester);
  });

  group('the storage usage line', () {
    testWidgets('shows the line the controls give', (tester) async {
      await pumpPage(tester, fakeUploadsOverview([fakeUploadRow('a')]));
      expect(find.text('1.0 GB of 100.0 GB used'), findsNothing);
      fake.usageText = '1.0 GB of 100.0 GB used';
      fake.set(overview: fakeUploadsOverview([fakeUploadRow('a')]));
      await tester.pump();
      expect(find.text('1.0 GB of 100.0 GB used'), findsOneWidget);
      await teardownTree(tester);
    });

    testWidgets('shows no line while the usage is unknown', (tester) async {
      await pumpPage(tester, fakeUploadsOverview([fakeUploadRow('a')]));
      expect(fake.usageText, isNull);
      expect(find.textContaining(' used'), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('opening the page asks for fresh figures once', (tester) async {
      await pumpPage(tester, fakeUploadsOverview([fakeUploadRow('a')]));
      expect(fake.usageRefreshes, 1);
      await teardownTree(tester);
    });
  });

  group('a run\'s line', () {
    UploadRunLine run(
      String id,
      String label, {
      String? line,
      bool cancel = false,
      int? cancelCount,
      int? keptCount,
      bool nothingLeft = false,
    }) => UploadRunLine(
      runId: id,
      label: label,
      line: line,
      offersCancel: cancel,
      cancelCount: cancelCount,
      keptCount: keptCount,
      nothingLeftToCancel: nothingLeft,
    );

    testWidgets('each run shows its label and the line of its state', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [
          run('r1', 'Albums', line: 'Preparing 3 of 12,000', cancel: true),
          run('r2', 'Selected files', cancel: true),
          run(
            'r3',
            'Old',
            line: 'Not uploaded, over your storage limit: 1 file',
          ),
          run('r4', 'Finished'),
        ],
      );
      expect(find.text('Albums'), findsOneWidget);
      expect(find.text('Preparing 3 of 12,000'), findsOneWidget);
      expect(find.text('Selected files'), findsOneWidget);
      expect(
        find.text('Not uploaded, over your storage limit: 1 file'),
        findsOneWidget,
      );
      expect(find.text('Finished'), findsOneWidget);
      expect(find.textContaining('/Users'), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('a run that is not connected reads Paused', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a'),
        ], availability: UploadsAvailability.offline),
        runs: [
          run(
            'r1',
            'Albums',
            line: 'Paused: not connected to the server',
            cancel: true,
          ),
        ],
      );
      expect(find.text('Paused: not connected to the server'), findsOneWidget);
      await teardownTree(tester);
    });

    testWidgets('Cancel is on a run that is preparing or sending only', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [
          run('prep', 'A', line: 'Preparing 1 of 2', cancel: true),
          run('send', 'B', cancel: true),
          run('need', 'C', cancel: true),
          run('lim', 'D'),
          run('done', 'E'),
          run('canc', 'F'),
        ],
      );
      Finder cancelOf(String id) => find.descendant(
        of: find.byKey(ValueKey('upload-run-$id')),
        matching: find.text('Cancel'),
      );
      expect(cancelOf('prep'), findsOneWidget);
      expect(cancelOf('send'), findsOneWidget);
      expect(cancelOf('need'), findsOneWidget);
      for (final id in ['lim', 'done', 'canc']) {
        expect(cancelOf(id), findsNothing, reason: id);
      }
      await tester.tap(cancelOf('need'));
      await tester.pumpAndSettle();
      expect(find.text('Cancel this upload?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Keep uploading'));
      await tester.pumpAndSettle();
      expect(fake.calls, ['refreshForCancelBox']);
      await tester.tap(cancelOf('send'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Cancel upload'));
      await tester.pumpAndSettle();
      expect(fake.calls, [
        'refreshForCancelBox',
        'refreshForCancelBox',
        'cancelRun send',
      ]);
      await teardownTree(tester);
    });

    testWidgets('Cancel on an upload\'s line asks first; Keep uploading '
        'cancels nothing', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [run('send', 'B', cancel: true, cancelCount: 40, keptCount: 60)],
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('upload-run-send')),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      // The box asks for a fresh read of the server's state as it opens.
      expect(fake.calls, ['refreshForCancelBox']);
      expect(find.text('Cancel this upload?'), findsOneWidget);
      expect(
        find.text(
          '40 files that are queued or uploading will be cancelled. '
          '60 files that already finished uploading are kept.',
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextButton, 'Keep uploading'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel upload'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Keep uploading'));
      await tester.pumpAndSettle();
      expect(fake.calls, ['refreshForCancelBox']);
      expect(find.byType(AlertDialog), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('the box\'s numbers follow the page while it is open', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [run('send', 'B', cancel: true, cancelCount: 50, keptCount: 10)],
      );
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('upload-run-send')),
          matching: find.text('Cancel'),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          '50 files that are queued or uploading will be cancelled. '
          '10 files that already finished uploading are kept.',
        ),
        findsOneWidget,
      );

      fake.runs = [
        run('send', 'B', cancel: true, cancelCount: 49, keptCount: 11),
      ];
      fake.set();
      await tester.pump();
      expect(
        find.text(
          '49 files that are queued or uploading will be cancelled. '
          '11 files that already finished uploading are kept.',
        ),
        findsOneWidget,
      );

      fake.runs = [run('send', 'B', cancel: true, keptCount: 11)];
      fake.set();
      await tester.pump();
      expect(
        find.text(
          'Files that are queued or still uploading are cancelled. '
          'Files that already finished uploading are kept.',
        ),
        findsOneWidget,
      );

      fake.runs = [
        run(
          'send',
          'B',
          cancel: true,
          cancelCount: 0,
          keptCount: 60,
          nothingLeft: true,
        ),
      ];
      fake.set();
      await tester.pump();
      expect(
        find.text(
          'Every file of this upload has finished uploading. '
          'Nothing is left to cancel.',
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.byType(TextButton),
        ),
        findsOneWidget,
      );
      expect(find.widgetWithText(TextButton, 'Close'), findsOneWidget);
      expect(find.widgetWithText(TextButton, 'Cancel upload'), findsNothing);
      await tester.tap(find.widgetWithText(TextButton, 'Close'));
      await tester.pumpAndSettle();
      expect(fake.calls, ['refreshForCancelBox']);
      expect(find.byType(AlertDialog), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('the box closes itself when its upload leaves the page or '
        'stops', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [run('send', 'B', cancel: true, cancelCount: 5, keptCount: 1)],
      );
      Finder cancel() => find.descendant(
        of: find.byKey(const ValueKey('upload-run-send')),
        matching: find.text('Cancel'),
      );

      // A stopped run: no Cancel, nothing left that could be cancelled.
      await tester.tap(cancel());
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      fake.runs = [run('send', 'B')];
      fake.set();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(fake.calls, ['refreshForCancelBox']);

      // The run left the page.
      fake.runs = [
        run('send', 'B', cancel: true, cancelCount: 5, keptCount: 1),
      ];
      fake.set();
      await tester.pumpAndSettle();
      await tester.tap(cancel());
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);
      fake.runs = const [];
      fake.set();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(fake.calls, ['refreshForCancelBox', 'refreshForCancelBox']);
      await teardownTree(tester);
    });

    // As in the app: the box opens in the root navigator, the page lives in
    // a nested one, and the root navigator's route is not the page.
    Future<void> pumpNested(
      WidgetTester tester,
      FakeUploadsControls controls,
    ) async {
      tester.view.physicalSize = const Size(800, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      fake = controls
        ..overview = fakeUploadsOverview([fakeUploadRow('a')])
        ..runs = [run('send', 'B', cancel: true, cancelCount: 5, keptCount: 1)];
      review = FakeUploadReviewControls();
      await tester.pumpWidget(
        harness.wrap(
          Navigator(
            key: const ValueKey('nested-navigator'),
            onGenerateRoute: (_) =>
                MaterialPageRoute<void>(builder: (_) => const UploadsPage()),
          ),
          overrides: [
            uploadsControllerFactoryProvider.overrideWithValue(() => fake),
            sessionControlsProvider.overrideWithValue(session),
            uploadReviewControllerFactoryProvider.overrideWithValue(
              () => review,
            ),
          ],
        ),
      );
      await tester.pump();
    }

    Finder cancelOfSend() => find.descendant(
      of: find.byKey(const ValueKey('upload-run-send')),
      matching: find.text('Cancel'),
    );

    testWidgets('Cancel upload closes only the box when the run ends during '
        'the press', (tester) async {
      await pumpNested(tester, _EndingRunControls());
      await tester.tap(cancelOfSend());
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel upload'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const ValueKey('nested-navigator')), findsOneWidget);
      expect(find.byType(UploadsPage), findsOneWidget);
      expect(fake.calls, ['refreshForCancelBox', 'cancelRun send']);
      await teardownTree(tester);
    });

    testWidgets('Keep uploading closes only the box when the run ends in the '
        'same frame', (tester) async {
      await pumpNested(tester, FakeUploadsControls());
      await tester.tap(cancelOfSend());
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsOneWidget);

      await tester.tap(find.widgetWithText(TextButton, 'Keep uploading'));
      fake.runs = [run('send', 'B')];
      fake.set();
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byKey(const ValueKey('nested-navigator')), findsOneWidget);
      expect(find.byType(UploadsPage), findsOneWidget);
      expect(fake.calls, ['refreshForCancelBox']);
      await teardownTree(tester);
    });
  });

  testWidgets('each row: name, status, size, detail', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow('a', name: 'one.flac', status: 'Checking'),
        fakeUploadRow(
          'b',
          name: 'two.mp3',
          status: 'Failed',
          detail: 'The server could not store the file.',
          size: '3.0 MB',
          attention: true,
        ),
      ]),
    );
    expect(_inRow('a', find.text('one.flac')), findsOneWidget);
    expect(_inRow('a', find.textContaining('Checking')), findsOneWidget);
    expect(_inRow('a', find.textContaining('10.0 MB')), findsOneWidget);
    expect(_inRow('b', find.textContaining('Failed')), findsOneWidget);
    expect(_inRow('b', find.textContaining('3.0 MB')), findsOneWidget);
    expect(
      _inRow('b', find.text('The server could not store the file.')),
      findsOneWidget,
    );
    await teardownTree(tester);
  });

  testWidgets('a sending row shows its progress; unknown is indeterminate', (
    tester,
  ) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow('a', status: 'Uploading', sending: true),
        fakeUploadRow('b', status: 'Uploading', sending: true),
        fakeUploadRow('c', status: 'Checking'),
      ]),
    );
    fake.setProgress('a', 3 * 1024 * 1024);
    await tester.pump();
    final a = tester.widget<LinearProgressIndicator>(
      _inRow('a', find.byType(LinearProgressIndicator)),
    );
    expect(a.value, closeTo(0.3, 1e-9));
    expect(
      _inRow('a', find.textContaining('3.0 MB of 10.0 MB')),
      findsOneWidget,
    );
    final b = tester.widget<LinearProgressIndicator>(
      _inRow('b', find.byType(LinearProgressIndicator)),
    );
    expect(b.value, isNull);
    expect(_inRow('c', find.byType(LinearProgressIndicator)), findsNothing);
    await teardownTree(tester);
  });

  testWidgets("a transfer's progress rebuilds its own row, not the page or "
      'another row', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow('a', status: 'Uploading', sending: true),
        fakeUploadRow('b', status: 'Uploading', sending: true),
        fakeUploadRow('c', status: 'Checking'),
      ]),
    );
    final rebuilt = <Element>[];
    debugOnRebuildDirtyWidget = (element, builtOnce) => rebuilt.add(element);
    addTearDown(() => debugOnRebuildDirtyWidget = null);

    fake.setProgress('a', 1024 * 1024);
    await tester.pump();
    fake.setProgress('a', 2 * 1024 * 1024);
    await tester.pump();

    bool inRow(Element e, String uuid) {
      var found = e.widget.key == ValueKey('upload-row-$uuid');
      e.visitAncestorElements((a) {
        if (a.widget.key == ValueKey('upload-row-$uuid')) found = true;
        return !found;
      });
      return found;
    }

    // A row's own listener (an indeterminate bar also animates by itself,
    // so the rows are told apart by what listens to progress).
    final listening = rebuilt.where(
      (e) => e.widget is ValueListenableBuilder<int?>,
    );
    expect(listening.where((e) => inRow(e, 'a')), isNotEmpty);
    expect(listening.where((e) => !inRow(e, 'a')), isEmpty);
    expect(
      rebuilt.where(
        (e) =>
            e.widget is ListView ||
            (e.widget is ListenableBuilder &&
                (e.widget as ListenableBuilder).listenable == fake) ||
            e.widget is UploadsPage,
      ),
      isEmpty,
      reason: 'the page was not rebuilt',
    );
    expect(
      tester
          .widget<LinearProgressIndicator>(
            _inRow('a', find.byType(LinearProgressIndicator)),
          )
          .value,
      closeTo(0.2, 1e-9),
    );
    await teardownTree(tester);
  });

  testWidgets('row actions go to the controller', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow('a', name: 'one.flac', cancel: true),
        fakeUploadRow('b', name: 'two.flac', reselect: true, cancel: true),
        fakeUploadRow('c', name: 'three.flac', reviewTags: true, cancel: true),
      ]),
    );
    await tester.tap(_inRow('a', find.byTooltip('Cancel upload')));
    await tester.tap(_inRow('b', find.text('Reselect file')));
    await tester.tap(_inRow('c', find.text('Review tags')));
    await tester.pumpAndSettle();
    expect(fake.calls, ['cancel a', 'reselect b']);
    // Review tags opens the review of the row's batch at that file.
    expect(find.byType(UploadReviewPage), findsOneWidget);
    expect(review.calls, contains('start b-1 c'));
    await teardownTree(tester);
  });

  testWidgets('a row shows only the actions its state offers', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([fakeUploadRow('a', status: 'Imported')]),
    );
    expect(_inRow('a', find.byType(IconButton)), findsNothing);
    expect(_inRow('a', find.byType(TextButton)), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('the cancel button names its file for screen readers', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpPage(
      tester,
      fakeUploadsOverview([fakeUploadRow('a', name: 'one.flac', cancel: true)]),
    );
    expect(find.bySemanticsLabel(RegExp('Cancel one.flac')), findsOneWidget);
    handle.dispose();
    await teardownTree(tester);
  });

  // ---- Add files, notices, availability -------------------------------

  testWidgets('Add files goes to the controller', (tester) async {
    await pumpPage(tester, fakeUploadsOverview(const []));
    await tester.tap(find.widgetWithText(FilledButton, 'Add files'));
    await tester.pump();
    expect(fake.calls, ['addFiles']);
    await teardownTree(tester);
  });

  testWidgets('while adding, Add files is busy and cannot be tapped again', (
    tester,
  ) async {
    await pumpPage(tester, fakeUploadsOverview(const []));
    fake.set(adding: true);
    await tester.pump();
    final button = tester.widget<FilledButton>(
      find.widgetWithText(FilledButton, 'Adding files…'),
    );
    expect(button.onPressed, isNull);
    fake.set(adding: false);
    await tester.pump();
    expect(find.widgetWithText(FilledButton, 'Add files'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('left-out files are listed with their reason, dismissible', (
    tester,
  ) async {
    await pumpPage(tester, fakeUploadsOverview(const []));
    fake.set(
      notice: const UploadsNotice('2 files were left out', [
        'empty.flac: The file is empty.',
        "locked.flac: The file couldn't be read.",
      ]),
    );
    await tester.pump();
    expect(find.text('2 files were left out'), findsOneWidget);
    expect(find.text('empty.flac: The file is empty.'), findsOneWidget);
    expect(
      find.text("locked.flac: The file couldn't be read."),
      findsOneWidget,
    );
    await tester.tap(find.byTooltip('Dismiss'));
    await tester.pump();
    expect(fake.calls, ['dismissNotice']);
    expect(find.text('2 files were left out'), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('offline: cached statuses, the offline banner, network actions '
      'disabled with the reason', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow(
          'a',
          status: 'Ready for review',
          reviewTags: true,
          cancel: true,
          enabled: false,
        ),
      ], availability: UploadsAvailability.offline),
    );
    expect(find.byType(OfflineBanner), findsOneWidget);
    expect(
      _inRow('a', find.textContaining('Ready for review')),
      findsOneWidget,
    );
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Add files'))
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<TextButton>(
            _inRow('a', find.widgetWithText(TextButton, 'Review tags')),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester.widget<IconButton>(_inRow('a', find.byType(IconButton))).onPressed,
      isNull,
    );
    expect(find.byTooltip('Unavailable while offline'), findsWidgets);
    await tester.tap(
      _inRow('a', find.text('Review tags')),
      warnIfMissed: false,
    );
    await tester.tap(find.text('Add files'), warnIfMissed: false);
    await tester.pump();
    expect(fake.calls, isEmpty);
    await teardownTree(tester);
  });

  testWidgets('different server: the blocked banner, not the offline one', (
    tester,
  ) async {
    session.serverBlocked = ServerBlockedReason.differentServer;
    await pumpPage(
      tester,
      fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.serverBlocked,
      ),
    );
    expect(find.byType(ServerBlockedBanner), findsOneWidget);
    expect(find.byType(OfflineBanner), findsNothing);
    expect(
      find.byTooltip('Unavailable while network features are paused'),
      findsWidgets,
    );
    await teardownTree(tester);
  });

  testWidgets('signed out: the blocked banner', (tester) async {
    session.serverBlocked = ServerBlockedReason.signedOut;
    await pumpPage(
      tester,
      fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.serverBlocked,
      ),
    );
    expect(find.byType(ServerBlockedBanner), findsOneWidget);
    expect(find.textContaining('Signed out'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('a server that has not answered yet, or offers no uploads', (
    tester,
  ) async {
    await pumpPage(
      tester,
      fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.cachedOnly,
      ),
    );
    expect(find.text('Waiting for the server to answer'), findsOneWidget);
    fake.set(
      overview: fakeUploadsOverview(
        const [],
        availability: UploadsAvailability.notAdvertised,
      ),
    );
    await tester.pump();
    expect(find.text("This server doesn't offer uploads"), findsOneWidget);
    expect(find.byType(OfflineBanner), findsNothing);
    await teardownTree(tester);
  });

  testWidgets('back online: actions come back without reopening the page', (
    tester,
  ) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow('a', cancel: true, enabled: false),
      ], availability: UploadsAvailability.offline),
    );
    fake.set(overview: fakeUploadsOverview([fakeUploadRow('a', cancel: true)]));
    await tester.pump();
    expect(find.byType(OfflineBanner), findsNothing);
    await tester.tap(_inRow('a', find.byTooltip('Cancel upload')));
    await tester.tap(find.text('Add files'));
    await tester.pump();
    expect(fake.calls, ['cancel a', 'addFiles']);
    await teardownTree(tester);
  });

  // ---- An unpacked ZIP's files ---------------------------------------

  ZipChildren zip(List<UploadChildRow> children, {int? skipped}) => ZipChildren(
    children: children,
    valid: 2,
    failed: 1,
    checking: 0,
    cancelled: 0,
    skipped: skipped,
  );

  UploadChildRow child(
    String uuid, {
    String status = 'Ready for review',
    String? detail,
    bool attention = false,
  }) => UploadChildRow(
    itemUuid: uuid,
    displayName: '$uuid.flac',
    statusText: status,
    detailText: detail,
    needsAttention: attention,
  );

  Future<void> openZip(WidgetTester tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow(
          'zip',
          name: 'album.zip',
          status: 'Archive unpacked',
          children: true,
        ),
      ]),
    );
    await tester.tap(_inRow('zip', find.text('Show files')));
    // The route transition; a spinner never settles, so no pumpAndSettle.
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  }

  testWidgets('Show files loads the archive and opens its file list', (
    tester,
  ) async {
    await openZip(tester);
    expect(fake.calls, ['loadChildren b-1/zip']);
    expect(find.widgetWithText(AppBar, 'album.zip'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    fake.setChildren('zip', const ChildListLoading());
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('the files with their counts, status and error', (tester) async {
    await openZip(tester);
    fake.setChildren(
      'zip',
      ChildListLoaded(
        zip([
          child('c1'),
          child('c2'),
          child(
            'c3',
            status: 'Failed',
            detail: "The upload couldn't be completed.",
            attention: true,
          ),
        ]),
      ),
    );
    await tester.pump();
    expect(find.text('2 valid · 1 failed'), findsOneWidget);
    Finder childRow(String uuid) => find.byKey(ValueKey('upload-child-$uuid'));
    expect(
      find.descendant(of: childRow('c1'), matching: find.text('c1.flac')),
      findsOneWidget,
    );
    expect(
      find.descendant(
        of: childRow('c3'),
        matching: find.text("The upload couldn't be completed."),
      ),
      findsOneWidget,
    );
    expect(
      find.descendant(of: childRow('c3'), matching: find.text('Failed')),
      findsOneWidget,
    );
    await teardownTree(tester);
  });

  testWidgets('a known skipped count is shown', (tester) async {
    await openZip(tester);
    fake.setChildren('zip', ChildListLoaded(zip(const [], skipped: 4)));
    await tester.pump();
    expect(
      find.text('2 valid · 1 failed · 4 other files ignored'),
      findsOneWidget,
    );
    await teardownTree(tester);
  });

  testWidgets('a failed load says so and can be retried', (tester) async {
    await openZip(tester);
    fake.setChildren('zip', const ChildListFailed());
    await tester.pump();
    expect(
      find.text("Couldn't load the files in this archive."),
      findsOneWidget,
    );
    await tester.tap(find.widgetWithText(TextButton, 'Try again'));
    await tester.pump();
    expect(fake.calls, ['loadChildren b-1/zip', 'loadChildren b-1/zip']);
    await teardownTree(tester);
  });

  // A file reviewed from the list changes the list; it is read again when
  // the review closes.
  testWidgets(
    "returning from a file's review reads the archive's files again",
    (tester) async {
      await openZip(tester);
      fake.setChildren(
        'zip',
        ChildListLoaded(
          zip([
            const UploadChildRow(
              itemUuid: 'c1',
              displayName: 'c1.flac',
              statusText: 'Ready for review',
              detailText: null,
              needsAttention: false,
              offersReviewTags: true,
            ),
            child('c2'),
          ]),
        ),
      );
      await tester.pump();
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey('upload-child-c1')),
          matching: find.text('Review tags'),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(UploadReviewPage), findsOneWidget);
      expect(review.calls, contains('start b-1 c1'));
      expect(fake.calls, ['loadChildren b-1/zip']);

      Navigator.of(tester.element(find.byType(UploadReviewPage))).pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(UploadReviewPage), findsNothing);
      // Quietly: the list stays on screen while it is read.
      expect(fake.calls, [
        'loadChildren b-1/zip',
        'loadChildren b-1/zip quiet',
      ]);
      await teardownTree(tester);
    },
  );

  // The archive's own row keeps its state: upload_manager_adoption_test,
  // 'an unpacked archive whose batch the server forgot keeps its state'.
  testWidgets('a list the server no longer keeps says so, with no Try again', (
    tester,
  ) async {
    await openZip(tester);
    fake.setChildren('zip', const ChildListGone());
    await tester.pump();
    expect(
      find.text(
        'The server no longer keeps the list of files from this '
        'archive. Check your library for the files it imported.',
      ),
      findsOneWidget,
    );
    expect(find.text("Couldn't load the files in this archive."), findsNothing);
    expect(find.widgetWithText(TextButton, 'Try again'), findsNothing);
    expect(fake.calls, ['loadChildren b-1/zip']);
    await teardownTree(tester);
  });

  testWidgets('offline, Try again is disabled with the reason', (tester) async {
    await openZip(tester);
    fake.setChildren('zip', const ChildListFailed());
    fake.set(
      overview: fakeUploadsOverview([
        fakeUploadRow('zip', children: true, enabled: false),
      ], availability: UploadsAvailability.offline),
    );
    await tester.pump();
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Try again'))
          .onPressed,
      isNull,
    );
    expect(find.byTooltip('Unavailable while offline'), findsWidgets);
    await teardownTree(tester);
  });

  testWidgets('back returns to the uploads list', (tester) async {
    await openZip(tester);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(_row('zip'), findsOneWidget);
    expect(fake.disposed, isFalse);
    await teardownTree(tester);
  });

  testWidgets('leaving the files page closes that archive\'s list', (
    tester,
  ) async {
    await openZip(tester);
    expect(fake.closedChildren, isEmpty);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(fake.closedChildren, ['zip']);
    await teardownTree(tester);
  });

  // ---- Long lists, long names, narrow width, text scale 2 ------------

  void largeText(WidgetTester tester) {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  }

  final longName = '${'A very long file name that goes on and on ' * 6}.flac';

  testWidgets('more items than a screen holds are built lazily; the last is '
      'reachable', (tester) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([
        for (var i = 0; i < 60; i++)
          fakeUploadRow('r$i', name: 'track $i.flac', cancel: true),
      ]),
    );
    expect(
      tester.widget<ListView>(find.byType(ListView)).childrenDelegate,
      isA<SliverChildBuilderDelegate>(),
    );
    expect(_row('r59'), findsNothing);
    await tester.scrollUntilVisible(
      _row('r59'),
      3000,
      maxScrolls: 200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(_inRow('r59', find.byTooltip('Cancel upload')));
    await tester.pump();
    expect(fake.calls, ['cancel r59']);
    await teardownTree(tester);
  });

  testWidgets('narrow window at text scale 2: no overflow, actions reachable', (
    tester,
  ) async {
    largeText(tester);
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow(
          'a',
          name: longName,
          status: 'Uploading',
          size: '123.4 MB of 250.0 MB',
          sending: true,
          sent: 1,
          total: 2,
          cancel: true,
        ),
        fakeUploadRow(
          'b',
          name: longName,
          status: 'Reselect file to retry',
          detail:
              'This app can no longer open the file. Pick the same file '
              'again to continue.',
          attention: true,
          reselect: true,
          cancel: true,
        ),
        fakeUploadRow(
          'c',
          name: longName,
          status: 'Ready for review',
          reviewTags: true,
          cancel: true,
        ),
        fakeUploadRow('d', name: longName, children: true),
      ]),
      size: const Size(320, 640),
    );
    fake.set(
      notice: UploadsNotice('3 files were left out', [
        for (var i = 0; i < 3; i++) '$longName: The file is empty.',
      ]),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    for (final (id, action) in [
      ('a', find.byTooltip('Cancel upload')),
      ('b', find.text('Reselect file')),
      ('d', find.text('Show files')),
      ('c', find.text('Review tags')),
    ]) {
      await tester.scrollUntilVisible(
        _inRow(id, action).hitTestable(),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.ensureVisible(_inRow(id, action));
      await tester.pump();
      await tester.tap(_inRow(id, action));
      await tester.pump();
      expect(tester.takeException(), isNull);
      if (id == 'd') {
        await tester.pump(const Duration(seconds: 1));
        await tester.pageBack();
        await tester.pumpAndSettle();
      }
    }
    expect(fake.calls, ['cancel a', 'reselect b', 'loadChildren b-1/d']);
    // Review tags opened the review of the row's batch at that file.
    await tester.pumpAndSettle();
    expect(find.byType(UploadReviewPage), findsOneWidget);
    expect(review.calls, contains('start b-1 c'));
    await teardownTree(tester);
  });

  testWidgets('a long name ends with an ellipsis; the full name is available', (
    tester,
  ) async {
    await pumpPage(
      tester,
      fakeUploadsOverview([fakeUploadRow('a', name: longName)]),
      size: const Size(320, 640),
    );
    final text = tester.widget<Text>(_inRow('a', find.text(longName)));
    expect(text.maxLines, 1);
    expect(text.overflow, TextOverflow.ellipsis);
    expect(_inRow('a', find.byTooltip(longName)), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('an archive with more than 100 files, narrow at text scale 2', (
    tester,
  ) async {
    largeText(tester);
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow('zip', name: longName, children: true),
      ]),
      size: const Size(320, 640),
    );
    await tester.tap(_inRow('zip', find.text('Show files')));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    fake.setChildren(
      'zip',
      ChildListLoaded(
        ZipChildren(
          children: [
            for (var i = 0; i < 150; i++)
              UploadChildRow(
                itemUuid: 'c$i',
                displayName: '$i $longName',
                statusText: 'Failed',
                detailText: "The upload couldn't be completed.",
                needsAttention: true,
              ),
          ],
          valid: 0,
          failed: 150,
          checking: 0,
          cancelled: 0,
          skipped: 12,
        ),
      ),
    );
    await tester.pump();
    expect(tester.takeException(), isNull);
    final last = find.byKey(const ValueKey('upload-child-c149'));
    expect(last, findsNothing); // lazy
    await tester.scrollUntilVisible(
      last,
      3000,
      maxScrolls: 200,
      scrollable: find.byType(Scrollable).last,
    );
    expect(last, findsOneWidget);
    expect(tester.takeException(), isNull);
    await teardownTree(tester);
  });

  // ---- The reused banners at a narrow width, text scale 2 ----

  for (final (name, availability, reason) in [
    ('offline', UploadsAvailability.offline, ServerBlockedReason.none),
    (
      'different server',
      UploadsAvailability.serverBlocked,
      ServerBlockedReason.differentServer,
    ),
    (
      'signed out',
      UploadsAvailability.serverBlocked,
      ServerBlockedReason.signedOut,
    ),
  ]) {
    testWidgets('$name banner: no overflow at 320 px and text scale 2', (
      tester,
    ) async {
      largeText(tester);
      session.serverBlocked = reason;
      await pumpPage(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a', cancel: true, enabled: false),
        ], availability: availability),
        size: const Size(320, 640),
      );
      expect(tester.takeException(), isNull);
      if (reason == ServerBlockedReason.differentServer) {
        expect(find.text('Reset').hitTestable(), findsOneWidget);
        expect(find.text('Disconnect').hitTestable(), findsOneWidget);
      }
      if (reason == ServerBlockedReason.signedOut) {
        expect(find.text('Log in').hitTestable(), findsOneWidget);
      }
      await teardownTree(tester);
    });
  }

  // ---- The file list while network work is off -------------

  testWidgets('a file list waiting on a paused network says why', (
    tester,
  ) async {
    await openZip(tester);
    fake.setChildren('zip', const ChildListLoading());
    fake.set(
      overview: fakeUploadsOverview([
        fakeUploadRow('zip', children: true, enabled: false),
      ], availability: UploadsAvailability.serverBlocked),
    );
    await tester.pump();
    expect(
      find.text('Unavailable while network features are paused'),
      findsOneWidget,
    );
    await teardownTree(tester);
  });

  // ---- Every row action names its file ----------------------

  testWidgets('row actions and progress name their file for screen readers', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpPage(
      tester,
      fakeUploadsOverview([
        fakeUploadRow('a', name: 'one.flac', sending: true, sent: 1, total: 2),
        fakeUploadRow('b', name: 'two.flac', reselect: true),
        fakeUploadRow('c', name: 'three.flac', reviewTags: true),
        fakeUploadRow('d', name: 'album.zip', children: true),
      ]),
    );
    expect(find.bySemanticsLabel('Review tags for three.flac'), findsOneWidget);
    expect(find.bySemanticsLabel('Reselect file for two.flac'), findsOneWidget);
    expect(find.bySemanticsLabel('Show files in album.zip'), findsOneWidget);
    expect(
      tester
          .widget<LinearProgressIndicator>(
            _inRow('a', find.byType(LinearProgressIndicator)),
          )
          .semanticsLabel,
      'Upload progress for one.flac',
    );
    // The visible labels stay short.
    expect(_inRow('c', find.text('Review tags')), findsOneWidget);
    handle.dispose();
    await teardownTree(tester);
  });

  testWidgets('a ZIP with more server pages asks for the next one near the '
      'end of its list, and the counts wait for every file', (tester) async {
    await openZip(tester);
    fake.childrenMore.add('zip');
    fake.setChildren(
      'zip',
      ChildListLoaded(zip([for (var k = 0; k < 100; k++) child('c$k')])),
    );
    await tester.pump();
    expect(
      fake.calls.where((c) => c.startsWith('loadMoreChildren')),
      isEmpty,
      reason: 'the first screen is far from the end of 100 files',
    );
    expect(find.text('2 valid · 1 failed'), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, -6000));
    await tester.pump();
    expect(fake.calls, contains('loadMoreChildren zip'));
    fake.childrenMore.clear();
    fake.setChildren(
      'zip',
      ChildListLoaded(zip([for (var k = 0; k < 100; k++) child('c$k')])),
    );
    await tester.pump();
    for (var k = 0; k < 4; k++) {
      await tester.drag(find.byType(ListView), const Offset(0, 3000));
      await tester.pump();
    }
    expect(find.text('2 valid · 1 failed'), findsOneWidget);
    await teardownTree(tester);
  });

  testWidgets('350 intents: opening the page builds at most the rows on '
      'screen', (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final token = await seedTestBinding(db);
    await db.batch((b) {
      for (var k = 0; k < 350; k++) {
        b.insert(
          db.uploadIntents,
          UploadIntentsCompanion.insert(
            itemUuid: 'i-${k.toString().padLeft(6, '0')}',
            batchUuid: 'b-${k ~/ 100}',
            selectionIndex: k % 100,
            displayName: 'f$k.flac',
            lastState: 'imported',
            localBindingId: token,
            createdAt: 1000 + k,
            updatedAt: 1,
          ),
        );
      }
    });

    // The real reads give the count and every page the list will be shown.
    final store = UploadIntentStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: FakeClock(),
    );
    final real = UploadsListReads(store, ServerBindingRepository(db));
    expect(await _firstOf(real.watchRowCount()), 350);
    final dbPages = <int, List<UploadIntentRecord>>{};
    for (final offset in const [0, 100, 200, 300]) {
      final rows = await _firstOf(real.watchPage(offset: offset, limit: 100));
      expect(rows.length, offset == 300 ? 50 : 100);
      expect(rows.first.displayName, 'f$offset.flac');
      dbPages[offset] = rows;
    }

    final reads = _ScriptedListReads(store, ServerBindingRepository(db));
    var tileBuilds = 0;
    debugOnRebuildDirtyWidget = (element, builtOnce) {
      final key = element.widget.key;
      if (key is ValueKey<String> && key.value.startsWith('upload-row-')) {
        tileBuilds++;
      }
    };
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await tester.pumpWidget(
      harness.wrap(
        const UploadsPage(),
        overrides: [
          sessionControlsProvider.overrideWithValue(session),
          uploadManagerProvider.overrideWithValue(progress),
          uploadUsageProvider.overrideWith(NoUploadUsage.new),
          uploadsOverviewProvider.overrideWith(
            (ref) => fakeUploadsOverview(const []),
          ),
          uploadsListReadsProvider.overrideWithValue(reads),
        ],
      ),
    );
    // The opening frame listens to the count; the count mounts the slots,
    // whose page is asked for and then given.
    expect(reads.counts, hasLength(1));
    expect(reads.counts.single.hasListener, isTrue);
    reads.counts.single.add(350);
    await tester.pump();
    expect(reads.requested, [0]);
    reads.pages.single.c.add(dbPages[0]!);
    await tester.pump();

    final tiles = find.byWidgetPredicate(
      (w) =>
          w.key is ValueKey<String> &&
          (w.key! as ValueKey<String>).value.startsWith('upload-row-'),
    );
    expect(tiles, findsWidgets);
    expect(find.text('f0.flac'), findsOneWidget);
    expect(tiles.evaluate().length, lessThanOrEqualTo(40));
    expect(tileBuilds, lessThanOrEqualTo(80));

    // Far down: the rows there load, and the first page is let go.
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable).first)
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump();
    expect(reads.requested.where((o) => o > 0), isNotEmpty);
    for (final p in [...reads.pages]) {
      if (p.offset > 0 && p.c.hasListener) p.c.add(dbPages[p.offset]!);
    }
    await tester.pump();
    final laterRows = find.byWidgetPredicate((w) {
      final key = w.key;
      if (key is! ValueKey<String> || !key.value.startsWith('upload-row-i-')) {
        return false;
      }
      return int.parse(key.value.substring('upload-row-i-'.length)) >= 100;
    });
    expect(laterRows, findsWidgets);
    expect(reads.cancelled, contains(0));
    expect(find.text('f0.flac'), findsNothing);
    expect(tiles.evaluate().length, lessThanOrEqualTo(40));
    await teardownTree(tester);
    expect(reads.all.where((c) => c.hasListener), isEmpty);
    for (final c in reads.all) {
      unawaited(c.close());
    }
    debugOnRebuildDirtyWidget = null;
    progress.dispose();
  });

  testWidgets('a failed page read stays steady on screen and clears at that '
      "page's next value", (tester) async {
    tester.view.physicalSize = const Size(800, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final token = await seedTestBinding(db);
    await db.batch((b) {
      for (var k = 0; k < 3; k++) {
        b.insert(
          db.uploadIntents,
          UploadIntentsCompanion.insert(
            itemUuid: 'i-$k',
            batchUuid: 'b-0',
            selectionIndex: k,
            displayName: 'f$k.flac',
            lastState: 'imported',
            localBindingId: token,
            createdAt: 1000 + k,
            updatedAt: 1,
          ),
        );
      }
    });
    final store = UploadIntentStore(
      db: db,
      binding: ServerBindingRepository(db),
      clock: FakeClock(),
    );
    final real = UploadsListReads(store, ServerBindingRepository(db));
    final rows = await _firstOf(real.watchPage(offset: 0, limit: 100));
    expect(rows, hasLength(3));

    final reads = _ScriptedListReads(store, ServerBindingRepository(db));
    await tester.pumpWidget(
      harness.wrap(
        const UploadsPage(),
        overrides: [
          sessionControlsProvider.overrideWithValue(session),
          uploadManagerProvider.overrideWithValue(progress),
          uploadUsageProvider.overrideWith(NoUploadUsage.new),
          uploadsOverviewProvider.overrideWith(
            (ref) => fakeUploadsOverview(const []),
          ),
          uploadsListReadsProvider.overrideWithValue(reads),
        ],
      ),
    );
    reads.counts.single.add(3);
    await tester.pump();
    expect(reads.requested, [0]);
    reads.pages.single.c.add(rows);
    await tester.pump();
    expect(find.text('f0.flac'), findsOneWidget);

    reads.pages.single.c.addError(StateError('database is busy'));
    await tester.pump();
    const failed = "Couldn't read the list of uploads on this device.";
    expect(find.text(failed), findsOneWidget);
    expect(find.text('f0.flac'), findsNothing);

    // Nothing else happens: the sentence stays, and the page is not read again.
    await tester.pump();
    expect(find.text(failed), findsOneWidget);
    expect(reads.requested, [0], reason: 'the failed page is not read again');

    // The same read's next value brings the rows back on its own.
    // Seen before the tree is taken down, checked after it, so that a failure
    // still ends the test.
    reads.pages.single.c.add(rows);
    await tester.pump();
    final sentenceShown = find.text(failed).evaluate().length;
    final rowShown = find.text('f0.flac').evaluate().length;
    await teardownTree(tester);
    expect(sentenceShown, 0);
    expect(rowShown, 1);
    expect(reads.requested, [0]);
    expect(reads.all.where((c) => c.hasListener), isEmpty);
    for (final c in reads.all) {
      unawaited(c.close());
    }
    progress.dispose();
  });

  group('Add folder', () {
    Finder addFolder() => find.byKey(const ValueKey('add-folder'));

    testWidgets('shown beside Add files while the controls offer it, and not '
        'otherwise', (tester) async {
      await pumpPage(tester, fakeUploadsOverview(const []));
      expect(addFolder(), findsNothing);
      fake.offersAddFolder = true;
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(addFolder(), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Add folder'), findsOneWidget);
      expect(find.widgetWithText(FilledButton, 'Add files'), findsOneWidget);
      fake.offersAddFolder = false;
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(addFolder(), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('while a folder is read the header says what is found and '
        'offers Stop; Add files keeps its label', (tester) async {
      await pumpPage(tester, fakeUploadsOverview(const []));
      fake
        ..offersAddFolder = true
        ..adding = true
        ..folderWalk = (folderName: 'Music', audioFound: null);
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();

      expect(find.text('Looking for audio files in Music…'), findsOneWidget);
      expect(find.textContaining('0 found'), findsNothing);
      fake.folderWalk = (folderName: 'Music', audioFound: 0);
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      // Nothing found yet: the form without a count, whatever the walk has
      // reported.
      expect(find.text('Looking for audio files in Music…'), findsOneWidget);
      expect(find.textContaining('0 found'), findsNothing);
      expect(find.widgetWithText(FilledButton, 'Add files'), findsOneWidget);
      expect(find.text('Adding files…'), findsNothing);

      fake.folderWalk = (folderName: 'Music', audioFound: 1);
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(
        find.text('Looking for audio files in Music: 1 found'),
        findsOneWidget,
      );

      fake.folderWalk = (folderName: 'Music', audioFound: 1234);
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(
        find.text('Looking for audio files in Music: 1,234 found'),
        findsOneWidget,
      );

      await tester.tap(find.byKey(const ValueKey('stop-folder-walk')));
      expect(fake.calls, contains('stopFolderWalk'));

      fake
        ..folderWalk = null
        ..adding = false;
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(find.byKey(const ValueKey('stop-folder-walk')), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('is enabled exactly when Add files is', (tester) async {
      Future<void> check(
        UploadsOverview overview, {
        required bool adding,
      }) async {
        fake.adding = adding;
        fake.set(overview: overview);
        await tester.pump();
        final files = tester.widget<FilledButton>(
          find.byWidgetPredicate(
            (w) =>
                w is FilledButton &&
                w.child is Text &&
                ((w.child! as Text).data == 'Add files' ||
                    (w.child! as Text).data == 'Adding files…'),
          ),
        );
        final folder = tester.widget<FilledButton>(addFolder());
        expect(folder.onPressed == null, files.onPressed == null);
        expect(folder.onPressed != null, !adding && overview.canAddFiles);
      }

      await pumpPage(
        tester,
        fakeUploadsOverview(const []),
        controls: FakeUploadsControls()..offersAddFolder = true,
      );
      await check(fakeUploadsOverview(const []), adding: false);
      await check(fakeUploadsOverview(const []), adding: true);
      await check(
        fakeUploadsOverview(
          const [],
          availability: UploadsAvailability.offline,
        ),
        adding: false,
      );
      await teardownTree(tester);
    });

    testWidgets('tapping it calls the controls', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview(const []),
        controls: FakeUploadsControls()..offersAddFolder = true,
      );
      await tester.tap(addFolder());
      await tester.pump();
      expect(fake.calls, ['addFolder']);
      await teardownTree(tester);
    });

    Future<_AskingControls> openSheet(WidgetTester tester) async {
      final asking = _AskingControls()..offersAddFolder = true;
      await pumpPage(tester, fakeUploadsOverview(const []), controls: asking);
      await tester.tap(addFolder());
      await tester.pumpAndSettle();
      return asking;
    }

    testWidgets('confirm shows the sheet; Upload answers true', (tester) async {
      final asking = await openSheet(tester);
      expect(find.text('2 audio files (2.0 KB) in Music'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Upload'));
      await tester.pumpAndSettle();
      expect(await asking.answer, isTrue);
      expect(find.text('Upload'), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('Cancel answers false', (tester) async {
      final asking = await openSheet(tester);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      expect(await asking.answer, isFalse);
      await teardownTree(tester);
    });

    testWidgets('a dismissal answers false', (tester) async {
      final asking = await openSheet(tester);
      await tester.tapAt(const Offset(400, 10));
      await tester.pumpAndSettle();
      expect(find.text('Upload'), findsNothing);
      expect(await asking.answer, isFalse);
      await teardownTree(tester);
    });

    testWidgets("the sheet's switch reads and writes the setting", (
      tester,
    ) async {
      final asking = await openSheet(tester);
      final key = find.byKey(
        const ValueKey('folder-sheet-import-without-review'),
      );
      expect(tester.widget<Switch>(key).value, isFalse);
      await tester.tap(key);
      await tester.pump();
      expect(asking.calls, contains('setImportWithoutReview true'));
      asking.importWithoutReview = true;
      asking.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(tester.widget<Switch>(key).value, isTrue);
      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();
      await teardownTree(tester);
    });

    UploadRunLine waiting(String id, {bool pick = true}) => UploadRunLine(
      runId: id,
      label: 'Music',
      line: 'Choose the folder again to continue',
      offersCancel: false,
      offersFolderPick: pick,
    );

    testWidgets('a run waiting for its folder shows Choose folder, which '
        'calls the controls with its run id', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [waiting('r1'), waiting('r2', pick: false)],
      );
      expect(find.text('Choose folder'), findsOneWidget);
      expect(find.byKey(const ValueKey('choose-folder-r2')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('choose-folder-r1')));
      await tester.pump();
      expect(fake.calls, ['chooseFolderAgain r1']);
      await teardownTree(tester);
    });

    testWidgets('Choose folder is off while adding and works offline', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a'),
        ], availability: UploadsAvailability.offline),
        runs: [waiting('r1')],
      );
      TextButton button() => tester.widget<TextButton>(
        find.byKey(const ValueKey('choose-folder-r1')),
      );
      expect(button().onPressed, isNotNull);
      fake.set(adding: true);
      await tester.pump();
      expect(button().onPressed, isNull);
      await teardownTree(tester);
    });

    testWidgets('a batch line of another device shows none', (tester) async {
      await pumpPage(tester, fakeUploadsOverview([fakeUploadRow('a')]));
      fake.otherBatches = const [
        UploadBatchLine(
          batchUuid: 'b1',
          title: 'Other',
          tally: null,
          importFailed: null,
          reviewBatchUuid: null,
        ),
      ];
      fake.set(overview: fakeUploadsOverview([fakeUploadRow('a')]));
      await tester.pump();
      expect(find.text('Other'), findsOneWidget);
      expect(find.text('Choose folder'), findsNothing);
      await teardownTree(tester);
    });
  });

  group('Import without review, the tally and Try again', () {
    UploadRunLine run(
      String id, {
      String? tally,
      int? importFailed,
      String? reviewBatchUuid,
      List<String> reviewBatchUuids = const [],
    }) => UploadRunLine(
      runId: id,
      label: 'Run $id',
      line: null,
      offersCancel: false,
      tally: tally,
      importFailed: importFailed,
      reviewBatchUuid: reviewBatchUuid,
      reviewBatchUuids: reviewBatchUuids,
    );

    UploadBatchLine batch(
      String id, {
      String? tally,
      int? importFailed,
      String? reviewBatchUuid,
    }) => UploadBatchLine(
      batchUuid: id,
      title: 'Batch $id',
      tally: tally,
      importFailed: importFailed,
      reviewBatchUuid: reviewBatchUuid,
    );

    Finder tryAgain([int n = 5]) => find.text('Try again ($n)');

    testWidgets('the switch beside Add files shows the controls value and '
        'toggling it goes to the controls', (tester) async {
      await pumpPage(tester, fakeUploadsOverview(const []));
      expect(find.text('Import without review'), findsOneWidget);
      final key = find.byKey(const ValueKey('import-without-review'));
      expect(tester.widget<Switch>(key).value, isFalse);
      await tester.tap(key);
      await tester.pump();
      expect(fake.calls, ['setImportWithoutReview true']);
      fake.importWithoutReview = true;
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(tester.widget<Switch>(key).value, isTrue);
      await teardownTree(tester);
    });

    testWidgets('the switch works while offline', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview(
          const [],
          availability: UploadsAvailability.offline,
        ),
      );
      expect(
        tester
            .widget<Switch>(find.byKey(const ValueKey('import-without-review')))
            .onChanged,
        isNotNull,
      );
      await teardownTree(tester);
    });

    testWidgets('each run and each other batch shows its tally line', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [run('r1', tally: '5 files · 4 imported')],
      );
      fake.otherBatches = [batch('o1', tally: '3 files · 2 failed')];
      fake.set(overview: fakeUploadsOverview([fakeUploadRow('a')]));
      await tester.pump();
      expect(find.text('5 files · 4 imported'), findsOneWidget);
      expect(find.text('Batch o1'), findsOneWidget);
      expect(find.text('3 files · 2 failed'), findsOneWidget);
      await teardownTree(tester);
    });

    testWidgets('the two waiting lines show from the controls', (tester) async {
      await pumpPage(tester, fakeUploadsOverview(const []));
      expect(find.textContaining('waiting to be checked'), findsNothing);
      fake.waitingToCheckLine = '480 files waiting to be checked';
      fake.serverBusyLine =
          'The server is busy. Checking is slower until it is quieter.';
      fake.set(overview: fakeUploadsOverview(const []));
      await tester.pump();
      expect(find.text('480 files waiting to be checked'), findsOneWidget);
      expect(
        find.text(
          'The server is busy. Checking is slower until it is quieter.',
        ),
        findsOneWidget,
      );
      await teardownTree(tester);
    });

    testWidgets('Try again (5) on a run and on a batch calls the controls', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [run('r1', tally: 't', importFailed: 5)],
      );
      fake.otherBatches = [batch('o1', tally: 't', importFailed: 5)];
      fake.set(overview: fakeUploadsOverview([fakeUploadRow('a')]));
      await tester.pump();
      expect(tryAgain(), findsNWidgets(2));
      await tester.tap(tryAgain().first);
      await tester.tap(tryAgain().last);
      await tester.pump();
      expect(fake.calls, ['retryFailedImports r1', 'retryFailedImports o1']);
      await teardownTree(tester);
    });

    testWidgets('while a run is being sent again its own Try again is '
        'disabled and another line\'s is not', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [
          run('a', tally: 't', importFailed: 5),
          run('b', tally: 't', importFailed: 5),
        ],
      );
      fake.retrying.add('run:a');
      fake.set(overview: fakeUploadsOverview([fakeUploadRow('a')]));
      await tester.pump();
      bool enabled(Finder f) => tester.widget<TextButton>(f).onPressed != null;
      final buttons = find.widgetWithText(TextButton, 'Try again (5)');
      expect(enabled(buttons.first), isFalse);
      expect(enabled(buttons.last), isTrue);
      expect(tryAgain(), findsNWidgets(2));
      await teardownTree(tester);
    });

    testWidgets('no Try again for 0 failed imports or an unknown number', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [
          run('r1', tally: 't', importFailed: 0),
          run('r2', tally: 't'),
        ],
      );
      expect(find.textContaining('Try again'), findsNothing);
      await teardownTree(tester);
    });

    testWidgets('Try again is off while network actions are off', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a'),
        ], availability: UploadsAvailability.offline),
        runs: [run('r1', tally: 't', importFailed: 5)],
      );
      final button = tester.widget<TextButton>(
        find.widgetWithText(TextButton, 'Try again (5)'),
      );
      expect(button.onPressed, isNull);
      await teardownTree(tester);
    });

    testWidgets('while the server is unconfirmed, Review tags, Try again and '
        'Retry are off and say why; Add files stays on', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([
          fakeUploadRow('a', retry: true, enabled: false),
        ], transfersPaused: true),
        runs: [
          run('r1', tally: 't', importFailed: 2, reviewBatchUuid: 'b-run'),
        ],
      );
      const why = "Can't reach your server right now.";
      for (final label in ['Try again (2)', 'Review tags', 'Retry']) {
        final button = find.widgetWithText(TextButton, label);
        expect(
          tester.widget<TextButton>(button).onPressed,
          isNull,
          reason: label,
        );
        expect(
          find.ancestor(
            of: button,
            matching: find.byWidgetPredicate(
              (w) => w is Tooltip && w.message == why,
            ),
          ),
          findsOneWidget,
          reason: label,
        );
      }
      expect(
        tester
            .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Add files'),
            )
            .onPressed,
        isNotNull,
      );
      await teardownTree(tester);
    });

    testWidgets('Review tags on a run or batch line opens that batch with no '
        'start item', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [run('r1', tally: 't', reviewBatchUuid: 'b-run')],
      );
      fake.otherBatches = [batch('o1', tally: 't', reviewBatchUuid: 'o1')];
      fake.set(overview: fakeUploadsOverview([fakeUploadRow('a')]));
      await tester.pump();
      await tester.tap(find.text('Review tags').first);
      await tester.pumpAndSettle();
      expect(find.byType(UploadReviewPage), findsOneWidget);
      expect(review.calls, contains('start b-run - @r1'));
      await teardownTree(tester);
    });

    testWidgets('Review tags on an upload\'s line goes through every batch it '
        'lists, oldest first', (tester) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [
          run(
            'r1',
            tally: 't',
            reviewBatchUuid: 'b-1',
            reviewBatchUuids: ['b-1', 'b-2', 'b-3'],
          ),
        ],
      );
      await tester.tap(find.text('Review tags'));
      await tester.pumpAndSettle();
      expect(find.byType(UploadReviewPage), findsOneWidget);
      expect(review.calls, contains('start b-1 - +b-2,b-3 @r1'));
      await teardownTree(tester);

      // Another device's batch line is one batch: no more batches.
      await pumpPage(tester, fakeUploadsOverview([fakeUploadRow('a')]));
      fake.otherBatches = [batch('o1', tally: 't', reviewBatchUuid: 'o1')];
      fake.set(overview: fakeUploadsOverview([fakeUploadRow('a')]));
      await tester.pump();
      await tester.tap(find.text('Review tags'));
      await tester.pumpAndSettle();
      expect(review.calls, contains('start o1 -'));
      await teardownTree(tester);
    });

    testWidgets('no Review tags on a line without a batch to review', (
      tester,
    ) async {
      await pumpPage(
        tester,
        fakeUploadsOverview([fakeUploadRow('a')]),
        runs: [run('r1', tally: 't', importFailed: 5)],
      );
      expect(find.text('Review tags'), findsNothing);
      await teardownTree(tester);
    });
  });
}
