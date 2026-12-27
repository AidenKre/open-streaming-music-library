// The edits of each file: which survive, which go, and whether they are
// written into the file.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/metadata_edit.dart';

import 'upload_review_harness.dart';

void main() {
  _keptTests();
  _unreadTests();
  _droppedTests();
  _changeTests();
  _tagWritingTests();
}

Map<String, Object?> _editIn(UploadReviewHarness h) => h.state.edit.toPayload();

void _keptTests() {
  test('edits survive next, previous, a file that comes in front, and leaving '
      'the page', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    await h.opens();
    h.commands.changeTag('title', 'New u2');
    h.commands.pressNext();
    await h.showsFile('u1');
    expect(_editIn(h), isEmpty);
    h.commands.changeTag('year', null);
    h.commands.pressPrevious();
    await h.showsFile('u2');
    expect(_editIn(h), {'title': 'New u2'});

    h.review.snap = [file('u0'), file('u2'), file('u1')];
    h.commands.pressShowNewFiles();
    await h.shows((state) => state.positionText == 'File 2 of 3');
    expect(h.fileOnScreen, 'u2');
    expect(_editIn(h), {'title': 'New u2'});

    h.cover();
    h.uncover();
    expect(h.fileOnScreen, 'u2');
    expect(_editIn(h), {'title': 'New u2'});

    h.close();
    await h.container.pump();
    await h.opens();
    h.commands.pressNext();
    await h.showsFile('u2');
    expect(_editIn(h), {'title': 'New u2'});
    h.commands.pressNext();
    await h.showsFile('u1');
    expect(_editIn(h), {'year': null});
  });

  test('however the user moves and new files come, each file keeps its own '
      'edits and place', () async {
    final random = Random(7);
    final h = UploadReviewHarness(files: [file('u0')]);
    await h.opens();
    final titles = <String, String>{};
    for (var step = 1; step <= 60; step++) {
      final onScreen = h.fileOnScreen!;
      final at = h.review.snap.indexWhere((f) => f.itemUuid == onScreen);
      switch (random.nextInt(4)) {
        case 0:
          titles[onScreen] = 'Title $step';
          h.commands.changeTag('title', 'Title $step');
        case 1:
          final List<UploadItem> files = [...h.review.snap];
          files.insert(random.nextInt(files.length + 1), file('n$step'));
          h.review.snap = files;
          h.commands.pressShowNewFiles();
          await h.shows((s) => s.positionText!.endsWith('of ${files.length}'));
          expect(h.fileOnScreen, onScreen, reason: 'step $step');
        case 2 when at + 1 < h.review.snap.length:
          h.commands.pressNext();
          await h.showsFile(h.review.snap[at + 1].itemUuid);
        case 3 when at > 0:
          h.commands.pressPrevious();
          await h.showsFile(h.review.snap[at - 1].itemUuid);
      }
      final now = h.review.snap.indexWhere((f) => f.itemUuid == h.fileOnScreen);
      expect(
        (h.state.positionText, h.state.edit.values['title']),
        ('File ${now + 1} of ${h.review.snap.length}', titles[h.fileOnScreen]),
        reason: 'step $step',
      );
    }
    expect(titles.length, greaterThan(2));
  });

  test('a file is not shown before its edits are read', () async {
    final h = UploadReviewHarness(files: [file('u3'), file('u2'), file('u1')]);
    h.review.drafts['u2'] = const MetadataEdit.empty().set('title', 'Kept');
    await h.opens();
    final slow = h.review.draftGates['u2'] = Completer();
    h.commands.pressNext();
    h.commands.changeTag('title', 'Still u3');
    expect(h.fileOnScreen, 'u3');
    slow.complete();
    await h.showsFile('u2');
    expect(_editIn(h), {'title': 'Kept'});
    expect(h.review.drafts['u3']!.toPayload(), {'title': 'Still u3'});
  });

  test('a move that ends late does not undo the one after it', () async {
    final h = UploadReviewHarness(files: [file('u3'), file('u2'), file('u1')]);
    await h.opens();
    h.commands.pressNext();
    await h.showsFile('u2');
    final slow = h.review.draftGates['u1'] = Completer();
    h.commands
      ..pressNext()
      ..pressPrevious();
    await h.showsFile('u3');
    slow.complete();
    await slow.future;
    await h.container.pump();
    expect(h.fileOnScreen, 'u3');
  });
}

