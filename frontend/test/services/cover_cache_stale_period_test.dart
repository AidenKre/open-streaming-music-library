// The library's stale cleanup must never reach the cover cache: it would
// leave files behind that the size and Clear cannot see.
import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/cover_cache.dart';

import '../helpers/memory_cover_cache.dart';

void main() {
  test('the stale period is far beyond any cover age', () {
    final cache = CoverDiskCache(
      repo: MemoryCoverIndex(),
      fileSystem: MemoryCoverFiles(),
      fileService: FakeCoverServer(),
    );

    expect(
      cache.config.stalePeriod,
      greaterThanOrEqualTo(const Duration(days: 365 * 50)),
    );
  });
}
