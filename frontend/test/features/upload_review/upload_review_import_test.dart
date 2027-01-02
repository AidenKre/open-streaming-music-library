// What the buttons of a file send to the model, and what they say of a file
// that is not what was pressed for.
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_types.dart'
    show RetryOutcome, UploadIntentMissing;
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/fake_uploads_api.dart' show apiError;
import 'upload_review_harness.dart';

void main() {
  _importTests();
  _changedFileTests();
  _cancelTests();
  _tryAgainTests();
  _nextWaitingTests();
}

const _changed =
    'This file changed while you were choosing. Check it and import again.';

/// What was asked of the model beside reads.
List<String> _sent(UploadReviewHarness h) => [
  for (final call in h.review.calls)
    if (!call.startsWith('snapshot') && !call.startsWith('item')) call,
];

void _importTests() {
  test('confirm sends the version on screen with its edits and the switch, '
      'once', () async {
    final h = UploadReviewHarness(files: [file('u1', version: 4)]);
    await h.opens();
    h.commands
      ..changeTag('title', 'New')
      ..setWritesTags(writesTags: true);
    final sending = h.review.submitGate = Completer();
    h.commands
      ..pressConfirm(h.shown)
      ..pressConfirm(h.shown)
      ..pressSkip(h.shown)
      ..pressCancelFile(h.shown);
    expect(h.state.isSending, isTrue);
    expect(h.state.notice, isNull);
    expect(
      (
        h.state.file!.canConfirm,
        h.state.file!.canSkip,
        h.state.file!.canCancel,
      ),
      (false, false, false),
    );
    sending.complete();
    await h.shows((state) => !state.isSending);
    final (uuid, version, edit, writesTags) = h.review.confirmed.single;
    expect((uuid, version, writesTags), ('u1', 4, true));
    expect(edit.toPayload(), {'title': 'New'});
    expect(_sent(h), ['confirm u1 v4']);
  });

  test('skip imports the file without its edits', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.commands
      ..changeTag('title', 'New')
      ..pressSkip(h.shown);
    await h.shows((state) => !state.isSending);
    expect(_sent(h), ['skip u1 v1']);
  });

  test('while the server cannot be reached nothing is sent, and the notice '
      'says why', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    final shown = h.shown;
    h.overview = uploadsOverview(
      const [],
      availability: UploadsAvailability.offline,
    );
    await h.shows((state) => !state.file!.canConfirm);
    h.commands.pressConfirm(shown);
    expect(h.state.notice, endsWith('. Nothing was imported.'));
    expect(_sent(h), isEmpty);
  });
}

void _changedFileTests() {
  test('a file that changed after it was drawn is shown again with a notice, '
      'and not imported', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    final drawn = h.shown;
    h.change(file('u2', state: 'validating'));
    await h.shows((state) => !state.file!.isEditable);
    h.commands.pressConfirm(drawn);
    expect(h.state.notice, _changed);
    h.commands.dismissNotice();

    h.change(file('u2', version: 2));
    await h.shows((state) => state.file!.shown.reviewVersion == 2);
    h.commands.pressConfirm(drawn);
    expect(h.state.notice, _changed);
    h.commands.dismissNotice();
    h.commands.pressSkip(drawn);
    expect(h.state.notice, _changed);

    h.commands.pressNext();
    final other = await h.showsFile('u1');
    expect(other.notice, isNull);
    h.commands.pressConfirm(drawn);
    expect(h.state.notice, _changed);
    expect(_sent(h), isEmpty);
  });

  test('a file that the server says has changed is read again', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.commands.changeTag('title', 'New');
    h.review.submitError = apiError(409, 'upload_review_version_conflict');
    h.review.server['u1'] = file('u1', version: 2);
    h.commands.pressConfirm(h.shown);
    final state = await h.shows(
      (state) => state.file!.shown.reviewVersion == 2,
    );
    expect(
      state.notice,
      'This file changed on the server since you opened it. Check it and '
      'confirm again.',
    );
    expect(state.edit.toPayload(), {'title': 'New'});
    expect((state.isSending, state.file!.canConfirm), (false, true));
  });

  test('a file this device has no record of is said so, and the files are '
      'read again', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.review.submitError = const UploadIntentMissing();
    h.review.snap = [file('u0'), file('u1')];
    h.commands.pressConfirm(h.shown);
    final state = await h.shows((state) => state.notice != null);
    expect(state.notice, startsWith("This file isn't in this device's list"));
    expect(state.positionText, 'File 2 of 2');
  });
}

