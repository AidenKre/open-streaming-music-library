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
/// previous read, and per batch the time of the last arrival seen. A read
/// changes it in place: taking over a large upload reads many pages, and no
/// page may cost a copy of the pages before it.
class UploadArrivals {
  /// This device's previous read of each item, by item UUID, the one read
  /// longest ago first.
  final _reads = <String, ({UploadItemState state, int atMs})>{};

  /// This device's clock at the last arrival it saw, by batch UUID.
  final _lastArrivalMs = <String, int>{};

  /// How many items' previous reads are kept.
  @visibleForTesting
  int get trackedItems => _reads.length;

  /// Records a read of [items] at [nowMs]. An item `receiving`, or one that
  /// was waiting for its bytes at the previous read and has moved on (but
  /// not to a cancel or an expiry), is an arrival for its batch. With no
  /// previous read of an item, or one older than [otherDeviceArrivalWindow],
  /// nothing is known about when it changed.
  /// An item read more than the window before [nowMs] is not kept: such a
  /// read answers nothing.
  void observe(List<UploadItem> items, int nowMs) {
    final window = otherDeviceArrivalWindow.inMilliseconds;
    // One pass: to ask for the first key again after each removal walks past
    // all that were removed before it.
    final expired = _reads.keys
        .takeWhile((item) => nowMs - _reads[item]!.atMs > window)
        .toList();
    expired.forEach(_reads.remove);
    for (final item in items) {
      final now = item.state;
      // Taken out and put back, so the order stays that of the reads.
      final before = _reads.remove(item.itemUuid);
      final arrived =
          now == UploadItemState.receiving ||
          (before != null &&
              nowMs - before.atMs <= window &&
              UploadStateGroup.awaitingOrReceivingBytes.contains(
                before.state,
              ) &&
              !UploadStateGroup.awaitingOrReceivingBytes.contains(now) &&
              !UploadStateGroup.noArrival.contains(now));
      if (arrived) _lastArrivalMs[item.batchUuid] = nowMs;
      _reads[item.itemUuid] = (state: now, atMs: nowMs);
    }
  }

  /// Records at [nowMs] an arrival for each of [batchUuids] without reading
  /// its items: the server's own count of a `receiving` file in the batch
  /// says a file is arriving now.
  void seenReceiving(Set<String> batchUuids, int nowMs) {
    for (final batch in batchUuids) {
      _lastArrivalMs[batch] = nowMs;
    }
  }

  /// The batches with an arrival seen at most [otherDeviceArrivalWindow]
  /// before [nowMs].
  Set<String> sendingBatches(int nowMs) => {
    for (final e in _lastArrivalMs.entries)
      if (nowMs - e.value <= otherDeviceArrivalWindow.inMilliseconds) e.key,
  };
}
