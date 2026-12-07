import 'dart:math';

import 'package:frontend/services/clock.dart';

/// Makes upload batch ids that sort, as text, in the order this device made
/// them: RFC 9562 UUIDs of version 7 with a 12-bit counter ("Method 1").
///
/// Why: the batches of one upload are often made in the same second, and
/// both the server's batch list and the app's review break equal creation
/// times by the batch id; these ids keep the order the batches were made in,
/// also when the clock is set back.
///
/// Only batch ids are made here: item ids and operation ids stay version 4.
class OrderedBatchIds {
  OrderedBatchIds(this._clock, {Random? random})
    : _random = random ?? Random.secure();

  final Clock _clock;
  final Random _random;
  int _lastMs = -1;
  int _counter = 0;

  /// The next id, as lowercase canonical text
  /// `xxxxxxxx-xxxx-7xxx-yxxx-xxxxxxxxxxxx`; greater than every id this
  /// generator made before.
  String next() {
    final now = _clock.nowUtcMs();
    if (now > _lastMs) {
      _lastMs = now;
      _counter = 0;
    } else {
      _counter++;
      if (_counter > 0xfff) {
        _lastMs++;
        _counter = 0;
      }
    }
    final bytes = <int>[
      for (var shift = 40; shift >= 0; shift -= 8) (_lastMs >> shift) & 0xff,
      0x70 | (_counter >> 8),
      _counter & 0xff,
      0x80 | _random.nextInt(0x40),
      for (var i = 0; i < 7; i++) _random.nextInt(0x100),
    ];
    final hex = [
      for (final b in bytes) b.toRadixString(16).padLeft(2, '0'),
    ].join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-'
        '${hex.substring(20)}';
  }
}
