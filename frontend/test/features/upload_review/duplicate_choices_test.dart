// The answers about a possible duplicate: which are offered, and what each
// one does.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_duplicate_answer.dart';
import 'package:frontend/models/upload_duplicate_banners.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/duplicate_check_fixtures.dart';
import 'upload_review_harness.dart';

void main() {
  _answerTests();
  _conflictTests();
  _batchTests();
  _playTests();
}

const _use = DuplicateAnswer.useExistingTrack;
const _separate = DuplicateAnswer.importAsSeparateTrack;
const _both = DuplicateAnswer.importBoth;
const _cancel = DuplicateAnswer.cancelFile;

List<DuplicateAnswer> _on(List<DuplicateAnswerButton>? buttons) => [
  for (final button in buttons ?? const <DuplicateAnswerButton>[])
    if (button.isOn) button.answer,
];

void _answerTests() {
  test('the same audio as a track and as another file needs both '
      'answers', () async {
    final matches = [libraryMatchJson('t-1'), stagedMatchJson('u9')];
    final h = UploadReviewHarness(files: [file('u1', matches: matches)]);
    await h.opens();
    final asked = h.choicesState;
    expect(_on(asked.answers[DuplicateBannerKind.exactLibrary]), [
      _use,
      _separate,
    ]);
    expect(_on(asked.answers[DuplicateBannerKind.exactStaged]), [
      _both,
      _cancel,
    ]);
    expect(asked.chosenTexts, isEmpty);
    expect((h.state.file!.canConfirm, h.state.file!.canSkip), (false, false));

    h.choices.pressAnswer(h.shown, _separate);
    expect(h.state.file!.canConfirm, isFalse);
    final half = h.choicesState;
    expect(_on(half.answers[DuplicateBannerKind.exactLibrary]), [_use]);
    expect(half.chosenTexts, {
      DuplicateBannerKind.exactLibrary:
          'Confirm this file to import it as a separate track.',
    });

    h.choices.pressAnswer(h.shown, _both);
    expect((h.state.file!.canConfirm, h.state.file!.canSkip), (true, true));
    expect(
      h.choicesState.chosenTexts[DuplicateBannerKind.exactStaged],
      'Confirm this file to import it too.',
    );
    expect(_on(h.choicesState.answers[DuplicateBannerKind.exactStaged]), [
      _cancel,
    ]);

    h.change(file('u1', state: 'committing', matches: matches));
    await h.shows((state) => state.file!.isImporting);
    expect(h.choicesState.chosenTexts, isEmpty);
  });

  test('using the track in the library closes the file with it, and '
      'cancelling takes the file away', () async {
    final h = UploadReviewHarness(
      files: [
        file('u2', version: 3, matches: [libraryMatchJson('t-1')]),
        file('u1', matches: [stagedMatchJson('u9')]),
      ],
    );
    await h.opens();
    final drawn = h.shown;
    h.choices
      ..pressAnswer(drawn, _both)
      ..pressAnswer((itemUuid: 'u2', reviewVersion: 2), _use)
      ..pressAnswer(drawn, _use);
    await h.shows((state) => !state.isSending);
    h.commands.pressNext();
    await h.showsFile('u1');
    h.choices
      ..pressAnswer(drawn, _cancel)
      ..pressAnswer(h.shown, _cancel);
    expect(
      h.review.calls.where(
        (c) => c.startsWith(RegExp('resolve|cancel|choose')),
      ),
      ['resolve u2 v3 t-1', 'cancel u1'],
    );
  });

  test('a match by sound needs no answer; one in the library offers not to '
      'import', () async {
    final h = UploadReviewHarness(
      files: [
        file(
          'u1',
          matches: [
            libraryMatchJson('t-1', kind: 'fingerprint', score: .8),
            stagedMatchJson('u9', kind: 'fingerprint', score: .9),
          ],
        ),
      ],
    );
    expect((await h.opens()).file!.canConfirm, isTrue);
    expect(
      _on(h.choicesState.answers[DuplicateBannerKind.fingerprintLibrary]),
      [DuplicateAnswer.dontImport],
    );
    expect(
      h.choicesState.answers[DuplicateBannerKind.fingerprintStaged],
      isEmpty,
    );
    h.choices.pressAnswer(h.shown, DuplicateAnswer.dontImport);
    await h.shows((state) => !state.isSending);
    expect(h.review.calls, contains('resolve u1 v1 t-1'));
  });

  test('while the server cannot be reached only cancelling is on', () async {
    final h = UploadReviewHarness(
      files: [
        file('u1', matches: [libraryMatchJson('t-1'), stagedMatchJson('u9')]),
      ],
    );
    await h.opens();
    h.overview = uploadsOverview(
      const [],
      availability: UploadsAvailability.offline,
    );
    final state = await h.offers((state) => !state.canPlayTracks);
    expect(_on(state.answers[DuplicateBannerKind.exactLibrary]), isEmpty);
    expect(_on(state.answers[DuplicateBannerKind.exactStaged]), [_cancel]);
    h.choices.pressAnswer(h.shown, _separate);
    expect(h.review.chosen, isEmpty);
  });
}

