import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/destination.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';
import 'uploads_harness.dart';

void main() {
  _entryTests();
  _cancelTests();
  _retryTests();
  _readAgainTests();
  _reviewTests();
}

Future<UploadsHarness> _open(
  List<UploadRunSummary> runs, {
  List<UploadBatchSummary> others = const [],
}) async {
  final h = await UploadsHarness.create();
  h.openPage();
  h.show(runs, others: others);
  return h;
}

extension on UploadsHarness {
  void show(
    List<UploadRunSummary> runs, {
    List<UploadBatchSummary> others = const [],
    bool isPaused = false,
  }) {
    final overview = uploadsOverview(runs);
    this.overview = UploadsOverview(
      availability: overview.availability,
      counts: overview.counts,
      runs: runs,
      otherBatches: others,
      transfersPaused: isPaused,
    );
  }
}

const _otherDevice = UploadBatchSummary(
  batchUuid: 'phone',
  title: 'Phone',
  tallyLine: '4 files · 2 imported',
  importFailed: 2,
  reviewBatchUuid: 'phone',
);

void _entryTests() {
  test('an upload offers what its state allows, and one that ended over the '
      'storage limit offers Dismiss while one that still sends offers '
      'Cancel', () async {
    final h = await _open(
      [
        uploadRun('ended', label: 'Jazz', notSentLimit: 3000, imported: 2),
        uploadRun('sends', label: 'Rock', notSentLimit: 1, queued: 2),
        uploadRun('waits', state: UploadRunState.needsFolder),
        uploadRun(
          'done',
          kind: UploadRunKind.files,
          state: UploadRunState.done,
          imported: 1,
        ),
      ],
      others: [_otherDevice],
    );
    expect(
      [for (final run in h.runsState.runs) run.isFolder],
      [true, true, true, false],
    );
    expect(
      [
        for (final run in h.runsState.runs)
          (run.id, run.offersCancel, run.offersDismiss, run.offersChooseFolder),
      ],
      [
        ('ended', false, true, false),
        ('sends', true, false, false),
        ('waits', true, false, true),
        ('done', false, false, false),
      ],
    );
    expect(
      h.runsState.runs.first.statusText,
      'Not uploaded, over your storage limit: 3,000 files',
    );
    expect(h.runsState.runs.first.failedImports, isNull);
    expect(h.runsState.otherDeviceUploads, const [
      UploadBatchEntry(
        id: 'phone',
        name: 'Phone',
        tallyText: '4 files · 2 imported',
        failedImports: 2,
        isRetryingImports: false,
        offersReview: true,
      ),
    ]);
  });
}

void _cancelTests() {
  test('the question asks the server when it opens, follows the upload, leaves '
      'out what is unknown, and goes with the upload', () async {
    final h = await _open([
      uploadRun('run', filesFound: 9, filesPrepared: 9, queued: 2),
      uploadRun('other', queued: 1),
    ]);
    expect(h.runsState.cancelQuestion, isNull);
    h.runs.pressCancelRun('run');
    expect(h.manager.calls, ['pollNow']);
    expect(
      h.runsState.cancelQuestion,
      const CancelRunQuestion(
        title: 'Cancel this upload?',
        text:
            'Files that are queued or still uploading are cancelled. '
            'Files that already finished uploading are kept.',
        confirmLabel: 'Cancel upload',
        closeLabel: 'Keep uploading',
      ),
    );

    h.show([
      uploadRun('other', queued: 1),
      uploadRun(
        'run',
        filesFound: 9,
        filesPrepared: 9,
        queued: 2,
        serverNeeds: 2,
        serverKeeps: 1007,
      ),
    ]);
    expect(
      h.runsState.cancelQuestion!.text,
      '2 files that are queued or uploading will be cancelled. '
      '1,007 files are kept.',
    );

    h.show([uploadRun('run', filesFound: 9, imported: 9)]);
    expect(
      h.runsState.cancelQuestion,
      const CancelRunQuestion(
        title: 'Cancel this upload?',
        text:
            'No file of this upload is queued or uploading. '
            'Nothing is left to cancel.',
        confirmLabel: null,
        closeLabel: 'Close',
      ),
    );
    h.runs.confirmCancelRun();
    expect(h.runsState.cancelQuestion, isNull);
    expect(h.manager.calls, ['pollNow']);
  });

  test('the question closes when its upload is gone or was cancelled, and does '
      'not come back with it', () async {
    final run = uploadRun('run', queued: 2);
    final h = await _open([run]);
    for (final without in [
      <UploadRunSummary>[],
      [uploadRun('run', state: UploadRunState.cancelled)],
    ]) {
      h.runs.pressCancelRun('run');
      expect(h.runsState.cancelQuestion, isNotNull);
      h.show(without);
      expect(h.runsState.cancelQuestion, isNull);
      h.show([run]);
      expect(h.runsState.cancelQuestion, isNull);
    }
    h.runs.confirmCancelRun();
    expect(h.manager.calls, ['pollNow', 'pollNow']);
  });

  test('Cancel upload cancels once, Keep uploading and a closed page nothing, '
      'and an upload that offers no cancel is not asked about', () async {
    final h = await _open([
      uploadRun('run', queued: 2),
      uploadRun('done', state: UploadRunState.done),
    ]);
    h.runs
      ..pressCancelRun('done')
      ..pressCancelRun('missing');
    expect(h.manager.calls, isEmpty);
    h.runs
      ..pressCancelRun('run')
      ..closeCancelQuestion()
      ..confirmCancelRun()
      ..pressCancelRun('run');
    await h.closePage();
    h.openPage();
    expect(h.runsState.cancelQuestion, isNull);

    final gate = h.manager.cancelGate = Completer();
    h.runs
      ..pressCancelRun('run')
      ..confirmCancelRun()
      ..confirmCancelRun()
      ..pressCancelRun('run')
      ..confirmCancelRun();
    gate.complete();
    await h.container.pump();
    expect(h.manager.calls.where((call) => call != 'pollNow'), [
      'cancelRun run',
    ]);
  });
}

