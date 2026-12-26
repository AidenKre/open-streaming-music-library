import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_duplicate_banners.dart';

import '../../helpers/duplicate_check_fixtures.dart';

DuplicateBanner _exactMatches(List<bool?> available) => DuplicateBanners.of(
  reviewItem(
    'i-1',
    check: duplicateCheckJson(
      matches: [
        for (final (i, isThere) in available.indexed)
          libraryMatchJson('t-$i', available: isThere),
      ],
    ),
  ),
).banners.single;

void _headlineTests() {
  test('a file whose exact matches were all deleted is not said to be in the '
      'library, and still asks for the choice', () {
    const gone = 'Same audio as a track that is no longer in your library';
    const present = 'This audio is already in your library';
    for (final (available, headline) in [
      ([false], gone),
      ([false, false], gone),
      ([false, true], present),
      ([true, false], present),
    ]) {
      final banner = _exactMatches(available);
      expect(banner.headline, headline, reason: '$available');
      expect(banner.needsChoice, isTrue, reason: '$available');
    }
  });
}

void main() {
  _headlineTests();
}