void _cancelTests() {
  test('cancel takes the file that was drawn, also offline, and not the one '
      'that is on screen by then', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    final drawn = h.shown;
    h.overview = uploadsOverview(
      const [],
      availability: UploadsAvailability.offline,
    );
    h.commands.pressNext();
    await h.showsFile('u1');
    h.commands.pressCancelFile(drawn);
    h.commands.pressCancelFile(h.shown);
    expect(_sent(h), ['cancel u1']);
    h.change(file('u1', state: 'cancelled'));
    await h.shows((state) => !state.file!.canCancel);
    h.commands.pressCancelFile(h.shown);
    expect(_sent(h), ['cancel u1']);
  });
}

void _tryAgainTests() {
  test('try again imports a file whose import failed as it is, until it is '
      'edited', () async {
    final h = UploadReviewHarness(
      files: [file('u1', holdReason: 'import_failed')],
    );
    expect((await h.opens()).file!.offersTryAgain, isTrue);
    h.commands.changeTag('title', 'New');
    expect(h.state.file!.offersTryAgain, isFalse);
    h.commands.pressTryAgainFile(h.shown);
    h.commands.changeTag('title', 'Old u1');
    h.commands.pressTryAgainFile(h.shown);
    await h.shows((state) => !state.isSending);
    expect(_sent(h), ['skip u1 v1']);
  });

  test('try again sends a file again that the server lost, and says why that '
      'did not work', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.change(file('u1', state: 'failed'), errorCode: 'upload_source_missing');
    await h.shows((state) => state.file!.offersTryAgain);
    h.review.retryOutcome = RetryOutcome.notRetryable;
    h.commands.pressTryAgainFile(h.shown);
    final state = await h.shows((state) => state.notice != null);
    expect(state.notice, "This file can't be retried.");
    expect(_sent(h), ['backToReview u1']);
  });

  test('what became of a file that is not on screen any more is told with its '
      'name', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    h.change(file('u2', state: 'failed'), errorCode: 'upload_source_missing');
    await h.shows((state) => state.file!.offersTryAgain);
    h.review.retryOutcome = RetryOutcome.notRetryable;
    final answer = h.review.retryGate = Completer();
    h.commands
      ..pressTryAgainFile(h.shown)
      ..pressNext();
    await h.showsFile('u1');
    answer.complete();
    final state = await h.shows((state) => state.notice != null);
    expect(state.notice, "u2.flac: This file can't be retried.");
  });
}

/// The import of [uuid] ends, and this device hears of it.
void _imports(UploadReviewHarness h, String uuid) =>
    h.change(file(uuid, state: 'imported', track: 't-$uuid'));

void _nextWaitingTests() {
  group('after an import', () {
    test('the review goes from the end on to the file that still waits at the '
        'start', () async {
      final h = UploadReviewHarness(
        files: [
          file('u10', state: 'duplicate_conflict'),
          for (var n = 9; n > 0; n--) file('u$n'),
        ],
        opened: OpenUploadReview(batchUuid: 'b-1', startAt: 'u6'),
      );
      expect((await h.opens()).positionText, 'File 5 of 10');
      for (var n = 6; n > 1; n--) {
        _imports(h, 'u$n');
        await h.showsFile('u${n - 1}');
      }
      _imports(h, 'u1');
      expect((await h.showsFile('u10')).positionText, 'File 1 of 10');
    });

    test('files imported before are passed over, and stay reachable after the '
        'files were read again', () async {
      final h = UploadReviewHarness(
        files: [for (var n = 5; n > 0; n--) file('u$n')],
        opened: OpenUploadReview(batchUuid: 'b-1', startAt: 'u3'),
      );
      await h.opens();
      _imports(h, 'u3');
      await h.showsFile('u2');
      h.commands.pressPrevious();
      await h.showsFile('u3');
      h.commands.pressPrevious();
      await h.showsFile('u4');
      _imports(h, 'u4');
      await h.showsFile('u2');

      h.review.snap = [...h.review.snap, file('u0')];
      h.commands.pressShowNewFiles();
      await h.shows((state) => state.positionText == 'File 4 of 6');
      h.commands.pressPrevious();
      expect((await h.showsFile('u3')).positionText, 'File 3 of 6');
    });

    test('the review stays on the last file that waited, with its '
        'outcome', () async {
      final h = UploadReviewHarness(
        files: [file('u3'), file('u2'), file('u1')],
        opened: OpenUploadReview(batchUuid: 'b-1', startAt: 'u1'),
      );
      await h.opens();
      _imports(h, 'u1');
      await h.showsFile('u3');
      _imports(h, 'u3');
      await h.showsFile('u2');
      final before = h.review.calls.length;
      _imports(h, 'u2');
      final state = await h.shows(
        (state) => state.outcome?.text == '“u2.flac” was imported',
      );
      expect((h.fileOnScreen, state.file!.isDone), ('u2', true));
      // No other file was gone to: a move reads its file at once.
      expect(h.review.calls.skip(before), ['item u2']);
    });
  });
}
