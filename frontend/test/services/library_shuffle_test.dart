import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/library_shuffle.dart';
import 'package:riverpod/riverpod.dart';

import '../helpers/test_container.dart';

void main() {
  test('a library has music when it has a track or cannot be counted, and '
      'while it is being counted that is not known', () {
    bool? hasMusicAt(AsyncValue<int> count) => testContainer(
      overrides: [libraryTrackCountProvider.overrideWithValue(count)],
    ).read(libraryHasMusicProvider);

    expect(hasMusicAt(const AsyncLoading()), isNull);
    expect(hasMusicAt(const AsyncData(0)), isFalse);
    expect(hasMusicAt(const AsyncData(1)), isTrue);
    expect(hasMusicAt(AsyncError('no disk', StackTrace.empty)), isTrue);
  });
}
