import 'dart:async';

import 'package:flutter/foundation.dart' show mapEquals;
import 'package:frontend/models/upload_item_state.dart';
import 'package:frontend/services/uploads/upload_intent_store.dart';

/// The real store, recording each grouped count map as it is delivered to
/// the import sync.
class ForwardingIntentStore extends UploadIntentStore {
  ForwardingIntentStore({
    required super.db,
    required super.binding,
    required super.clock,
  });

  final delivered = <Map<UploadItemState, int>>[];
  final _waiters =
      <(bool Function(Map<UploadItemState, int>), Completer<void>)>[];

  /// Completes once [counts] has been delivered (at once if it was).
  Future<void> delivers(Map<UploadItemState, int> counts) =>
      deliversWhere((delivered) => mapEquals(delivered, counts));

  /// Completes once counts that [matches] were delivered (at once if they
  /// were).
  Future<void> deliversWhere(
    bool Function(Map<UploadItemState, int> counts) matches,
  ) {
    if (delivered.any(matches)) return Future.value();
    final waiter = Completer<void>();
    _waiters.add((matches, waiter));
    return waiter.future;
  }

  @override
  Stream<Map<UploadItemState, int>> watchStateCounts(String bindingToken) =>
      super.watchStateCounts(bindingToken).map((counts) {
        delivered.add(counts);
        for (final w in [..._waiters]) {
          if (w.$1(counts)) {
            _waiters.remove(w);
            w.$2.complete();
          }
        }
        return counts;
      });
}
