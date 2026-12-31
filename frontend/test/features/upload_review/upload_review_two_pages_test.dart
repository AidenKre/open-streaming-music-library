// One upload open in two reviews, each on a tab of its own: both show, keep and
// import what was typed last, whichever of them it was typed in.
import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/app/navigation.dart';

import 'upload_review_harness.dart';

void main() {
  _lastTypedTests();
  _keptInMemoryTests();
  _manyStepsTests();
}

final _first = OpenUploadReview(batchUuid: 'b-1');
final _second = OpenUploadReview(batchUuid: 'b-1', startAt: 'u2');

Future<void> _toFirst(UploadReviewHarness h) =>
    h.switchesTo(_first, ShellTab.home);

Future<void> _toSecond(UploadReviewHarness h) =>
    h.switchesTo(_second, ShellTab.library);

Map<String, Object?> _editIn(UploadReviewHarness h) => h.state.edit.toPayload();

/// Both reviews are open at the file 'u2', and the second is on screen.
Future<UploadReviewHarness> _twoReviews() async {
  final h = UploadReviewHarness(files: [file('u2'), file('u1')]);
  await _toFirst(h);
  h.commands.changeTag('title', 'First');
  await _toSecond(h);
  expect(h.fileOnScreen, 'u2');
  expect(_editIn(h), {'title': 'First'});
  return h;
}

void _lastTypedTests() {
  test('the first review shows and imports what was typed in the second, also '
      'before its files are read again', () async {
    final h = await _twoReviews();
    h.commands.changeTag('title', 'Second');
    final slow = h.review.snapshotGate = Completer();
    await _toFirst(h);
    expect(_editIn(h), {'title': 'Second'});

    h.commands.pressConfirm(h.shown);
    final (uuid, _, edit, _) = h.review.confirmed.single;
    expect(uuid, 'u2');
    expect(edit.toPayload(), {'title': 'Second'});
    slow.complete();
  });

  test('a letter typed in the first review keeps another field that was typed '
      'in the second', () async {
    final h = await _twoReviews();
    h.commands.changeTag('year', 2001);
    await _toFirst(h);
    h.commands.changeTag('title', 'First!');
    expect(_editIn(h), {'title': 'First!', 'year': 2001});
    expect(h.review.drafts['u2']!.toPayload(), {
      'title': 'First!',
      'year': 2001,
    });
  });
}

void _keptInMemoryTests() {
  test('edits that could not be stored are in both reviews, also after neither '
      'was on screen', () async {
    final h = await _twoReviews();
    h.review.saveError = Exception('disk');
    h.commands.changeTag('title', 'Only here');
    h.cover();
    await h.container.pump();
    h.uncover();
    expect(_editIn(h), {'title': 'Only here'});
    await _toFirst(h);
    expect(_editIn(h), {'title': 'Only here'});
    expect(h.review.drafts['u2']!.toPayload(), {'title': 'First'});
  });
}

void _manyStepsTests() {
  test('however the user types, moves and changes between the reviews, each '
      'file has what was typed last', () async {
    final random = Random(3);
    final h = await _twoReviews();
    final typed = {
      'u2': <String, Object?>{'title': 'First'},
      'u1': <String, Object?>{},
    };
    for (var step = 1; step <= 60; step++) {
      final onScreen = h.fileOnScreen!;
      switch (random.nextInt(4)) {
        case 0:
          typed[onScreen]!['title'] = 'Title $step';
          h.commands.changeTag('title', 'Title $step');
        case 1:
          typed[onScreen]!['year'] = 2000 + step;
          h.commands.changeTag('year', 2000 + step);
        case 2 when onScreen == 'u2':
          h.commands.pressNext();
          await h.showsFile('u1');
        case 2:
          h.commands.pressPrevious();
          await h.showsFile('u2');
        case _:
          await (h.opened == _first ? _toSecond(h) : _toFirst(h));
      }
      expect(_editIn(h), typed[h.fileOnScreen], reason: 'step $step');
    }
  });
}
