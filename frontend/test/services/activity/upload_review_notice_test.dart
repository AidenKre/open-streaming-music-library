// When the closed banner of the uploads to review shows itself again.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import '../../helpers/activity_fakes.dart';

const _id = 'upload:review';

/// The feed with a number of uploads to review, and perhaps an upload that is
/// still sending its files.
class _Notice {
  final _feed = FakedActivityFeed();

  Future<void> report(int toReview, {bool isUploading = false}) async {
    _feed.uploads = uploadsOverview([
      if (isUploading) uploadRun('run', filesFound: 900, queued: 1),
    ], readyForReview: toReview);
    await _feed.items();
  }

  void close() => _feed.closeBanner(_id);

  /// Whether the banner is closed; null when nothing is to review.
  Future<bool?> isClosed() async => (await _feed.items())
      .where((item) => item.id == _id && !item.cleared)
      .firstOrNull
      ?.dismissedFromBanner;

  Future<bool?> isClosedAt(int toReview, {bool isUploading = false}) async {
    await report(toReview, isUploading: isUploading);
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
    expect(await notice.isClosedAt(4), isTrue);
    expect(await notice.isClosedAt(5), isTrue);
    expect(await notice.isClosedAt(6), isFalse);

    // The only one is being imported, and the import is refused.
    expect(await notice.isClosedAt(1), isFalse);
    notice.close();
    expect(await notice.isClosedAt(0), isNull);
    expect(await notice.isClosedAt(1), isTrue);
    expect(await notice.isClosedAt(2), isFalse);
  });
}

void _uploadingTests() {
  test('it comes back once while an upload raises the number file by file, '
      'and again for what came after once that has ended', () async {
    final notice = _Notice();
    await notice.report(5);
    notice.close();
    expect(await notice.isClosedAt(5, isUploading: true), isTrue);
    expect(await notice.isClosedAt(6, isUploading: true), isFalse);
    notice.close();
    expect(await notice.isClosedAt(7, isUploading: true), isTrue);
    expect(await notice.isClosedAt(8, isUploading: true), isTrue);
    expect(await notice.isClosedAt(8), isFalse);

    notice.close();
    expect(await notice.isClosedAt(9, isUploading: true), isFalse);
    notice.close();
    expect(await notice.isClosedAt(9), isTrue);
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
      isUploading: isUploading,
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
    if (isClosed == false && random.nextBool()) {
      notice.close();
      closedAt = toReview;
    }
  }
}

void _manyStepsTests() {
  test('over many steps it opens only above the number it was closed at, once '
      'in each upload, and is never closed above it at rest', () async {
    for (var seed = 0; seed < 25; seed++) {
      await _checkManySteps(seed);
    }
  });
}

void main() {
  _numberTests();
  _uploadingTests();
  _manyStepsTests();
}
