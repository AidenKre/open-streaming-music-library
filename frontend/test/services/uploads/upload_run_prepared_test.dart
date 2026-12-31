import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_run_store.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

/// A files run that found and prepared [prepared] files, with rows [byState].
UploadRunSummary _summary(
  Map<UploadItemState, int> byState, {
  String state = 'sending',
  int prepared = 3,
  int? leftOut,
  int? alreadyOnServer,
}) => UploadRunSummary(
  UploadRun(
    runId: 'r1',
    localBindingId: 'bind',
    kind: 'files',
    label: 'Selected files',
    rootPath: null,
    autoImport: false,
    state: state,
    filesFound: prepared,
    bytesFound: null,
    filesPrepared: prepared,
    alreadyOnServer: alreadyOnServer,
    leftOut: leftOut,
    notSentLimit: null,
    createdAt: 0,
    updatedAt: 0,
  ),
  byState,
);

void _preparedCountTests() {
  group('a sending upload with prepared files', () {
    test('has something left to do until all are counted, unless one waits '
        'for review', () {
      for (final counted in <Map<UploadItemState, int>>[
        {},
        {.imported: 2},
      ]) {
        final run = _summary(counted);
        expect(run.nothingLeftToDo, isFalse, reason: '$counted');
        expect(run.offersCancel, isTrue, reason: '$counted');
        expect(run.displayState, 'sending', reason: '$counted');
      }
      // Rows that ended long ago are deleted, also while one waits for review.
      for (final held in [
        UploadItemState.reviewReady,
        UploadItemState.duplicateConflict,
      ]) {
        final run = _summary({held: 1});
        expect(run.nothingLeftToDo, isTrue, reason: held.name);
        expect(run.displayState, 'done', reason: held.name);
      }
      // A stopped upload prepares no more, whatever it still holds.
      final stopped = _summary({}, state: 'stopped_at_limit');
      expect(stopped.nothingLeftToDo, isTrue);
    });

    test('counts those left out and those the server already had', () {
      final all = _summary({.imported: 1}, leftOut: 1, alreadyOnServer: 1);
      expect(all.nothingLeftToDo, isTrue);
      final oneMissing = _summary(
        {.imported: 1},
        prepared: 4,
        leftOut: 1,
        alreadyOnServer: 1,
      );
      expect(oneMissing.nothingLeftToDo, isFalse);
    });
  });
}

void main() {
  _preparedCountTests();
}
