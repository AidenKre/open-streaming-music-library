import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';

import '../../helpers/activity_fakes.dart';

void _preparedCountTests() {
  group('a sending upload with prepared files', () {
    test('has something left to do until all are counted, unless one waits '
        'for review', () {
      for (final imported in [0, 2]) {
        final run = uploadRun('r1', filesPrepared: 3, imported: imported);
        expect(run.nothingLeftToDo, isFalse, reason: '$imported');
        expect(run.offersCancel, isTrue, reason: '$imported');
        expect(run.displayState, UploadRunState.sending, reason: '$imported');
      }
      // Rows that ended long ago are deleted, also while one waits for review.
      for (final run in [
        uploadRun('r1', filesPrepared: 3, forReview: 1),
        uploadRun('r1', filesPrepared: 3, duplicatesToCheck: 1),
      ]) {
        expect(run.nothingLeftToDo, isTrue);
        expect(run.displayState, UploadRunState.done);
      }
      // A stopped upload prepares no more, whatever it still holds.
      final stopped = uploadRun(
        'r1',
        state: UploadRunState.stoppedAtLimit,
        filesPrepared: 3,
      );
      expect(stopped.nothingLeftToDo, isTrue);
      // It offers no Cancel for a file the server is only checking.
      final checked = uploadRun(
        'r1',
        state: UploadRunState.stoppedAtLimit,
        checking: 1,
      );
      expect(checked.nothingLeftToDo, isFalse);
      expect(checked.offersCancel, isFalse);
    });

    test('counts those left out and those the server already had', () {
      final all = uploadRun(
        'r1',
        filesPrepared: 3,
        imported: 1,
        leftOut: 1,
        alreadyOnServer: 1,
      );
      expect(all.nothingLeftToDo, isTrue);
      final oneMissing = uploadRun(
        'r1',
        filesPrepared: 4,
        imported: 1,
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
