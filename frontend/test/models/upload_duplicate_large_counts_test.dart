import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/upload_duplicate_summary.dart';

import '../helpers/duplicate_check_fixtures.dart';

void _largeCountTests() {
  test('counts of 1,000 and more have a comma', () {
    final s = DuplicateSummary.of([
      for (var i = 0; i < 1100; i++)
        reviewItem(
          'match-$i',
          check: duplicateCheckJson(
            matches: [
              libraryMatchJson('t'),
              stagedMatchJson('m', batchUuid: 'b-1'),
              stagedMatchJson('o', batchUuid: 'b-other'),
            ],
            exact: coverageJson(pending: 5012, failed: 6012),
            fingerprint: coverageJson(notComparable: 7012),
          ),
        ),
      for (var i = 0; i < 1200; i++) reviewItem('new-$i'),
      for (var i = 0; i < 1300; i++)
        reviewItem('failed-$i', check: duplicateCheckJson(status: 'failed')),
    ]);
    expect(
      s.line,
      '1,100 of 3,600 files may already be in your library · '
      '1,100 files may be duplicates within this upload · '
      '1,100 files may match files in other uploads · '
      '1,200 files not checked for duplicates yet · '
      "the duplicate check couldn't run for 1,300 files",
    );
    expect(s.footnotes, [
      '5,012 library tracks not yet scanned',
      '6,012 library tracks could not be checked',
      '7,012 library tracks are too short or quiet to compare by sound',
    ]);
  });
}

void main() {
  _largeCountTests();
}
