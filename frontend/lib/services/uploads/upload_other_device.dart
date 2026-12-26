// Whether another device is sending an upload: judged from this device's
// own reads of the upload's items and its own clock, never from the server's
// `updated_at` (it also moves on validation, retries and commits). Pure
// model code: no I/O, no providers.
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:frontend/models/dto/upload_dtos.dart';
import 'package:frontend/models/upload_item_state.dart';

/// How long after the last arrival this device saw an upload still counts
/// as being sent: longer than two polls of the open page and than the gap
/// between two files of a sending device.
const otherDeviceArrivalWindow = Duration(minutes: 1);

/// What this device saw of the uploads' items: each item's state at the
/// previous read, and per batch the time of the last arrival seen.
class UploadArrivals {
  const UploadArrivals._(this._states, this._readAtMs, this._lastArrivalMs);

  static const empty = UploadArrivals._({}, {}, {});

  /// Item state at this device's previous read, by item UUID.
  final Map<String, UploadItemState> _states;

  /// This device's clock at that read, by item UUID.
  final Map<String, int> _readAtMs;

  /// This device's clock at the last arrival it saw, by batch UUID.
  final Map<String, int> _lastArrivalMs;

  /// How many items' previous reads are kept.
  @visibleForTesting
  int get trackedItems => _states.length;

  /// Records a read of [items] at [nowMs]. An item `receiving`, or one that
  /// was waiting for its bytes at the previous read and has moved on (but
  /// not to a cancel or an expiry), is an arrival for its batch. With no
  /// previous read of an item, or one older than [otherDeviceArrivalWindow],
  /// nothing is known about when it changed.
  /// An item read more than the window before [nowMs] is not kept: such a
  /// read answers nothing.
  UploadArrivals observe(List<UploadItem> items, int nowMs) {
    final window = otherDeviceArrivalWindow.inMilliseconds;
    final states = <String, UploadItemState>{};
    final readAt = <String, int>{};
    for (final MapEntry(key: item, value: at) in _readAtMs.entries) {
      if (nowMs - at > window) continue;
      states[item] = _states[item]!;
      readAt[item] = at;
    }
    final arrivals = {..._lastArrivalMs};
    for (final item in items) {
      final now = item.state;
      final before = _states[item.itemUuid];
      final beforeAt = _readAtMs[item.itemUuid];
      final arrived =
          now == UploadItemState.receiving ||
          (before != null &&
              beforeAt != null &&
              nowMs - beforeAt <= window &&
              UploadStateGroup.awaitingOrReceivingBytes.contains(before) &&
              !UploadStateGroup.awaitingOrReceivingBytes.contains(now) &&
              !UploadStateGroup.noArrival.contains(now));
      if (arrived) arrivals[item.batchUuid] = nowMs;
      states[item.itemUuid] = now;
      readAt[item.itemUuid] = nowMs;
    }
    return UploadArrivals._(states, readAt, arrivals);
  }

  /// Records at [nowMs] an arrival for each of [batchUuids] without reading
  /// its items: the server's own count of a `receiving` file in the batch
  /// says a file is arriving now. Nothing else is copied or changed.
  UploadArrivals seenReceiving(Set<String> batchUuids, int nowMs) {
    if (batchUuids.isEmpty) return this;
    return UploadArrivals._(_states, _readAtMs, {
      ..._lastArrivalMs,
      for (final batch in batchUuids) batch: nowMs,
    });
  }

  /// The batches with an arrival seen at most [otherDeviceArrivalWindow]
  /// before [nowMs].
  Set<String> sendingBatches(int nowMs) => {
    for (final e in _lastArrivalMs.entries)
      if (nowMs - e.value <= otherDeviceArrivalWindow.inMilliseconds) e.key,
  };
}
