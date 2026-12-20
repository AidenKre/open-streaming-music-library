// The library's stale cleanup must never reach the cover cache: it would
// leave files behind that the size and Clear cannot see.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/cover_cache_stale_period.dart';

import '../helpers/lib_sources.dart';

void main() {
  test('the stale period is far beyond any cover age', () {
    expect(
      coverCacheStalePeriod,
      greaterThanOrEqualTo(const Duration(days: 365 * 50)),
    );
  });

  test('the app builds its cover cache with that stale period', () {
    expect(
      libSources()['main.dart'],
      contains('stalePeriod: coverCacheStalePeriod,'),
    );
  });
}