void _retryTests() {
  test(
    'failed imports are sent again once for each upload, and the notice says '
    'how many',
    () async {
      final h = await _open(
        [
          uploadRun('run', importFailed: 3),
          uploadRun('none', importFailed: 0),
          uploadRun('unknown'),
        ],
        others: [_otherDevice],
      );
      final gate = h.manager.retryGate = Completer();
      h.manager
        ..retrySends = 2
        ..retryKept = 1;
      h.runs
        ..pressRetryRunImports('none')
        ..pressRetryRunImports('unknown')
        ..pressRetryRunImports('run')
        ..pressRetryRunImports('run')
        ..pressRetryBatchImports('phone');
      expect(h.manager.calls, [
        'retryFailedImports run',
        'retryFailedImports phone',
      ]);
      expect(
        [for (final run in h.runsState.runs) run.isRetryingImports],
        [true, false, false],
      );
      expect(h.runsState.otherDeviceUploads.single.isRetryingImports, isTrue);

      gate.complete();
      await h.showsNotice(
        '2 files were sent to be imported again. '
        '1 file you started editing was kept for review.',
      );
      expect(h.runsState.runs.first.isRetryingImports, isFalse);
      expect(h.runsState.otherDeviceUploads.single.isRetryingImports, isFalse);
    },
  );
}

void _readAgainTests() {
  group('after Retry', () {
    test('the uploads are read again as soon as the retry is answered, not '
        'before', () async {
      final h = await _open(
        [uploadRun('run', importFailed: 5)],
        others: [_otherDevice],
      );
      h.manager.retrySends = 5;
      for (final (press, sent) in [
        (() => h.runs.pressRetryRunImports('run'), 'run'),
        (() => h.runs.pressRetryBatchImports('phone'), 'phone'),
      ]) {
        final answer = h.manager.retryGate = Completer();
        h.manager.calls.clear();
        press();
        await h.container.pump();
        expect(h.manager.calls, ['retryFailedImports $sent']);
        answer.complete();
        await h.container.pump();
        expect(h.manager.calls, ['retryFailedImports $sent', 'pollNow']);
      }

      h.manager
        ..retryGate = null
        ..retryError = const FormatException('gone')
        ..calls.clear();
      h.runs.pressRetryRunImports('run');
      await h.container.pump();
      expect(h.manager.calls, ['retryFailedImports run', 'pollNow']);
    });
  });
}

void _reviewTests() {
  test('Review tags goes through every batch of the upload, oldest first, and '
      'opens nothing while the server cannot be used', () async {
    final runs = [
      uploadRun('run', reviewBatches: ['b9', 'b1', 'b5']),
      uploadRun('none'),
    ];
    final h = await _open(runs, others: [_otherDevice]);
    h.runs
      ..pressReviewRun('run')
      ..pressReviewRun('none')
      ..pressReviewBatch('phone')
      ..pressReviewBatch('missing');
    final opened = [
      OpenUploadReview(
        batchUuid: 'b9',
        runId: 'run',
        moreBatches: const ['b1', 'b5'],
      ),
      OpenUploadReview(batchUuid: 'phone'),
    ];
    expect(h.destinations, opened);

    h.show(runs, others: [_otherDevice], isPaused: true);
    h.runs
      ..pressReviewRun('run')
      ..pressReviewBatch('phone')
      ..pressRetryBatchImports('phone');
    expect(h.destinations, opened);
    expect(h.manager.calls, isEmpty);
  });
}
