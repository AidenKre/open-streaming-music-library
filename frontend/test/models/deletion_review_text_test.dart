import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/models/deletion_review_text.dart';

void main() {
  _numberTests();
  _streamTests();
}

void _streamTests() {
  test('the review says which music may stop, of one track and of several', () {
    expect(
      [streamsStopText(1), streamsStopText(2)],
      [
        'If this track is playing from the server on any device, it may stop '
            'before its end.',
        'Any of these tracks that is playing from the server may stop before '
            'its end, on every device.',
      ],
    );
  });
}

void _numberTests() {
  test('the review speaks of one track and of several, and never says that '
      'they are deleted already', () {
    expect(
      [
        deletionHeadline(1),
        removesFromServerText(1),
        checkingTracksText(1),
        deletingTracksText(1),
      ],
      [
        'Delete 1 track from the server permanently',
        'This removes this track from the server. Each device removes its '
            'download of this track when it next syncs.',
        'Checking the track with the server',
        'Deleting 1 track from the server.',
      ],
    );
    expect(
      [
        deletionHeadline(3),
        removesFromServerText(3),
        checkingTracksText(3),
        deletingTracksText(3),
        typeToConfirmText(3),
        wrongNumberText(3),
      ],
      [
        'Delete 3 tracks from the server permanently',
        'This removes these tracks from the server. Each device removes its '
            'downloads of these tracks when it next syncs.',
        'Checking the tracks with the server',
        'Deleting 3 tracks from the server.',
        'Type 3 to confirm',
        'This review has 3 tracks.',
      ],
    );
  });
}
