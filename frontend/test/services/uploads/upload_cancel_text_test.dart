// The words of the box an upload's Cancel opens: how many files are cancelled
// and how many are kept, never an unknown number shown as one.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_cancel_text.dart';

void main() {
  test('the box says how many files are cancelled and kept; a part at 0 is '
      'left out', () {
    expect(
      cancelRunBoxText(toCancel: 40, kept: 60),
      '40 files that are queued or uploading will be cancelled. '
      '60 files that already finished uploading are kept.',
    );
    expect(
      cancelRunBoxText(toCancel: 1, kept: 1),
      '1 file that is queued or uploading will be cancelled. '
      '1 file that already finished uploading is kept.',
    );
    expect(
      cancelRunBoxText(toCancel: 1200, kept: 0),
      '1,200 files that are queued or uploading will be cancelled.',
    );
  });

  test('an unknown number is never shown: the box says what is cancelled '
      'without one', () {
    const unknown =
        'Files that are queued or still uploading are cancelled. '
        'Files that already finished uploading are kept.';
    expect(cancelRunBoxText(toCancel: null, kept: 5), unknown);
    expect(cancelRunBoxText(toCancel: 5, kept: null), unknown);
    expect(cancelRunBoxText(toCancel: null, kept: null), unknown);
  });

  test('with nothing to cancel the box says so', () {
    expect(
      cancelRunBoxText(toCancel: 0, kept: 7),
      'Every file of this upload has finished uploading. '
      'Nothing is left to cancel.',
    );
  });
}