void _conflictTests() {
  test('a duplicate that is found after confirm can be used, or sent back to '
      'review', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    expect(h.choicesState.conflictAnswers, isEmpty);
    h.commands.pressConfirm(h.shown);
    h.change(
      file(
        'u1',
        state: 'duplicate_conflict',
        version: 2,
        conflicts: [libraryMatchJson('t-new')],
      ),
    );
    final state = await h.offers(
      (state) => _on(state.conflictAnswers).length == 2,
    );
    expect(_on(state.conflictAnswers), [_use, DuplicateAnswer.backToReview]);
    expect(h.state.file!.conflict!.rows.single.trackUuid, 't-new');
    expect(h.state.file!.canConfirm, isFalse);

    h.choices.pressAnswer(h.shown, _use);
    await h.shows((state) => !state.isSending);
    h.review.server['u1'] = file('u1', version: 3);
    h.choices.pressAnswer(h.shown, DuplicateAnswer.backToReview);
    await h.shows((state) => state.file!.shown.reviewVersion == 3);
    expect(h.review.calls.where((c) => c.startsWith(RegExp('resolve|back'))), [
      'resolve u1 v2 t-new',
      'backToReview u1',
    ]);
  });
}

void _batchTests() {
  test('a file of another batch of the review is one of the same '
      'upload', () async {
    final h = UploadReviewHarness(
      opened: OpenUploadReview(batchUuid: 'b-1', moreBatches: const ['b-2']),
    );
    h.review.snapByBatch.addAll({
      'b-1': [
        file(
          'u1',
          matches: [
            stagedMatchJson('u9', filename: 'nine.flac', batchUuid: 'b-2'),
          ],
        ),
      ],
      'b-2': [file('u9', batch: 'b-2')],
    });
    final state = await h.opens();
    expect(
      state.file!.duplicates.banners.single.headline,
      'Same audio as nine.flac in this upload',
    );
    expect(
      state.duplicateSummary!.line,
      '1 file may be a duplicate within this upload',
    );
  });
}

void _playTests() {
  test('a track that matches can be played and paused, and stops when the '
      'file changes', () async {
    final h = UploadReviewHarness(
      files: [
        file('u2', matches: [libraryMatchJson('t-1'), libraryMatchJson('t-2')]),
        file('u1'),
      ],
    );
    await h.opens();
    h.choices.pressPlayTrack('t-2');
    await h.offers((state) => state.playingTrackUuid == 't-2');
    expect(h.state.preview.isPlaying, isFalse);
    h.choices.pressPlayTrack('t-2');
    await h.offers((state) => state.playingTrackUuid == null);
    h.choices
      ..pressPlayTrack('t-2')
      ..pressPlayTrack('t-other');
    await h.offers((state) => state.playingTrackUuid == 't-2');
    expect(h.player.asked, ['play track t-2', 'pause', 'resume']);
    h.commands.pressNext();
    await h.showsFile('u1');
    expect(h.player.shown, isNull);
  });
}