void _unreadTests() {
  test('edits that cannot be read are said so, stay on this device, and are '
      'read again when the file is shown again', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    h.review
      ..drafts['u2'] = const MetadataEdit.empty().set('title', 'Kept')
      ..draftError = Exception('locked');
    final state = await h.opens();
    expect(
      state.notice,
      "Couldn't load your edits of this file. It is shown with its own tags.",
    );
    expect(_editIn(h), isEmpty);
    expect(h.review.saved, isEmpty);

    h.review.draftError = null;
    h.commands.pressNext();
    expect((await h.showsFile('u1')).notice, isNull);
    h.commands.pressPrevious();
    expect((await h.showsFile('u2')).notice, isNull);
    expect(_editIn(h), {'title': 'Kept'});
  });

  test('a failed file whose edits cannot be read is not sent again without '
      'them', () async {
    final h = UploadReviewHarness(
      files: [file('u1', holdReason: 'import_failed')],
    );
    h.review.draftError = Exception('locked');
    expect((await h.opens()).file!.offersTryAgain, isFalse);
  });

  test('the summary of the duplicates is not made again for a letter that is '
      'typed', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    final before = (await h.opens()).duplicateSummary;
    h.commands.changeTag('title', 'New');
    expect(h.state.duplicateSummary, same(before));
    h.review.snap = [file('u2'), file('u1'), file('u0')];
    h.commands.pressShowNewFiles();
    final after = await h.shows((s) => s.positionText == 'File 1 of 3');
    expect(after.duplicateSummary, isNot(same(before)));
  });
}

void _droppedTests() {
  test('the edits of a file go when it is imported, was in the library '
      'already, or is cancelled', () async {
    for (final state in ['imported', 'duplicate', 'cancelled']) {
      final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
      await h.opens();
      h.commands.changeTag('title', 'New');
      h.commands.pressNext();
      await h.showsFile('u1');
      h.commands.changeTag('title', 'Stays');

      h.change(file('u2', state: state));
      h.commands.pressPrevious();
      await h.shows((s) => s.file!.name == 'u2.flac' && !s.file!.isEditable);
      expect(_editIn(h), isEmpty, reason: state);
      expect(h.review.drafts['u2']!.isEmpty, isTrue, reason: state);
      expect(h.review.drafts['u1']!.toPayload(), {'title': 'Stays'});
    }
  });

  test('they go as soon as the cancel is taken, and stay when it '
      'fails', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.commands.changeTag('title', 'New');
    h.review.cancelError = Exception('disk');
    h.commands.pressCancelFile(h.shown);
    await h.shows((state) => state.notice != null);
    expect(_editIn(h), {'title': 'New'});
    h.review.cancelError = null;
    h.commands.pressCancelFile(h.shown);
    await h.shows((state) => state.edit.isEmpty);
    expect(h.review.drafts['u1']!.isEmpty, isTrue);
  });
}

void _changeTests() {
  test('a value that is typed back is no edit, and only a file that waits for '
      'its review can be edited', () async {
    final h = UploadReviewHarness(files: [file('u1')]);
    await h.opens();
    h.commands
      ..changeTag('title', 'New')
      ..changeTag('year', 2001)
      ..changeTag('title', 'Old u1');
    expect(_editIn(h), {'year': 2001});
    expect(h.review.drafts['u1']!.toPayload(), {'year': 2001});

    h.change(file('u1', state: 'committing'));
    await h.shows((state) => !state.file!.isEditable);
    h.commands.changeTag('title', 'Late');
    expect(_editIn(h), {'year': 2001});
  });
}

void _tagWritingTests() {
  test('writing the tags is off for every file shown, also for one that is '
      'gone back to', () async {
    final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
    final first = (await h.opens()).tagWriting;
    expect((first.isOn, first.canChange), (false, true));
    expect(first.text, 'Your original file is never changed.');
    h.commands.setWritesTags(writesTags: true);
    expect(h.state.tagWriting.isOn, isTrue);
    h.commands.pressNext();
    expect((await h.showsFile('u1')).tagWriting.isOn, isFalse);
    h.commands.setWritesTags(writesTags: true);
    h.commands.pressPrevious();
    expect((await h.showsFile('u2')).tagWriting.isOn, isFalse);
  });

  test('a file that cannot take tags never sends it on, also when that is '
      'found out late', () async {
    final h = UploadReviewHarness(
      files: [file('u2', takesTags: null), file('u1', takesTags: false)],
    );
    final unknown = (await h.opens()).tagWriting;
    expect(unknown.canChange, isTrue);
    expect(unknown.text, startsWith("It isn't known yet"));
    h.commands.setWritesTags(writesTags: true);
    h.change(file('u2', state: 'validating'));
    await h.shows((state) => !state.file!.isEditable);
    h.change(file('u2', takesTags: false, version: 2));
    await h.shows((state) => !state.tagWriting.canChange);
    h.commands.pressConfirm(h.shown);
    await h.shows((state) => !state.isSending);

    h.commands.pressNext();
    final cannot = (await h.showsFile('u1')).tagWriting;
    expect((cannot.isOn, cannot.canChange), (false, false));
    expect(cannot.text, "This file type can't take written tags.");
    h.commands.setWritesTags(writesTags: true);
    h.commands.pressConfirm(h.shown);
    expect(
      [
        for (final (uuid, _, _, writesTags) in h.review.confirmed)
          (uuid, writesTags),
      ],
      [('u2', false), ('u1', false)],
    );
  });
}
