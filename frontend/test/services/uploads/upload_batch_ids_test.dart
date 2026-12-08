// Batch ids are made so that they sort in the order this device made them:
// the server and the app both break equal creation times by the batch id,
// so batches made in the same second must still list oldest first.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/uploads/upload_batch_ids.dart';

import '../../helpers/fake_clock.dart';

final _v7 = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

void main() {
  test('ids made under a frozen clock are version 7, distinct and each '
      'greater than the one before, past the counter of 4,096', () {
    final clock = FakeClock(startUtcMs: 1800000000123);
    final ids = OrderedBatchIds(clock, random: Random(1));

    final made = [for (var i = 0; i < 5000; i++) ids.next()];

    for (final id in made) {
      expect(id, matches(_v7));
    }
    for (var i = 1; i < made.length; i++) {
      expect(
        made[i].compareTo(made[i - 1]),
        greaterThan(0),
        reason: 'id $i is not greater than id ${i - 1}',
      );
    }
    expect(made.toSet(), hasLength(made.length));
    expect(
      made.first.replaceAll('-', '').substring(0, 12),
      1800000000123.toRadixString(16).padLeft(12, '0'),
    );
  });

  test('a later millisecond and a clock set back both give a greater id', () {
    final clock = FakeClock(startUtcMs: 1800000000000);
    final ids = OrderedBatchIds(clock, random: Random(1));
    final first = ids.next();

    clock.advance(const Duration(milliseconds: 1));
    final later = ids.next();
    expect(later.compareTo(first), greaterThan(0));

    clock.jumpWallClock(const Duration(hours: -1));
    final afterSetBack = ids.next();
    expect(afterSetBack.compareTo(later), greaterThan(0));
  });

  test('two generators at the same millisecond give different ids', () {
    final clock = FakeClock(startUtcMs: 1800000000000);
    final one = OrderedBatchIds(clock, random: Random(1)).next();
    final two = OrderedBatchIds(clock, random: Random(2)).next();
    expect(one, isNot(two));
  });
}
