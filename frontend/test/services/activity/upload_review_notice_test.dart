// When the closed banner of the uploads to review shows itself again.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_item_rules.dart';

import '../../helpers/activity_fakes.dart';

const _id = 'upload:review';

enum _Upload { none, preparing, sending, waitingForPick, submitted, importing }

/// The feed with a number of uploads to review, and perhaps an upload that is
/// not over.
class _Notice {
  final _feed = FakedActivityFeed();

  Future<void> report(int toReview, [_Upload upload = _Upload.none]) async {
    _feed.uploads = switch (upload) {
      _Upload.none => uploadsOverview([], readyForReview: toReview),
      _Upload.preparing => uploadsOverview([
        uploadRun('run', state: UploadRunState.preparing, filesFound: 900),
      ], readyForReview: toReview),
      _Upload.sending => uploadsOverview(
        [uploadRun('run', queued: 1)],
        readyForReview: toReview,
        inProgress: 1,
      ),
      _Upload.waitingForPick => uploadsOverview(
        [uploadRun('run', toPickAgain: 1)],
        readyForReview: toReview,
        needsAttention: 1,
      ),
      _Upload.submitted => uploadsInStates({
        .reviewReady: toReview,
        .reviewSubmitted: 1,
      }),
      _Upload.importing => uploadsInStates({
        .reviewReady: toReview,
        .committing: 1,
      }),
    };
    await _feed.items();
  }

  void close() => _feed.closeBanner(_id);

  /// Whether the banner is closed; null when nothing is to review.
  Future<bool?> isClosed() async => (await _feed.items())
      .where((item) => item.id == _id && !item.cleared)
      .firstOrNull
      ?.dismissedFromBanner;

  Future<bool?> isClosedAt(
    int toReview, [
    _Upload upload = _Upload.none,
  ]) async {
    await report(toReview, upload);
    return isClosed();
  }
}

void _numberTests() {
  test('it stays closed until there are more than when it was closed, also '
      'when an import is refused', () async {
    final notice = _Notice();
    await notice.report(7);
    expect(await notice.isClosedAt(5), isFalse);
    notice.close();
    expect(await notice.isClosedAt(4, _Upload.importing), isTrue);
    expect(await notice.isClosedAt(5), isTrue);
    expect(await notice.isClosedAt(6), isFalse);

    // The only one is being imported, and the import is refused.
    expect(await notice.isClosedAt(1), isFalse);
    notice.close();
    expect(await notice.isClosedAt(0, _Upload.submitted), isNull);
    expect(await notice.isClosedAt(0, _Upload.importing), isNull);
    expect(await notice.isClosedAt(1), isTrue);
    expect(await notice.isClosedAt(2), isFalse);
  });

  test('once the files it was closed for were imported, fewer new ones open it '
      'again', () async {
    for (final left in [0, 2]) {
      final notice = _Notice();
      await notice.report(10);
      notice.close();
      await notice.report(left, _Upload.importing);
      await notice.report(left);
      expect(await notice.isClosedAt(8), isFalse, reason: '$left left');
    }
  });
}

void _uploadingTests() {
  test('it comes back once while an upload raises the number file by file, '
      'and again for what came after once that has ended', () async {
    final notice = _Notice();
    await notice.report(5);
    notice.close();
    expect(await notice.isClosedAt(5, _Upload.preparing), isTrue);
    expect(await notice.isClosedAt(6, _Upload.preparing), isFalse);
    notice.close();
    expect(await notice.isClosedAt(7, _Upload.preparing), isTrue);
    expect(await notice.isClosedAt(8, _Upload.sending), isTrue);
    expect(await notice.isClosedAt(8), isFalse);

    notice.close();
    expect(await notice.isClosedAt(9, _Upload.sending), isFalse);
    notice.close();
    expect(await notice.isClosedAt(9), isTrue);

    // One that only waits for a file to be picked again holds nothing back.
    for (final toReview in [10, 11]) {
      expect(
        await notice.isClosedAt(toReview, _Upload.waitingForPick),
        isFalse,
      );
      notice.close();
    }
  });
}

/// Random numbers to review, with uploads that begin and end, and a person who
/// closes the open banner now and then.
Future<void> _checkManySteps(int seed) async {
  final random = Random(seed);
  final notice = _Notice();
  int? closedAt;
  var openings = 0;
  var isUploading = false;
  for (var step = 0; step < 40; step++) {
    if (random.nextInt(6) == 0) isUploading = !isUploading;
    if (!isUploading) openings = 0;
    final toReview = random.nextInt(9);
    final isClosed = await notice.isClosedAt(
      toReview,
      isUploading ? _Upload.sending : _Upload.none,
    );
    final reason = 'seed $seed, step $step: $toReview, closed at $closedAt';
    final isAbove = closedAt != null && toReview > closedAt;
    if (closedAt != null && isClosed == false) {
      expect(isAbove, isTrue, reason: reason);
      closedAt = null;
      if (isUploading) openings++;
    }
    expect(
      closedAt != null && isAbove && !isUploading,
      isFalse,
      reason: reason,
    );
    expect(openings, lessThanOrEqualTo(1), reason: reason);
    if (closedAt != null) closedAt = min(closedAt, toReview);
    if (isClosed == false && random.nextBool()) {
      notice.close();
      closedAt = toReview;
    }
  }
}

void _manyStepsTests() {
  test(
    'over many steps it opens only for more than were left since it was '
    'closed, once in each upload, and is never closed above that at rest',
    () async {
      for (var seed = 0; seed < 25; seed++) {
        await _checkManySteps(seed);
      }
    },
  );
}

void main() {
  _numberTests();
  _uploadingTests();
  _manyStepsTests();
}
