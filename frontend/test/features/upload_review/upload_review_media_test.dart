// The picture and the preview of the file on screen, and the suggestions for
// its tags. testWidgets where fake time is needed.
import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/audio_preview.dart';
import 'package:frontend/services/uploads/uploads_overview.dart';

import '../../helpers/activity_fakes.dart';
import '../../helpers/duplicate_check_fixtures.dart';
import 'upload_review_harness.dart';

void main() {
  _pictureTests();
  _previewTests();
  _leavingTests();
  _otherPagesPreviewTests();
  _pauseTests();
  _suggestionTests();
}

final _bytes = Uint8List.fromList([1, 2, 3]);

void _pictureTests() {
  test('the picture is asked for once, and one that comes after a move is '
      'dropped', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    expect((await h.opens()).picture, isNull);
    h.commands.changeTag('title', 'New');
    h.review.snap = [file('u2', version: 2), file('u1')];
    h.commands.pressShowNewFiles();
    await h.shows((state) => state.file!.shown.reviewVersion == 2);
    final [(first, late)] = h.review.pictures;
    expect(first, 'u2');

    h.commands.pressNext();
    await h.showsFile('u1');
    final (second, inTime) = h.review.pictures.last;
    expect((second, h.review.pictures.length), ('u1', 2));
    inTime.complete(_bytes);
    await h.shows((state) => state.picture == UploadPicture('u1', _bytes));
    late.complete(Uint8List.fromList([9]));
    await late.future;
    await h.container.pump();
    expect(h.state.picture, UploadPicture('u1', _bytes));

    h.commands.pressPrevious();
    expect((await h.showsFile('u2')).picture, isNull);
  });

  test('a file without a picture is no error', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    final (_, answer) = h.review.pictures.single;
    answer.complete(null);
    await answer.future;
    await h.container.pump();
    expect((h.state.picture, h.state.notice), (null, null));
    expect(h.state.status, const ReadyStatus());
    expect(h.review.pictures, hasLength(1));
  });
}

void _previewTests() {
  test('the file on screen plays, pauses and goes on, and stops when the '
      'user moves', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    expect((await h.opens()).preview.isOn, isTrue);
    h.commands.pressPreview();
    await h.shows((state) => state.preview.isPlaying);
    h.commands.pressPreview();
    await h.shows((state) => !state.preview.isPlaying);
    h.commands.pressPreview();
    await h.shows((state) => state.preview.isPlaying);
    expect(h.player.asked, ['play file u2', 'pause', 'resume']);

    // Before the next file's edits are read.
    final slow = h.review.draftGates['u1'] = Completer();
    h.commands.pressNext();
    expect((h.fileOnScreen, h.player.shown), ('u2', null));
    h.commands.pressPreview();
    slow.complete();
    await h.showsFile('u1');
    expect(h.player.shown, isNull);
    h.commands.pressPreview();
    expect(h.player.asked.last, 'play file u1');
    h.commands.pressPrevious();
    expect(h.player.shown, isNull);
  });

  test('it stops when the page is covered, and when it is left', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    for (final leave in [h.cover, h.close]) {
      await h.opens();
      h.commands.pressPreview();
      expect(h.player.shown, const StagedUploadPreview('u1'));
      final stopped = h.player.closed();
      leave();
      await stopped;
      expect(h.player.shown, isNull);
    }
  });

  test('what does not play says why, and a file that cannot be reached is '
      'not asked for', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.player.show(const StagedUploadPreview('u1'), PreviewStatus.failed);
    final failed = await h.shows((state) => state.preview.message != null);
    expect(failed.preview.message, "Preview couldn't play");
    h.overview = uploadsOverview(
      const [],
      availability: UploadsAvailability.offline,
    );
    await h.shows((state) => !state.preview.isOn);
    h.commands.pressPreview();
    expect(h.player.asked, isEmpty);
  });
}

void _leavingTests() {
  test('the preview ends when the page is closed, also while it still slides '
      'out', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.commands.pressPreview();
    expect(h.player.shown, const StagedUploadPreview('u1'));
    h.slidesOut();
    await h.container.pump();
    expect(h.player.shown, isNull);
  });

  test(
    'a new position of the preview gives no new state of the review',
    () async {
      final h = UploadReviewHarness(files: [file('u1')]);
      await h.opens();
      h.commands.pressPreview();
      await h.shows((state) => state.preview.isPlaying);
      var states = 0;
      h.container.listen(
        uploadReviewStateProvider(h.opened),
        (_, _) => states++,
      );
      h.player.show(
        const StagedUploadPreview('u1'),
        PreviewStatus.playing,
        position: const Duration(seconds: 3),
      );
      await h.container.pump();
      expect(states, 0);
      h.slidesOut();
      await h.container.pump();
      expect(h.player.shown, isNull);
    },
  );
}

void _otherPagesPreviewTests() {
  test('a file that ends while another page is drawn leaves the preview of '
      'that page alone', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    h
      ..cover()
      ..player.show(const LibraryTrackPreview('t-9'), PreviewStatus.playing)
      ..change(file('u2', state: 'imported'));
    await h.showsFile('u1');
    expect(h.player.shown, const LibraryTrackPreview('t-9'));
  });

  test('a possible duplicate that plays stops when the user moves', () async {
    final h = UploadReviewHarness(
      files: [
        file('u2', matches: [libraryMatchJson('t-1')]),
        file('u1'),
      ],
    );
    await h.opens();
    h.choices.pressPlayTrack('t-1');
    expect(h.player.shown, const LibraryTrackPreview('t-1'));
    h.commands.pressNext();
    expect(h.player.shown, isNull);
  });
}

void _pauseTests() {
  test('a preview that plays can be paused once the server cannot be '
      'reached, but not begun again', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    h.commands.pressPreview();
    h.overview = uploadsOverview(
      const [],
      availability: UploadsAvailability.offline,
    );
    final state = await h.shows((state) => !state.file!.canConfirm);
    expect((state.preview.isPlaying, state.preview.isOn), (true, true));
    h.commands.pressPreview();
    await h.shows((state) => !state.preview.isOn);
    h.commands.pressPreview();
    expect(h.player.asked, ['play file u2', 'pause']);
    h.commands.pressNext();
    await h.showsFile('u1');
    expect(h.player.shown, isNull);
  });
}

void _suggestionTests() {
  testWidgets('five letters typed fast ask for suggestions once, and an '
      'answer that comes after a move changes nothing', (tester) async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')])..open();
    await tester.pump();
    expect(h.fileOnScreen, 'u2');
    final commands = h.commands;
    for (final text in ['M', 'Mi', 'Mir', 'Mira', 'Miran']) {
      commands.changeTag('artist', text);
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(h.library.asked, isEmpty);
    await tester.pump(const Duration(milliseconds: 150));
    expect(h.library.asked, [('artist', 'Miran')]);
    h.library.answer(0, ['Miranda']);
    await tester.pump();
    expect(h.state.suggestions!.texts, ['Miranda']);

    commands.changeTag('artist', 'Mirand');
    await tester.pump(const Duration(milliseconds: 250));
    commands.pressNext();
    await tester.pump();
    expect((h.fileOnScreen, h.state.suggestions), ('u1', null));
    h.library.answer(1, ['Miranda']);
    await tester.pump();
    expect(h.state.suggestions, isNull);
    expect(h.library.asked, hasLength(2));
    h.container.dispose();
    await tester.pump();
  });
}
